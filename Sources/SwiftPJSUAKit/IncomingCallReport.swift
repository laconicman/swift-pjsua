import Foundation

/// The outcome of reporting an incoming call to CallKit — from a VoIP push
/// (``VoIPPushHandler/handleIncomingPush(_:for:)``) or the SIP INVITE that follows it.
///
/// The push and the INVITE describe one logical call (``CallIdentity`` derives the same
/// CallKit UUID from the SIP `Call-ID` on both paths), so whichever arrives second gets
/// `isNew == false`: its report was deduplicated onto the entry the first one created.
public struct IncomingCallReport: Sendable, Equatable {
    /// The CallKit UUID the call was reported under — stable across push and INVITE.
    public let uuid: UUID
    /// Whether this report was the call's first sighting: `true` when it created the
    /// ``CallRegistry`` entry and rang CallKit; `false` when the matching INVITE or an
    /// earlier push had already reported the same call — the router may still update that
    /// entry (e.g. a video upgrade), and `false` does not guarantee CallKit accepted the
    /// earlier report: one still in flight can still be refused.
    public let isNew: Bool

    public init(uuid: UUID, isNew: Bool) {
        self.uuid = uuid
        self.isNew = isNew
    }
}
