import XCTest
import Foundation

/// Real native H264 through the loopback pinned gateway. Every image is MOCK.
@MainActor final class ViewerMockUITests: XCTestCase {
    let app = XCUIApplication()
    func control(_ mode: String, reset: Bool = false) async throws {
        var request = URLRequest(url: URL(string:"http://localhost:18767/__mock/mode")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject:["mode":mode,"reset":reset])
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
    }
    func sessions() async throws -> Int {
        let (data, _) = try await URLSession.shared.data(from: URL(string:"http://localhost:18767/__mock/stats")!)
        return (try JSONSerialization.jsonObject(with:data) as? [String:Any])?["sessions"] as? Int ?? -1
    }
    func launch() { app.launchArguments=["--connect"]; app.launch() }
    func evidence(_ name: String) {
        let item = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        item.name="MOCK-H264-"+name; item.lifetime = .keepAlways; add(item)
    }
    func testLiveVideoAndExplicitDisconnectDeleteSession() async throws {
        app.terminate(); try await control("live",reset:true); launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        XCTAssertTrue(app.staticTexts["MOCK"].exists)
        let liveSessions=try await sessions(); XCTAssertEqual(liveSessions,1)
        evidence("live")
        app.buttons["connectDisconnect"].tap()
        XCTAssertTrue(app.staticTexts["DISCONNECTED"].waitForExistence(timeout:3))
        var remaining = -1
        for _ in 0..<40 {
            remaining=try await sessions()
            if remaining == 0 { break }
            try await Task.sleep(for:.milliseconds(200))
        }
        XCTAssertEqual(remaining,0,"Explicit disconnect must DELETE its known allocation")
    }
    func testResolutionChangesAndStaleSourceLoseLiveLabel() async throws {
        app.terminate(); try await control("resolution",reset:true); launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        let changed=app.staticTexts.matching(NSPredicate(format:"label == '640 × 480' OR label == '720 × 1,280' OR label == '720 × 1280'")).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout:10))
        evidence("resolution")
        try await control("stale")
        XCTAssertTrue(app.staticTexts["STALE · NOT LIVE"].waitForExistence(timeout:8))
        XCTAssertFalse(app.staticTexts["LIVE MOCK VIDEO"].exists)
        evidence("stale")
        app.buttons["connectDisconnect"].tap()
    }
    func waitForNoSessions() async throws {
        var remaining = -1
        for _ in 0..<40 {
            remaining = try await sessions()
            if remaining == 0 { break }
            try await Task.sleep(for:.milliseconds(200))
        }
        XCTAssertEqual(remaining,0)
    }
    func testBackgroundDeletesSessionAndForegroundMakesFreshVideo() async throws {
        app.terminate(); try await control("live",reset:true); launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        XCUIDevice.shared.press(.home)
        try await waitForNoSessions()
        app.activate()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        let count = try await sessions(); XCTAssertEqual(count,1)
        evidence("foreground-reconnected")
        app.buttons["connectDisconnect"].tap()
        try await waitForNoSessions()
    }
    func testColdReopenResumesAndExplicitDisconnectRemainsStopped() async throws {
        app.terminate(); try await control("live",reset:true); launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        XCUIDevice.shared.press(.home)
        try await waitForNoSessions()
        app.terminate()
        app.launchArguments=[]
        app.launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:25),"Normal reopen must resume without the diagnostic --connect argument")
        evidence("cold-reopened")
        app.buttons["connectDisconnect"].tap()
        try await waitForNoSessions()
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["DISCONNECTED"].waitForExistence(timeout:5))
        let (data,_)=try await URLSession.shared.data(from:URL(string:"http://localhost:18767/__mock/stats")!)
        let counters=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        XCTAssertEqual(counters["offers"] as? Int,2)
        XCTAssertEqual(counters["peak_sessions"] as? Int,1)
        XCTAssertEqual(counters["sessions"] as? Int,0)
    }
    func testSustainedOfflineSourceAutomaticallyRecoversWithFreshSession() async throws {
        app.terminate(); try await control("live",reset:true); launch()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        try await control("offline")
        XCTAssertTrue(app.staticTexts["VIDEO SOURCE OFFLINE"].waitForExistence(timeout:8))
        XCTAssertFalse(app.staticTexts["LIVE MOCK VIDEO"].exists)
        try await waitForNoSessions()
        evidence("source-offline")

        // Reproduce the reported 30–60 second outage without restarting the app.
        // A source outage must not keep allocating peers against an offline board.
        try await Task.sleep(for:.seconds(45))
        XCTAssertTrue(app.staticTexts["VIDEO SOURCE OFFLINE"].exists)
        XCTAssertFalse(app.staticTexts["LIVE MOCK VIDEO"].exists)
        let (offlineData,_)=try await URLSession.shared.data(from:URL(string:"http://localhost:18767/__mock/stats")!)
        let offlineStats=try JSONSerialization.jsonObject(with:offlineData) as! [String:Any]
        XCTAssertEqual(offlineStats["offers"] as? Int,1)
        XCTAssertEqual(offlineStats["sessions"] as? Int,0)

        try await control("live")
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:25))
        evidence("source-recovered-without-relaunch")
        // Keep the replacement alive long enough to exercise its first keepalive.
        try await Task.sleep(for:.seconds(22))
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].exists)
        let (data,_)=try await URLSession.shared.data(from:URL(string:"http://localhost:18767/__mock/stats")!)
        let counters=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        XCTAssertEqual(counters["offers"] as? Int,2)
        XCTAssertEqual(counters["sessions"] as? Int,1)
        XCTAssertEqual(counters["peak_sessions"] as? Int,1)
        XCTAssertGreaterThanOrEqual(counters["deletes"] as? Int ?? 0,1)
        XCTAssertGreaterThanOrEqual(counters["keepalives"] as? Int ?? 0,1)
        app.buttons["connectDisconnect"].tap()
        try await waitForNoSessions()
    }
    func testRepeatedReconnectKeepsOnlyOneAllocatedSession() async throws {
        app.terminate(); try await control("live",reset:true); launch()
        for index in 0..<3 {
            if index > 0 { app.buttons["connectDisconnect"].tap() }
            XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
            let count = try await sessions(); XCTAssertEqual(count,1)
            app.buttons["connectDisconnect"].tap()
            XCTAssertTrue(app.staticTexts["DISCONNECTED"].waitForExistence(timeout:3))
            try await waitForNoSessions()
        }
    }
    func testLiveLandscapeAndFullscreenKeepTheSameSession() async throws {
        app.terminate(); try await control("live",reset:true); launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:20))
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotation=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            self.app.frame.width > self.app.frame.height
        },object:nil)
        let result=await XCTWaiter.fulfillment(of:[rotation],timeout:5)
        XCTAssertEqual(result,.completed)
        XCTAssertTrue(app.buttons["connectDisconnect"].isHittable)
        evidence("live-landscape")
        app.buttons["Full screen video"].tap()
        XCTAssertTrue(app.buttons["Exit full screen"].waitForExistence(timeout:3))
        let full=try await sessions(); XCTAssertEqual(full,1)
        evidence("live-fullscreen")
        app.buttons["Exit full screen"].tap()
        XCTAssertTrue(app.staticTexts["LIVE MOCK VIDEO"].waitForExistence(timeout:5))
        let (data,_)=try await URLSession.shared.data(from:URL(string:"http://localhost:18767/__mock/stats")!)
        let counters=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        XCTAssertEqual(counters["offers"] as? Int,1,"Layout changes must reuse the same peer")
        app.buttons["connectDisconnect"].tap()
        try await waitForNoSessions()
    }
    func testAPIAuthErrorsAndPublicEdgeErrorsAreDistinct() async throws {
        app.terminate(); try await control("auth401",reset:true); launch()
        let message=app.staticTexts["connectionMessage"]
        XCTAssertTrue(message.waitForExistence(timeout:5))
        let auth=NSPredicate(format:"label CONTAINS '401'")
        let wait401=XCTNSPredicateExpectation(predicate:auth,object:message)
        let result401 = await XCTWaiter.fulfillment(of:[wait401],timeout:8); XCTAssertEqual(result401,.completed)
        try await control("auth403")
        app.buttons["connectDisconnect"].tap()
        let wait403=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label CONTAINS 'route (403)'"),object:message)
        let result403 = await XCTWaiter.fulfillment(of:[wait403],timeout:8); XCTAssertEqual(result403,.completed)
        evidence("api403")
        try await control("edge403")
        app.buttons["connectDisconnect"].tap()
        let edge=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label CONTAINS 'public network edge'"),object:message)
        let resultEdge = await XCTWaiter.fulfillment(of:[edge],timeout:8); XCTAssertEqual(resultEdge,.completed)
        evidence("edge403")
    }
}
