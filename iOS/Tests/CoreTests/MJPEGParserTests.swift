import XCTest
@testable import TE0950Core

final class MJPEGParserTests: XCTestCase {
    private let type = "multipart/x-mixed-replace; boundary=te0950frame"
    private let jpeg = Data([0xff, 0xd8, 0x42, 0xff, 0xd9])

    private func part(id: String = "1", length: String? = nil, payload: Data? = nil, extra: String = "") -> Data {
        let body = payload ?? jpeg
        return Data("--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(length ?? String(body.count))\r\nX-Frame-Id: \(id)\r\n\(extra)\r\n".utf8) + body
    }

    func testEveryPossibleSingleSplitAcrossHeadersAndJPEG() throws {
        let data = part(extra: "X-Future: ignored\r\n")
        for split in 0...data.count {
            var parser = try MJPEGParser(contentType: type)
            let a = try parser.feed(Data(data.prefix(split)))
            let b = try parser.feed(Data(data.dropFirst(split)))
            XCTAssertEqual((b ?? a)?.jpeg, jpeg)
            XCTAssertEqual((b ?? a)?.id, "1")
        }
    }

    func testByteAtATimeAndClosingBoundary() throws {
        var parser = try MJPEGParser(contentType: type)
        var received: [JPEGFrame] = []
        let data = part() + Data("\r\n--te0950frame--\r\n".utf8)
        for byte in data {
            if let frame = try parser.feed(Data([byte])) { received.append(frame) }
        }
        XCTAssertEqual(received.count, 1)
        XCTAssertNoThrow(try parser.finish())
    }

    func testCoalescedFramesKeepOnlyLatestAndAllowDroppedIDs() throws {
        var parser = try MJPEGParser(contentType: type)
        let data = part(id: "1") + Data("\r\n".utf8) + part(id: "9999999999999999999999999999")
        XCTAssertEqual(try parser.feed(data)?.id, "9999999999999999999999999999")
    }

    func testBoundaryBytesInsideJPEGAreContent() throws {
        var parser = try MJPEGParser(contentType: type)
        let body = Data([0xff, 0xd8]) + Data("\r\n--te0950frame\r\n".utf8) + Data([0xff, 0xd9])
        XCTAssertEqual(try parser.feed(part(payload: body))?.jpeg, body)
    }

    func testInvalidLengths() throws {
        for length in ["", "0", "-1", "+4", "4.5", "abc", "99999999999999999999999999999"] {
            var parser = try MJPEGParser(contentType: type)
            XCTAssertThrowsError(try parser.feed(part(length: length)), length)
        }
    }

    func testOversizedLengthRejectedBeforeBodyArrives() throws {
        var parser = try MJPEGParser(contentType: type)
        XCTAssertThrowsError(try parser.feed(part(length: String(MJPEGParser.maxJPEGBytes + 1)))) {
            XCTAssertEqual($0 as? VisionError, .oversizedFrame)
        }
        XCTAssertLessThan(parser.bufferedBytes, 1024)
    }

    func testMaximumFrameAndMemoryBound() throws {
        var parser = try MJPEGParser(contentType: type)
        let body = Data([0xff, 0xd8]) + Data(repeating: 0x55, count: MJPEGParser.maxJPEGBytes - 4) + Data([0xff, 0xd9])
        XCTAssertEqual(try parser.feed(part(payload: body))?.jpeg.count, MJPEGParser.maxJPEGBytes)
        XCTAssertLessThanOrEqual(parser.peakBufferedBytes, MJPEGParser.maxBufferedBytes)
    }

    func testHeadersBoundedAndDuplicateRequiredRejected() throws {
        var parser = try MJPEGParser(contentType: type)
        XCTAssertThrowsError(try parser.feed(Data("--te0950frame\r\n".utf8) + Data(repeating: 65, count: 20_000)))
        parser = try MJPEGParser(contentType: type)
        XCTAssertThrowsError(try parser.feed(part(extra: "Content-Length: 5\r\n")))
    }

    func testDisconnectInHeadersOrJPEG() throws {
        let data = part()
        for cut in [2, 30, data.count - 1, data.count] {
            var parser = try MJPEGParser(contentType: type)
            _ = try parser.feed(Data(data.prefix(cut)))
            XCTAssertThrowsError(try parser.finish()) { XCTAssertEqual($0 as? VisionError, .disconnected) }
        }
    }

    func testInvalidBoundaryTypeAndFrameID() throws {
        XCTAssertThrowsError(try MJPEGParser(contentType: "text/html"))
        XCTAssertThrowsError(try MJPEGParser(contentType: "multipart/x-mixed-replace; boundary=other"))
        var parser = try MJPEGParser(contentType: type)
        XCTAssertThrowsError(try parser.feed(part(id: "not-decimal")))
        parser = try MJPEGParser(contentType: type)
        XCTAssertThrowsError(try parser.feed(part(payload: Data([0, 1, 2]))))
    }

    func testResolutionIndependentPayloads() throws {
        var parser = try MJPEGParser(contentType: type)
        XCTAssertEqual(try parser.feed(part(id: "1"))?.jpeg.count, 5)
        let larger = Data([0xff, 0xd8]) + Data(repeating: 42, count: 6000) + Data([0xff, 0xd9])
        XCTAssertEqual(try parser.feed(Data("\r\n".utf8) + part(id: "2", payload: larger))?.jpeg, larger)
    }
}
