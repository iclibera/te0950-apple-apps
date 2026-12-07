import XCTest
import UIKit
@testable import TE0950Vision
import TE0950Core

/// Opt-in actual URLSession + ImageIO + ViewerModel tests against a loopback-only server.
@MainActor final class RelayIntegrationTests: XCTestCase {
    private let base = "http://localhost:18768"
    private var ephemeral = ""
    private var endpoint: ServerEndpoint { try! ServerEndpoint(base, allowLocalMock:true) }
    override func setUp() async throws {
        ephemeral = UUID().uuidString
        var request = try endpoint.request(path:"__mock/bootstrap",key:ephemeral)
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for:request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
    }
    override func tearDown() async throws {
        // TCP cancellation is asynchronous; a prior test must actually release
        // its sockets before the next test exercises the two-viewer limit.
        var active = 1
        for _ in 0..<60 {
            active = try await stats()["active"] ?? -1
            if active == 0 { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertEqual(active,0,"Fixture retained a stream after its test cancelled or returned")
    }
    private func mode(_ name: String) async throws {
        var request = try endpoint.request(path:"__mock/mode",key:ephemeral)
        request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject:["mode":name])
        let (_, response) = try await URLSession.shared.data(for:request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
    }
    private func stats() async throws -> [String:Int] {
        let (data, _) = try await URLSession.shared.data(for:endpoint.request(path:"__mock/stats",key:ephemeral))
        return try JSONDecoder().decode([String:Int].self,from:data)
    }
    private func stream(id: UUID = UUID()) throws -> AsyncThrowingStream<VisionEvent,Error> {
        try VisionTransport().stream(endpoint:endpoint,key:ephemeral,limits:.relay,clientID:id)
    }
    private func frame() async throws -> JPEGFrame {
        let events = try stream()
        return try await withThrowingTaskGroup(of:JPEGFrame.self) { group in
            group.addTask {
                for try await event in events { if case .frame(let frame) = event { return frame } }
                throw VisionError.disconnected
            }
            group.addTask { try await Task.sleep(for:.seconds(5)); throw URLError(.timedOut) }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
    func testFragmentedURLSessionJPEGsActuallyDecodeAndChangeResolution() async throws {
        let events = try stream(), decoder = FrameDecoder()
        var dimensions: Set<String> = []
        for try await event in events {
            if case .frame(let frame) = event {
                let decoded = try await decoder.decode(frame.jpeg)
                dimensions.insert("\(decoded.width)x\(decoded.height)")
                if dimensions.count == 3 { break }
            }
        }
        XCTAssertEqual(dimensions,["1280x720","640x480","720x1280"])
    }
    func testActualStreamErrorsAndRedirectNeverForwardAuthentication() async throws {
        for code in [401,403,409,429,502,503] {
            try await mode("http\(code)")
            do { _ = try await frame(); XCTFail("Expected HTTP failure") }
            catch { XCTAssertEqual(error as? VisionError,.http(code)) }
        }
        try await mode("redirect")
        do { _ = try await frame(); XCTFail("Redirect accepted") }
        catch { XCTAssertEqual(error as? VisionError,.redirect) }
        let result = try await stats(); XCTAssertEqual(result["redirects"],0)
    }
    func testActualInvalidOversizedDuplicateAndDisconnectedFramesFail() async throws {
        for name in ["oversized","invalid","disconnect"] {
            try await mode(name)
            do { _ = try await frame(); XCTFail("Expected malformed stream failure") }
            catch { XCTAssertTrue(error is VisionError) }
        }
        try await mode("frozen")
        do { for try await _ in try stream() { }; XCTFail("Duplicate IDs accepted") }
        catch { XCTAssertEqual(error as? VisionError,.protocolViolation("frame IDs did not advance")) }
    }
    func testSameClientReplacementAndCancelCloseActualSockets() async throws {
        let id = UUID()
        let first = Task { for try await _ in try stream(id:id) { } }
        try await Task.sleep(for:.milliseconds(500))
        let second = Task { for try await _ in try stream(id:id) { } }
        try await Task.sleep(for:.milliseconds(500))
        let third = Task { for try await _ in try stream() { } }
        try await Task.sleep(for:.milliseconds(500))
        let during = try await stats()
        XCTAssertEqual(during["active"],2)
        XCTAssertGreaterThanOrEqual(during["replacements"] ?? 0,1)
        first.cancel(); second.cancel(); third.cancel()
        _ = await first.result; _ = await second.result; _ = await third.result
        try await Task.sleep(for:.milliseconds(500))
        let after = try await stats(); XCTAssertEqual(after["active"],0)
    }
    func testStalledRelaySessionCancelsAndDoesNotMistakeStateForVideo() async throws {
        try await mode("stall")
        let session = HTTPSRelaySession(maximumSeconds:1800)
        var count = 0
        do {
            try await session.run(stream:stream(),shouldRestart:{ false },onFrame:{ _, _ in count += 1 })
            XCTFail("Stalled stream remained running")
        } catch {
            XCTAssertEqual(error as? DirectVideoError,.mediaStalled)
        }
        XCTAssertEqual(count,1)
        try await Task.sleep(for:.milliseconds(300))
        let after = try await stats(); XCTAssertEqual(after["active"],0)
    }
    func testViewerUsesRelayActualFPSAndSurvivesDisconnectReopenAndBackground() async throws {
        let suite = "TE0950Vision.relay-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(true,forKey:"vision.directMigration.v1"); defaults.set(base,forKey:"vision.serverURL")
        let store = KeychainStore(); try store.save(ephemeral,for:base)
        defer { try? store.remove(for:base); try? store.removeClientInstance(for:base); defaults.removePersistentDomain(forName:suite) }
        let model = ViewerModel(defaults:defaults,monitorsNetwork:false)
        model.networkChanged(name:"Cellular",available:true,identity:"mock-cellular")
        defer { model.disconnect() }
        func live(_ viewer: ViewerModel) async throws {
            for _ in 0..<120 {
                if viewer.health == .live && viewer.receiver.frames >= 10 && viewer.receivedFPS > 0 { return }
                try await Task.sleep(for:.milliseconds(100))
            }
            XCTFail("Mock relay did not become live")
        }
        model.connect(); try await live(model)
        XCTAssertEqual(model.transportKind,.httpsRelay); XCTAssertEqual(model.receiver.codec,"JPEG")
        XCTAssertNotNil(model.relayImage); XCTAssertNil(model.videoTrack)
        XCTAssertLessThan(model.receivedFPS,9); XCTAssertEqual(model.state?.stream_fps,15); XCTAssertEqual(model.state?.yolo_hz,12)
        model.disconnect(); XCTAssertNil(model.relayImage); XCTAssertEqual(model.receivedFPS,0)
        model.connect(); try await live(model)
        model.background(); XCTAssertNil(model.relayImage); XCTAssertFalse(model.connected)
        try await Task.sleep(for:.milliseconds(400))
        XCTAssertNil(model.relayImage,"A late decode must not restore a backgrounded image")
        model.foreground(); try await live(model)
        // Simulate ordinary cold launch using the saved intent after the previous owner cleaned up.
        model.background()
        try await Task.sleep(for:.milliseconds(500))
        let reopened = ViewerModel(defaults:defaults,monitorsNetwork:false)
        reopened.networkChanged(name:"Cellular",available:true,identity:"mock-cellular-new-process")
        defer { reopened.disconnect() }
        reopened.startOnLaunch(arguments:[]); try await live(reopened)
        XCTAssertEqual(reopened.transportLabel,"HTTPS relay")
    }
    private func leasedStream(id: UUID) throws -> AsyncThrowingStream<VisionEvent,Error> {
        try VisionTransport().stream(endpoint:endpoint,key:ephemeral,limits:.relay,clientID:id,continuity:true)
    }
    func testStateFailureRetainsReaderWithoutCallingUnverifiedVideoLive() async throws {
        try await mode("leased")
        let suite = "TE0950Vision.state-fault-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(true,forKey:"vision.directMigration.v1"); defaults.set(base,forKey:"vision.serverURL")
        let store = KeychainStore(); try store.save(ephemeral,for:base)
        defer { try? store.remove(for:base); try? store.removeClientInstance(for:base); defaults.removePersistentDomain(forName:suite) }
        let model = ViewerModel(defaults:defaults,monitorsNetwork:false)
        model.networkChanged(name:"Wi-Fi",available:true,identity:"fixture-state-fault")
        defer { model.disconnect() }
        model.connect()
        for _ in 0..<100 {
            if model.health == .live && model.receiver.frames >= 10 { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertEqual(model.health,.live)
        let before = try await stats(), frames = model.receiver.frames
        try await mode("state-unavailable")
        try await Task.sleep(for:.seconds(4))
        let unavailable = try await stats()
        XCTAssertGreaterThan(unavailable["state_errors"] ?? 0,0)
        XCTAssertEqual(unavailable["active"],1)
        XCTAssertEqual(unavailable["identity_requests"],before["identity_requests"],"A failed state request must not replace healthy media")
        XCTAssertGreaterThan(model.receiver.frames,frames + 10)
        XCTAssertGreaterThan(model.receivedFPS,0)
        XCTAssertNotEqual(model.health,.live,"Decoded frames alone cannot certify board freshness")
        XCTAssertNotEqual(model.health,.offline,"A network/API failure is not an explicit board-offline report")
        XCTAssertEqual(model.boardStatus,"Board freshness unverified")
        try await mode("leased")
        for _ in 0..<40 where model.health != .live { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertEqual(model.health,.live)
        let recovered = try await stats()
        XCTAssertEqual(recovered["identity_requests"],before["identity_requests"])
        // An authenticated explicit offline report must still close the reader.
        try await mode("state-offline")
        var active = 1
        for _ in 0..<40 {
            active = try await stats()["active"] ?? -1
            if model.health == .offline && active == 0 && model.relayImage == nil { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertEqual(model.health,.offline); XCTAssertEqual(active,0); XCTAssertNil(model.relayImage)
        try await mode("leased")
        for _ in 0..<60 where model.health != .live { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertEqual(model.health,.live)
        let resumed = try await stats()
        XCTAssertEqual(resumed["active"],1)
        XCTAssertEqual(resumed["identity_requests"],(before["identity_requests"] ?? 0) + 1)
    }
    func testViewerPrefersQualifiedLeasedRouteOnWiFiWithoutStartingNativeICE() async throws {
        try await mode("leased-preferred")
        let descriptor = try await VisionAPI(endpoint:endpoint,key:ephemeral).media()
        XCTAssertNil(descriptor.https_fallback?.continuity)
        XCTAssertNotNil(descriptor.https_preferred?.continuity)
        XCTAssertEqual(descriptor.httpsVideo,descriptor.https_preferred)
        let suite = "TE0950Vision.leased-wifi-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(true,forKey:"vision.directMigration.v1"); defaults.set(base,forKey:"vision.serverURL")
        let store = KeychainStore(); try store.save(ephemeral,for:base)
        defer { try? store.remove(for:base); try? store.removeClientInstance(for:base); defaults.removePersistentDomain(forName:suite) }
        let model = ViewerModel(defaults:defaults,monitorsNetwork:false)
        model.networkChanged(name:"Wi-Fi",available:true,identity:"fixture-remote-wifi")
        defer { model.disconnect() }
        model.connect()
        for _ in 0..<80 {
            if model.health == .live && model.receiver.frames >= 10 { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertEqual(model.health,.live)
        XCTAssertEqual(model.transportKind,.httpsRelay); XCTAssertEqual(model.receiver.codec,"JPEG")
        XCTAssertNotNil(model.relayImage); XCTAssertNil(model.videoTrack)
        model.disconnect()
        try await Task.sleep(for:.milliseconds(300))
    }
    func testOptedStreamUsesRealHeartbeatAndStaysOnSameConnectionPastLegacyBoundary() async throws {
        try await mode("leased")
        let api = VisionAPI(endpoint:endpoint,key:ephemeral)
        let descriptor = try await api.media()
        let fallback = try XCTUnwrap(descriptor.https_fallback)
        XCTAssertNotNil(fallback.continuity)
        let id = UUID(), before = try await stats()
        // Compress only the legacy absolute-age timer to one second. The actual
        // HTTP heartbeat still runs at its production 20-second interval.
        let session = HTTPSRelaySession(maximumSeconds:31,continuity:true,renew:{ lease in
            try await api.streamKeepalive(fallback:fallback,clientID:id,leaseID:lease)
        })
        var frames: UInt64 = 0
        var changing: UInt64 = 0
        var largestGap: TimeInterval = 0
        let running = Task {
            try await session.run(stream:leasedStream(id:id),shouldRestart:{ false },onFrame:{ _, sample in
                frames = sample.frames; changing = sample.changingSamples; largestGap = sample.largestFrameGapSeconds
            })
        }
        defer { running.cancel() }
        try await Task.sleep(for:.milliseconds(21_500))
        let during = try await stats()
        XCTAssertGreaterThan(frames,80,"Real decoded JPEGs must keep advancing beyond the old timer")
        XCTAssertGreaterThan(changing,0,"Generated fixture images must produce decoded pixel changes")
        XCTAssertGreaterThan(largestGap,0); XCTAssertLessThan(largestGap,3)
        XCTAssertEqual(during["active"],1)
        XCTAssertEqual(during["identity_requests"],(before["identity_requests"] ?? 0) + 1,"No scheduled reconnect may create another GET")
        XCTAssertGreaterThanOrEqual(during["heartbeats"] ?? 0,(before["heartbeats"] ?? 0) + 1)
        running.cancel(); _ = await running.result
        try await Task.sleep(for:.milliseconds(300))
        let after = try await stats()
        XCTAssertEqual(after["active"],0); XCTAssertEqual(after["leases"],0)
        XCTAssertEqual(after["heartbeats"],during["heartbeats"],"Cancelled reader and heartbeat must stop together")
    }
    func testOldLeaseIDCannotRenewAReplacementActualStream() async throws {
        try await mode("leased")
        let api = VisionAPI(endpoint:endpoint,key:ephemeral)
        let descriptor = try await api.media()
        let fallback = try XCTUnwrap(descriptor.https_fallback)
        let client = UUID()
        var oldID: UUID?, newID: UUID?
        let first = Task {
            for try await event in try leasedStream(id:client) {
                if case .frame(let frame) = event { oldID = frame.streamMetadata?.leaseID }
            }
        }
        defer { first.cancel() }
        for _ in 0..<150 where oldID == nil { try await Task.sleep(for:.milliseconds(20)) }
        let previous = try XCTUnwrap(oldID)
        try await api.streamKeepalive(fallback:fallback,clientID:client,leaseID:previous)
        try await mode("heartbeat-delayed")
        let lateHeartbeat = Task { try await api.streamKeepalive(fallback:fallback,clientID:client,leaseID:previous) }
        defer { lateHeartbeat.cancel() }
        try await Task.sleep(for:.milliseconds(150))
        try await mode("leased")
        let second = Task {
            for try await event in try leasedStream(id:client) {
                if case .frame(let frame) = event { newID = frame.streamMetadata?.leaseID }
            }
        }
        defer { second.cancel() }
        for _ in 0..<150 where newID == nil { try await Task.sleep(for:.milliseconds(20)) }
        let current = try XCTUnwrap(newID)
        XCTAssertNotEqual(previous,current)
        do { try await lateHeartbeat.value; XCTFail("A delayed old heartbeat renewed the replacement") }
        catch { XCTAssertEqual(error as? DirectVideoError,.api(404)) }
        do { try await api.streamKeepalive(fallback:fallback,clientID:client,leaseID:previous); XCTFail("Stale lease renewed replacement") }
        catch { XCTAssertEqual(error as? DirectVideoError,.api(404)) }
        try await api.streamKeepalive(fallback:fallback,clientID:client,leaseID:current)
        let during = try await stats(); XCTAssertEqual(during["active"],1); XCTAssertEqual(during["leases"],1)
        first.cancel(); second.cancel(); _ = await first.result; _ = await second.result
        try await Task.sleep(for:.milliseconds(300))
        let after = try await stats(); XCTAssertEqual(after["active"],0)
    }
    func testLeasedURLSessionMissingConfirmationFailsBeforeRendering() async throws {
        try await mode("missing-confirmation")
        do {
            for try await _ in try leasedStream(id:UUID()) { XCTFail("Unconfirmed stream rendered") }
            XCTFail("Missing lease confirmation accepted")
        } catch {
            XCTAssertEqual(error as? VisionError,.protocolViolation("leased stream confirmation missing or invalid"))
        }
    }
    func testHeartbeatRedirectBoundsInvalidAckAndCancellationThroughActualURLSession() async throws {
        try await mode("leased")
        let api = VisionAPI(endpoint:endpoint,key:ephemeral)
        let descriptor = try await api.media()
        let fallback = try XCTUnwrap(descriptor.https_fallback)
        let client = UUID(); var lease: UUID?
        let reader = Task {
            for try await event in try leasedStream(id:client) {
                if case .frame(let frame) = event { lease = frame.streamMetadata?.leaseID }
            }
        }
        defer { reader.cancel() }
        for _ in 0..<150 where lease == nil { try await Task.sleep(for:.milliseconds(20)) }
        let id = try XCTUnwrap(lease)
        for (scenario,expected) in [("heartbeat-redirect",DirectVideoError.redirect),("heartbeat-oversized",.responseTooLarge),("heartbeat-invalid",.invalidResponse)] {
            try await mode(scenario)
            do { try await api.streamKeepalive(fallback:fallback,clientID:client,leaseID:id); XCTFail("Bad heartbeat accepted") }
            catch { XCTAssertEqual(error as? DirectVideoError,expected) }
        }
        let checked = try await stats(); XCTAssertEqual(checked["redirects"],0)
        try await mode("heartbeat-slow")
        let started = ProcessInfo.processInfo.systemUptime
        let pending = Task { try await api.streamKeepalive(fallback:fallback,clientID:client,leaseID:id) }
        try await Task.sleep(for:.milliseconds(100)); pending.cancel(); _ = await pending.result
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started,1)
        reader.cancel(); _ = await reader.result
    }

}
