import Foundation

/// This is an allowlist, never a descriptor-controlled credential forwarding rule.
public struct HTTPSFallback: Decodable, Sendable, Equatable {
    public static let reviewedOrigin = "https://bera-pc.tailc96e02.ts.net:8443"
    /// Dedicated video-only node, independently verified in the owner account.
    /// Deployment still requires public TLS/auth/media qualification before rollout.
    public static let reviewedPreferredOrigin = "https://te0950-video.tailc96e02.ts.net"
    public static let trustedDiscoveryOrigin = "https://vision.camtable.co.uk"
    public let transport: String
    public let base_url: String
    public let stream_path: String
    public let width: Int
    public let height: Int
    public let max_fps: Int
    public let max_jpeg_bytes: Int
    public let max_session_seconds: Int
    public let client_id_header: String
    public let resume_replaces_previous_stream: Bool
    public let paid_relay: Bool
    public let phone_vpn_required: Bool
    public let continuity: ViewerContinuity?
    private enum CodingKeys: String, CodingKey {
        case transport, base_url, stream_path, width, height, max_fps, max_jpeg_bytes, max_session_seconds, client_id_header, resume_replaces_previous_stream, paid_relay, phone_vpn_required, continuity
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transport = try c.decode(String.self, forKey: .transport)
        base_url = try c.decode(String.self, forKey: .base_url)
        stream_path = try c.decode(String.self, forKey: .stream_path)
        width = try c.decode(Int.self, forKey: .width); height = try c.decode(Int.self, forKey: .height)
        max_fps = try c.decode(Int.self, forKey: .max_fps)
        max_jpeg_bytes = try c.decode(Int.self, forKey: .max_jpeg_bytes)
        max_session_seconds = try c.decode(Int.self, forKey: .max_session_seconds)
        client_id_header = try c.decode(String.self, forKey: .client_id_header)
        resume_replaces_previous_stream = try c.decode(Bool.self, forKey: .resume_replaces_previous_stream)
        paid_relay = try c.decode(Bool.self, forKey: .paid_relay)
        phone_vpn_required = try c.decode(Bool.self, forKey: .phone_vpn_required)
        let raw = try? c.decode(ViewerContinuity.self, forKey: .continuity)
        continuity = raw?.validated(for: .stream)
    }

    func validated(discoveredAt origin: URL?, allowLocalMock: Bool) -> Self? {
        let reviewedMedia = base_url == Self.reviewedOrigin ||
            (base_url == Self.reviewedPreferredOrigin && continuity != nil)
        var trusted = origin?.absoluteString == Self.trustedDiscoveryOrigin && reviewedMedia
        #if DEBUG && targetEnvironment(simulator)
        if allowLocalMock, let origin, origin.scheme == "http", origin.host == "localhost",
           let local = try? ServerEndpoint(base_url, allowLocalMock: true),
           local.baseURL.scheme == "http", local.baseURL.host == "localhost" { trusted = true }
        #endif
        guard trusted, transport == "mjpeg-https", stream_path == "/api/v1/vision/stream.mjpeg",
              width > 0, width <= 1920, height > 0, height <= 1080,
              (1...8).contains(max_fps), (1...262_144).contains(max_jpeg_bytes),
              (31...1800).contains(max_session_seconds), client_id_header == "X-Vision-Client-ID",
              resume_replaces_previous_stream, !paid_relay, !phone_vpn_required else { return nil }
        return self
    }

    func validatedPreferred(discoveredAt origin: URL?, allowLocalMock: Bool) -> Self? {
        guard validated(discoveredAt: origin, allowLocalMock: allowLocalMock) != nil,
              continuity != nil, let url = URL(string: base_url) else { return nil }
        if url.scheme == "https", (url.port ?? 443) == 443 { return self }
        #if DEBUG && targetEnvironment(simulator)
        if allowLocalMock, url.scheme == "http", url.host == "localhost" { return self }
        #endif
        return nil
    }
}

public enum VideoTransportKind: String, Sendable { case direct, httpsRelay }

public enum VideoPreference: String, CaseIterable, Hashable, Sendable {
    case automatic
    case directH264 = "direct-h264"
    public var title: String { self == .automatic ? "Automatic" : "Direct H264" }
}

public enum VideoSelection {
    public static let establishmentSeconds: TimeInterval = 20
    public static func initial(cellular: Bool, fallback: HTTPSFallback?, preference: VideoPreference = .automatic) -> VideoTransportKind {
        guard preference == .automatic else { return .direct }
        guard let fallback else { return .direct }
        if fallback.continuity != nil, let url = URL(string:fallback.base_url) {
            // The caller supplies the exact-origin-validated descriptor. A qualified
            // standard HTTPS route avoids making remote Wi-Fi wait for blocked ICE.
            if url.scheme == "https", (url.port ?? 443) == 443 { return .httpsRelay }
            #if DEBUG && targetEnvironment(simulator)
            if url.scheme == "http", url.host == "localhost" { return .httpsRelay }
            #endif
        }
        return cellular ? .httpsRelay : .direct
    }
    public static func shouldTryDirect(after error: Error, sourceFresh: Bool) -> Bool {
        guard sourceFresh else { return false }
        if let error = error as? URLError {
            return [.timedOut,.cannotFindHost,.dnsLookupFailed,.cannotConnectToHost,.networkConnectionLost,
                    .secureConnectionFailed,.serverCertificateUntrusted,.serverCertificateHasBadDate,
                    .serverCertificateHasUnknownRoot,.serverCertificateNotYetValid].contains(error.code)
        }
        return error as? DirectVideoError == .mediaUnavailable || error as? VisionError == .http(502)
    }
    public static func shouldFallback(after error: Error, sourceFresh: Bool, fallback: HTTPSFallback?, preference: VideoPreference = .automatic) -> Bool {
        guard preference == .automatic, sourceFresh, fallback != nil, let error = error as? DirectVideoError else { return false }
        return [.gatherTimeout, .iceFailed, .secureMediaFailed, .mediaUnavailable, .mediaStalled].contains(error)
    }
}

/// A new instance is created for each GET. Source state never advances this clock.
public struct RelayProgress: Sendable {
    public let startedAt: TimeInterval
    public let maximumSeconds: TimeInterval
    public private(set) var lastDecodedAt: TimeInterval?
    public private(set) var frames: UInt64 = 0
    public let requestedContinuity: Bool
    private var lease: SessionLease?
    public var streamLeaseID: UUID? { lease?.id }
    public init(now: TimeInterval, maximumSeconds: Int, requestedContinuity: Bool = false) {
        startedAt = now; self.maximumSeconds = Double(maximumSeconds); self.requestedContinuity = requestedContinuity
    }
    public mutating func confirm(_ metadata: StreamMetadata?) throws {
        guard requestedContinuity else { return }
        guard let metadata, metadata.continuity == "lease-v1" else {
            throw VisionError.protocolViolation("leased stream confirmation missing or invalid")
        }
        if let lease {
            guard lease.id == metadata.leaseID else { throw VisionError.protocolViolation("stream lease changed within one connection") }
        } else {
            lease = SessionLease(id: metadata.leaseID, now: startedAt, leaseSeconds: 75, maximumSeconds: Int(maximumSeconds))
        }
    }
    @discardableResult public mutating func acknowledge(leaseID: UUID, requestStartedAt: TimeInterval) -> Bool {
        guard lease?.id == leaseID else { return false }
        lease?.acknowledge(requestStartedAt: requestStartedAt)
        return true
    }
    public mutating func decoded(at time: TimeInterval) { lastDecodedAt = time; frames += 1 }
    public func check(now: TimeInterval) throws {
        if let lease {
            if lease.expired(now: now) { throw DirectVideoError.leaseExpired }
        } else if now - startedAt >= maximumSeconds - 30 { throw DirectVideoError.rotateSession }
        if let lastDecodedAt {
            if now - lastDecodedAt >= 10 { throw DirectVideoError.mediaStalled }
        } else if now - startedAt >= VideoSelection.establishmentSeconds { throw DirectVideoError.mediaUnavailable }
    }
}

/// Invalidates callbacks on Disconnect/background/route change, including an in-flight JPEG decode.
public struct ConnectionGeneration: Sendable {
    private var value: UInt64 = 0
    public init() {}
    public mutating func advance() -> UInt64 { value &+= 1; return value }
    public func accepts(_ token: UInt64) -> Bool { token == value }
}

/// A lease wait protects a potentially allocated native offer, not discovery or relay GETs.
public enum VideoRetry {
    public static func delay(base: TimeInterval, error: Error, possibleAllocation: Bool) -> TimeInterval {
        if possibleAllocation { return max(base, 75) }
        if error as? DirectVideoError == .rotateSession { return 0 }
        if error as? DirectVideoError == .api(429) || error as? VisionError == .http(429) { return max(base, 20) }
        return base
    }
}
