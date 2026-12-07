import Foundation

/// Additive lease-v1 contract. Invalid optional metadata leaves the legacy age limit in force.
public struct ViewerContinuity: Decodable, Sendable, Equatable {
    public let request_header: String
    public let request_value: String
    public let keepalive_seconds: Int
    public let lease_seconds: Int
    public let keepalive_path: String?
    public let keepalive_path_template: String?
    public let lease_id_header: String?
    enum Kind { case stream, direct }
    func validated(for kind: Kind) -> Self? {
        guard request_header == "X-Vision-Continuity", request_value == "lease-v1",
              keepalive_seconds == 20, lease_seconds == 75 else { return nil }
        switch kind {
        case .stream:
            guard keepalive_path == "/api/v1/vision/stream/keepalive", keepalive_path_template == nil,
                  lease_id_header == "X-Vision-Lease-ID" else { return nil }
        case .direct:
            guard keepalive_path_template == "/api/v1/vision/webrtc/sessions/{session_id}/keepalive",
                  keepalive_path == nil, lease_id_header == nil else { return nil }
        }
        return self
    }
}

public struct ContinuityConfirmation: Decodable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let lease_seconds: Int
    var accepted: Bool { enabled && mode == "renewable-lease" && lease_seconds == 75 }
}
