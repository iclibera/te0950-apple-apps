import XCTest
@testable import TE0950Core

private func streamContinuity() -> [String:Any] {
    ["request_header":"X-Vision-Continuity","request_value":"lease-v1","keepalive_path":"/api/v1/vision/stream/keepalive",
     "keepalive_seconds":20,"lease_seconds":75,"lease_id_header":"X-Vision-Lease-ID"]
}
func nativeContinuity() -> [String:Any] {
    ["request_header":"X-Vision-Continuity","request_value":"lease-v1","keepalive_seconds":20,"lease_seconds":75,
     "keepalive_path_template":"/api/v1/vision/webrtc/sessions/{session_id}/keepalive"]
}
private func fallbackWithContinuity(_ continuity: Any?) throws -> HTTPSFallback {
    var object: [String:Any] = ["transport":"mjpeg-https","base_url":HTTPSFallback.reviewedOrigin,
        "stream_path":"/api/v1/vision/stream.mjpeg","width":960,"height":540,"max_fps":8,"max_jpeg_bytes":262144,
        "max_session_seconds":1800,"client_id_header":"X-Vision-Client-ID","resume_replaces_previous_stream":true,
        "paid_relay":false,"phone_vpn_required":false]
    object["continuity"] = continuity
    return try JSONDecoder().decode(HTTPSFallback.self,from:JSONSerialization.data(withJSONObject:object))
}
final class ViewerContinuityTests: XCTestCase {
    func testLegacyAndMalformedContinuityKeepLegacyTransportUsable() throws {
        for value: Any? in [nil,NSNull(),"invalid",["request_value":"lease-v1"]] {
            let fallback = try fallbackWithContinuity(value)
            XCTAssertNil(fallback.continuity)
            XCTAssertNotNil(fallback.validated(discoveredAt:URL(string:HTTPSFallback.trustedDiscoveryOrigin),allowLocalMock:false))
            let direct = try syntheticDescriptor { $0["continuity"] = value }
            XCTAssertNil(direct.continuity)
        }
        XCTAssertNotNil(try fallbackWithContinuity(streamContinuity()).continuity)
    }
    func testContinuityRejectsArbitraryHeaderDestinationPathAndLeaseChanges() throws {
        for (field,value): (String,Any) in [("request_header","Authorization"),("request_value","other"),
            ("keepalive_path","https://foreign.invalid/renew"),("keepalive_path","/api/v1/vision/stream/keepalive?x=1"),
            ("lease_id_header","Authorization"),("keepalive_seconds",21),("lease_seconds",76)] {
            var object = streamContinuity(); object[field] = value
            XCTAssertNil(try fallbackWithContinuity(object).continuity)
        }
        for (field,value): (String,Any) in [("request_header","Authorization"),("request_value","other"),
            ("keepalive_path_template","/other/{session_id}/keepalive"),("keepalive_seconds",10),("lease_seconds",74)] {
            var object = nativeContinuity(); object[field] = value
            XCTAssertNil(try syntheticDescriptor { $0["client_id_header"] = "X-Vision-Client-ID"; $0["continuity"] = object }.continuity)
        }
        XCTAssertNotNil(try syntheticDescriptor { $0["client_id_header"] = "X-Vision-Client-ID"; $0["continuity"] = nativeContinuity() }.continuity)
        XCTAssertNil(try syntheticDescriptor { $0["continuity"] = nativeContinuity() }.continuity,"Stable instance identity must be advertised")
    }
    func testNativeAnswerNeedsActualRequestAndExactConfirmationToRemoveAgeLimit() throws {
        var object: [String:Any] = ["schema":"te0950.webrtc-answer.v1","session_id":UUID().uuidString,"type":"answer",
            "sdp":syntheticSDP(offer:false),"lease_seconds":75,"max_session_seconds":1800]
        func answer(requested: Bool) throws -> WebRTCAnswer {
            try WebRTCAnswer.decode(JSONSerialization.data(withJSONObject:object),requestedContinuity:requested)
        }
        XCTAssertFalse(try answer(requested:true).renewable)
        object["continuity"] = ["enabled":true,"mode":"renewable-lease","lease_seconds":75]
        XCTAssertFalse(try answer(requested:false).renewable,"Unsolicited confirmation cannot waive the age timer")
        XCTAssertTrue(try answer(requested:true).renewable)
        for confirmation: [String:Any] in [["enabled":false,"mode":"renewable-lease","lease_seconds":75],
            ["enabled":true,"mode":"other","lease_seconds":75],["enabled":true,"mode":"renewable-lease","lease_seconds":76]] {
            object["continuity"] = confirmation
            XCTAssertFalse(try answer(requested:true).renewable)
        }
    }
    func testQualifiedStandardHTTPSPreferenceAndSafeAlternateSelection() throws {
        var object = try JSONSerialization.jsonObject(with:JSONEncoderStub.fallbackData()) as! [String:Any]
        // Pure routing policy with a synthetic route; the independent origin
        // validator and heartbeat API still reject this unreviewed destination.
        object["base_url"] = "https://synthetic-media.invalid"
        let standard = try JSONDecoder().decode(HTTPSFallback.self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertEqual(VideoSelection.initial(cellular:false,fallback:standard),.httpsRelay)
        XCTAssertEqual(VideoSelection.initial(cellular:true,fallback:standard),.httpsRelay)
        XCTAssertNil(standard.validated(discoveredAt:URL(string:HTTPSFallback.trustedDiscoveryOrigin),allowLocalMock:false))
        let legacy = try fallbackWithContinuity(nil)
        XCTAssertEqual(VideoSelection.initial(cellular:false,fallback:legacy),.direct)
        XCTAssertTrue(VideoSelection.shouldTryDirect(after:URLError(.cannotConnectToHost),sourceFresh:true))
        XCTAssertFalse(VideoSelection.shouldTryDirect(after:URLError(.cannotConnectToHost),sourceFresh:false))
        for error: Error in [DirectVideoError.api(401),DirectVideoError.api(403),VisionError.http(429),VisionError.redirect,VisionError.http(503)] {
            XCTAssertFalse(VideoSelection.shouldTryDirect(after:error,sourceFresh:true))
        }
    }
    func testExplicitDirectRollbackNeverSelectsOrFallsBackToHTTPS() throws {
        var object = try JSONSerialization.jsonObject(with:JSONEncoderStub.fallbackData()) as! [String:Any]
        object["base_url"] = "https://synthetic-media.invalid"
        let qualifiedShape = try JSONDecoder().decode(HTTPSFallback.self,from:JSONSerialization.data(withJSONObject:object))
        for fallback in [nil,try fallbackWithContinuity(nil),qualifiedShape] {
            for cellular in [false,true] {
                XCTAssertEqual(VideoSelection.initial(cellular:cellular,fallback:fallback,preference:.directH264),.direct)
            }
            for error: DirectVideoError in [.gatherTimeout,.iceFailed,.secureMediaFailed,.mediaUnavailable,.mediaStalled] {
                XCTAssertFalse(VideoSelection.shouldFallback(after:error,sourceFresh:true,fallback:fallback,preference:.directH264))
            }
        }
        XCTAssertEqual(VideoSelection.initial(cellular:true,fallback:qualifiedShape,preference:.automatic),.httpsRelay)
        XCTAssertTrue(VideoSelection.shouldFallback(after:DirectVideoError.iceFailed,sourceFresh:true,fallback:qualifiedShape,preference:.automatic))
    }
    func testStreamHeartbeatRejectsUnreviewedOriginBeforeAnyRequest() async throws {
        var object = try JSONSerialization.jsonObject(with:JSONEncoderStub.fallbackData()) as! [String:Any]
        object["base_url"] = "https://foreign.invalid"
        let untrusted = try JSONDecoder().decode(HTTPSFallback.self,from:JSONSerialization.data(withJSONObject:object))
        let api = VisionAPI(endpoint:try ServerEndpoint(HTTPSFallback.trustedDiscoveryOrigin),key:UUID().uuidString)
        do { try await api.streamKeepalive(fallback:untrusted,clientID:UUID(),leaseID:UUID()); XCTFail("Unreviewed relay accepted") }
        catch { XCTAssertEqual(error as? DirectVideoError,.invalidDescriptor) }
    }
}
// Produce only public contract data; no credential, actual connection or identifier fixtures.
private enum JSONEncoderStub {
    static func fallbackData() throws -> Data {
        let object: [String:Any] = ["transport":"mjpeg-https","base_url":HTTPSFallback.reviewedOrigin,
            "stream_path":"/api/v1/vision/stream.mjpeg","width":960,"height":540,"max_fps":8,"max_jpeg_bytes":262144,
            "max_session_seconds":1800,"client_id_header":"X-Vision-Client-ID","resume_replaces_previous_stream":true,
            "paid_relay":false,"phone_vpn_required":false,"continuity":streamContinuity()]
        return try JSONSerialization.data(withJSONObject:object)
    }
}
