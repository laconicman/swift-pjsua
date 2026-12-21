import XCTest
@testable import SwiftPJSUAKit

final class VoIPPushPayloadTests: XCTestCase {
    /// The shape Flexisip 2.6.2 sends (`AppleRequest`, PushType::VoIP), as JSON-decoded by iOS.
    func testFlexisipPayload() throws {
        let json = #"""
        { "aps": { "sound": "", "loc-key": "IC_MSG", "loc-args": ["Alice"],
                   "call-id": "1-97362@192.168.64.1",
                   "uuid": "<urn:uuid:fd3b6f76-b04d-44a8-9e15-788bf09fc0f8>",
                   "send-time": "2026-10-05 13:17:23" },
          "from-uri": "sip:alice@example.com", "display-name": "Alice", "pn_ttl": 90,
          "customPayload": {} }
        """#
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [AnyHashable: Any])
        let push = VoIPPushPayload(payload)
        XCTAssertEqual(push.sipCallID, "1-97362@192.168.64.1")
        XCTAssertEqual(push.handle, "Alice")
    }

    /// With `display-from-uri=false` (Flexisip's default) both caller fields arrive empty.
    func testFlexisipPayloadWithoutCallerFallsBackToUnknown() {
        let push = VoIPPushPayload(["aps": ["call-id": "c1"], "from-uri": "", "display-name": ""])
        XCTAssertEqual(push.sipCallID, "c1")
        XCTAssertEqual(push.handle, "Unknown")
    }

    func testFlexisipPayloadWithURIOnly() {
        let push = VoIPPushPayload(["aps": ["call-id": "c1"], "from-uri": "sip:bob@example.com",
                                    "display-name": ""])
        XCTAssertEqual(push.handle, "sip:bob@example.com")
    }

    /// `call_uuid` is ignored (TD-30): the call is identified by its Call-ID alone.
    func testPlaceholderKeysStillRead() {
        let push = VoIPPushPayload(["call_uuid": UUID().uuidString, "sip_call_id": "c2",
                                    "from": "sip:carol@example.com"])
        XCTAssertEqual(push.sipCallID, "c2")
        XCTAssertEqual(push.handle, "sip:carol@example.com")
    }

    // MARK: FPNS format

    /// The SBC backend's own schema: caller fields at the top level, `call-id` and
    /// `is_video` alongside them.
    func testFPNSPayloadTopLevel() {
        let push = VoIPPushPayload([
            "aps": ["push-type": "INCOMING_CALL"],
            "caller_sip_username": "6312@flat.ru",
            "caller_name": "Alice",
            "caller_sip_displayname": "\"Alice A.\"",
            "call-id": "fpns-call-1",
            "is_video": true,
        ])
        XCTAssertEqual(push.sipCallID, "fpns-call-1")
        XCTAssertEqual(push.handle, "Alice")
        XCTAssertTrue(push.hasVideo)
    }

    /// The same keys nested inside `aps` decode identically — FPNS puts caller fields in
    /// either place.
    func testFPNSPayloadNestedInAps() {
        let push = VoIPPushPayload([
            "aps": [
                "call-id": "fpns-call-2",
                "is_video": true,
                "caller_sip_username": "6312@flat.ru",
                "caller_sip_displayname": "\"Bob B.\"",
            ] as [String: Any],
        ])
        XCTAssertEqual(push.sipCallID, "fpns-call-2")
        XCTAssertEqual(push.handle, "Bob B.")
        XCTAssertTrue(push.hasVideo)
    }

    /// Without `caller_name`, the display name is the next FPNS candidate; literal quotes
    /// are stripped.
    func testFPNSPayloadDisplayNameWithoutCallerName() {
        let push = VoIPPushPayload(["caller_sip_displayname": "\"Carol C.\"",
                                    "caller_sip_username": "7@flat.ru"])
        XCTAssertEqual(push.handle, "Carol C.")
    }

    /// With only the SIP username left, the handle is the full `user@domain` — the same
    /// role `from-uri` plays for Flexisip.
    func testFPNSPayloadFallsBackToUsername() {
        let push = VoIPPushPayload(["caller_sip_username": "6312@flat.ru", "call-id": "c9"])
        XCTAssertEqual(push.handle, "6312@flat.ru")
    }

    /// An "empty FPNS storm" — caller fields present but blank, no `call-id` — decodes to
    /// no Call-ID, `"Unknown"` and no video, exactly like a blank Flexisip payload.
    func testFPNSPayloadEmptyFields() {
        let push = VoIPPushPayload(["aps": ["caller_name": "", "caller_sip_username": ""] as [String: Any]])
        XCTAssertNil(push.sipCallID)
        XCTAssertEqual(push.handle, "Unknown")
        XCTAssertFalse(push.hasVideo)
    }

    /// Flexisip payloads carry no `is_video`: `hasVideo` stays false and the INVITE's SDP
    /// decides later.
    func testFlexisipPayloadHasNoVideoFlag() {
        let push = VoIPPushPayload(["aps": ["call-id": "c1"], "display-name": "Alice"])
        XCTAssertFalse(push.hasVideo)
    }

    /// A Flexisip-style payload that also carries `is_video` inside `aps` still reports it.
    func testIsVideoReadInsideAps() {
        let push = VoIPPushPayload(["aps": ["call-id": "c1", "is_video": true]])
        XCTAssertTrue(push.hasVideo)
    }
}
