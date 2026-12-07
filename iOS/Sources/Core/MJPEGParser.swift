import Foundation

public struct JPEGFrame: Sendable, Equatable {
    public let id: String
    public let jpeg: Data
    public let receivedAt: TimeInterval
    /// Connection metadata travels with the latest frame so a dropped/coalesced event cannot lose it.
    public let streamMetadata: StreamMetadata?
    public init(id: String, jpeg: Data, receivedAt: TimeInterval, streamMetadata: StreamMetadata? = nil) {
        self.id = id; self.jpeg = jpeg; self.receivedAt = receivedAt; self.streamMetadata = streamMetadata
    }
}

/// No credentials or response body; an identifier binds heartbeats to one HTTP connection.
public struct StreamMetadata: Sendable, Equatable {
    public let continuity: String
    public let leaseID: UUID
    public init(continuity: String, leaseID: UUID) { self.continuity = continuity; self.leaseID = leaseID }
}

public enum VisionError: Error, Sendable, Equatable, LocalizedError {
    case invalidURL, missingKey, invalidKey, http(Int), redirect, invalidResponse
    case protocolViolation(String), oversizedFrame, oversizedState, disconnected, invalidState

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter an HTTPS server URL without a username, query or fragment."
        case .missingKey: "Add your CLIENT key in Connection settings."
        case .invalidKey: "The CLIENT key contains invalid characters."
        case .http(401): "Authentication failed (401). Check your CLIENT key."
        case .http(403): "Access denied (403). This CLIENT key is not permitted."
        case .http(let code): "The server returned HTTP \(code)."
        case .redirect: "The server redirected the request. Use its direct HTTPS address."
        case .invalidResponse: "The server did not return a supported response."
        case .protocolViolation(let detail): "Invalid video stream: \(detail)."
        case .oversizedFrame: "The server sent a JPEG larger than the permitted frame limit."
        case .oversizedState: "The server state exceeded the 64 KiB limit."
        case .disconnected: "The video connection ended."
        case .invalidState: "The server state does not match contract v1."
        }
    }

    public var isAuthenticationFailure: Bool {
        self == .http(401) || self == .http(403)
    }
}

public struct MJPEGLimits: Sendable {
    public let jpegBytes: Int
    public let headerBytes: Int
    public let increasingIDs: Bool
    public static let legacy = MJPEGLimits(jpegBytes: 4 * 1024 * 1024, headerBytes: 8 * 1024, increasingIDs: false)
    public static let relay = MJPEGLimits(jpegBytes: 262_144, headerBytes: 4096, increasingIDs: true)
    public init(jpegBytes: Int, headerBytes: Int = 4096, increasingIDs: Bool = true) {
        self.jpegBytes = min(max(1, jpegBytes), 4 * 1024 * 1024)
        self.headerBytes = min(max(128, headerBytes), 8192)
        self.increasingIDs = increasingIDs
    }
}

/// Content-Length driven: boundary-like bytes inside a JPEG are never scanned.
/// feed returns only the newest complete frame, even for a coalesced network read.
public struct MJPEGParser: Sendable {
    public static let maxJPEGBytes = 4 * 1024 * 1024
    public static let maxHeaderBytes = 8 * 1024
    public static let maxBufferedBytes = maxJPEGBytes + 16 * 1024
    private enum Phase: Sendable { case boundary(Bool), headers, body(Int, String), closed }
    private var phase: Phase = .boundary(true)
    private var buffer = Data()
    private let boundary: Data
    private let limits: MJPEGLimits
    private var lastID: String?
    public private(set) var peakBufferedBytes = 0
    public var bufferedBytes: Int { buffer.count }

    public init(contentType: String, limits: MJPEGLimits = .legacy) throws {
        self.limits = limits
        let parts = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first?.lowercased() == "multipart/x-mixed-replace",
              let parameter = parts.dropFirst().first(where: { $0.lowercased().hasPrefix("boundary=") }) else {
            throw VisionError.protocolViolation("expected multipart content type and boundary")
        }
        let token = String(parameter.dropFirst("boundary=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard token == "te0950frame" else {
            throw VisionError.protocolViolation("unsupported boundary")
        }
        boundary = Data(("--" + token).utf8)
    }

    public mutating func feed(_ data: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> JPEGFrame? {
        var newest: JPEGFrame?
        var offset = data.startIndex
        while offset < data.endIndex {
            let slice: Int
            switch phase {
            case .headers: slice = max(1, min(16 * 1024, limits.headerBytes - buffer.count))
            case .boundary: slice = 1
            default: slice = 16 * 1024
            }
            let end = min(offset + slice, data.endIndex)
            buffer.append(data[offset..<end])
            offset = end
            peakBufferedBytes = max(peakBufferedBytes, buffer.count)
            guard buffer.count <= limits.jpegBytes + 16 * 1024 else { throw VisionError.oversizedFrame }
            while try drain(now: now, newest: &newest) {}
        }
        return newest
    }

    private mutating func consume(_ count: Int) {
        // Rebase indices so fragmented headers and bodies have the same behavior.
        buffer = Data(buffer.dropFirst(count))
    }

    private mutating func drain(now: TimeInterval, newest: inout JPEGFrame?) throws -> Bool {
        switch phase {
        case .boundary(let first):
            let prefix = (first ? Data() : Data("\r\n".utf8)) + boundary
            let checked = min(buffer.count, prefix.count)
            guard buffer.prefix(checked) == prefix.prefix(checked) else {
                throw VisionError.protocolViolation("missing multipart boundary")
            }
            guard buffer.count >= prefix.count + 2 else { return false }
            let suffix = Data(buffer[prefix.count..<prefix.count + 2])
            if suffix == Data("--".utf8) {
                consume(prefix.count + 2)
                phase = .closed
            } else if suffix == Data("\r\n".utf8) {
                consume(prefix.count + 2)
                phase = .headers
            } else { throw VisionError.protocolViolation("invalid boundary terminator") }
            return true
        case .headers:
            guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                guard buffer.count < limits.headerBytes else { throw VisionError.protocolViolation("headers too large") }
                return false
            }
            guard range.upperBound <= limits.headerBytes,
                  let text = String(data: buffer.prefix(range.lowerBound), encoding: .utf8) else {
                throw VisionError.protocolViolation("invalid headers")
            }
            var headers: [String: String] = [:]
            for line in text.components(separatedBy: "\r\n") {
                guard let colon = line.firstIndex(of: ":") else { throw VisionError.protocolViolation("malformed header") }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                // Unknown extension headers are intentionally ignored.
                if ["content-length", "content-type", "x-frame-id"].contains(name) {
                    guard headers[name] == nil else { throw VisionError.protocolViolation("duplicate required header") }
                    headers[name] = value
                }
            }
            guard let rawLength = headers["content-length"], Self.decimal(rawLength),
                  let length = Int(rawLength), length > 0 else {
                throw VisionError.protocolViolation("invalid Content-Length")
            }
            guard length <= limits.jpegBytes else { throw VisionError.oversizedFrame }
            guard headers["content-type"]?.lowercased() == "image/jpeg",
                  let id = headers["x-frame-id"], Self.decimal(id), id.count <= 128 else {
                throw VisionError.protocolViolation("missing JPEG type or decimal frame ID")
            }
            consume(range.upperBound)
            phase = .body(length, id)
            return true
        case .body(let length, let id):
            guard buffer.count >= length else { return false }
            let jpeg = Data(buffer.prefix(length))
            guard jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2) == Data([0xff, 0xd9]) else {
                throw VisionError.protocolViolation("invalid JPEG markers")
            }
            let canonical = String(id.drop(while: { $0 == "0" }))
            let numeric = canonical.isEmpty ? "0" : canonical
            if limits.increasingIDs, let lastID {
                guard numeric.count > lastID.count || (numeric.count == lastID.count && numeric > lastID) else {
                    throw VisionError.protocolViolation("frame IDs did not advance")
                }
            }
            lastID = numeric
            newest = JPEGFrame(id: id, jpeg: jpeg, receivedAt: now)
            consume(length)
            phase = .boundary(false)
            return true
        case .closed:
            guard buffer.count <= 2, Data("\r\n".utf8).starts(with: buffer) else {
                throw VisionError.protocolViolation("data after closing boundary")
            }
            return false
        }
    }

    public func finish() throws {
        if case .closed = phase { return }
        throw VisionError.disconnected
    }

    private static func decimal(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}
