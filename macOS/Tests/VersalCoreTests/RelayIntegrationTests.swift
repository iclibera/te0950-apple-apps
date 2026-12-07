import XCTest
@testable import VersalCore

/// Opt-in against a disposable local instance of the authoritative relay. No board measurements.
final class RelayIntegrationTests: XCTestCase {
    func testActualRelayDuplicateSendCancelPaginationConflictReplay() async throws {
        guard let root = ProcessInfo.processInfo.environment["VERSAL_SYNTHETIC_RELAY"] else { throw XCTSkip("Run script/test.sh to start the disposable authoritative relay") }
        let api = APIClient(base:URL(string:root)!,key:"synthetic-client-only")
        let clientID = UUID().uuidString
        func body(_ extra: [String:Any]) throws -> Data { var object = extra; object["client_id"] = clientID; object["client_request_id"] = UUID().uuidString; return try jsonBody(object) }
        let snapshot: Snapshot = try await api.call("GET","/api/v1/state")
        let createBody = try body(["title":"SYNTHETIC TEST"])
        let c: Created = try await api.call("POST","/api/v1/conversations",body:createBody)
        let c2: Created = try await api.call("POST","/api/v1/conversations",body:createBody); XCTAssertEqual(c.conversation,c2.conversation)
        let path = "/api/v1/conversations/\(c.conversation.id)/messages", sendBody = try body(["content":"Synthetic queued message"])
        let first: Sent = try await api.call("POST",path,body:sendBody)
        let second: Sent = try await api.call("POST",path,body:sendBody); XCTAssertEqual(first.user_message.id,second.user_message.id); XCTAssertEqual(first.assistant_message.id,second.assistant_message.id)
        let page: MessagePage = try await api.call("GET",path+"?limit=1"); XCTAssertTrue(page.has_more)
        let earlier: MessagePage = try await api.call("GET",path+"?limit=1&before="+page.before!); XCTAssertEqual(earlier.messages.count,1); XCTAssertFalse(earlier.has_more)
        let cancel: CancelResponse = try await api.call("POST","/api/v1/jobs/\(first.assistant_message.job_id!)/cancel",body:body([:])); XCTAssertTrue(cancel.cancel_requested)
        let cancelled: MessagePage = try await api.call("GET",path); XCTAssertEqual(cancelled.messages.last?.status,"cancelled")
        let viewBody = try jsonBody(["client_id":clientID,"selected_conversation_id":c.conversation.id,"if_revision":snapshot.view.revision])
        let v: ViewResponse = try await api.call("PUT","/api/v1/view",body:viewBody)
        do { let _: ViewResponse = try await api.call("PUT","/api/v1/view",body:viewBody); XCTFail("Expected 409") }
        catch let h as HTTPFailure { XCTAssertEqual(h.status,409); XCTAssertEqual(h.body?.view,v.view) }
        let exp = expectation(description:"authenticated SSE replay")
        let task = Task {
            do { try await api.events(after:snapshot.event_cursor,onOpen:{},receive:{ e in if e.type == "message.updated", case .message(let m) = e.payload, m.status == "cancelled" { exp.fulfill(); throw ClientError.disconnected } }) } catch {}
        }
        await fulfillment(of:[exp],timeout:8); task.cancel()
        let wrong = APIClient(base:URL(string:root)!,key:"synthetic-wrong")
        do { let _: Snapshot = try await wrong.call("GET","/api/v1/state"); XCTFail("Expected 401") } catch let h as HTTPFailure { XCTAssertEqual(h.status,401) }
    }
    struct Poll: Decodable { let job: Job?; let cancel_job_ids: [String]; struct Job: Decodable { let id: String; let attempt_id: String } }
    struct Update: Decodable { let message: Message }
    func testRunningCancelAcknowledgementCumulativeStreamingTwoClientsAndReconnect() async throws {
        guard let root = ProcessInfo.processInfo.environment["VERSAL_SYNTHETIC_RELAY"] else { throw XCTSkip("Run script/test.sh") }
        let url = URL(string:root)!, a = APIClient(base:URL(string:root)!,key:"synthetic-client-only")
        let b = APIClient(base:url,key:"synthetic-client-only"), device = APIClient(base:url,key:"synthetic-device-only")
        let clientID = UUID().uuidString
        func body(_ extra: [String:Any]) throws -> Data { var object = extra; object["client_id"] = clientID; object["client_request_id"] = UUID().uuidString; return try jsonBody(object) }
        let c: Created = try await a.call("POST","/api/v1/conversations",body:body(["title":"Synthetic streaming"]))
        let path = "/api/v1/conversations/\(c.conversation.id)/messages"
        let sent: Sent = try await a.call("POST",path,body:body(["content":"SYNTHETIC stream test"]))
        var poll: [String:Any] = ["device_id":"synthetic-only","boot_id":"synthetic-boot","model":"SYNTHETIC_NO_BOARD","runtime":"ARM_CPU_LOCAL","telemetry":["yolo_hz":11,"yolo_window_seconds":10,"yolo_window_complete":true,"yolo_sample_age_ms":0,"temperature_c":30,"gt_faults":0]]
        let leased: Poll = try await device.call("POST","/api/v1/device/poll",body:jsonBody(poll)); let job = try XCTUnwrap(leased.job)
        let updatePath = "/api/v1/device/jobs/\(job.id)/update"
        let first: Update = try await device.call("POST",updatePath,body:jsonBody(["attempt_id":job.attempt_id,"revision":1,"content":"Partial","status":"streaming"]))
        let snapshot: Snapshot = try await a.call("GET","/api/v1/state")
        let next: Update = try await device.call("POST",updatePath,body:jsonBody(["attempt_id":job.attempt_id,"revision":2,"content":"Partial reply","status":"streaming"]))
        XCTAssertEqual(next.message.content,"Partial reply")
        let cancelled: CancelResponse = try await a.call("POST","/api/v1/jobs/\(job.id)/cancel",body:body([:])); XCTAssertTrue(cancelled.cancel_requested)
        let pending: MessagePage = try await b.call("GET",path); XCTAssertEqual(pending.messages.last?.status,"streaming")
        poll["active_job_id"] = job.id
        let requested: Poll = try await device.call("POST","/api/v1/device/poll",body:jsonBody(poll)); XCTAssertTrue(requested.cancel_job_ids.contains(job.id))
        let ack: Update = try await device.call("POST",updatePath,body:jsonBody(["attempt_id":job.attempt_id,"revision":3,"content":"Partial reply","status":"cancelled"]))
        XCTAssertEqual(ack.message.status,"cancelled"); XCTAssertEqual(ack.message.content,"Partial reply")
        let finalA: MessagePage = try await a.call("GET",path), finalB: MessagePage = try await b.call("GET",path)
        XCTAssertEqual(finalA.messages,finalB.messages); XCTAssertEqual(finalA.messages.first?.id,sent.user_message.id)
        let exp = expectation(description:"reconnected replay after known cursor")
        let replay = Task {
            do { try await b.events(after:snapshot.event_cursor,onOpen:{},receive:{ e in
                if case .message(let m) = e.payload, m.id == first.message.id, m.status == "cancelled" { exp.fulfill(); throw ClientError.disconnected }
            }) } catch {}
        }
        await fulfillment(of:[exp],timeout:8); replay.cancel()
        let recovered = APIClient(base:url,key:"synthetic-client-only")
        let history: MessagePage = try await recovered.call("GET",path); XCTAssertEqual(history.messages,finalA.messages)
    }

}
