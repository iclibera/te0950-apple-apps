import Foundation
import TE0950Core

/// Private, bounded acceptance evidence. Contains no credentials, SDP, candidates, or network addresses.
@MainActor final class PrivateDiagnostics {
    struct Sample: Codable {
        let time: Date
        let network: String
        let transport: String
        let health: String
        let mockSource: Bool
        let boardOnline: Bool?
        let stateAgeSeconds: Double?
        let sourceAgeMilliseconds: Double?
        let cameraFPS: Double?
        let detectionHz: Double?
        let sourceExportFPS: Double?
        let temperatureC: Double?
        let receivedFPS: Double
        let receiver: ReceiverSnapshot
    }
    struct Event: Codable { let time: Date; let name: String }
    struct Report: Encodable {
        let schema = "te0950.ios-direct-diagnostics.v1"
        let build: String = {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
            return "\(version) (\(number))"
        }()
        #if targetEnvironment(simulator)
        let platform = "Simulator"
        #else
        let platform = "Physical iPhone"
        #endif
        let started = Date()
        var samples: [Sample] = []
        var events: [Event] = []
    }
    private var report = Report()
    private var lastWritten: TimeInterval = 0
    private let file = URL.documentsDirectory.appendingPathComponent("DirectVideoDiagnostics.json")
    func event(_ name: String) {
        report.events.append(Event(time: Date(), name: name))
        if report.events.count > 100 { report.events.removeFirst(report.events.count - 100) }
        write()
    }
    func sample(network: String, health: SourceHealth, state: VisionState?, stateAt: TimeInterval?,
                receiver: ReceiverSnapshot, fps: Double, mockSource: Bool = false, transport: String = "Direct H264") {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastWritten >= 1 else { return }
        lastWritten = now
        report.samples.append(Sample(time: Date(), network: network, transport: transport, health: health.rawValue, mockSource: mockSource,
            boardOnline: state?.online, stateAgeSeconds: stateAt.map { max(0, now - $0) },
            sourceAgeMilliseconds: state?.frame_age_ms, cameraFPS: state?.camera_fps,
            detectionHz: state?.yolo_hz, sourceExportFPS: state?.stream_fps,
            temperatureC: state?.temperature_c, receivedFPS: fps, receiver: receiver))
        if report.samples.count > 600 { report.samples.removeFirst(report.samples.count - 600) }
        write()
    }
    private func write() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report), data.count < 1_048_576 else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var url = file; try? url.setResourceValues(values)
    }
}
