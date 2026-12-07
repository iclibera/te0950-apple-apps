import XCTest
import Foundation

@MainActor final class ShortLeaseUITests: XCTestCase {
    func stats() async throws -> [String:Int] {
        let (data,_)=try await URLSession.shared.data(from:URL(string:"http://localhost:18767/__mock/stats")!)
        let object=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        return object.compactMapValues { $0 as? Int }
    }
    func testKeepalivesAndRenewalBeforeAbsoluteLimit() async throws {
        let app=XCUIApplication(); app.launchArguments=["--connect"]; app.launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        var current=try await stats()
        XCTAssertEqual(current["sessions"],1)
        for _ in 0..<80 {
            current=try await stats()
            if (current["offers"] ?? 0) >= 2 { break }
            try await Task.sleep(for:.seconds(1))
        }
        XCTAssertGreaterThanOrEqual(current["offers"] ?? 0,2)
        XCTAssertGreaterThanOrEqual(current["deletes"] ?? 0,1)
        XCTAssertGreaterThanOrEqual(current["keepalives"] ?? 0,2)
        XCTAssertEqual(current["peak_sessions"],1,"Renewal must delete before allocating its replacement")
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        let image=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        image.name="MOCK-H264-renewed-short-lease"; image.lifetime = .keepAlways; add(image)
        app.buttons["connectDisconnect"].tap()
        for _ in 0..<30 {
            current=try await stats()
            if current["sessions"] == 0 { break }
            try await Task.sleep(for:.milliseconds(200))
        }
        XCTAssertEqual(current["sessions"],0)
        XCTAssertGreaterThanOrEqual(current["deletes"] ?? 0,2)
    }
}
