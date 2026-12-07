import XCTest
@testable import VersalCore

final class ProtocolTests: XCTestCase {
    func fixture() throws -> [String:Any] { let url = Bundle.module.url(forResource:"fixtures",withExtension:"json",subdirectory:"Fixtures")!; return try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as! [String:Any] }
    func decode<T:Decodable>(_ object: Any,as: T.Type) throws -> T { try JSONDecoder().decode(T.self,from:JSONSerialization.data(withJSONObject:object)) }
    func testOfflineNullsAndFutureFields() throws { var object = try fixture()["offline_state"] as! [String:Any]; object["future"] = 5; let s = try decode(object,as:Snapshot.self); XCTAssertFalse(s.device.online); XCTAssertNil(s.device.telemetry.yolo_hz); XCTAssertNil(s.device.model); XCTAssertEqual(s.api_version,1) }
    func testRevisionMergeReplacementAndReplay() throws {
        let ms = try decode(fixture()["same_timestamp_updates"]!,as:[Message].self); var r = Replica()
        r.merge(ms[1]); r.merge(ms[0]); r.merge(ms[1]); XCTAssertEqual(r.rows(ms[0].conversation_id).count,1); XCTAssertEqual(r.rows(ms[0].conversation_id).first?.content,"Example reply.")
        let data = try JSONEncoder().encode(ms[1]); let payload = try JSONSerialization.jsonObject(with:data)
        let e = try decode(["seq":4,"type":"message.updated","payload":payload],as:Change.self)
        XCTAssertTrue(r.apply(e)); XCTAssertFalse(r.apply(e)); XCTAssertEqual(r.cursor,4)
    }
    func testSequenceOrderingAndPartialInterruptedReply() throws {
        var objects = try fixture()["same_timestamp_updates"] as! [[String:Any]]
        objects[0]["id"] = "earlier"; objects[0]["sequence"] = 1; objects[1]["status"] = "interrupted"
        var r = Replica(); for m in try decode(objects,as:[Message].self).reversed() { r.merge(m) }
        XCTAssertEqual(r.rows(objects[0]["conversation_id"] as? String).map(\.sequence),[1,2]); XCTAssertEqual(r.messages.values.first(where:{$0.status == "interrupted"})?.content,"Example reply.")
    }
    func testViewConflictAdoptsCurrentAndRejectsStale() throws {
        let error = try decode(fixture()["view_conflict"]!,as:APIError.self); var r = Replica()
        XCTAssertTrue(r.accept(error.view!)); XCTAssertFalse(r.accept(WorkspaceView(revision:1))); XCTAssertEqual(r.view.revision,2)
    }
    func testSSEEveryFragmentBoundaryUTF8CRLFCommentsMultiline() throws {
        let wire = Data(": heartbeat\r\nid: 1\r\nevent: change\r\ndata: {\"text\":\"café 🦊\",\r\ndata: \"seq\":1}\r\n\r\n".utf8)
        let expected = "{\"text\":\"café 🦊\",\n\"seq\":1}"
        for i in 0...wire.count { var p = SSEParser(); let results = try p.feed(wire.prefix(i)) + p.feed(wire.suffix(wire.count-i)); XCTAssertEqual(results.map { String(decoding:$0,as:UTF8.self) },[expected]) }
        var p = SSEParser(); var results: [Data] = []; for b in wire { results += try p.feed(Data([b])) }; XCTAssertEqual(results.count,1)
    }
    func testSSEDiscardIncompleteReplayAndCR() throws {
        var p = SSEParser(); XCTAssertTrue(try p.feed(Data("data: partial".utf8)).isEmpty)
        p = SSEParser(); XCTAssertEqual(try p.feed(Data("data: replay\r\r".utf8)),[Data("replay".utf8)])
    }
    func testSSEBounds() throws { var p = SSEParser(); XCTAssertThrowsError(try p.feed(Data(repeating:65,count:2_000_001))) }
    func testURLAndHeaderValidation() throws {
        XCTAssertNoThrow(try APIClient.validate("https://example.ts.net/"))
        for value in ["http://home", "https://key@host", "https://host/path", "https://host/?key=x", "https://host/#x"] { XCTAssertThrowsError(try APIClient.validate(value)) }
        XCTAssertThrowsError(try APIClient.validateKey("key\r\nInjected: true"))
    }
    func testPendingIdentityBodySurvivesRelaunch() throws {
        let body = try jsonBody(["client_id":UUID().uuidString,"client_request_id":UUID().uuidString,"content":"hello"])
        let op = PendingOperation(endpoint:"https://example.ts.net",method:"POST",path:"/api/v1/conversations/c/messages",body:body)
        let restored = try JSONDecoder().decode(PendingOperation.self,from:JSONEncoder().encode(op)); XCTAssertEqual(restored.id,op.id); XCTAssertEqual(restored.body,body); XCTAssertEqual(restored.endpoint,op.endpoint)
    }
    func testTelemetryFreshnessAndTransportLabels() throws {
        var d = (try fixture()["offline_state"] as! [String:Any])["device"] as! [String:Any]
        d["online"] = true; d["last_seen"] = "2026-10-28T10:00:00Z"; d["transport"] = "USB_UART_TEST"
        d["telemetry"] = ["yolo_hz":10.5,"yolo_window_complete":true,"yolo_window_seconds":10,"yolo_sample_age_ms":100]
        let device = try decode(d,as:Device.self), now = ISO8601DateFormatter().date(from:"2026-10-28T10:00:05Z")!
        XCTAssertTrue(device.freshYOLO(at:now,connected:true)); XCTAssertFalse(device.freshYOLO(at:now.addingTimeInterval(16),connected:true)); XCTAssertFalse(device.isOnline(at:now,connected:false)); XCTAssertEqual(device.transport,"USB_UART_TEST")
    }
}
