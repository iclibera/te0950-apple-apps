import Foundation

/// Bounded HTTP/1 response/framing adapter for URLSessionStreamTask.
/// Dechunks incrementally without accumulating whole HTTP chunks or responses.
struct HTTPVideoParser: Sendable {
    private enum Phase: Sendable {
        case headers, plain, chunkSize, chunkBody(Int), chunkEnd, trailers, ended
    }
    private var phase: Phase = .headers
    private var line = Data()
    private var jpeg: MJPEGParser?
    private let limits: MJPEGLimits
    private let expectsContinuity: Bool
    private var metadata: StreamMetadata?
    init(limits: MJPEGLimits = .legacy, expectsContinuity: Bool = false) {
        self.limits = limits; self.expectsContinuity = expectsContinuity
    }
    private static let maxHTTPHeaders = 16 * 1024

    mutating func feed(_ data: Data) throws -> JPEGFrame? {
        var newest: JPEGFrame?
        var offset = data.startIndex
        while offset < data.endIndex {
            switch phase {
            case .headers, .chunkSize, .chunkEnd, .trailers:
                line.append(data[offset])
                offset += 1
                guard line.count <= min(Self.maxHTTPHeaders, limits.headerBytes) else { throw VisionError.protocolViolation("HTTP headers too large") }
                switch phase {
                case .headers:
                    if line.suffix(4) == Data("\r\n\r\n".utf8) { try parseHeaders(); line = Data() }
                case .chunkSize:
                    if line.suffix(2) == Data("\r\n".utf8) {
                        let raw = String(decoding: line.dropLast(2), as: UTF8.self).split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                        guard !raw.isEmpty, raw.count <= 16,
                              raw.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                              let size = Int(raw, radix: 16) else { throw VisionError.protocolViolation("invalid HTTP chunk size") }
                        phase = size == 0 ? .trailers : .chunkBody(size)
                        line = Data()
                    }
                case .chunkEnd:
                    guard Data("\r\n".utf8).starts(with: line) else { throw VisionError.protocolViolation("invalid HTTP chunk terminator") }
                    if line.count == 2 { phase = .chunkSize; line = Data() }
                case .trailers:
                    if line == Data("\r\n".utf8) || line.suffix(4) == Data("\r\n\r\n".utf8) { phase = .ended; line = Data() }
                default: break
                }
            case .plain:
                if let frame = try jpeg?.feed(Data(data[offset...])) { newest = frame }
                offset = data.endIndex
            case .chunkBody(let remaining):
                let count = min(remaining, data.endIndex - offset)
                if let frame = try jpeg?.feed(Data(data[offset..<offset + count])) { newest = frame }
                offset += count
                phase = remaining == count ? .chunkEnd : .chunkBody(remaining - count)
            case .ended:
                throw VisionError.disconnected
            }
        }
        return newest.map { JPEGFrame(id: $0.id, jpeg: $0.jpeg, receivedAt: $0.receivedAt, streamMetadata: metadata) }
    }

    private mutating func parseHeaders() throws {
        guard let text = String(data: line, encoding: .utf8) else { throw VisionError.invalidResponse }
        let lines = text.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(String(status[0])),
              let code = Int(status[1]) else { throw VisionError.invalidResponse }
        if (300...399).contains(code) { throw VisionError.redirect }
        guard code == 200 else { throw VisionError.http(code) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw VisionError.invalidResponse }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if ["content-type", "content-length", "transfer-encoding", "content-encoding"].contains(name) ||
                (expectsContinuity && ["x-vision-continuity", "x-vision-lease-id"].contains(name)) {
                guard headers[name] == nil else { throw VisionError.protocolViolation("duplicate HTTP framing header") }
                headers[name] = value
            }
        }
        guard headers["content-encoding"] == nil || headers["content-encoding"]?.lowercased() == "identity" else {
            throw VisionError.protocolViolation("compressed multipart responses are unsupported")
        }
        if expectsContinuity {
            guard headers["x-vision-continuity"] == "lease-v1",
                  let raw = headers["x-vision-lease-id"], let id = UUID(uuidString: raw),
                  id.uuidString.lowercased() == raw else {
                throw VisionError.protocolViolation("leased stream confirmation missing or invalid")
            }
            metadata = StreamMetadata(continuity: "lease-v1", leaseID: id)
        }
        jpeg = try MJPEGParser(contentType: headers["content-type"] ?? "", limits: limits)
        if let transfer = headers["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", headers["content-length"] == nil else {
                throw VisionError.protocolViolation("unsupported or ambiguous HTTP transfer framing")
            }
            phase = .chunkSize
        } else {
            // A perpetual multipart response is delimited by EOF or its final boundary.
            if let length = headers["content-length"] {
                guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }), Int(length) != nil else {
                    throw VisionError.protocolViolation("invalid HTTP content length")
                }
            }
            phase = .plain
        }
    }
}
