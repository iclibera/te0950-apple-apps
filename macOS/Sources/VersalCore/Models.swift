import Foundation

public struct Conversation: Codable, Identifiable, Equatable { public let id: String; public let title: String; public let created_at: String; public let updated_at: String }
public struct Message: Codable, Identifiable, Equatable {
    public let id: String; public let conversation_id: String; public let sequence: Int; public let revision: Int
    public let role: String; public let content: String; public let status: String; public let job_id: String?; public let error: String?
    public var active: Bool { ["queued", "streaming"].contains(status) }
}
public struct WorkspaceView: Codable, Equatable {
    public let selected_conversation_id: String?; public let revision: Int
    public init(selected_conversation_id: String? = nil, revision: Int = 0) { self.selected_conversation_id = selected_conversation_id; self.revision = revision }
}
public struct Telemetry: Codable {
    public let yolo_hz: Double?; public let yolo_window_seconds: Double?; public let yolo_window_complete: Bool?; public let yolo_sample_age_ms: Double?
    public let camera_fps: Double?; public let temperature_c: Double?; public let gt_faults: Double?; public let chat_allowed: Bool?; public let reason: String?
}
public struct Device: Codable {
    public let id: String; public let online: Bool; public let last_seen: String?; public let model: String?; public let runtime: String?; public let transport: String?; public let telemetry: Telemetry
    public func age(at now: Date) -> Double? {
        guard let last_seen else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = f.date(from: last_seen) ?? ISO8601DateFormatter().date(from: last_seen) else { return nil }
        return now.timeIntervalSince(date)
    }
    public func isOnline(at now: Date, connected: Bool) -> Bool { guard let age = age(at: now) else { return false }; return connected && online && age >= -5 && age <= 15 }
    public func freshYOLO(at now: Date, connected: Bool) -> Bool {
        guard isOnline(at: now, connected: connected), let age = age(at: now), let sample = telemetry.yolo_sample_age_ms else { return false }
        return telemetry.yolo_window_complete == true && telemetry.yolo_window_seconds == 10 && sample >= 0 && sample + max(0,age)*1000 <= 15000
    }
}
public struct Snapshot: Decodable { public let api_version: Int; public let event_cursor: Int; public let conversations: [Conversation]; public let view: WorkspaceView; public let device: Device }
public struct MessagePage: Decodable { public let messages: [Message]; public let has_more: Bool; public let before: String? }
public struct Created: Decodable { public let conversation: Conversation }
public struct Sent: Decodable { public let user_message: Message; public let assistant_message: Message }
public struct ViewResponse: Decodable { public let view: WorkspaceView }
public struct CancelResponse: Decodable { public let job_id: String; public let cancel_requested: Bool }
public struct APIError: Error, Decodable { public let error: Detail; public let view: WorkspaceView?; public struct Detail: Decodable { public let code: String; public let message: String } }
public struct HTTPFailure: Error { public let status: Int; public let body: APIError? }
public enum ClientError: Error { case invalidURL, invalidKey, invalidResponse, incompatibleAPI, disconnected, oversizedEvent }
public struct Change: Decodable {
    public let seq: Int; public let type: String; public let payload: Payload
    public enum Payload: Decodable {
        case message(Message), conversation(Conversation), view(WorkspaceView), device(Device), cancel(String), unknown
        public init(from decoder: Decoder) throws { self = .unknown }
    }
    enum Keys: String, CodingKey { case seq, type, payload }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self); seq = try c.decode(Int.self, forKey: .seq); type = try c.decode(String.self, forKey: .type)
        switch type {
        case "message.created", "message.updated": payload = .message(try c.decode(Message.self, forKey: .payload))
        case "conversation.created": payload = .conversation(try c.decode(Conversation.self, forKey: .payload))
        case "view.updated": payload = .view(try c.decode(WorkspaceView.self, forKey: .payload))
        case "device.updated": payload = .device(try c.decode(Device.self, forKey: .payload))
        case "job.cancel_requested": payload = .cancel(try c.decode([String:String].self, forKey: .payload)["job_id"] ?? "")
        default: payload = .unknown
        }
    }
}
public struct Replica {
    public private(set) var cursor = 0
    public private(set) var messages: [String: Message] = [:]
    public private(set) var view = WorkspaceView()
    public init() {}
    public mutating func reset(cursor: Int, view: WorkspaceView) { self.cursor = cursor; self.view = view; messages = [:] }
    public mutating func merge(_ m: Message) { if let old = messages[m.id], old.revision >= m.revision { return }; messages[m.id] = m }
    @discardableResult public mutating func accept(_ v: WorkspaceView) -> Bool { guard v.revision >= view.revision else { return false }; view = v; return true }
    public mutating func apply(_ e: Change) -> Bool {
        guard e.seq > cursor else { return false }
        if case .message(let m) = e.payload { merge(m) }; if case .view(let v) = e.payload { _ = accept(v) }
        cursor = e.seq; return true
    }
    public func rows(_ id: String?) -> [Message] { messages.values.filter { $0.conversation_id == id }.sorted { $0.sequence == $1.sequence ? $0.id < $1.id : $0.sequence < $1.sequence } }
}
