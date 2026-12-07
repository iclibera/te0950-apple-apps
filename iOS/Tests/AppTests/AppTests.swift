import XCTest
import UIKit
@testable import TE0950Vision
import TE0950Core

final class AppTests: XCTestCase {
    @MainActor func testSavedDirectRollbackSurvivesReopenAndFailedSaveKeepsExistingProfile() throws {
        let suite = "TE0950Vision.video-preference-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(true,forKey:"vision.directMigration.v1")
        defaults.set("unknown-future-mode",forKey:"vision.videoPreference")
        let endpoint = try ServerEndpoint("https://" + UUID().uuidString.lowercased() + ".invalid")
        defaults.set(endpoint.baseURL.absoluteString,forKey:"vision.serverURL")
        let store = KeychainStore(), ephemeral = UUID().uuidString
        try store.save(ephemeral,for:endpoint.baseURL.absoluteString)
        defer { try? store.remove(for:endpoint.baseURL.absoluteString); defaults.removePersistentDomain(forName:suite) }
        let model = ViewerModel(defaults:defaults,monitorsNetwork:false)
        XCTAssertEqual(model.videoPreference,.automatic)
        try model.saveSettings(url:endpoint.baseURL.absoluteString,replacementKey:"",videoPreference:.directH264)
        XCTAssertFalse(model.connected)
        let reopened = ViewerModel(defaults:defaults,monitorsNetwork:false)
        XCTAssertEqual(reopened.videoPreference,.directH264)
        XCTAssertEqual(try store.read(for:endpoint.baseURL.absoluteString),ephemeral)
        XCTAssertThrowsError(try reopened.saveSettings(url:"https://" + UUID().uuidString.lowercased() + ".invalid",replacementKey:"",videoPreference:.automatic))
        XCTAssertEqual(reopened.serverURL,endpoint.baseURL.absoluteString)
        XCTAssertEqual(reopened.videoPreference,.directH264)
        XCTAssertEqual(defaults.string(forKey:"vision.videoPreference"),VideoPreference.directH264.rawValue)
        try reopened.saveSettings(url:endpoint.baseURL.absoluteString,replacementKey:"")
        XCTAssertEqual(reopened.videoPreference,.directH264,"Other settings edits preserve the saved explicit choice")
        try reopened.saveSettings(url:endpoint.baseURL.absoluteString,replacementKey:"",videoPreference:.automatic)
        XCTAssertEqual(ViewerModel(defaults:defaults,monitorsNetwork:false).videoPreference,.automatic)
    }
    func testDecoderHandlesResolutionChangesAndRejectsCorruptImages() async throws {
        let decoder = FrameDecoder()
        for size in [CGSize(width: 1280, height: 720), CGSize(width: 640, height: 480), CGSize(width: 720, height: 1280)] {
            let data = await MainActor.run {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.7) { context in
                    UIColor.darkGray.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                }
            }
            let frame = try await decoder.decode(data)
            XCTAssertEqual(frame.width, Int(size.width))
            XCTAssertEqual(frame.height, Int(size.height))
            XCTAssertEqual(frame.image.width, Int(size.width))
        }
        do {
            _ = try await decoder.decode(Data([0xff, 0xd8, 0xff, 0xd9]))
            XCTFail("Invalid JPEG accepted")
        } catch { XCTAssertTrue(error is VisionError) }
    }

    func testDecodedPixelProbeIsOptionalStableAndDetectsGeneratedImageChange() async throws {
        let decoder = FrameDecoder()
        let images = await MainActor.run {
            [UIColor.black,UIColor.white,UIColor.black].map { color in
                UIGraphicsImageRenderer(size:CGSize(width:64,height:48)).jpegData(withCompressionQuality:0.7) { context in
                    color.setFill(); context.fill(CGRect(x:0,y:0,width:64,height:48))
                }
            }
        }
        let unprobed = try await decoder.decode(images[0])
        XCTAssertNil(unprobed.pixelSample)
        let a = try await decoder.decode(images[0],sampleChanges:true)
        let b = try await decoder.decode(images[1],sampleChanges:true)
        let c = try await decoder.decode(images[2],sampleChanges:true)
        XCTAssertNotNil(a.pixelSample); XCTAssertEqual(a.pixelSample,c.pixelSample); XCTAssertNotEqual(a.pixelSample,b.pixelSample)
    }

    @MainActor func testNativeOfferUsesOnlyReceiveOnlyH264VideoAndCloses() async throws {
        let data = Data(#"{"schema":"te0950.vision-media.v1","transport":"webrtc-direct","offer_path":"/api/v1/vision/webrtc/sessions","ice_servers":[{"urls":["stun:stun.cloudflare.com:3478"]}],"video_codec":"H264","max_viewers":2,"keepalive_seconds":20,"lease_seconds":75,"max_session_seconds":1800,"paid_relay":false}"#.utf8)
        let external = ProcessInfo.processInfo.environment["EXTERNAL_STUN_PROBE"] == "1" || ProcessInfo.processInfo.environment["TEST_RUNNER_EXTERNAL_STUN_PROBE"] == "1"
        let peer = try WebRTCPeer(descriptor: MediaDescriptor.decode(data), discoveryServersForTesting: external ? nil : [])
        defer { peer.close() }
        let offer = try await peer.makeOffer()
        try SDPPolicy.validate(offer, offer: true)
        if external { XCTAssertTrue(offer.contains(" typ srflx"), "No STUN-derived candidate obtained") }
        XCTAssertFalse(offer.contains("m=audio"))
        XCTAssertFalse(offer.contains("m=application"))
        XCTAssertFalse(offer.contains("VP8/"))
        XCTAssertFalse(offer.contains("VP9/"))
        XCTAssertFalse(offer.contains("AV1/"))
        XCTAssertTrue(offer.contains("a=recvonly"))
        peer.close()
        XCTAssertEqual(peer.snapshot().state, .closed)
    }

    func testKeychainRoundTripUsesIsolatedAccount() throws {
        let store = KeychainStore()
        let account = "test-" + UUID().uuidString
        let ephemeral = UUID().uuidString
        defer { try? store.remove(for: account) }
        XCTAssertNil(try store.read(for: account))
        try store.save(ephemeral, for: account)
        XCTAssertTrue(try store.read(for: account) == ephemeral)
        let replacement = UUID().uuidString
        try store.save(replacement, for: account)
        XCTAssertTrue(try store.read(for: account) == replacement)
        try store.remove(for: account)
        XCTAssertNil(try store.read(for: account))
    }

    func testClientInstanceSurvivesReopenAndIsScopedWithoutReplacingCredential() throws {
        let store = KeychainStore()
        let a = "test-instance-a-" + UUID().uuidString
        let b = "test-instance-b-" + UUID().uuidString
        let ephemeral = UUID().uuidString
        defer { try? store.remove(for:a); try? store.removeClientInstance(for:a); try? store.removeClientInstance(for:b) }
        try store.save(ephemeral,for:a)
        let first = try store.clientInstanceID(for:a)
        XCTAssertEqual(try KeychainStore().clientInstanceID(for:a),first)
        XCTAssertNotEqual(try store.clientInstanceID(for:b),first)
        XCTAssertTrue(try store.read(for:a) == ephemeral)
        try store.removeClientInstance(for:a)
        XCTAssertNotEqual(try store.clientInstanceID(for:a),first)
    }

    @MainActor func testDisconnectClearsFrameStateAndCounters() {
        let model = ViewerModel()
        model.connected = true
        model.health = .live
        model.receivedFPS = 15
        model.disconnect()
        XCTAssertFalse(model.connected)
        XCTAssertEqual(model.health, .disconnected)
        XCTAssertNil(model.videoTrack)
        XCTAssertEqual(model.receiver.frames, 0)
        XCTAssertNil(model.state)
        XCTAssertEqual(model.receivedFPS, 0)
    }

    @MainActor func testRepeatedBackgroundSignalsPreserveForegroundResumeIntent() throws {
        let endpoint = try ServerEndpoint("https://background-resume.test.invalid")
        let keychain = KeychainStore()
        try keychain.save(UUID().uuidString, for:endpoint.baseURL.absoluteString)
        defer { try? keychain.remove(for:endpoint.baseURL.absoluteString); try? keychain.removeClientInstance(for:endpoint.baseURL.absoluteString) }
        let model = ViewerModel()
        model.serverURL = endpoint.baseURL.absoluteString
        model.connected = true
        model.background()
        model.background()
        XCTAssertFalse(model.connected)
        model.foreground()
        XCTAssertTrue(model.connected)
        model.disconnect() // Cancel before its queued run can issue any network request.
    }

    @MainActor func testErrorMessagesDoNotEchoNetworkSecretsOrURLs() {
        let ephemeral = UUID().uuidString
        let error = NSError(domain: NSURLErrorDomain, code: URLError.cannotConnectToHost.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: ephemeral])
        XCTAssertFalse(ViewerModel.safeMessage(error).contains(ephemeral))
    }

    @MainActor func testExplicitReconnectDoesNotInheritIPv4FallbackFromPreviousAttempt() {
        let model = ViewerModel()
        defer { model.disconnect() }
        // No saved profile or network request is needed to reproduce the retry
        // state inherited from a timed-out hotspot-era connection.
        model.serverURL = "https://" + UUID().uuidString.lowercased() + ".invalid"
        model.recordGatherTimeout(ReceiverSnapshot())
        XCTAssertFalse(model.preferIPv4Discovery,"Fallback requires a verified IPv4 STUN response")
        var gathered = ReceiverSnapshot()
        gathered.reflexiveIPv4 = 1
        model.recordGatherTimeout(gathered)
        XCTAssertTrue(model.preferIPv4Discovery)
        model.disconnect()
        model.connect()
        XCTAssertFalse(model.preferIPv4Discovery,"Explicit Connect must try IPv6 again after the previous fallback, even when NWPath still reports Cellular")
    }

    @MainActor func testSavedConnectionSurvivesBackgroundAndColdLaunchUntilExplicitDisconnect() throws {
        let suite = "TE0950Vision.lifecycle-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(true,forKey:"vision.directMigration.v1")
        let endpoint = try ServerEndpoint("https://" + UUID().uuidString.lowercased() + ".invalid")
        defaults.set(endpoint.baseURL.absoluteString,forKey:"vision.serverURL")
        let store = KeychainStore()
        try store.save(UUID().uuidString,for:endpoint.baseURL.absoluteString)
        defer { try? store.remove(for:endpoint.baseURL.absoluteString); try? store.removeClientInstance(for:endpoint.baseURL.absoluteString); defaults.removePersistentDomain(forName:suite) }
        let first = ViewerModel(defaults:defaults)
        defer { first.disconnect() }
        first.connect()
        XCTAssertTrue(first.connected)
        XCTAssertTrue(first.reconnectOnLaunch)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        first.background()
        first.background()
        XCTAssertFalse(first.connected)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        XCTAssertTrue(first.reconnectOnLaunch)
        let reopened = ViewerModel(defaults:defaults)
        defer { reopened.disconnect() }
        reopened.startOnLaunch(arguments:[])
        XCTAssertTrue(reopened.connected,"Normal cold launch must resume the saved connection without --connect")
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        reopened.disconnect()
        XCTAssertFalse(reopened.reconnectOnLaunch)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        let deliberatelyDisconnected = ViewerModel(defaults:defaults)
        deliberatelyDisconnected.startOnLaunch(arguments:[])
        XCTAssertFalse(deliberatelyDisconnected.connected)
        // All queued work is cancelled before leaving this synchronous MainActor test.
    }

    @MainActor func testRouteMetadataUpdatePreservesFreshMediaButStaleOrOfflineRoutesRestart() async throws {
        let suite = "TE0950Vision.route-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defaults.set(true,forKey:"vision.directMigration.v1")
        let endpoint = try ServerEndpoint("https://" + UUID().uuidString.lowercased() + ".invalid")
        defaults.set(endpoint.baseURL.absoluteString,forKey:"vision.serverURL")
        let store = KeychainStore()
        try store.save(UUID().uuidString,for:endpoint.baseURL.absoluteString)
        defer { try? store.remove(for:endpoint.baseURL.absoluteString); try? store.removeClientInstance(for:endpoint.baseURL.absoluteString); defaults.removePersistentDomain(forName:suite) }
        let model = ViewerModel(defaults:defaults,monitorsNetwork:false)
        defer { model.disconnect() }
        model.connect()
        model.networkChanged(name:"Wi-Fi",available:true,identity:"fixture-route-a")
        model.receiver.state = .connected
        model.receiver.frameReceivedAt = ProcessInfo.processInfo.systemUptime
        model.receiver.frames = 120
        model.health = .live
        model.receivedFPS = 12
        // A metadata-only callback must not blank currently advancing media.
        model.networkChanged(name:"Wi-Fi",available:true,identity:"fixture-route-b")
        try await Task.sleep(for:.milliseconds(900))
        XCTAssertEqual(model.receivedFPS,12,"Fresh connected media must survive an available-path update")
        XCTAssertTrue(model.connected)
        // A stale peer must still restart even while NWPath says available.
        model.health = .live
        model.receiver.state = .connected
        model.receiver.frameReceivedAt = ProcessInfo.processInfo.systemUptime - 5
        model.networkChanged(name:"Wi-Fi",available:true,identity:"fixture-route-c")
        try await Task.sleep(for:.milliseconds(900))
        XCTAssertEqual(model.receivedFPS,0,"Stale media must not bypass route recovery")
        model.health = .live
        model.receiver.state = .connected
        model.receiver.frameReceivedAt = ProcessInfo.processInfo.systemUptime
        model.receivedFPS = 12
        model.networkChanged(name:"Offline",available:false,identity:"fixture-route-d")
        try await Task.sleep(for:.milliseconds(900))
        XCTAssertEqual(model.receivedFPS,0,"An unavailable route must still clear old video")
    }

    @MainActor func testUnavailableSavedCredentialStopsAutomaticColdLaunch() throws {
        let suite = "TE0950Vision.missing-key-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        defaults.set(true,forKey:"vision.directMigration.v1")
        defaults.set(true,forKey:"vision.reconnectOnLaunch.v1")
        defaults.set("https://" + UUID().uuidString.lowercased() + ".invalid",forKey:"vision.serverURL")
        let model = ViewerModel(defaults:defaults)
        defer { model.disconnect() }
        model.startOnLaunch(arguments:["--ui-tests"])
        XCTAssertFalse(model.connected)
        model.startOnLaunch(arguments:[])
        XCTAssertFalse(model.connected)
        XCTAssertFalse(model.reconnectOnLaunch)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }
}
