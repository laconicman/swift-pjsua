import Foundation

/// What ``VoIPPushHandler`` reads from a VoIP push: the identifiers that match it to the INVITE
/// that follows, a handle to show, and whether the call is video.
///
/// Two payload schemas are decoded — the server side is unifying on the first, so both must
/// work through the transition period:
///
/// **Flexisip** (`AppleRequest`, checked in its 2.6.2 source):
///
/// ```json
/// { "aps": { "sound": "", "loc-key": "IC_MSG", "loc-args": ["…"],
///            "call-id": "<SIP Call-ID>", "uuid": "<+sip.instance>", "send-time": "…" },
///   "from-uri": "sip:…", "display-name": "…", "pn_ttl": 90, "customPayload": {} }
/// ```
///
/// **FPNS** — the SBC backend's own format. Its caller fields may sit at the top level or
/// inside `aps`; both are read, top level first. The keys: `caller_sip_username`
/// (`user@domain`), `caller_sip_displayname`, `caller_name`, `caller_position`,
/// `caller_image`, `caller_id`, `registrar` (which can literally be the string `"<null>"`),
/// `call-id`, `is_video`.
///
/// `aps.uuid` is the **device's** instance ID, not a call identifier, so it is never used as
/// the CallKit UUID (Tech-Debt TD-30). The earlier placeholder schema's `sip_call_id` and
/// `from` are still read as a fallback; its `call_uuid` is not (TD-30). FPNS's remaining
/// enrichment fields — `registrar`, `caller_id`, `caller_position`, `caller_image` — are
/// app-level concerns and deliberately not surfaced here.
struct VoIPPushPayload {
    /// The INVITE's `Call-ID`: `call-id` at the top level or inside `aps` (Flexisip and FPNS
    /// spell it the same), else the placeholder schema's `sip_call_id`.
    var sipCallID: String?
    /// Who is calling: Flexisip's `display-name` / `from-uri` / `from` (read at the top level,
    /// then inside `aps`, like `call-id`), else FPNS's `caller_name` /
    /// `caller_sip_displayname` / `caller_sip_username`, else `"Unknown"`.
    var handle: String
    /// Whether the push announces a video call — FPNS's `is_video`, at either level.
    /// Flexisip payloads don't carry it. The registry OR-merges `hasVideo`, so the INVITE's
    /// SDP can upgrade a `false` here to `true`, but nothing ever downgrades a `true` — a
    /// wrong `is_video: true` would stick.
    var hasVideo: Bool

    init(_ payload: [AnyHashable: Any]) {
        let aps = payload["aps"] as? [AnyHashable: Any]
        /// A string read raw — empty counts as absent (partner-ios `nilIfEmpty`).
        func text(_ value: Any?) -> String? {
            (value as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        /// A string key read at the top level, then inside `aps` — FPNS sends caller fields
        /// in either place.
        func field(_ key: String) -> String? { text(payload[key]) ?? text(aps?[key]) }
        /// `caller_name` is whitespace-trimmed before the empty check (partner-ios
        /// `callerDisplayName`).
        func trimmedField(_ key: String) -> String? {
            func trimmed(_ value: Any?) -> String? {
                (value as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .flatMap { $0.isEmpty ? nil : $0 }
            }
            return trimmed(payload[key]) ?? trimmed(aps?[key])
        }
        /// `caller_sip_displayname` arrives wrapped in literal quotes; strip them, then
        /// treat a blank remainder as absent (partner-ios `sanitizedSipDisplayName`).
        func displayName(_ key: String) -> String? {
            guard let raw = field(key) else { return nil }
            let unquoted = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let trimmed = unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        sipCallID = field("call-id") ?? text(payload["sip_call_id"])
        hasVideo = (payload["is_video"] as? Bool) ?? (aps?["is_video"] as? Bool) ?? false
        handle = field("display-name") ?? field("from-uri") ?? field("from")
            ?? trimmedField("caller_name") ?? displayName("caller_sip_displayname")
            ?? field("caller_sip_username") ?? "Unknown"
    }
}
