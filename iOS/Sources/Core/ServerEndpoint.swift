import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ServerEndpoint: Sendable, Equatable {
    public let baseURL: URL
    public init(_ text: String, allowLocalMock: Bool = false) throws {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              host.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil,
              !host.contains("%"), !host.contains("\\"),
              parts.query == nil, parts.fragment == nil,
              parts.port == nil || (1...65535).contains(parts.port!),
              parts.scheme?.lowercased() == "https" ||
                (allowLocalMock && parts.scheme == "http" && host.lowercased() == "localhost") else {
            throw VisionError.invalidURL
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        // Contract paths are rooted at the service origin. Reject ambiguous base paths.
        guard parts.path.isEmpty || parts.path == "/" else { throw VisionError.invalidURL }
        parts.path = ""
        guard let url = parts.url else { throw VisionError.invalidURL }
        baseURL = url
    }

    public func request(path: String, key: String) throws -> URLRequest {
        guard !key.isEmpty else { throw VisionError.missingKey }
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw VisionError.invalidKey }
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "GET"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("TE0950-Vision/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return request
    }
}
