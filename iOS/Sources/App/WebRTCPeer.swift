import SwiftUI
import CoreVideo
@preconcurrency import WebRTC
import TE0950Core

/// One receive-only connection. No capturers, audio tracks, data channels, or relay credentials.
@MainActor final class WebRTCPeer: NSObject, DirectPeer, RTCPeerConnectionDelegate {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        RTCSetMinDebugLogLevel(.none)
        let factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                               decoderFactory: RTCDefaultVideoDecoderFactory())
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreVPNNetworkAdapter = true
        options.ignoreLoopbackNetworkAdapter = true
        factory.setOptions(options)
        RTCSetMinDebugLogLevel(.none)
        return factory
    }()
    private var connection: RTCPeerConnection?
    private(set) var videoTrack: RTCVideoTrack?
    private let probe = FrameProbe()
    private let discovery = DiscoveryCounters()
    var onDiscovery: ((ReceiverSnapshot) -> Void)?
    private var lastStatsAt: TimeInterval = 0
    private var statsPending = false
    private var counters = MediaCounters()

    init(descriptor: MediaDescriptor, activeNetwork: String? = nil, ipv4Only: Bool = false, discoveryServersForTesting: [RTCIceServer]? = nil) throws {
        super.init()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.iceTransportPolicy = .all
        config.continualGatheringPolicy = .gatherOnce
        config.iceCandidatePoolSize = 0
        config.disableLinkLocalNetworks = true
        config.maxIPv6Networks = ipv4Only ? 0 : 1
        config.iceServers = discoveryServersForTesting ?? descriptor.ice_servers.map { RTCIceServer(urlStrings: $0.urls) }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        // Bind discovery to the actual uplink, excluding the Personal Hotspot AP
        // and unused cellular interfaces when Wi-Fi is the selected route. A path
        // update closes this PC before creating another with the new adapter mask.
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreVPNNetworkAdapter = true
        options.ignoreLoopbackNetworkAdapter = true
        options.ignoreWiFiNetworkAdapter = activeNetwork == "Cellular"
        options.ignoreCellularNetworkAdapter = activeNetwork == "Wi-Fi"
        Self.factory.setOptions(options)
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw DirectVideoError.negotiation
        }
        RTCSetMinDebugLogLevel(.none)
        connection = pc
        let setup = RTCRtpTransceiverInit()
        setup.direction = .recvOnly
        guard let transceiver = pc.addTransceiver(of: .video, init: setup) else {
            close(); throw DirectVideoError.negotiation
        }
        let h264 = Self.factory.rtpReceiverCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs
            .filter { $0.name.caseInsensitiveCompare("H264") == .orderedSame }
        guard !h264.isEmpty else { close(); throw DirectVideoError.negotiation }
        do { try transceiver.setCodecPreferences(h264, error: ()) }
        catch { close(); throw DirectVideoError.negotiation }
        attachTrackIfNeeded()
    }

    func makeOffer() async throws -> String {
        guard let pc = connection else { throw DirectVideoError.negotiation }
        let sdp: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            pc.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { value, _ in
                if let value { continuation.resume(returning: value) }
                else { continuation.resume(throwing: DirectVideoError.negotiation) }
            }
        }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(sdp) { error in
                if error == nil { continuation.resume() }
                else { continuation.resume(throwing: DirectVideoError.negotiation) }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        var progressAt: TimeInterval = 0
        while pc.iceGatheringState != .complete {
            try Task.checkCancellation()
            if ProcessInfo.processInfo.systemUptime - progressAt >= 0.25 {
                progressAt = ProcessInfo.processInfo.systemUptime
                let sample = snapshot(); onDiscovery?(sample)
                if sample.localCandidates > SDPPolicy.maxCandidates { throw DirectVideoError.tooManyCandidates }
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw DirectVideoError.gatherTimeout }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        onDiscovery?(snapshot())
        guard let complete = pc.localDescription?.sdp else { throw DirectVideoError.negotiation }
        try SDPPolicy.validate(complete, offer: true)
        return complete
    }

    func applyAnswer(_ sdp: String) async throws {
        try SDPPolicy.validate(sdp, offer: false)
        guard let pc = connection else { throw DirectVideoError.negotiation }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { error in
                if error == nil { continuation.resume() }
                else { continuation.resume(throwing: DirectVideoError.negotiation) }
            }
        }
        attachTrackIfNeeded()
    }

    private func attachTrackIfNeeded() {
        guard videoTrack == nil, let track = connection?.receivers.compactMap({ $0.track as? RTCVideoTrack }).first else { return }
        videoTrack = track
        track.add(probe)
    }

    func snapshot() -> ReceiverSnapshot {
        attachTrackIfNeeded()
        var value = probe.snapshot()
        guard let pc = connection else { value.state = .closed; return value }
        let gathering = discovery.read()
        value.localCandidates = gathering.count; value.discoveryErrors = gathering.errors
        value.reflexiveIPv4 = gathering.ipv4; value.reflexiveIPv6 = gathering.ipv6
        value.gathering = pc.iceGatheringState == .complete ? "complete" : pc.iceGatheringState == .gathering ? "gathering" : "new"
        switch pc.iceConnectionState {
        case .new: value.iceState = "new"
        case .checking: value.iceState = "checking"
        case .connected: value.iceState = "connected"
        case .completed: value.iceState = "completed"
        case .failed: value.iceState = "failed"
        case .disconnected: value.iceState = "disconnected"
        case .closed: value.iceState = "closed"
        default: value.iceState = "unknown"
        }
        switch pc.connectionState {
        case .connected: value.state = .connected
        case .disconnected: value.state = .disconnected
        case .failed: value.state = (pc.iceConnectionState == .connected || pc.iceConnectionState == .completed) ? .securityFailed : .failed
        case .closed: value.state = .closed
        default: value.state = .connecting
        }
        if pc.iceConnectionState == .failed { value.state = .failed }
        let time = ProcessInfo.processInfo.systemUptime
        if !statsPending && time - lastStatsAt >= 1 {
            lastStatsAt = time; statsPending = true
            pc.statistics { [weak self] report in
                let parsed = MediaCounters.parse(report)
                Task { @MainActor [weak self] in
                    self?.counters = parsed; self?.statsPending = false
                }
            }
        }
        value.bytesReceived = counters.bytes
        value.framesDecoded = counters.frames
        value.codec = counters.codec
        value.directCandidateTypes = counters.path
        value.dtlsState = counters.dtlsState
        value.iceChecksSent = counters.checks
        value.iceResponsesReceived = counters.responses
        return value
    }

    func close() {
        videoTrack?.remove(probe)
        videoTrack = nil
        connection?.delegate = nil
        connection?.close()
        connection = nil
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) { discovery.candidate(candidate) }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didFailToGatherIceCandidate event: RTCIceCandidateErrorEvent) { discovery.error(Int(event.errorCode)) }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) { dataChannel.close() }
}

private final class DiscoveryCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var ipv4 = 0, ipv6 = 0
    private var errors: [Int] = []
    func candidate(_ candidate: RTCIceCandidate) {
        // Parse only to classify; addresses and SDP are never retained or emitted.
        let fields = candidate.sdp.split(whereSeparator: { $0.isWhitespace })
        lock.lock(); defer { lock.unlock() }
        count = min(count + 1, 33)
        if fields.count > 7, fields[6] == "typ", fields[7] == "srflx" {
            if fields[4].contains(":") { ipv6 = min(ipv6 + 1, 33) }
            else if fields[4].contains(".") { ipv4 = min(ipv4 + 1, 33) }
        }
    }
    func error(_ code: Int) {
        lock.lock(); defer { lock.unlock() }
        if !errors.contains(code) && errors.count < 8 { errors.append(code) }
    }
    func read() -> (count: Int, errors: [Int], ipv4: Int, ipv6: Int) { lock.lock(); defer { lock.unlock() }; return (count, errors, ipv4, ipv6) }
}

private struct MediaCounters: Sendable {
    var bytes: UInt64 = 0
    var frames: UInt64 = 0
    var codec = "Unverified"
    var path = ""
    var dtlsState = "new"
    var checks: UInt64 = 0, responses: UInt64 = 0
    nonisolated static func parse(_ report: RTCStatisticsReport) -> Self {
        var result = Self()
        for stat in report.statistics.values where stat.type == "inbound-rtp" {
            guard stat.values["kind"] as? String == "video" || stat.values["mediaType"] as? String == "video" else { continue }
            result.bytes += (stat.values["bytesReceived"] as? NSNumber)?.uint64Value ?? 0
            result.frames += (stat.values["framesDecoded"] as? NSNumber)?.uint64Value ?? 0
            if let id = stat.values["codecId"] as? String,
               let mime = report.statistics[id]?.values["mimeType"] as? String {
                result.codec = mime.lowercased() == "video/h264" ? "H264" : "Unsupported"
            }
        }
        // Retain only candidate TYPES and transport, never addresses, identifiers, SDP, or fingerprints.
        for stat in report.statistics.values where stat.type == "candidate-pair" {
            result.checks += (stat.values["requestsSent"] as? NSNumber)?.uint64Value ?? 0
            result.responses += (stat.values["responsesReceived"] as? NSNumber)?.uint64Value ?? 0
        }
        for stat in report.statistics.values where stat.type == "transport" {
            if let state = stat.values["dtlsState"] as? String,
               ["new", "connecting", "connected", "closed", "failed"].contains(state) { result.dtlsState = state }
            if let id = stat.values["selectedCandidatePairId"] as? String,
               let pair = report.statistics[id] {
                let names = ["localCandidateId", "remoteCandidateId"].compactMap { name -> String? in
                    guard let key = pair.values[name] as? String,
                          let type = report.statistics[key]?.values["candidateType"] as? String,
                          ["host", "srflx", "prflx"].contains(type) else { return nil }
                    return type
                }
                result.path = names.joined(separator: " → ")
            }
        }
        return result
    }
}

/// A synchronous bounded observer: no per-frame Task, image queue, recognition, or retained history.
final class FrameProbe: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var value = ReceiverSnapshot()
    private var timestamp: Int64?
    private var lastSample: TimeInterval = 0
    private var lastHash: UInt64?
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        lock.lock(); defer { lock.unlock() }
        guard timestamp == nil || frame.timeStampNs > timestamp! else { return }
        timestamp = frame.timeStampNs
        let time = ProcessInfo.processInfo.systemUptime
        if let previous = value.frameReceivedAt { value.largestFrameGapSeconds = max(value.largestFrameGapSeconds,time - previous) }
        value.frames += 1; value.frameReceivedAt = time
        value.width = Int(frame.width); value.height = Int(frame.height)
        if time - lastSample >= 1 {
            lastSample = time
            let buffer = frame.buffer.toI420()
            var hash: UInt64 = 14695981039346656037
            var minimum: UInt8 = 255, maximum: UInt8 = 0
            if let native = frame.buffer as? RTCCVPixelBuffer {
                switch CVPixelBufferGetPixelFormatType(native.pixelBuffer) {
                case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: value.decodedBufferFormat = "CV-NV12-video"
                case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: value.decodedBufferFormat = "CV-NV12-full"
                default: value.decodedBufferFormat = "CV-other"
                }
            } else { value.decodedBufferFormat = "I420" }
            // Sparse luma change evidence, not object recognition. Only a count is retained.
            for y in stride(from: 0, to: Int(buffer.height), by: max(1, Int(buffer.height) / 24)) {
                for x in stride(from: 0, to: Int(buffer.width), by: max(1, Int(buffer.width) / 32)) {
                    let luma = buffer.dataY[y * Int(buffer.strideY) + x]
                    minimum = min(minimum, luma); maximum = max(maximum, luma)
                    hash = (hash ^ UInt64(luma)) &* 1099511628211
                }
            }
            if let lastHash, lastHash != hash { value.changingSamples += 1 }
            lastHash = hash
            value.decodedLumaMinimum = Int(minimum); value.decodedLumaMaximum = Int(maximum)
        }
    }
    func snapshot() -> ReceiverSnapshot { lock.lock(); defer { lock.unlock() }; return value }
}

struct NativeVideoView: UIViewRepresentable {
    let track: RTCVideoTrack
    final class Coordinator {
        var track: RTCVideoTrack?
        var renderer: I420VideoRenderer?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFit
        view.backgroundColor = .black
        updateUIView(view, context: context)
        return view
    }
    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        if context.coordinator.track !== track {
            if let renderer = context.coordinator.renderer {
                context.coordinator.track?.remove(renderer)
                renderer.deactivate()
            }
            view.renderFrame(nil)
            context.coordinator.track = track
            let renderer = I420VideoRenderer(target: view)
            context.coordinator.renderer = renderer
            track.add(renderer)
        }
    }
    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        if let renderer = coordinator.renderer {
            coordinator.track?.remove(renderer)
            renderer.deactivate()
        }
        coordinator.renderer = nil; coordinator.track = nil; view.renderFrame(nil)
    }
}
