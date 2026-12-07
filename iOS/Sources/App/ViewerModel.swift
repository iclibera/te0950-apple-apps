import Foundation
import Observation
import Network
import UIKit
@preconcurrency import WebRTC
import TE0950Core

@MainActor @Observable
final class ViewerModel {
    static let publicOrigin = "https://vision.camtable.co.uk"
    var serverURL: String
    private(set) var videoPreference: VideoPreference = .automatic
    var connected = false {
        didSet { UIApplication.shared.isIdleTimerDisabled = connected }
    }
    var health: SourceHealth = .disconnected
    var videoTrack: RTCVideoTrack?
    var relayImage: CGImage?
    var transportKind: VideoTransportKind = .direct
    var transportLabel: String { transportKind == .httpsRelay ? "HTTPS relay" : "Direct H264" }
    var receiver = ReceiverSnapshot()
    var state: VisionState?
    var lastVideoError: String?
    var message = "Board video · recognition runs on TE0950."
    var receivedFPS: Double = 0
    var reconnectIn: Int?
    var network = "Checking network"
    var boardStatus = "Video source status unknown"
    var isMock: Bool { (try? ServerEndpoint(serverURL, allowLocalMock: Self.allowsLocalMock).baseURL.host) == "localhost" }
    var legacyServerURL: String? { defaults.string(forKey: "vision.legacyServerURL") }
    var reconnectOnLaunch: Bool { defaults.bool(forKey: "vision.reconnectOnLaunch.v1") }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain = KeychainStore()
    @ObservationIgnored private let diagnostics = PrivateDiagnostics()
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var wantsConnection = false
    @ObservationIgnored private var resumeAfterBackground = false
    @ObservationIgnored private var freshness = Freshness()
    @ObservationIgnored private var peer: WebRTCPeer?
    @ObservationIgnored private var gate = NegotiationGate()
    @ObservationIgnored private var restartSource = false
    @ObservationIgnored private(set) var preferIPv4Discovery = false
    @ObservationIgnored private var previousSample: (time: TimeInterval, frames: UInt64)?
    @ObservationIgnored private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var networkAvailable = true
    @ObservationIgnored private var routeIdentity: String?
    @ObservationIgnored private var generation = ConnectionGeneration()
    @ObservationIgnored private var verifyHTTPSRelay = false

    init(defaults: UserDefaults = .standard, monitorsNetwork: Bool = true) {
        self.defaults = defaults
        let old = defaults.string(forKey: "vision.serverURL")
        serverURL = old ?? Self.publicOrigin
        videoPreference = defaults.string(forKey:"vision.videoPreference").flatMap(VideoPreference.init(rawValue:)) ?? .automatic
        // One-time migration takes place entirely on the phone. The original Keychain entry is preserved.
        if !defaults.bool(forKey: "vision.directMigration.v1") {
            if let old, let previous = try? ServerEndpoint(old),
               let current = try? ServerEndpoint(Self.publicOrigin), previous.baseURL != current.baseURL {
                defaults.set(old, forKey: "vision.legacyServerURL")
                if (try? keychain.read(for: current.baseURL.absoluteString)) == nil,
                   let saved = try? keychain.read(for: previous.baseURL.absoluteString) {
                    try? keychain.save(saved, for: current.baseURL.absoluteString)
                }
            }
            serverURL = Self.publicOrigin
            defaults.set(serverURL, forKey: "vision.serverURL")
            defaults.set(true, forKey: "vision.directMigration.v1")
        }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--ui-tests") { serverURL = "" }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let name = !available ? "Offline" : path.usesInterfaceType(.cellular) ? "Cellular" : path.usesInterfaceType(.wifi) ? "Wi-Fi" : "Other network"
            let identity = RouteIdentity.fingerprint(path)
            Task { @MainActor [weak self] in self?.networkChanged(name: name, available: available, identity: identity) }
        }
        if monitorsNetwork { monitor.start(queue: DispatchQueue(label: "vision.network")) }
        diagnostics.event("app_started")
    }

    static var allowsLocalMock: Bool {
        #if DEBUG && targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    func hasStoredKey(for url: String) -> Bool {
        guard let endpoint = try? ServerEndpoint(url, allowLocalMock: Self.allowsLocalMock) else { return false }
        return (try? keychain.read(for: endpoint.baseURL.absoluteString)) != nil
    }

    func saveSettings(url: String, replacementKey: String, videoPreference: VideoPreference? = nil) throws {
        let endpoint = try ServerEndpoint(url, allowLocalMock: Self.allowsLocalMock)
        if !replacementKey.isEmpty {
            _ = try endpoint.request(path: "api/v1/vision/state", key: replacementKey)
            try keychain.save(replacementKey, for: endpoint.baseURL.absoluteString)
        }
        guard try keychain.read(for: endpoint.baseURL.absoluteString) != nil else { throw VisionError.missingKey }
        let selected = videoPreference ?? self.videoPreference
        disconnect()
        serverURL = endpoint.baseURL.absoluteString
        self.videoPreference = selected
        defaults.set(serverURL, forKey: "vision.serverURL")
        defaults.set(selected.rawValue,forKey:"vision.videoPreference")
        diagnostics.event("video_preference_" + selected.rawValue)
        message = "Connection saved. Ready when you are."
    }

    func forgetKey() throws {
        let endpoint = try ServerEndpoint(serverURL, allowLocalMock: Self.allowsLocalMock)
        disconnect()
        try keychain.remove(for: endpoint.baseURL.absoluteString)
        try keychain.removeClientInstance(for: endpoint.baseURL.absoluteString)
        message = "CLIENT key removed from this device."
    }

    func connect() {
        // A user-requested connection is a new discovery attempt. Hotspot
        // changes can leave the effective Cellular route unchanged, so a fallback
        // from the previous attempt must not suppress IPv6 indefinitely.
        preferIPv4Discovery = false
        defaults.set(true, forKey: "vision.reconnectOnLaunch.v1")
        wantsConnection = true
        startIfReady()
    }

    func startOnLaunch(arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard !arguments.contains("--ui-tests") else { return }
        verifyHTTPSRelay = arguments.contains("--verify-https-relay")
        if arguments.contains("--connect") || reconnectOnLaunch { connect() }
    }

    private func startIfReady() {
        guard wantsConnection, runTask == nil else { return }
        do {
            let endpoint = try ServerEndpoint(serverURL, allowLocalMock: Self.allowsLocalMock)
            guard let key = try keychain.read(for: endpoint.baseURL.absoluteString) else { throw VisionError.missingKey }
            let instance = try keychain.clientInstanceID(for:endpoint.baseURL.absoluteString)
            let api = VisionAPI(endpoint: endpoint, key: key, clientID:instance)
            connected = true; health = .waiting; lastVideoError = nil
            freshness = Freshness(); state = nil
            message = "Checking board video and connection services…"
            runTask = Task { [weak self] in
                guard let self else { return }
                let token = self.generation.advance()
                await self.run(api, key: key, token: token)
                self.runTask = nil
                self.peer = nil; self.videoTrack = nil; self.relayImage = nil
                self.endBackgroundTime()
                if self.wantsConnection { self.startIfReady() }
            }
        } catch {
            wantsConnection = false; connected = false
            defaults.set(false, forKey: "vision.reconnectOnLaunch.v1")
            message = Self.safeMessage(error)
        }
    }

    func disconnect(clearSavedIntent: Bool = true) {
        if clearSavedIntent { defaults.set(false, forKey: "vision.reconnectOnLaunch.v1") }
        _ = generation.advance()
        wantsConnection = false; resumeAfterBackground = false
        pollTask?.cancel(); runTask?.cancel()
        connected = false; health = .disconnected
        freshness = Freshness(); state = nil
        videoTrack = nil; relayImage = nil; receiver = ReceiverSnapshot()
        previousSample = nil; receivedFPS = 0; reconnectIn = nil
        message = "Disconnected."; lastVideoError = nil
        diagnostics.event("disconnect_requested")
    }

    func background() {
        let shouldResume = resumeAfterBackground || connected || wantsConnection || reconnectOnLaunch
        disconnect(clearSavedIntent: !shouldResume)
        resumeAfterBackground = shouldResume
        if runTask != nil && backgroundID == .invalid {
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Close direct video") { }
        }
        diagnostics.event("background_cleanup_requested")
    }
    func foreground() {
        if resumeAfterBackground { resumeAfterBackground = false; connect() }
    }
    private func endBackgroundTime() {
        if backgroundID != .invalid { UIApplication.shared.endBackgroundTask(backgroundID); backgroundID = .invalid }
    }

    func networkChanged(name: String, available: Bool, identity: String) {
        let changed = routeIdentity != nil && routeIdentity != identity
        routeIdentity = identity
        network = name; networkAvailable = available
        guard changed else { return }
        networkTask?.cancel()
        networkTask = nil
        let now = ProcessInfo.processInfo.systemUptime
        if available, health == .live, receiver.state == .connected,
           let lastFrame = receiver.frameReceivedAt, (0..<3).contains(now - lastFrame) {
            // Address/route metadata can change while the selected ICE path still works.
            // Keep proven live media. The existing ICE/stall watchdog reconnects if it
            // actually fails, and freshness still removes the Live label after 3 seconds.
            diagnostics.event("network_update_retained_live_peer")
            return
        }
        preferIPv4Discovery = false
        diagnostics.event("network_changed_" + name)
        networkTask = Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, self.wantsConnection else { return }
            self.freshness.frameAt = nil
            _ = self.generation.advance()
            self.videoTrack = nil; self.relayImage = nil; self.receivedFPS = 0
            self.message = available ? DirectVideoError.networkChanged.localizedDescription : "Network unavailable. Waiting for Internet access."
            self.pollTask?.cancel(); self.runTask?.cancel()
        }
    }

    private func run(_ api: VisionAPI, key: String, token: UInt64) async {
        let poller = Task { await self.pollState(api) }
        pollTask = poller
        let ticker = Task {
            while !Task.isCancelled {
                self.refreshHealth()
                self.diagnostics.sample(network: self.network, health: self.health, state: self.state,
                    stateAt: self.freshness.stateAt, receiver: self.receiver, fps: self.receivedFPS, mockSource: self.isMock, transport: self.transportLabel)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        var backoff = ReconnectBackoff()
        // The explicit diagnostic flag overrides the saved choice only for this process.
        let preference: VideoPreference = verifyHTTPSRelay ? .automatic : videoPreference
        var useFallback = false
        var tryDirectOnce = false
        while !Task.isCancelled && wantsConnection && generation.accepts(token) {
            if !networkAvailable || !boardIsFresh {
                try? await Task.sleep(for: .seconds(1)); continue
            }
            restartSource = false; previousSample = nil
            receiver = ReceiverSnapshot(); freshness.frameAt = nil
            videoTrack = nil; relayImage = nil; receivedFPS = 0; reconnectIn = nil
            let session = DirectSession()
            var fallback: HTTPSFallback?
            var attempted: VideoTransportKind = .direct
            do {
                // This authenticated descriptor must succeed before any secondary origin receives a key.
                let descriptor = try await api.media()
                try Task.checkCancellation()
                guard generation.accepts(token) else { break }
                fallback = descriptor.httpsVideo
                if verifyHTTPSRelay && fallback == nil { throw DirectVideoError.invalidDescriptor }
                attempted = tryDirectOnce && !verifyHTTPSRelay ? .direct :
                    (useFallback || verifyHTTPSRelay) && fallback != nil ? .httpsRelay : VideoSelection.initial(cellular: network == "Cellular", fallback: fallback, preference:preference)
                tryDirectOnce = false
                let delay = gate.delay(now: ProcessInfo.processInfo.systemUptime)
                if delay > 0 {
                    reconnectIn = Int(ceil(delay)); message = "Waiting for the video connection request limit."
                    try await Task.sleep(for: .seconds(delay))
                }
                try Task.checkCancellation()
                guard generation.accepts(token) else { break }
                gate.record(now: ProcessInfo.processInfo.systemUptime)
                transportKind = attempted; reconnectIn = nil
                diagnostics.event(attempted == .httpsRelay ? "https_relay_attempt" : "session_attempt")
                if attempted == .httpsRelay, let fallback {
                    // Key is used for this validated stream, never saved under or sent to arbitrary discovery URLs.
                    let endpoint = try ServerEndpoint(fallback.base_url, allowLocalMock: Self.allowsLocalMock)
                    let id = try keychain.clientInstanceID(for: endpoint.baseURL.absoluteString)
                    let continuity = fallback.continuity != nil
                    let stream = try VisionTransport().stream(endpoint: endpoint, key: key,
                        limits: MJPEGLimits(jpegBytes: fallback.max_jpeg_bytes), clientID: id,
                        path: fallback.stream_path, continuity: continuity)
                    let renew: (@Sendable (UUID) async throws -> Void)? = continuity ? { @Sendable leaseID in
                        try await api.streamKeepalive(fallback:fallback,clientID:id,leaseID:leaseID)
                    } : nil
                    let relay = HTTPSRelaySession(maximumSeconds: fallback.max_session_seconds,
                        continuity:continuity,renew:renew)
                    try await relay.run(stream: stream, shouldRestart: {
                        !self.generation.accepts(token) || self.restartSource || self.state?.online == false
                    }, onFrame: { decoded, sample in
                        guard self.generation.accepts(token), self.wantsConnection else { return }
                        self.relayImage = decoded.image
                        self.receive(sample)
                    })
                } else {
                    try await session.run(service: api, descriptor: descriptor,
                        establishmentSeconds: VideoSelection.establishmentSeconds, makePeer: { descriptor in
                        let native = try WebRTCPeer(descriptor: descriptor, activeNetwork: self.network, ipv4Only: self.preferIPv4Discovery)
                        self.peer = native
                        self.diagnostics.event(self.preferIPv4Discovery ? "ice_discovery_ipv4_only" : "ice_discovery_dual_stack")
                        native.onDiscovery = { [weak self] sample in
                            guard let self, self.generation.accepts(token) else { return }
                            self.receiver = sample; self.message = "Discovering the direct video path…"
                        }
                        return native
                    }, onSnapshot: { sample in
                        guard self.generation.accepts(token), self.wantsConnection else { return }
                        self.videoTrack = self.peer?.videoTrack
                        self.receive(sample)
                    }, shouldRestart: { !self.generation.accepts(token) || self.restartSource || self.state?.online == false })
                }
            } catch {
                videoTrack = nil; relayImage = nil; peer = nil; freshness.streamConnected = false
                receivedFPS = 0
                if attempted == .direct {
                    diagnostics.event(session.deletionSucceeded == true ? "session_deleted_then_closed" : session.deletionSucceeded == false ? "session_delete_unconfirmed_local_closed" : "local_peer_closed_no_known_session")
                } else { diagnostics.event("https_relay_cancelled") }
                guard !Task.isCancelled, wantsConnection, generation.accepts(token) else { break }
                if attempted == .direct, VideoSelection.shouldFallback(after: error, sourceFresh: boardIsFresh, fallback: fallback, preference:preference) {
                    // DirectSession.run has awaited DELETE and closed the peer before throwing here.
                    useFallback = true
                    diagnostics.event("direct_cleaned_up_switching_to_https")
                    message = "Direct video could not establish. Connecting through HTTPS relay…"
                    continue
                }
                if Self.stopsAutomaticRetries(error) {
                    wantsConnection = false; connected = false; health = .disconnected
                    defaults.set(false, forKey: "vision.reconnectOnLaunch.v1")
                    message = Self.safeMessage(error); diagnostics.event("terminal_" + Self.errorCode(error)); break
                }
                if attempted == .httpsRelay, receiver.frames == 0, !verifyHTTPSRelay,
                   VideoSelection.shouldTryDirect(after:error,sourceFresh:boardIsFresh) {
                    tryDirectOnce = true; useFallback = false
                    diagnostics.event("https_path_unavailable_trying_direct")
                }
                if receiver.frames >= 60 { backoff.reset() }
                if error as? DirectVideoError == .gatherTimeout { recordGatherTimeout(receiver) }
                let wait = VideoRetry.delay(base: backoff.nextDelay(), error: error,
                    possibleAllocation: attempted == .direct && session.mayHaveUnknownAllocation)
                if attempted == .direct, error as? DirectVideoError == .iceFailed && !boardIsFresh {
                    message = "Direct video failed; source freshness could not be verified. Check source status before diagnosing the network."
                } else if preference == .directH264, VideoSelection.shouldFallback(after:error,sourceFresh:boardIsFresh,fallback:fallback) {
                    message = Self.safeMessage(error) + " Select Automatic in Connection settings to try the HTTPS relay."
                } else { message = Self.safeMessage(error) }
                lastVideoError = message
                diagnostics.event("video_failed_" + Self.errorCode(error))
                reconnectIn = Int(ceil(wait)); refreshHealth()
                do { try await Task.sleep(for: .seconds(wait)) } catch { break }
            }
        }
        poller.cancel(); ticker.cancel()
        await poller.value; await ticker.value
        pollTask = nil
        diagnostics.event("viewer_tasks_stopped")
    }

    private func receive(_ sample: ReceiverSnapshot) {
        receiver = sample
        freshness.frameAt = sample.frameReceivedAt
        freshness.streamConnected = sample.state == .connected
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = previousSample, now - previous.time >= 1 {
            receivedFPS = Double(sample.frames >= previous.frames ? sample.frames - previous.frames : 0) / (now - previous.time)
            previousSample = (now, sample.frames)
        } else if previousSample == nil { previousSample = (now, sample.frames) }
        refreshHealth()
    }

    private static func stopsAutomaticRetries(_ error: Error) -> Bool {
        if let error = error as? DirectVideoError { return error.stopsAutomaticRetries }
        if let error = error as? VisionError { return error.isAuthenticationFailure || error == .redirect }
        return false
    }

    private func pollState(_ api: VisionAPI) async {
        while !Task.isCancelled {
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let value = try await api.state()
                try Task.checkCancellation()
                let changed = freshness.receive(value, at: ProcessInfo.processInfo.systemUptime)
                state = value
                if changed { restartSource = true; freshness.streamConnected = false }
                if !value.online { videoTrack = nil; relayImage = nil; receivedFPS = 0 }
                refreshHealth()
            } catch {
                guard !Task.isCancelled else { return }
                freshness.stateAt = nil
                if let failure = error as? DirectVideoError, failure.stopsAutomaticRetries {
                    wantsConnection = false; connected = false; health = .disconnected
                    defaults.set(false, forKey: "vision.reconnectOnLaunch.v1")
                    message = Self.safeMessage(failure)
                    runTask?.cancel(); return
                }
                message = "State unavailable. " + Self.safeMessage(error)
                refreshHealth()
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            try? await Task.sleep(for: .seconds(max(0, 1 - elapsed)))
        }
    }

    private var boardIsFresh: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard state?.online == true, let at = freshness.stateAt, let age = state?.frame_age_ms else { return false }
        return now - at < 3 && age / 1000 + max(0, now - at) < 3
    }
    func recordGatherTimeout(_ sample: ReceiverSnapshot) {
        guard sample.reflexiveIPv4 > 0 else { return }
        preferIPv4Discovery = true
        diagnostics.event("next_offer_uses_verified_ipv4_path")
    }
    private func refreshHealth() {
        let now = ProcessInfo.processInfo.systemUptime
        health = freshness.health(now: now, connected: connected)
        if let last = freshness.frameAt, now - last >= 3 { receivedFPS = 0 }
        let verifiedState = freshness.stateAt.map { now - $0 < Freshness.staleAfter } ?? false
        boardStatus = boardIsFresh ? (isMock ? "Mock source · fresh video" : "Board video · fresh source") : state?.online == false && verifiedState ? "Board video unavailable · gateway report" : "Source freshness unverified"
        switch health {
        case .live:
            lastVideoError = nil
            message = isMock ? "\(transportLabel) · \(network) · simulated test source" : "\(transportLabel) · \(network) · annotated on TE0950"
        case .offline: message = "Board video unavailable. " + (state?.reason?.prefix(160).description ?? "Waiting for fresh board video.")
        case .stale: if reconnectIn == nil { message = "Video or source status is stale. This image is not live." }
        case .waiting, .disconnected: break
        }
    }

    private static func errorCode(_ error: Error) -> String {
        if let error = error as? DirectVideoError {
            switch error {
            case .api(let status): return "http_\(status)"
            case .iceFailed: return "direct_ice"
            case .gatherTimeout: return "ice_gather_timeout"
            case .negotiationInProgress: return "negotiation_in_progress"
            case .tooManyCandidates: return "candidate_limit"
            case .invalidSDP, .oversizedSDP: return "invalid_or_oversized_sdp"
            case .edgeDenied: return "edge_denied"
            case .mediaStalled: return "media_stalled"
            case .mediaUnavailable: return "media_unavailable_after_connect"
            case .secureMediaFailed: return "media_security_handshake"
            case .rotateSession: return "maximum_age_rotation"
            case .leaseExpired: return "lease_expired"
            default: return "contract_or_negotiation"
            }
        }
        if case VisionError.http(let code) = error { return "http_\(code)" }
        return error is URLError ? "transport" : "stream_or_decode"
    }

    static func safeMessage(_ error: Error) -> String {
        if let error = error as? DirectVideoError { return error.localizedDescription }
        if let error = error as? VisionError {
            switch error {
            case .http(409): return "A previous HTTPS stream is still connecting (409). Retrying shortly."
            case .http(429): return "HTTPS viewer capacity or request limit reached (429). Retrying with backoff."
            case .http(502): return "The HTTPS relay cannot reach its video upstream (502). Board status is checked separately."
            case .http(503): return "The HTTPS relay reports stale source video (503). Waiting for fresh frames."
            default: return error.localizedDescription
            }
        }
        if error is KeychainFailure { return KeychainFailure().localizedDescription }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return "The HTTPS service timed out. Check Internet access and the home gateway."
            case .cannotFindHost, .dnsLookupFailed: return "The public server name could not be resolved."
            case .cannotConnectToHost, .networkConnectionLost: return "The HTTPS service is unreachable. This does not establish that the board is offline."
            case .notConnectedToInternet: return "No Internet connection. Check Wi-Fi or cellular."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "HTTPS trust failed. Check the certificate and device clock."
            default: return "The network request failed. Check Internet access."
            }
        }
        return "The service response did not match the direct video contract."
    }
}
