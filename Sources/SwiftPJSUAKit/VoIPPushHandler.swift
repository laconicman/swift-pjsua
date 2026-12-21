import Foundation
import os
import PushKit
import SwiftPJSUA

/// Routes APNs pushes to the engine and CallKit:
///
/// - a **VoIP** push (PushKit, ``pushRegistry(_:didReceiveIncomingPushWith:for:)``) reports an
///   incoming call to CallKit, deduplicated against the SIP INVITE via ``CallIdentity``;
/// - a **silent** background push — which is delivered through the app delegate's
///   `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`, **not** PushKit —
///   is forwarded to ``handleSilentPush(_:account:updatingPush:)`` to re-REGISTER with updated
///   push parameters (``PJSUA/reRegister(_:updatingPush:wait:)``).
///
/// The VoIP payload contract is Flexisip's (see ``VoIPPushPayload``). The silent-push schema
/// (`action == "reregister"`) is still a placeholder to be matched to a real server, and the app
/// owns the `PKPushRegistry` instance and its registration.
///
/// - SeeAlso: Responding to VoIP Notifications from PushKit
///   (<https://developer.apple.com/documentation/PushKit/responding-to-voip-notifications-from-pushkit>);
///   Pushing background updates to your App
///   (<https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app>).
public final class VoIPPushHandler: NSObject, PKPushRegistryDelegate {
    private static let logger = Logger(subsystem: "io.github.laconicman.SwiftPJSUAKit",
                                       category: "VoIPPushHandler")

    private let engine: PJSUA
    private let callKit: CallKitController

    public init(engine: PJSUA, callKit: CallKitController) {
        self.engine = engine
        self.callKit = callKit
        super.init()
    }

    // MARK: PKPushRegistryDelegate

    public func pushRegistry(_ registry: PKPushRegistry,
                             didUpdate pushCredentials: PKPushCredentials,
                             for type: PKPushType) {
        // pushCredentials.token is the APNs token. The app builds a PushConfiguration from it
        // and (re)registers; see PushConfiguration.apns(...) and PJSUA.reRegister(_:updatingPush:wait:).
    }

    // Modern async variant of `pushRegistry(_:didReceiveIncomingPushWith:for:)` (iOS 11+,
    // available at our iOS 17 floor). A VoIP push MUST result in a CallKit incoming-call
    // report before this method **returns** — i.e. before the `async` task completes — or iOS
    // terminates the app and repeated failures revoke the VoIP token. Reporting via `await`
    // here and returning afterwards satisfies that contract without the old completion-handler
    // dance. The payload may carry a server call UUID and the SIP Call-ID so the report dedups
    // against the INVITE that follows (see ``CallIdentity``).
    //
    // TODO: When the deployment target reaches iOS 26.4+, adopt
    // `pushRegistry(_:didReceiveIncomingVoIPPushWith:metadata:withCompletionHandler:)` and
    // honour `PKVoIPPushMetadata.mustReport` — it is `false` when the app is foreground / a
    // call is already active / the push arrived late, which lets us skip a redundant
    // CallKit report and is directly useful for the dual-mode no-double-ring path.
    public func pushRegistry(_ registry: PKPushRegistry,
                             didReceiveIncomingPushWith payload: PKPushPayload,
                             for type: PKPushType) async {
        _ = await handleIncomingPush(payload.dictionaryPayload, for: type)
    }

    /// Report a VoIP push's incoming call to CallKit and return the outcome — the form apps
    /// that own their `PKPushRegistry` should call (``pushRegistry(_:didReceiveIncomingPushWith:for:)``
    /// discards it to satisfy the delegate signature).
    ///
    /// The returned ``IncomingCallReport/isNew`` tells the app whether this push bound a call
    /// nobody had reported yet — `false` when the matching INVITE, an earlier delivery of the
    /// same push, or another push for the same `call-id` reported it first. A `false` push
    /// carries nothing new, so apps can gate engine wake-up on `report.isNew`; note that
    /// `false` doesn't guarantee CallKit is ringing — a report still in flight can be refused
    /// (see ``IncomingCallReport/isNew``).
    ///
    /// - Returns: the report, or `nil` when `type` isn't `.voIP` or CallKit refused to ring —
    ///   both meaning "no new pending call to act on".
    @discardableResult
    public func handleIncomingPush(_ payload: [AnyHashable: Any],
                                   for type: PKPushType) async -> IncomingCallReport? {
        guard type == .voIP else { return nil }

        let push = VoIPPushPayload(payload)
        // The Call-ID stays private: what a library logs in public is the host app's call.
        // A push without one derives a random CallKit UUID — no dedup with the INVITE, and
        // every delivery rings again — which both live schemas make anomalous enough to log
        // as an error (an FPNS keep-alive push lands here too; the app-side actionable check
        // is what keeps those from ringing).
        if let callID = push.sipCallID {
            Self.logger.notice("VoIP push: call-id \(callID, privacy: .private(mask: .hash))")
        } else {
            Self.logger.error("VoIP push without call-id: CallKit UUID is random, no dedup with the INVITE")
        }

        do {
            // No server UUID: the push and the INVITE both derive the UUID from the Call-ID, which
            // is what keeps them one call (Tech-Debt TD-30).
            let report = try await callKit.reportIncomingCall(serverUUID: nil,
                                                              sipCallID: push.sipCallID,
                                                              handle: push.handle,
                                                              hasVideo: push.hasVideo)
            // Reported now, or already by the INVITE; the router logs which.
            Self.logger.notice("VoIP push: the call is in CallKit as \(report.uuid, privacy: .public)")
            return report
        } catch {
            // PushKit's contract is satisfied — reportNewIncomingCall ran before this returns. The
            // system declined to ring (blocked caller, DND), which is its prerogative; nothing for
            // us to do beyond surfacing the refusal in the log.
            Self.logger.error("VoIP push report declined by CallKit: \(error, privacy: .public)")
            return nil
        }
    }

    // MARK: Silent push → re-REGISTER

    /// Handle a **silent** background push by re-REGISTERing `account`, optionally swapping in new
    /// push parameters. Call this from the app delegate's
    /// `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` — silent pushes do
    /// **not** flow through PushKit.
    ///
    /// This path is deliberately independent of the VoIP-push answer path and of app-lifecycle
    /// events: ``PJSUA/reRegister(_:updatingPush:wait:)`` only mutates this account's config and
    /// registration, so a silent re-REGISTER cannot race or tear down an in-flight incoming call.
    /// To carry a *regular* APNs token instead of the VoIP `pn-param` (a deviated scenario), build
    /// the override with ``PushConfiguration/init(params:scope:)`` or
    /// ``PushConfiguration/apns(teamID:bundleID:token:pushType:scope:)`` (e.g. `pushType: ""`).
    ///
    /// - Parameters:
    ///   - payload: the silent push's `dictionaryPayload` (or `userInfo`).
    ///   - account: the account to refresh; the app holds this from
    ///     ``PJSUA/addAccount(_:credentials:wait:)``.
    ///   - push: replacement push parameters, or `nil` to keep the account's current ones.
    public func handleSilentPush(_ payload: [AnyHashable: Any],
                                 account: AccountID,
                                 updatingPush push: PushConfiguration? = nil) async {
        // Skeleton contract: a silent push carrying `"action": "reregister"` asks the client to
        // refresh its registration (e.g. the server rotated push routing). Unrelated silent pushes
        // are ignored. Match this to the real server payload schema.
        guard (payload["action"] as? String) == "reregister" else { return }
        do {
            try await engine.reRegister(account, updatingPush: push)
        } catch {
            // Best-effort: the account's periodic REGISTER refresh recovers if this fails.
        }
    }
}
