import XCTest
@testable import TE0950Core

final class HTTPVideoParserTests: XCTestCase {
    private let body = Data("--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: 5\r\nX-Frame-Id: 8\r\n\r\n".utf8) + Data([0xff, 0xd8, 42, 0xff, 0xd9])
    private func headers(_ extra: String = "") -> Data {
        Data("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=te0950frame\r\n\(extra)\r\n".utf8)
    }

    func testAllSplitPointsInHTTPHeadersAndJPEG() throws {
        let wire = headers() + body
        for split in 0...wire.count {
            var parser = HTTPVideoParser()
            let a = try parser.feed(Data(wire.prefix(split)))
            let b = try parser.feed(Data(wire.dropFirst(split)))
            XCTAssertEqual((b ?? a)?.id, "8")
        }
    }

    func testChunkedByteAtATimeWithExtensionsAndTrailers() throws {
        var wire = headers("Transfer-Encoding: chunked\r\n")
        for byte in body { wire += Data("1;future=yes\r\n".utf8) + Data([byte]) + Data("\r\n".utf8) }
        wire += Data("0\r\nX-Future: ignored\r\n\r\n".utf8)
        var parser = HTTPVideoParser()
        var frames: [JPEGFrame] = []
        for byte in wire { if let frame = try parser.feed(Data([byte])) { frames.append(frame) } }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.id, "8")
    }

    func testHTTPAuthAndRedirectRejection() {
        for code in [301, 302, 307, 308, 401, 403, 503] {
            var parser = HTTPVideoParser()
            XCTAssertThrowsError(try parser.feed(Data("HTTP/1.1 \(code) Failure\r\nContent-Length: 0\r\n\r\n".utf8))) {
                XCTAssertEqual($0 as? VisionError, (300...399).contains(code) ? .redirect : .http(code))
            }
        }
    }

    func testHTTPHeaderLimitAndAmbiguousFraming() throws {
        var parser = HTTPVideoParser()
        XCTAssertThrowsError(try parser.feed(Data(repeating: 65, count: 16 * 1024 + 1)))
        for extra in ["Transfer-Encoding: chunked\r\nContent-Length: 99\r\n",
                      "Transfer-Encoding: gzip\r\n", "Content-Encoding: gzip\r\n",
                      "Content-Length: -1\r\n", "Content-Length: 1\r\nContent-Length: 2\r\n"] {
            parser = HTTPVideoParser()
            XCTAssertThrowsError(try parser.feed(headers(extra)))
        }
    }

    func testInvalidChunkSizeAndTerminator() throws {
        for chunk in ["zz\r\n", "-1\r\n", "FFFFFFFFFFFFFFFFF\r\n", "1\r\nxzz"] {
            var parser = HTTPVideoParser()
            XCTAssertThrowsError(try parser.feed(headers("Transfer-Encoding: chunked\r\n") + Data(chunk.utf8)))
        }
    }
    private func leasedResponse(_ headers: String) -> Data {
        let frame = Data("--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: 4\r\nX-Frame-Id: 1\r\n\r\n".utf8) + Data([255,216,255,217]) + Data("\r\n".utf8)
        return Data(("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=te0950frame\r\n" + headers + "\r\n").utf8) + frame
    }
    func testLeasedConnectionMetadataSurvivesFragmentationAndLatestOnlyDelivery() throws {
        let id = UUID()
        let headers = "X-Vision-Continuity: lease-v1\r\nX-Vision-Lease-ID: \(id.uuidString.lowercased())\r\n"
        let wire = leasedResponse(headers)
        for split in 0...wire.count {
            var parser = HTTPVideoParser(limits:.relay,expectsContinuity:true)
            let first = try parser.feed(Data(wire.prefix(split)))
            let second = try parser.feed(Data(wire.dropFirst(split)))
            let frame = try XCTUnwrap(second ?? first)
            XCTAssertEqual(frame.streamMetadata?.leaseID,id)
            XCTAssertEqual(frame.streamMetadata?.continuity,"lease-v1")
        }
        var coalesced = HTTPVideoParser(limits:.relay,expectsContinuity:true)
        let extra = Data("--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: 4\r\nX-Frame-Id: 2\r\n\r\n".utf8) + Data([255,216,255,217]) + Data("\r\n".utf8)
        let latest = try coalesced.feed(wire + extra)
        XCTAssertEqual(latest?.id,"2"); XCTAssertEqual(latest?.streamMetadata?.leaseID,id)
    }
    func testContinuityCannotBeEnabledByUnrequestedOrMalformedHeaders() throws {
        let id = UUID().uuidString.lowercased()
        var legacy = HTTPVideoParser(limits:.relay)
        XCTAssertNil(try legacy.feed(leasedResponse("X-Vision-Continuity: lease-v1\r\nX-Vision-Lease-ID: \(id)\r\n"))?.streamMetadata)
        for headers in ["", "X-Vision-Continuity: lease-v1\r\n", "X-Vision-Continuity: other\r\nX-Vision-Lease-ID: \(id)\r\n",
                        "X-Vision-Continuity: lease-v1\r\nX-Vision-Lease-ID: invalid\r\n",
                        "X-Vision-Continuity: lease-v1\r\nX-Vision-Lease-ID: \(id)\r\nX-Vision-Lease-ID: \(id)\r\n"] {
            var parser = HTTPVideoParser(limits:.relay,expectsContinuity:true)
            XCTAssertThrowsError(try parser.feed(leasedResponse(headers)))
        }
    }
    func testStreamRequestRejectsForeignAmbiguousAndInjectedPathsBeforeNetworking() throws {
        let endpoint = try ServerEndpoint("https://vision.camtable.co.uk")
        let key = UUID().uuidString
        for path in ["//other.invalid/stream", "https://other.invalid/stream", "/../stream", "/api/./stream", "/stream?x=1", "/stream#fragment", "/%2e%2e/stream", "/stream\r\nX-Injected: value"] {
            XCTAssertThrowsError(try VisionTransport().stream(endpoint:endpoint,key:key,path:path))
        }
        XCTAssertThrowsError(try VisionTransport().stream(endpoint:endpoint,key:key,continuity:true))
    }

}
