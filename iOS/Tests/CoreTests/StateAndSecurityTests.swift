import XCTest
@testable import TE0950Core

final class StateAndSecurityTests: XCTestCase {
    private func state(online: Bool = true, age: Double? = 10, boot: String? = "boot-a") throws -> VisionState {
        var json: [String: Any] = ["schema": "te0950.vision-state.v1", "online": online]
        json["boot_id"] = boot
        json["frame_age_ms"] = age
        return try VisionState.decode(JSONSerialization.data(withJSONObject: json))
    }

    func testNullMetricsAndOfflineContract() throws {
        let data = Data(#"{"schema":"te0950.vision-state.v1","online":false,"boot_id":null,"model":null,"width":null,"height":null,"camera_fps":null,"yolo_hz":null,"stream_fps":null,"temperature_c":null,"frame_age_ms":null,"reason":"Waiting for board video"}"#.utf8)
        let value = try VisionState.decode(data)
        XCTAssertNil(value.temperature_c)
        XCTAssertFalse(value.online)
        XCTAssertEqual(value.reason, "Waiting for board video")
    }

    func testSchemaAndInvalidMetrics() {
        for json in [#"{"schema":"unknown","online":true}"#,
                     #"{"schema":"te0950.vision-state.v1","online":true,"yolo_hz":-1}"#] {
            XCTAssertThrowsError(try VisionState.decode(Data(json.utf8)))
        }
    }

    func testFreshnessRequiresStateVideoAndMeasuredServerAge() throws {
        var freshness = Freshness()
        XCTAssertEqual(freshness.health(now: 10, connected: true), .waiting)
        _ = freshness.receive(try state(), at: 10)
        XCTAssertEqual(freshness.health(now: 10, connected: true), .waiting)
        freshness.streamConnected = true
        freshness.frameAt = 10
        XCTAssertEqual(freshness.health(now: 10.1, connected: true), .live)
        XCTAssertEqual(freshness.health(now: 13.1, connected: true), .stale)
        XCTAssertEqual(freshness.health(now: 10.1, connected: false), .disconnected)
        _ = freshness.receive(try state(age: nil), at: 10)
        XCTAssertEqual(freshness.health(now: 10.1, connected: true), .stale)
    }

    func testServerAgeAdvancesBetweenPolls() throws {
        var freshness = Freshness()
        _ = freshness.receive(try state(age: 2900), at: 10)
        freshness.streamConnected = true
        freshness.frameAt = 10
        XCTAssertEqual(freshness.health(now: 10.2, connected: true), .stale)
    }

    func testStaleStateAndFrameAreIndependent() throws {
        var freshness = Freshness()
        _ = freshness.receive(try state(), at: 10)
        freshness.streamConnected = true
        freshness.frameAt = 14
        XCTAssertEqual(freshness.health(now: 14, connected: true), .stale)
        _ = freshness.receive(try state(), at: 14)
        freshness.frameAt = 10
        XCTAssertEqual(freshness.health(now: 14, connected: true), .stale)
    }

    func testOfflineAndBoardRebootInvalidateFrame() throws {
        var freshness = Freshness()
        _ = freshness.receive(try state(), at: 10)
        freshness.streamConnected = true
        freshness.frameAt = 10
        XCTAssertTrue(freshness.receive(try state(boot: "boot-b"), at: 11))
        XCTAssertNil(freshness.frameAt)
        XCTAssertEqual(freshness.health(now: 11, connected: true), .waiting)
        _ = freshness.receive(try state(online: false), at: 12)
        XCTAssertEqual(freshness.health(now: 12, connected: true), .offline)
    }

    func testBackoffIsBoundedAndResettable() {
        var backoff = ReconnectBackoff()
        XCTAssertEqual((0..<10).map { _ in backoff.nextDelay() }, [1, 2, 4, 8, 16, 16, 16, 16, 16, 16])
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(), 1)
    }

    func testEndpointRejectsCredentialAndAmbiguousURLs() {
        for url in ["http://home.example", "http://localhost:8765", "https://user:password@home.example", "https://home.example?token=bad", "https://home.example/#bad", "https://home.example/api", "file:///tmp/test", "https://home%0d%0a.example"] {
            XCTAssertThrowsError(try ServerEndpoint(url), url)
        }
        XCTAssertNoThrow(try ServerEndpoint("https://home.example/"))
        XCTAssertNoThrow(try ServerEndpoint("https://[fd7a:115c:a1e0::1]"))
        XCTAssertNoThrow(try ServerEndpoint("http://localhost:8765", allowLocalMock: true))
        XCTAssertThrowsError(try ServerEndpoint("http://127.0.0.1:8765", allowLocalMock: true))
        XCTAssertThrowsError(try ServerEndpoint("http://other.local:8765", allowLocalMock: true))
    }

    func testAuthenticationOnlyInHeader() throws {
        let endpoint = try ServerEndpoint("https://home.example")
        let ephemeral = UUID().uuidString
        let request = try endpoint.request(path: "api/v1/vision/state", key: ephemeral)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + ephemeral)
        XCTAssertFalse(request.url!.absoluteString.contains(ephemeral))
        XCTAssertThrowsError(try endpoint.request(path: "api/v1/vision/state", key: ""))
        XCTAssertThrowsError(try endpoint.request(path: "api/v1/vision/state", key: "invalid\r\nheader"))
    }

    func test401And403AreTerminalAndUseful() {
        for status in [401, 403] {
            XCTAssertTrue(VisionError.http(status).isAuthenticationFailure)
            XCTAssertTrue(VisionError.http(status).localizedDescription.contains(String(status)))
        }
        XCTAssertFalse(VisionError.http(503).isAuthenticationFailure)
    }
}
