import Foundation

public enum DirectVideoError: Error, Sendable, Equatable, LocalizedError {
    case invalidDescriptor, invalidSDP, oversizedSDP, tooManyCandidates, gatherTimeout
    case negotiation, negotiationInProgress, secureMediaFailed, iceFailed, mediaUnavailable, mediaStalled, leaseExpired, rotateSession, sourceChanged
    case edgeDenied, api(Int), redirect, responseTooLarge, invalidResponse, networkChanged

    public var errorDescription: String? {
        switch self {
        case .invalidDescriptor: "The server does not advertise a supported video service."
        case .invalidSDP: "The video negotiation did not match the receive-only H264 contract."
        case .oversizedSDP: "The video negotiation exceeded its size limit."
        case .tooManyCandidates: "Too many network candidates were gathered for this connection."
        case .gatherTimeout: "Direct address discovery timed out after 20 seconds."
        case .negotiation: "The direct video negotiation failed."
        case .negotiationInProgress: "The previous connection is still being negotiated. Retrying shortly."
        case .secureMediaFailed: "Direct connectivity succeeded, but the secure video handshake failed."
        case .mediaUnavailable: "The direct connection is established, but no video frames arrived. Check the home video gateway."
        case .iceFailed: "The direct video path could not connect through this network."
        case .mediaStalled: "Video frames stopped advancing. Reconnecting to the source."
        case .leaseExpired: "The video session expired. Starting a fresh session."
        case .rotateSession: "Refreshing a legacy video session before its age limit."
        case .sourceChanged: "The board source changed. Establishing fresh video."
        case .edgeDenied: "The public network edge blocked this app request. This is separate from a CLIENT key rejection."
        case .api(401): "Authentication failed (401). Check the saved CLIENT key in Connection settings."
        case .api(403): "The vision API denied this route (403). No browser login is part of this protocol."
        case .api(404): "The video session is no longer known to the server."
        case .api(409): "The video connection is still being established (409). Retrying shortly."
        case .api(429): "Video capacity or request limit reached (429). Only two viewers can connect."
        case .api(503): "The video gateway reports stale board video (503). Waiting for a fresh source."
        case .api(502): "The video gateway could not negotiate with its upstream source (502)."
        case .api(let status): "The vision service returned HTTP \(status)."
        case .redirect: "The service redirected this request. Use its direct HTTPS origin."
        case .responseTooLarge: "The vision response exceeded its 64 KiB limit."
        case .invalidResponse: "The vision service returned an unsupported response."
        case .networkChanged: "The network changed. Establishing a fresh video connection."
        }
    }
    public var stopsAutomaticRetries: Bool {
        self == .api(401) || self == .api(403) || self == .edgeDenied || self == .redirect || self == .invalidDescriptor
    }
}

public struct MediaDescriptor: Decodable, Sendable, Equatable {
    public struct ICEServer: Decodable, Sendable, Equatable { public let urls: [String] }
    public let schema: String
    public let transport: String
    public let offer_path: String
    public let ice_servers: [ICEServer]
    public let video_codec: String
    public let max_viewers: Int
    public let keepalive_seconds: Int
    public let lease_seconds: Int
    public let max_session_seconds: Int
    public let paid_relay: Bool
    public let limitation: String?
    public let client_id_header: String?
    public let resume_replaces_previous_session: Bool?

    public let https_fallback: HTTPSFallback?
    public let https_preferred: HTTPSFallback?
    /// A rejected optional preferred route must never hide a usable legacy route.
    public var httpsVideo: HTTPSFallback? { https_preferred ?? https_fallback }
    public let continuity: ViewerContinuity?
    private enum CodingKeys: String, CodingKey {
        case schema, transport, offer_path, ice_servers, video_codec, max_viewers, keepalive_seconds, lease_seconds, max_session_seconds, paid_relay, limitation, client_id_header, resume_replaces_previous_session, https_fallback, https_preferred, continuity
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(String.self, forKey: .schema)
        transport = try c.decode(String.self, forKey: .transport)
        offer_path = try c.decode(String.self, forKey: .offer_path)
        ice_servers = try c.decode([ICEServer].self, forKey: .ice_servers)
        video_codec = try c.decode(String.self, forKey: .video_codec)
        max_viewers = try c.decode(Int.self, forKey: .max_viewers)
        keepalive_seconds = try c.decode(Int.self, forKey: .keepalive_seconds)
        lease_seconds = try c.decode(Int.self, forKey: .lease_seconds)
        max_session_seconds = try c.decode(Int.self, forKey: .max_session_seconds)
        paid_relay = try c.decode(Bool.self, forKey: .paid_relay)
        limitation = try c.decodeIfPresent(String.self, forKey: .limitation)
        client_id_header = try c.decodeIfPresent(String.self, forKey: .client_id_header)
        resume_replaces_previous_session = try c.decodeIfPresent(Bool.self, forKey: .resume_replaces_previous_session)
        // A malformed optional extension must not break legacy direct video.
        let raw = try? c.decode(HTTPSFallback.self, forKey: .https_fallback)
        let origin = decoder.userInfo[Self.originKey] as? URL
        let mock = decoder.userInfo[Self.mockKey] as? Bool ?? false
        https_fallback = raw?.validated(discoveredAt: origin, allowLocalMock: mock)
        let preferred = try? c.decode(HTTPSFallback.self, forKey: .https_preferred)
        https_preferred = preferred?.validatedPreferred(discoveredAt: origin, allowLocalMock: mock)
        let rawContinuity = try? c.decode(ViewerContinuity.self, forKey: .continuity)
        continuity = keepalive_seconds == 20 && lease_seconds == 75 && client_id_header == "X-Vision-Client-ID"
            ? rawContinuity?.validated(for: .direct) : nil
    }
    private static let originKey = CodingUserInfoKey(rawValue: "trustedDiscoveryOrigin")!
    private static let mockKey = CodingUserInfoKey(rawValue: "localSimulatorMock")!
    public static func decode(_ data: Data, trustedOrigin: URL? = nil, allowLocalMock: Bool = false) throws -> Self {
        guard data.count <= 65_536 else { throw DirectVideoError.responseTooLarge }
        let decoder = JSONDecoder()
        decoder.userInfo[originKey] = trustedOrigin
        decoder.userInfo[mockKey] = allowLocalMock
        let value = try decoder.decode(Self.self, from: data)
        guard value.schema == "te0950.vision-media.v1", value.transport == "webrtc-direct",
              value.offer_path == "/api/v1/vision/webrtc/sessions", value.video_codec == "H264",
              !value.paid_relay, (1...2).contains(value.max_viewers),
              (1...20).contains(value.keepalive_seconds),
              value.lease_seconds > value.keepalive_seconds, value.lease_seconds <= 75,
              value.max_session_seconds > value.lease_seconds, value.max_session_seconds <= 1800,
              value.client_id_header == nil || value.client_id_header == "X-Vision-Client-ID",
              value.resume_replaces_previous_session != true || value.client_id_header == "X-Vision-Client-ID",
              !value.ice_servers.isEmpty, value.ice_servers.count <= 4,
              value.ice_servers.allSatisfy({ !$0.urls.isEmpty && $0.urls.count <= 4 && $0.urls.allSatisfy({
                  $0.utf8.count <= 256 && ($0.hasPrefix("stun:") || $0.hasPrefix("stuns:")) &&
                  !$0.contains("@") && !$0.contains(where: { $0.isWhitespace })
              }) }) else { throw DirectVideoError.invalidDescriptor }
        return value
    }
}

public struct WebRTCAnswer: Decodable, Sendable {
    public let schema: String
    public let session_id: UUID
    public let type: String
    public let sdp: String
    public let lease_seconds: Int
    public let max_session_seconds: Int
    public let continuity: ContinuityConfirmation?
    public private(set) var renewable = false
    private enum CodingKeys: String, CodingKey { case schema, session_id, type, sdp, lease_seconds, max_session_seconds, continuity }
    public static func decode(_ data: Data, requestedContinuity: Bool = false) throws -> Self {
        guard data.count <= 65_536 else { throw DirectVideoError.responseTooLarge }
        var value = try JSONDecoder().decode(Self.self, from: data)
        guard value.schema == "te0950.webrtc-answer.v1", value.type == "answer",
              (21...75).contains(value.lease_seconds),
              value.max_session_seconds > value.lease_seconds, value.max_session_seconds <= 1800 else {
            throw DirectVideoError.invalidResponse
        }
        try SDPPolicy.validate(value.sdp, offer: false)
        value.renewable = requestedContinuity && value.lease_seconds == 75 && value.continuity?.accepted == true
        return value
    }
}

public struct KeepaliveReply: Decodable, Sendable {
    public let connection_state: String
    public let ice_state: String
}

public enum SDPPolicy {
    public static let maxBytes = 48 * 1024
    public static let maxCandidates = 32
    public static func validate(_ sdp: String, offer: Bool) throws {
        guard sdp.utf8.count <= maxBytes else { throw DirectVideoError.oversizedSDP }
        let lines = sdp.components(separatedBy: .newlines).filter { !$0.isEmpty }
        let media = lines.filter { $0.hasPrefix("m=") }
        let candidates = lines.filter { $0.hasPrefix("a=candidate:") }
        guard candidates.count <= maxCandidates else { throw DirectVideoError.tooManyCandidates }
        guard sdp.hasPrefix("v=0"), media.count == 1, media[0].hasPrefix("m=video "),
              !candidates.isEmpty, lines.contains(where: { $0.hasPrefix("a=fingerprint:") }),
              lines.contains(where: { $0.hasPrefix("a=rtpmap:") && $0.uppercased().contains(" H264/90000") }),
              lines.contains(offer ? "a=recvonly" : "a=sendonly"),
              !lines.contains("a=sendrecv"), !lines.contains("a=inactive") else {
            throw DirectVideoError.invalidSDP
        }
    }
    public static func offerBody(_ sdp: String) throws -> Data {
        try validate(sdp, offer: true)
        struct Offer: Encodable { let type = "offer"; let sdp: String }
        let body = try JSONEncoder().encode(Offer(sdp: sdp))
        guard body.count <= 65_536 else { throw DirectVideoError.oversizedSDP }
        return body
    }
}

/// Sliding-window admission remains in effect across network changes and manual reconnects.
public struct NegotiationGate: Sendable {
    private var attempts: [TimeInterval] = []
    public init() {}
    public mutating func delay(now: TimeInterval) -> TimeInterval {
        attempts.removeAll { now - $0 >= 60 }
        guard attempts.count >= 6 else { return 0 }
        return max(0, 60 - (now - attempts[0])) + 0.1
    }
    public mutating func record(now: TimeInterval) {
        attempts.removeAll { now - $0 >= 60 }
        if attempts.count < 6 { attempts.append(now) }
    }
    public var retainedAttemptCount: Int { attempts.count }
}

public struct SessionLease: Sendable {
    public let id: UUID
    public let createdAt: TimeInterval
    public let leaseSeconds: TimeInterval
    public let maximumSeconds: TimeInterval
    public private(set) var acknowledgedAt: TimeInterval
    public init(id: UUID, now: TimeInterval, leaseSeconds: Int, maximumSeconds: Int) {
        self.id = id; createdAt = now; acknowledgedAt = now
        self.leaseSeconds = Double(leaseSeconds); self.maximumSeconds = Double(maximumSeconds)
    }
    public mutating func acknowledge(requestStartedAt: TimeInterval) { acknowledgedAt = requestStartedAt }
    public func expired(now: TimeInterval) -> Bool { now - acknowledgedAt >= leaseSeconds }
    public func rotationDue(now: TimeInterval) -> Bool { now - createdAt >= max(1, maximumSeconds - 30) }
}
