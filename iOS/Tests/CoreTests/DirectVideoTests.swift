import XCTest
@testable import TE0950Core

// Synthetic TEST-NET SDP only. Actual negotiated descriptions are never test fixtures.
func syntheticSDP(offer: Bool = true, candidates: Int = 1) -> String {
    var lines = ["v=0", "m=video 9 UDP/TLS/RTP/SAVPF 96", "a=rtpmap:96 H264/90000", "a=fingerprint:sha-256 AA", offer ? "a=recvonly" : "a=sendonly"]
    lines += (0..<candidates).map { "a=candidate:\($0) 1 udp 1 192.0.2.1 1234 typ host" }
    return lines.joined(separator: "\r\n") + "\r\n"
}

func syntheticDescriptor(_ mutate: (inout [String: Any]) -> Void = { _ in }) throws -> MediaDescriptor {
    var value: [String: Any] = ["schema":"te0950.vision-media.v1", "transport":"webrtc-direct",
        "offer_path":"/api/v1/vision/webrtc/sessions", "ice_servers":[["urls":["stun:stun.cloudflare.com:3478"]]],
        "video_codec":"H264", "max_viewers":2, "keepalive_seconds":20, "lease_seconds":75,
        "max_session_seconds":1800, "paid_relay":false]
    mutate(&value)
    return try MediaDescriptor.decode(JSONSerialization.data(withJSONObject: value))
}

final class DirectVideoTests: XCTestCase {
    func testAdditiveSessionReplacementDescriptorIsExplicitAndBounded() throws {
        XCTAssertNil(try syntheticDescriptor().client_id_header)
        let current = try syntheticDescriptor {
            $0["client_id_header"] = "X-Vision-Client-ID"
            $0["resume_replaces_previous_session"] = true
        }
        XCTAssertEqual(current.resume_replaces_previous_session,true)
        XCTAssertThrowsError(try syntheticDescriptor { $0["client_id_header"] = "Authorization" })
        XCTAssertThrowsError(try syntheticDescriptor { $0["resume_replaces_previous_session"] = true })
        XCTAssertFalse(DirectVideoError.negotiationInProgress.stopsAutomaticRetries)
        XCTAssertNotEqual(DirectVideoError.negotiationInProgress,.api(409))
    }
    func testDescriptorRejectsRelayForeignOfferPathAndCapacity() throws {
        XCTAssertEqual(try syntheticDescriptor().max_viewers, 2)
        for mutate: (inout [String: Any]) -> Void in [
            { $0["paid_relay"] = true }, { $0["ice_servers"] = [["urls":["turn:relay.invalid:3478"]]] },
            { $0["offer_path"] = "https://other.invalid/offer" }, { $0["max_viewers"] = 3 },
            { $0["video_codec"] = "VP8" }, { $0["lease_seconds"] = 10 }
        ] { XCTAssertThrowsError(try syntheticDescriptor(mutate)) }
    }
    func testOfferIsExactlyReceiveOnlyVideoAndBounded() throws {
        let body = try SDPPolicy.offerBody(syntheticSDP())
        let object = try JSONSerialization.jsonObject(with: body) as! [String: String]
        XCTAssertEqual(Set(object.keys), ["type", "sdp"])
        XCTAssertEqual(object["type"], "offer")
        XCTAssertThrowsError(try SDPPolicy.offerBody(syntheticSDP() + "m=audio 9 RTP/AVP 0\r\n"))
        XCTAssertThrowsError(try SDPPolicy.offerBody(syntheticSDP().replacingOccurrences(of: "a=recvonly", with: "a=sendrecv")))
        XCTAssertThrowsError(try SDPPolicy.offerBody(syntheticSDP(candidates: 0)))
        XCTAssertThrowsError(try SDPPolicy.offerBody(String(repeating: "x", count: 49_153))) {
            XCTAssertEqual($0 as? DirectVideoError, .oversizedSDP)
        }
        XCTAssertThrowsError(try SDPPolicy.offerBody(syntheticSDP(candidates: 33))) {
            XCTAssertEqual($0 as? DirectVideoError, .tooManyCandidates)
        }
    }
    func testAnswerValidationAndSessionIdentifier() throws {
        var value: [String: Any] = ["schema":"te0950.webrtc-answer.v1", "type":"answer", "sdp":syntheticSDP(offer: false),
                                  "session_id":UUID().uuidString, "lease_seconds":75, "max_session_seconds":1800]
        XCTAssertNoThrow(try WebRTCAnswer.decode(JSONSerialization.data(withJSONObject: value)))
        value["session_id"] = "../foreign"
        XCTAssertThrowsError(try WebRTCAnswer.decode(JSONSerialization.data(withJSONObject: value)))
        value["session_id"] = UUID().uuidString; value["sdp"] = String(repeating: "x", count: 49_153)
        XCTAssertThrowsError(try WebRTCAnswer.decode(JSONSerialization.data(withJSONObject: value)))
    }
    func testKeepaliveLeaseAndAbsoluteMaximumAreIndependent() {
        var lease = SessionLease(id: UUID(), now: 0, leaseSeconds: 75, maximumSeconds: 1800)
        XCTAssertFalse(lease.expired(now: 74)); XCTAssertTrue(lease.expired(now: 75))
        lease.acknowledge(requestStartedAt: 60)
        XCTAssertFalse(lease.expired(now: 100)); XCTAssertTrue(lease.expired(now: 135))
        XCTAssertTrue(lease.rotationDue(now: 1770))
        lease.acknowledge(requestStartedAt: 1780)
        XCTAssertTrue(lease.rotationDue(now: 1781))
    }
    func testSlidingNegotiationLimitSurvivesReconnectAndIsBounded() {
        var gate = NegotiationGate()
        for i in 0..<6 { XCTAssertEqual(gate.delay(now: Double(i)), 0); gate.record(now: Double(i)) }
        XCTAssertGreaterThan(gate.delay(now: 6), 54)
        gate.record(now: 6); XCTAssertEqual(gate.retainedAttemptCount, 6)
        XCTAssertEqual(gate.delay(now: 61), 0)
    }
    func testEdgeVersusAPIAuthAndCapacityDiagnostics() {
        XCTAssertNotEqual(DirectVideoError.edgeDenied, .api(403))
        XCTAssertTrue(DirectVideoError.edgeDenied.stopsAutomaticRetries)
        XCTAssertTrue(DirectVideoError.api(401).stopsAutomaticRetries)
        XCTAssertFalse(DirectVideoError.api(429).stopsAutomaticRetries)
        XCTAssertTrue(DirectVideoError.iceFailed.localizedDescription.contains("direct video path"))
        XCTAssertTrue(DirectVideoError.api(409).localizedDescription.contains("409"))
    }
    func testAllAPIRequestsUseAppIdentityWithoutURLCredentials() throws {
        let request = try ServerEndpoint("https://vision.camtable.co.uk").request(path: "api/v1/vision/state", key: UUID().uuidString)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "TE0950-Vision/1.0")
        XCTAssertNil(request.url?.query)
    }
}

@MainActor private final class LifecycleLog { var events: [String] = [] }
private final class TestTime: @unchecked Sendable {
    private let lock = NSLock(); private var time: TimeInterval = 0
    func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return time }
    func advance(_ value: TimeInterval) { lock.lock(); time += value; lock.unlock() }
}
@MainActor private final class FakePeer: DirectPeer {
    let log: LifecycleLog
    var value = ReceiverSnapshot()
    var onSnapshot: (() -> Void)?
    var offerFailure: Error?
    init(_ log: LifecycleLog) { self.log = log; value.state = .connected; value.frameReceivedAt = 0 }
    func makeOffer() async throws -> String { log.events.append("local-offer"); if let offerFailure { throw offerFailure }; return syntheticSDP() }
    func applyAnswer(_ sdp: String) async throws { log.events.append("remote-answer") }
    func snapshot() -> ReceiverSnapshot { onSnapshot?(); return value }
    func close() { log.events.append("local-close") }
}
@MainActor private final class FakeService: VisionSessionService {
    let log: LifecycleLog; let id = UUID()
    var offerFailure: Error?; var keepaliveFailure: Error?; var mediaFailure: Error?
    var leaseSeconds = 75; var maximumSeconds = 1800
    var renewable = false
    var onKeepalive: (() -> Void)?
    init(_ log: LifecycleLog) { self.log = log }
    func media() async throws -> MediaDescriptor { log.events.append("descriptor"); if let mediaFailure { throw mediaFailure }; return try syntheticDescriptor {
        if renewable { $0["client_id_header"] = "X-Vision-Client-ID"; $0["continuity"] = nativeContinuity() }
    } }
    func offer(_ sdp: String) async throws -> WebRTCAnswer {
        log.events.append("server-allocation")
        if let offerFailure { throw offerFailure }
        var object: [String:Any] = ["schema":"te0950.webrtc-answer.v1", "session_id":id.uuidString,
            "type":"answer", "sdp":syntheticSDP(offer:false), "lease_seconds":leaseSeconds, "max_session_seconds":maximumSeconds]
        if renewable { object["continuity"] = ["enabled":true,"mode":"renewable-lease","lease_seconds":75] }
        return try WebRTCAnswer.decode(JSONSerialization.data(withJSONObject:object),requestedContinuity:renewable)
    }
    func keepalive(_ id: UUID) async throws -> KeepaliveReply {
        log.events.append("keepalive"); onKeepalive?(); if let keepaliveFailure { throw keepaliveFailure }
        return try JSONDecoder().decode(KeepaliveReply.self, from: Data(#"{"connection_state":"connected","ice_state":"completed"}"#.utf8))
    }
    func delete(_ id: UUID) async throws { log.events.append("server-delete") }
}

@MainActor final class DirectSessionTests: XCTestCase {
    private func quietPause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: seconds > 1 ? .seconds(100) : .milliseconds(1))
    }
    func testFailedICEDeletesAllocationBeforeClosingPeer() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
        peer.value.state = .failed
        let session = DirectSession(now: { 0 }, pause: { seconds in try await Task.sleep(for: .seconds(seconds)) })
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
        catch { XCTAssertEqual(error as? DirectVideoError, .iceFailed) }
        XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
        XCTAssertNil(session.activeID)
    }
    func testLostAnswerClosesLocalPeerWithoutInventingSessionID() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
        service.offerFailure = URLError(.timedOut)
        let session = DirectSession()
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() } catch { }
        XCTAssertFalse(log.events.contains("server-delete")); XCTAssertEqual(log.events.last, "local-close")
        XCTAssertTrue(session.mayHaveUnknownAllocation)
        XCTAssertEqual(VideoRetry.delay(base:1,error:URLError(.timedOut),possibleAllocation:session.mayHaveUnknownAllocation),75)
    }
    func testDiscoveryOrLocalFailureDoesNotWaitForANonexistentServerAllocation() async throws {
        for discovery in [true,false] {
            let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
            if discovery { service.mediaFailure = URLError(.timedOut) } else { peer.offerFailure = URLError(.timedOut) }
            let session = DirectSession()
            do { try await session.run(service:service,makePeer:{ _ in peer },onSnapshot:{ _ in }); XCTFail() } catch { }
            XCTAssertFalse(log.events.contains("server-allocation"))
            XCTAssertFalse(session.mayHaveUnknownAllocation)
            XCTAssertEqual(VideoRetry.delay(base:1,error:URLError(.timedOut),possibleAllocation:session.mayHaveUnknownAllocation),1)
        }
    }
    func testKnownRejectionDoesNotKeepAnUnknownLeaseAndCapacityBackoffSurvives() async throws {
        for rejection: DirectVideoError in [.api(401),.api(403),.negotiationInProgress,.api(429),.api(502),.api(503)] {
            let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
            service.offerFailure = rejection
            let session = DirectSession()
            do { try await session.run(service:service,makePeer:{ _ in peer },onSnapshot:{ _ in }); XCTFail() } catch { }
            XCTAssertFalse(session.mayHaveUnknownAllocation)
            XCTAssertFalse(log.events.contains("server-delete"))
            XCTAssertEqual(VideoRetry.delay(base:2,error:rejection,possibleAllocation:session.mayHaveUnknownAllocation), rejection == .api(429) ? 20 : 2)
        }
    }
    func testBackgroundCancellationCleansKnownSessionAndRejectsDuplicateRun() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
        let session = DirectSession(now: { 0 })
        let running = Task { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }) }
        for _ in 0..<100 where session.activeID == nil { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(session.activeID, service.id)
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
        catch { XCTAssertEqual(error as? DirectVideoError, .negotiation) }
        running.cancel(); _ = await running.result
        XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
        XCTAssertEqual(log.events.filter { $0 == "server-allocation" }.count, 1)
    }
    func testExpiredLeaseCleanup() async throws {
        for (elapsed, expected) in [(76.0, DirectVideoError.leaseExpired), (1771.0, .leaseExpired)] {
            let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log), clock = TestTime()
            peer.onSnapshot = { clock.advance(elapsed) }
            let session = DirectSession(now: { clock.now() }, pause: { seconds in
                try await Task.sleep(for: seconds > 1 ? .seconds(100) : .milliseconds(1))
            })
            do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
            catch { XCTAssertEqual(error as? DirectVideoError, expected) }
            XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
        }
    }
    func testAbsoluteSessionRotationDeletesBeforeOpeningReplacement() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log), clock = TestTime()
        service.leaseSeconds = 21; service.maximumSeconds = 22
        peer.onSnapshot = { clock.advance(2) }
        let session = DirectSession(now: { clock.now() }, pause: { seconds in
            try await Task.sleep(for: seconds > 1 ? .seconds(100) : .milliseconds(1))
        })
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
        catch { XCTAssertEqual(error as? DirectVideoError, .rotateSession) }
        XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
    }
    func testConnectedPeerWithoutVideoIsNotClassifiedAsICEBlocked() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log), clock = TestTime()
        peer.value.frameReceivedAt = nil
        peer.onSnapshot = { clock.advance(26) }
        let session = DirectSession(now: { clock.now() }, pause: { seconds in
            try await Task.sleep(for: seconds > 1 ? .seconds(100) : .milliseconds(1))
        })
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
        catch { XCTAssertEqual(error as? DirectVideoError, .mediaUnavailable) }
        XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
    }
    func testFallbackDeadlineCleansNativeAllocationBeforeTransportSwitch() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log), clock = TestTime()
        peer.value.frameReceivedAt = nil
        peer.onSnapshot = { clock.advance(20) }
        let session = DirectSession(now: { clock.now() }, pause: { seconds in
            try await Task.sleep(for: seconds > 1 ? .seconds(100) : .milliseconds(1))
        })
        do {
            try await session.run(service:service,establishmentSeconds:VideoSelection.establishmentSeconds,
                makePeer:{ _ in peer },onSnapshot:{ _ in })
            XCTFail("Missing native frames did not reach the fallback deadline")
        } catch { XCTAssertEqual(error as? DirectVideoError,.mediaUnavailable) }
        log.events.append("fallback-start")
        XCTAssertEqual(Array(log.events.suffix(3)),["server-delete","local-close","fallback-start"])
    }
    func testSecurityHandshakeFailureIsNotClassifiedAsICEBlocked() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
        peer.value.state = .securityFailed
        let session = DirectSession(now: { 0 })
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
        catch { XCTAssertEqual(error as? DirectVideoError, .secureMediaFailed) }
        XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
    }
    func testUnknownKeepaliveStartsFreshRatherThanRenewingUnknownSession() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log)
        service.keepaliveFailure = DirectVideoError.api(404)
        let session = DirectSession(now: { 0 }, pause: { seconds in
            if seconds > 1 { await Task.yield() } else { try await Task.sleep(for: .milliseconds(1)) }
        })
        do { try await session.run(service: service, makePeer: { _ in peer }, onSnapshot: { _ in }); XCTFail() }
        catch { XCTAssertEqual(error as? DirectVideoError, .leaseExpired) }
        XCTAssertTrue(log.events.contains("keepalive"))
        XCTAssertEqual(Array(log.events.suffix(2)), ["server-delete", "local-close"])
    }
    func testNegotiatedNativeLeaseKeepsSamePeerBeyondOldAbsoluteLimit() async throws {
        let log = LifecycleLog(), service = FakeService(log), peer = FakePeer(log), clock = TestTime()
        service.renewable = true
        var renewedAt: TimeInterval = -1
        service.onKeepalive = { renewedAt = clock.now() }
        let session = DirectSession(now:{ clock.now() },pause:{ _ in try await Task.sleep(for:.milliseconds(1)) })
        let running = Task { try await session.run(service:service,makePeer:{ _ in peer },onSnapshot:{ _ in }) }
        defer { running.cancel() }
        for _ in 0..<100 where session.activeID == nil { try await Task.sleep(for:.milliseconds(1)) }
        XCTAssertNotNil(session.activeID)
        for _ in 0..<190 {
            clock.advance(20); peer.value.frameReceivedAt = clock.now()
            for _ in 0..<100 where renewedAt < clock.now() && session.activeID != nil { try await Task.sleep(for:.milliseconds(1)) }
            if session.activeID == nil { XCTFail("Healthy renewable peer was torn down at an age boundary"); break }
        }
        XCTAssertGreaterThan(clock.now(),3600)
        XCTAssertEqual(log.events.filter { $0 == "server-allocation" }.count,1)
        XCTAssertFalse(log.events.contains("server-delete"))
        running.cancel(); _ = await running.result
        XCTAssertEqual(Array(log.events.suffix(2)),["server-delete","local-close"])
    }

}
