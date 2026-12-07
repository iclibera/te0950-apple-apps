import Foundation

/// Byte framing preserves UTF-8 across arbitrary network boundaries. CR, LF and CRLF are accepted.
public struct SSEParser {
    private var line = Data(); private var fields: [String] = []; private var previousCR = false; private var size = 0
    public init() {}
    public mutating func feed(_ bytes: Data) throws -> [Data] {
        var packets: [Data] = []
        for byte in bytes {
            if byte == 10 && previousCR { previousCR = false; continue }
            previousCR = byte == 13
            if byte == 10 || byte == 13 {
                if line.isEmpty {
                    if !fields.isEmpty { packets.append(Data(fields.joined(separator: "\n").utf8)) }
                    fields = []; size = 0
                } else {
                    guard let value = String(data: line, encoding: .utf8) else { throw ClientError.invalidResponse }
                    if value.hasPrefix("data:") { var part = String(value.dropFirst(5)); if part.first == " " { part.removeFirst() }; fields.append(part) }
                    line = Data()
                }
            } else { line.append(byte); size += 1; if size > 2_000_000 { throw ClientError.oversizedEvent } }
        }
        return packets
    }
}
