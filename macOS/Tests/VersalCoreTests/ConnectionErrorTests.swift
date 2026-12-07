import XCTest
@testable import VersalCore

final class ConnectionErrorTests: XCTestCase {
    func testDNSAuthenticationTLSAndDecodingAreDistinct() throws {
        XCTAssertTrue(safeError(URLError(.cannotFindHost)).contains("Tailscale DNS"))
        XCTAssertTrue(safeError(URLError(.serverCertificateUntrusted)).contains("certificate"))
        XCTAssertTrue(safeError(HTTPFailure(status:401,body:nil)).contains("Access key rejected"))
        let error = DecodingError.valueNotFound(String.self,.init(codingPath:[],debugDescription:"PRIVATE secret response"))
        XCTAssertTrue(safeError(error).contains("JSON")); XCTAssertFalse(safeError(error).contains("PRIVATE"))
        let diagnostic = ConnectionFailure(URLError(.cannotFindHost,userInfo:[NSURLErrorFailingURLStringErrorKey:"https://private.invalid/?key=secret"]))
        let json = String(decoding:try JSONEncoder().encode(diagnostic),as:UTF8.self)
        XCTAssertFalse(json.contains("private.invalid")); XCTAssertFalse(json.contains("secret")); XCTAssertEqual(diagnostic.code,-1003)
    }
    func testNullableTelemetryFractionalTimestampAndBothTransports() throws {
        let f = Bundle.module.url(forResource:"fixtures",withExtension:"json",subdirectory:"Fixtures")!
        let fixture = try JSONSerialization.jsonObject(with:Data(contentsOf:f)) as! [String:Any]
        let offline = fixture["offline_state"] as! [String:Any]
        var d = offline["device"] as! [String:Any]
        d["online"] = true; d["last_seen"] = "2026-10-28T10:00:00.123456Z"
        d["telemetry"] = ["yolo_hz":NSNull(),"temperature_c":NSNull(),"reason":NSNull()]
        for transport in ["DA16600_WIFI_UART2","USB_UART_TEST"] {
            d["transport"] = transport
            let decoded = try JSONDecoder().decode(Device.self,from:JSONSerialization.data(withJSONObject:d))
            let now = ISO8601DateFormatter().date(from:"2026-10-28T10:00:05Z")!
            XCTAssertTrue(decoded.isOnline(at:now,connected:true)); XCTAssertFalse(decoded.freshYOLO(at:now,connected:true)); XCTAssertNil(decoded.telemetry.yolo_hz)
        }
    }
}
