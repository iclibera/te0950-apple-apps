import Foundation

public struct VisionState: Codable, Sendable, Equatable {
    public var schema: String
    public var online: Bool
    public var boot_id: String?
    public var model: String?
    public var width: Int?
    public var height: Int?
    public var camera_fps: Double?
    public var yolo_hz: Double?
    public var stream_fps: Double?
    public var temperature_c: Double?
    public var frame_age_ms: Double?
    public var reason: String?

    public static func decode(_ data: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.schema == "te0950.vision-state.v1",
              [value.camera_fps, value.yolo_hz, value.stream_fps, value.frame_age_ms]
                .allSatisfy({ $0 == nil || ($0!.isFinite && $0! >= 0) }),
              value.width == nil || (1...8192).contains(value.width!),
              value.height == nil || (1...8192).contains(value.height!) else { throw VisionError.invalidState }
        return value
    }
}

public enum SourceHealth: String, Sendable { case disconnected, waiting, live, stale, offline }

/// Conservative by design: online JSON alone is insufficient to call the image live.
public struct Freshness: Sendable {
    public var state: VisionState?
    public var stateAt: TimeInterval?
    public var frameAt: TimeInterval?
    public var streamConnected = false
    public static let staleAfter: TimeInterval = 3
    public init() {}

    public func health(now: TimeInterval, connected: Bool) -> SourceHealth {
        guard connected else { return .disconnected }
        guard let state, let stateAt else { return .waiting }
        guard now - stateAt < Self.staleAfter else { return .stale }
        guard state.online else { return .offline }
        guard streamConnected, let frameAt else { return .waiting }
        guard now - frameAt < Self.staleAfter,
              let serverAge = state.frame_age_ms,
              serverAge / 1000 + max(0, now - stateAt) < Self.staleAfter else { return .stale }
        return .live
    }

    public mutating func receive(_ newState: VisionState, at time: TimeInterval) -> Bool {
        let bootChanged = state != nil && state?.boot_id != newState.boot_id
        if bootChanged || !newState.online { frameAt = nil }
        state = newState
        stateAt = time
        return bootChanged
    }
}

public struct ReconnectBackoff: Sendable {
    private var attempt = 0
    public init() {}
    public mutating func nextDelay() -> TimeInterval {
        defer { attempt = min(attempt + 1, 5) }
        return min(16, pow(2, Double(attempt)))
    }
    public mutating func reset() { attempt = 0 }
}
