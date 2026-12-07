import XCTest
@testable import TE0950Core

private func relayMetadata() -> [String: Any] {
    ["transport":"mjpeg-https", "base_url":HTTPSFallback.reviewedOrigin, "stream_path":"/api/v1/vision/stream.mjpeg",
     "width":960, "height":540, "max_fps":8, "max_jpeg_bytes":262144, "max_session_seconds":1800,
     "client_id_header":"X-Vision-Client-ID", "resume_replaces_previous_stream":true,
     "paid_relay":false, "phone_vpn_required":false]
}
private func relayDescriptor(_ fallback: Any?, preferred: Any? = nil,
                             origin: String = HTTPSFallback.trustedDiscoveryOrigin,
                             allowLocalMock: Bool = false) throws -> MediaDescriptor {
    var object: [String: Any] = ["schema":"te0950.vision-media.v1", "transport":"webrtc-direct",
        "offer_path":"/api/v1/vision/webrtc/sessions", "ice_servers":[["urls":["stun:stun.cloudflare.com:3478"]]],
        "video_codec":"H264", "max_viewers":2, "keepalive_seconds":20, "lease_seconds":75,
        "max_session_seconds":1800, "paid_relay":false]
    object["https_fallback"] = fallback
    object["https_preferred"] = preferred
    return try MediaDescriptor.decode(JSONSerialization.data(withJSONObject: object), trustedOrigin: URL(string:origin), allowLocalMock:allowLocalMock)
}
final class HTTPSFallbackTests: XCTestCase {
    func testOnlyExactReviewedOriginFromTrustedDiscoveryCanReceiveCredential() throws {
        XCTAssertNotNil(try relayDescriptor(relayMetadata()).https_fallback)
        XCTAssertNil(try relayDescriptor(relayMetadata(), origin:"https://untrusted.invalid").https_fallback)
        for url in ["http://bera-pc.tailc96e02.ts.net:8443", "https://bera-pc.tailc96e02.ts.net",
                    "https://bera-pc.tailc96e02.ts.net:443", HTTPSFallback.reviewedOrigin + "/",
                    HTTPSFallback.reviewedOrigin + "?x=1", HTTPSFallback.reviewedOrigin + "#fragment",
                    "https://user@bera-pc.tailc96e02.ts.net:8443", "https://bera-pc.tailc96e02.ts.net.evil.invalid:8443",
                    "https://localhost:8443"] {
            var value = relayMetadata(); value["base_url"] = url
            XCTAssertNil(try relayDescriptor(value).https_fallback)
        }
    }
    func testMissingMalformedAndUnsafeFallbackLeaveLegacyDirectUsable() throws {
        for value: Any? in [nil, NSNull(), "malformed", ["transport":"mjpeg-https"]] {
            let descriptor = try relayDescriptor(value)
            XCTAssertEqual(descriptor.transport,"webrtc-direct"); XCTAssertNil(descriptor.https_fallback)
        }
        for (field, value): (String, Any) in [("stream_path","/other"),("max_jpeg_bytes",262145),("max_fps",9),
            ("max_session_seconds",1801),("paid_relay",true),("phone_vpn_required",true),
            ("client_id_header","Authorization"),("resume_replaces_previous_stream",false)] {
            var object = relayMetadata(); object[field] = value
            XCTAssertNil(try relayDescriptor(object).https_fallback)
        }
    }
    func testRejectedPreferredNeverErasesOrMutatesLegacyFallback() throws {
        let legacy = try XCTUnwrap(relayDescriptor(relayMetadata()).https_fallback)
        for preferred: Any? in [nil, NSNull(), "malformed", ["base_url":"https://unreviewed.invalid"], relayMetadata()] {
            let descriptor = try relayDescriptor(relayMetadata(),preferred:preferred)
            XCTAssertNil(descriptor.https_preferred)
            XCTAssertEqual(descriptor.https_fallback,legacy)
            XCTAssertEqual(descriptor.httpsVideo,legacy)
        }
        var unreviewed = relayMetadata()
        unreviewed["base_url"] = "https://unreviewed.invalid"
        unreviewed["continuity"] = preferredContinuity()
        let descriptor = try relayDescriptor(relayMetadata(),preferred:unreviewed)
        XCTAssertNil(descriptor.https_preferred)
        XCTAssertEqual(descriptor.httpsVideo,legacy)
        XCTAssertNil(try relayDescriptor(nil,preferred:unreviewed).httpsVideo)
        XCTAssertNil(try relayDescriptor(relayMetadata(),preferred:unreviewed,origin:"https://untrusted.invalid").httpsVideo)
    }
    private func preferredContinuity() -> [String:Any] {
        ["request_header":"X-Vision-Continuity","request_value":"lease-v1",
         "keepalive_path":"/api/v1/vision/stream/keepalive","keepalive_seconds":20,
         "lease_seconds":75,"lease_id_header":"X-Vision-Lease-ID"]
    }
    func testExactDedicatedVideoOriginRequiresTrustedDiscoveryAndRenewal() throws {
        var preferred = relayMetadata()
        preferred["base_url"] = HTTPSFallback.reviewedPreferredOrigin
        preferred["continuity"] = preferredContinuity()
        let descriptor = try relayDescriptor(relayMetadata(),preferred:preferred)
        XCTAssertEqual(descriptor.https_preferred?.base_url,HTTPSFallback.reviewedPreferredOrigin)
        XCTAssertEqual(descriptor.https_fallback?.base_url,HTTPSFallback.reviewedOrigin)
        XCTAssertEqual(descriptor.httpsVideo,descriptor.https_preferred)
        for cellular in [false,true] {
            XCTAssertEqual(VideoSelection.initial(cellular:cellular,fallback:descriptor.httpsVideo),.httpsRelay)
            XCTAssertEqual(VideoSelection.initial(cellular:cellular,fallback:descriptor.httpsVideo,preference:.directH264),.direct)
        }
        XCTAssertNil(try relayDescriptor(nil,preferred:preferred,origin:"https://untrusted.invalid").httpsVideo)
        XCTAssertNil(try relayDescriptor(nil,preferred:preferred,origin:HTTPSFallback.trustedDiscoveryOrigin+"/").httpsVideo)
        preferred.removeValue(forKey:"continuity")
        let unleased = try relayDescriptor(relayMetadata(),preferred:preferred)
        XCTAssertNil(unleased.https_preferred); XCTAssertEqual(unleased.httpsVideo,unleased.https_fallback)
        XCTAssertNil(try relayDescriptor(preferred).https_fallback)
    }
    func testDedicatedOriginRejectsAllUnreviewedVariantsWithoutErasingLegacy() throws {
        let base = HTTPSFallback.reviewedPreferredOrigin
        for address in [base+"/",base+":443",base+":8443",base+"?x=1",base+"#fragment",
                        "http://te0950-video.tailc96e02.ts.net",
                        "https://user@te0950-video.tailc96e02.ts.net",
                        "https://te0950-video.tailc96e02.ts.net.evil.invalid",
                        "https://te0950-video-1.tailc96e02.ts.net"] {
            var preferred = relayMetadata(); preferred["base_url"] = address
            preferred["continuity"] = preferredContinuity()
            let descriptor = try relayDescriptor(relayMetadata(),preferred:preferred)
            XCTAssertNil(descriptor.https_preferred,address)
            XCTAssertEqual(descriptor.httpsVideo?.base_url,HTTPSFallback.reviewedOrigin,address)
        }
    }
    func testPreferredRequiresReviewedStandardHTTPSAndRenewal() throws {
        var sameLegacyOrigin = relayMetadata()
        sameLegacyOrigin["continuity"] = preferredContinuity()
        // The reviewed legacy8443 origin is not a qualified preferred443 origin.
        XCTAssertNil(try relayDescriptor(relayMetadata(),preferred:sameLegacyOrigin).https_preferred)
        for address in ["https://bera-pc.tailc96e02.ts.net", "https://bera-pc.tailc96e02.ts.net:443",
                        "https://te0950-video.unreviewed.invalid", "http://localhost:18769"] {
            var preferred = sameLegacyOrigin; preferred["base_url"] = address
            let descriptor = try relayDescriptor(relayMetadata(),preferred:preferred)
            XCTAssertNil(descriptor.https_preferred)
            XCTAssertEqual(descriptor.httpsVideo?.base_url,HTTPSFallback.reviewedOrigin)
        }
    }
    #if DEBUG && targetEnvironment(simulator)
    func testDebugSimulatorPreferredSelectionRequiresExplicitMockAndDoesNotReplaceLegacyField() throws {
        var legacy = relayMetadata(); legacy["base_url"] = "http://localhost:18768"
        var preferred = relayMetadata(); preferred["base_url"] = "http://localhost:18769"
        preferred["continuity"] = preferredContinuity()
        let descriptor = try relayDescriptor(legacy,preferred:preferred,origin:"http://localhost:18768",allowLocalMock:true)
        XCTAssertEqual(descriptor.https_fallback?.base_url,"http://localhost:18768")
        XCTAssertEqual(descriptor.https_preferred?.base_url,"http://localhost:18769")
        XCTAssertEqual(descriptor.httpsVideo,descriptor.https_preferred)
        XCTAssertEqual(VideoSelection.initial(cellular:false,fallback:descriptor.httpsVideo),.httpsRelay)
        preferred.removeValue(forKey:"continuity")
        let noRenewal = try relayDescriptor(legacy,preferred:preferred,origin:"http://localhost:18768",allowLocalMock:true)
        XCTAssertNil(noRenewal.https_preferred); XCTAssertEqual(noRenewal.httpsVideo,noRenewal.https_fallback)
        XCTAssertNil(try relayDescriptor(legacy,preferred:preferred,origin:"http://localhost:18768").httpsVideo)
    }
    #endif
    func testCellularPreferenceAndFreshSourceOnlyFallbackPolicy() throws {
        let fallback = try XCTUnwrap(relayDescriptor(relayMetadata()).https_fallback)
        XCTAssertEqual(VideoSelection.initial(cellular:true,fallback:fallback),.httpsRelay)
        XCTAssertEqual(VideoSelection.initial(cellular:false,fallback:fallback),.direct)
        XCTAssertEqual(VideoSelection.initial(cellular:true,fallback:nil),.direct)
        for error: DirectVideoError in [.iceFailed,.secureMediaFailed,.mediaUnavailable,.gatherTimeout,.mediaStalled] {
            XCTAssertTrue(VideoSelection.shouldFallback(after:error,sourceFresh:true,fallback:fallback))
            XCTAssertFalse(VideoSelection.shouldFallback(after:error,sourceFresh:false,fallback:fallback))
        }
        for error: DirectVideoError in [.api(401),.api(403),.invalidDescriptor,.rotateSession,.negotiation] {
            XCTAssertFalse(VideoSelection.shouldFallback(after:error,sourceFresh:true,fallback:fallback))
        }
    }
    func testMediaDeadlineStallAndRenewalDependOnlyOnDecodedFrames() throws {
        var progress = RelayProgress(now:100,maximumSeconds:1800)
        XCTAssertNoThrow(try progress.check(now:119.999))
        XCTAssertThrowsError(try progress.check(now:120)) { XCTAssertEqual($0 as? DirectVideoError,.mediaUnavailable) }
        progress.decoded(at:121)
        XCTAssertEqual(progress.frames,1)
        XCTAssertNoThrow(try progress.check(now:130.9))
        XCTAssertThrowsError(try progress.check(now:131)) { XCTAssertEqual($0 as? DirectVideoError,.mediaStalled) }
        progress.decoded(at:1869)
        XCTAssertThrowsError(try progress.check(now:1870)) { XCTAssertEqual($0 as? DirectVideoError,.rotateSession) }
    }
    func testGenerationRejectsLateFrameAfterDisconnectAndReconnect() {
        var generation = ConnectionGeneration()
        let first = generation.advance(); XCTAssertTrue(generation.accepts(first))
        _ = generation.advance(); XCTAssertFalse(generation.accepts(first))
        let next = generation.advance(); XCTAssertFalse(generation.accepts(first)); XCTAssertTrue(generation.accepts(next))
    }
    private func part(_ id: String, length: String = "4", extra: String = "") -> Data {
        Data(("--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(length)\r\nX-Frame-Id: \(id)\r\n" + extra + "\r\n").utf8) + Data([255,216,255,217]) + Data("\r\n".utf8)
    }
    func testRelayFragmentedBytesIncreasingHugeIDsAndLatestOnly() throws {
        let wire = part("0009",extra:"X-Future: ignored\r\n") + part("10") + part(String(repeating:"9",count:100))
        var parser = try MJPEGParser(contentType:"multipart/x-mixed-replace; boundary=te0950frame",limits:.relay)
        var ids: [String] = []
        for byte in wire { if let frame = try parser.feed(Data([byte])) { ids.append(frame.id) } }
        XCTAssertEqual(ids,["0009","10",String(repeating:"9",count:100)])
        XCTAssertLessThanOrEqual(parser.peakBufferedBytes,262144 + 16384)
        var coalesced = try MJPEGParser(contentType:"multipart/x-mixed-replace; boundary=te0950frame",limits:.relay)
        XCTAssertEqual(try coalesced.feed(wire)?.id,ids.last)
    }
    func testRelayRejectsDuplicateDecreasingIDsAndResetsOnNewConnection() throws {
        for pair in [("2","2"),("2","0002"),("10","9")] {
            var parser = try MJPEGParser(contentType:"multipart/x-mixed-replace; boundary=te0950frame",limits:.relay)
            _ = try parser.feed(part(pair.0))
            XCTAssertThrowsError(try parser.feed(part(pair.1)))
        }
        var restarted = try MJPEGParser(contentType:"multipart/x-mixed-replace; boundary=te0950frame",limits:.relay)
        XCTAssertEqual(try restarted.feed(part("1"))?.id,"1")
    }
    func testRelayLimitsRejectOversizeInvalidLengthAndHeaderAccumulation() throws {
        for length in ["262145","-1","0","9999999999999999999999999999999999"] {
            var parser = try MJPEGParser(contentType:"multipart/x-mixed-replace; boundary=te0950frame",limits:.relay)
            XCTAssertThrowsError(try parser.feed(part("1",length:length)))
        }
        var parser = try MJPEGParser(contentType:"multipart/x-mixed-replace; boundary=te0950frame",limits:.relay)
        let wire = Data(("--te0950frame\r\nX-Large: " + String(repeating:"a",count:5000)).utf8)
        XCTAssertThrowsError(try parser.feed(wire))
        XCTAssertLessThanOrEqual(parser.peakBufferedBytes,4096)
    }
    func testOnlyExplicitConfirmedRenewableLeaseCanCrossOldAgeBoundary() throws {
        let id = UUID()
        var progress = RelayProgress(now:0,maximumSeconds:1800,requestedContinuity:true)
        XCTAssertThrowsError(try progress.confirm(nil))
        XCTAssertFalse(progress.acknowledge(leaseID:id,requestStartedAt:1700))
        try progress.confirm(StreamMetadata(continuity:"lease-v1",leaseID:id))
        for time in stride(from:0.0,through:4000,by:20) {
            XCTAssertTrue(progress.acknowledge(leaseID:id,requestStartedAt:time))
            progress.decoded(at:time)
            XCTAssertNoThrow(try progress.check(now:time + 1))
        }
        var legacy = RelayProgress(now:0,maximumSeconds:1800)
        try legacy.confirm(StreamMetadata(continuity:"lease-v1",leaseID:id))
        legacy.decoded(at:1770)
        XCTAssertThrowsError(try legacy.check(now:1770)) { XCTAssertEqual($0 as? DirectVideoError,.rotateSession) }
    }
    func testLostOrWrongLeaseAcknowledgementCannotKeepReplacementOrStaleVideoAlive() throws {
        let old = UUID(), replacement = UUID()
        var progress = RelayProgress(now:0,maximumSeconds:1800,requestedContinuity:true)
        try progress.confirm(StreamMetadata(continuity:"lease-v1",leaseID:replacement))
        XCTAssertFalse(progress.acknowledge(leaseID:old,requestStartedAt:74))
        progress.decoded(at:74)
        XCTAssertThrowsError(try progress.check(now:75)) { XCTAssertEqual($0 as? DirectVideoError,.leaseExpired) }
        XCTAssertThrowsError(try progress.confirm(StreamMetadata(continuity:"lease-v1",leaseID:old)))
        XCTAssertTrue(progress.acknowledge(leaseID:replacement,requestStartedAt:75))
        // An acknowledged heartbeat is never media receive progress.
        XCTAssertThrowsError(try progress.check(now:84)) { XCTAssertEqual($0 as? DirectVideoError,.mediaStalled) }
    }

}
