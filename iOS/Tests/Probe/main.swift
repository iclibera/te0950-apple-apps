import Foundation
import ImageIO
import TE0950Core

struct ProbeFailure: Error { let message: String }

@main struct TransportProbe {
    struct Input: Decodable { let url: String; let key: String; let untrustedTLSURL: String? }

    static func main() async {
        do {
            let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readDataToEndOfFile())
            try await run(input)
            print("PASS: HTTP transport scenarios, cancellation, redirect rejection and TLS rejection (mock only)")
        } catch {
            // Never echo input, arbitrary server bodies or Foundation error metadata.
            if let failure = error as? ProbeFailure { print("FAIL: " + failure.message) }
            else if let failure = error as? VisionError { print("FAIL: " + failure.localizedDescription) }
            else if let failure = error as? URLError { print("FAIL: URLSession error code \(failure.code.rawValue)") }
            else {
                let failure = error as NSError
                print("FAIL: error domain \(failure.domain), code \(failure.code)")
            }
            exit(1)
        }
    }

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw ProbeFailure(message: message) }
    }

    static func run(_ input: Input) async throws {
        let endpoint = try ServerEndpoint(input.url, allowLocalMock: true)
        let transport = VisionTransport()
        func mode(_ mode: String) async throws {
            print("Checking mock scenario: " + mode)
            var request = try endpoint.request(path: "_mock/scenario", key: input.key)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: ["mode": mode])
            let (_, response) = try await URLSession.shared.data(for: request)
            try require((response as? HTTPURLResponse)?.statusCode == 200, "Scenario control")
        }
        func frame() async throws -> JPEGFrame {
            try await withThrowingTaskGroup(of: JPEGFrame.self) { group in
                group.addTask {
                    for try await event in try transport.stream(endpoint: endpoint, key: input.key) {
                        if case .frame(let frame) = event { return frame }
                    }
                    throw ProbeFailure(message: "Missing frame")
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(5))
                    throw ProbeFailure(message: "Frame timeout")
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
        func expectState(_ expected: VisionError) async throws {
            do {
                _ = try await transport.state(endpoint: endpoint, key: input.key)
                throw ProbeFailure(message: "State error expected")
            } catch let error as VisionError { try require(error == expected, "Wrong state error") }
        }
        func expectStream(_ expected: VisionError) async throws {
            do { _ = try await frame(); throw ProbeFailure(message: "Stream error expected") }
            catch let error as VisionError { try require(error == expected, "Wrong stream error") }
        }

        try await mode("live")
        let online = try await transport.state(endpoint: endpoint, key: input.key)
        print("Live state received")
        try require(online.online && online.stream_fps == 15, "Live state")
        _ = try await frame()
        print("Live frame received")
        try await mode("fragmented")
        let fragmented = try await frame()
        try require(CGImageSourceCreateWithData(fragmented.jpeg as CFData, nil) != nil, "Fragmented JPEG decode")
        try await mode("chunked")
        _ = try await frame()
        try await mode("offline")
        let offline = try await transport.state(endpoint: endpoint, key: input.key)
        try require(!offline.online && offline.yolo_hz == nil, "Offline state")
        try await mode("stale")
        let stale = try await transport.state(endpoint: endpoint, key: input.key)
        var freshness = Freshness()
        _ = freshness.receive(stale, at: 10)
        freshness.frameAt = 10
        freshness.streamConnected = true
        try require(freshness.health(now: 10, connected: true) == .stale, "Stale video")
        for code in [401, 403] {
            try await mode("auth\(code)")
            try await expectState(.http(code))
            try await expectStream(.http(code))
        }
        try await mode("oversized")
        try await expectStream(.oversizedFrame)
        try await mode("invalid-length")
        try await expectStream(.protocolViolation("invalid Content-Length"))
        try await mode("disconnect")
        try await expectStream(.disconnected)
        try await mode("oversized-state")
        try await expectState(.oversizedState)
        try await mode("redirect")
        try await expectState(.redirect)
        try await expectStream(.redirect)
        let statsRequest = try endpoint.request(path: "_mock/stats", key: input.key)
        let (statsData, _) = try await URLSession.shared.data(for: statsRequest)
        let stats = try JSONSerialization.jsonObject(with: statsData) as! [String: Int]
        try require(stats["redirect_hits"] == 0, "Redirect destination must receive zero requests")
        try await mode("resolution")
        var dimensions = Set<String>()
        for try await event in try transport.stream(endpoint: endpoint, key: input.key) {
            if case .frame(let frame) = event,
               let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                dimensions.insert("\(properties[kCGImagePropertyPixelWidth]!)x\(properties[kCGImagePropertyPixelHeight]!)")
            }
            if dimensions.count == 3 { break }
        }
        try require(dimensions == ["1280x720", "640x480", "720x1280"], "Resolution changes")
        try await mode("live")
        let consumer = Task {
            for try await _ in try transport.stream(endpoint: endpoint, key: input.key) { try Task.checkCancellation() }
        }
        try await Task.sleep(for: .milliseconds(150))
        consumer.cancel()
        _ = await consumer.result
        try await Task.sleep(for: .milliseconds(300))
        let (afterData, _) = try await URLSession.shared.data(for: statsRequest)
        let after = try JSONSerialization.jsonObject(with: afterData) as! [String: Int]
        try require(after["active_streams"] == 0, "Cancellation closes network streams")
        if let tlsURL = input.untrustedTLSURL {
            print("Checking untrusted TLS on state and video")
            let tlsEndpoint = try ServerEndpoint(tlsURL)
            do {
                _ = try await transport.state(endpoint: tlsEndpoint, key: input.key)
                throw ProbeFailure(message: "Untrusted state TLS accepted")
            } catch {
                try require(isTrustFailure(error), "State TLS must fail certificate validation")
            }
            do {
                for try await _ in try transport.stream(endpoint: tlsEndpoint, key: input.key) {
                    throw ProbeFailure(message: "Untrusted video TLS accepted")
                }
                throw ProbeFailure(message: "Untrusted stream ended without trust error")
            } catch {
                try require(isTrustFailure(error), "Video TLS must fail certificate validation")
            }
        }
    }

    static func isTrustFailure(_ error: Error) -> Bool {
        if let error = error as? URLError { return (-1206 ... -1200).contains(error.code.rawValue) }
        let error = error as NSError
        return error.domain == NSOSStatusErrorDomain && [-9807, -9812, -9813].contains(error.code)
    }
}
