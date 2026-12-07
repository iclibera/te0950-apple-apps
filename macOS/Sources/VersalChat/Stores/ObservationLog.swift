import Foundation
import VersalCore

/// Local acceptance evidence intentionally omits endpoints, keys, IDs, prompts and replies.
struct ObservationLog: Codable {
    struct Sample: Codable { let observedUTC: String; let yoloHz: Double; let temperatureC: Double?; let transport: String? }
    var scope = "MAC_CLIENT_OBSERVATIONS_ONLY_PHYSICAL_NETWORK_UNCONFIRMED"
    var connections = 0
    var streamedUpdates = 0
    var completedReplies = 0
    var acknowledgedCancellations = 0
    var samplesDuringActiveChat: [Sample] = []
    static var location: URL { LocalState.location.deletingLastPathComponent().appendingPathComponent("observations.json") }
    mutating func record(_ change: Change, active: Bool, connected: Bool) {
        if case .message(let m) = change.payload, m.role == "assistant" {
            if m.status == "streaming" { streamedUpdates += 1 }
            if m.status == "completed" { completedReplies += 1 }
            if m.status == "cancelled" { acknowledgedCancellations += 1 }
        }
        if case .device(let d) = change.payload, active, d.freshYOLO(at:Date(),connected:connected), let hz = d.telemetry.yolo_hz {
            samplesDuringActiveChat.append(Sample(observedUTC:ISO8601DateFormatter().string(from:Date()),yoloHz:hz,temperatureC:d.telemetry.temperature_c,transport:d.transport))
            if samplesDuringActiveChat.count > 10000 { samplesDuringActiveChat.removeFirst() }
        }
        save()
    }
    func save() { if let data = try? JSONEncoder().encode(self) { try? data.write(to:Self.location,options:.atomic); try? FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:Self.location.path) } }
}
