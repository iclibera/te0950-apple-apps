import Foundation

public final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
public final class APIClient: @unchecked Sendable {
    public let base: URL
    private let key: String
    private let session: URLSession
    public init(base: URL, key: String, session: URLSession? = nil) {
        self.base = base; self.key = key
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 35; config.timeoutIntervalForResource = 86400; config.urlCache = nil
        self.session = session ?? URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public static func validate(_ value: String) throws -> URL {
        guard let c = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme == "https", let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/", let url = c.url else { throw ClientError.invalidURL }
        return url
    }
    public static func validateKey(_ key: String) throws { guard !key.isEmpty, key.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }) else { throw ClientError.invalidKey } }
    private func request(_ method: String, _ path: String, _ body: Data?) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: base)!.absoluteURL); r.httpMethod = method; r.httpBody = body
        r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization"); r.setValue("application/json", forHTTPHeaderField: "Content-Type"); return r
    }
    public func call<T: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> T {
        let (data, response) = try await session.data(for: request(method,path,body))
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw HTTPFailure(status: http.statusCode, body: try? JSONDecoder().decode(APIError.self, from: data)) }
        return try JSONDecoder().decode(T.self, from: data)
    }
    public func events(after: Int, onOpen: @escaping @Sendable () async -> Void, receive: @escaping @Sendable (Change) async throws -> Void) async throws {
        var r = request("GET", "/api/v1/events?after=\(after)", nil); r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: r)
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        guard http.statusCode == 200 else { throw HTTPFailure(status: http.statusCode, body: nil) }
        guard http.mimeType == "text/event-stream" else { throw ClientError.invalidResponse }
        await onOpen(); var parser = SSEParser(); var buffer = Data()
        for try await byte in bytes {
            try Task.checkCancellation(); buffer.append(byte)
            if byte == 10 || byte == 13 || buffer.count >= 4096 {
                for packet in try parser.feed(buffer) { try await receive(JSONDecoder().decode(Change.self, from: packet)) }; buffer.removeAll(keepingCapacity: true)
            }
        }
        throw ClientError.disconnected
    }
}
public func jsonBody(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
public struct PendingOperation: Codable, Identifiable {
    public let id: String; public let endpoint: String; public let method: String; public let path: String; public let body: Data; public let sourceKey: String?; public let draft: String?
    public init(endpoint: String, method: String, path: String, body: Data, sourceKey: String? = nil, draft: String? = nil) { id = UUID().uuidString; self.endpoint = endpoint; self.method = method; self.path = path; self.body = body; self.sourceKey = sourceKey; self.draft = draft }
}
public func safeError(_ error: Error) -> String {
    if let h = error as? HTTPFailure {
        switch h.status { case 401: return "Access key rejected. Update the CLIENT key in Settings."; case 409: return "Request conflict. The server retained its current state."; case 404: return "Conversation or job is no longer available."; case 503: return "Home service is unavailable. Try again shortly."; default: return "Server returned HTTP \(h.status)." }
    }
    if let c = error as? ClientError { switch c { case .invalidURL: return "Enter an HTTPS root address without a path, credentials, query or fragment."; case .invalidKey: return "Enter the CLIENT access key from Windows Settings."; default: return "The server response was unavailable or incompatible. Reconnect to recover history." } }
    if error is DecodingError { return "The home service responded, but its JSON did not match API v1. " + decodingIssue(error) }
    if let e = error as? URLError {
        let detail: String
        switch e.code {
        case .cannotFindHost, .dnsLookupFailed: detail = "Server name could not be resolved. Enable Use Tailscale DNS settings on this Mac."
        case .cannotConnectToHost: detail = "The server refused the connection. Check Tailscale and the home HTTPS listener."
        case .timedOut: detail = "The home service timed out. Check Tailscale connectivity and try again."
        case .notConnectedToInternet, .networkConnectionLost: detail = "The network connection is unavailable or was interrupted."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: detail = "HTTPS certificate validation failed. Check the verified server address and this Mac’s date; TLS validation remains enabled."
        case .cancelled: detail = "The connection attempt was cancelled."
        default: detail = "The network request failed. Check Tailscale and the HTTPS server address."
        }
        return detail + " (URLSession \(e.errorCode))"
    }
    return "The request could not be completed by this Mac."
}

/// Only schema field names are exposed; response text and error descriptions may contain private data.
public func decodingIssue(_ error: Error) -> String {
    let path: [CodingKey]; let category: String
    switch error {
    case DecodingError.keyNotFound(let key,let c): path = c.codingPath + [key]; category = "Missing field"
    case DecodingError.valueNotFound(_,let c): path = c.codingPath; category = "Unexpected null at"
    case DecodingError.typeMismatch(_,let c): path = c.codingPath; category = "Unexpected value type at"
    case DecodingError.dataCorrupted(let c): path = c.codingPath; category = "Invalid JSON value at"
    default: return "JSON decoding failed."
    }
    let allowed: Set<String> = ["api_version","event_cursor","conversations","view","device","id","title","created_at","updated_at","selected_conversation_id","revision","online","last_seen","model","runtime","transport","telemetry","yolo_hz","yolo_window_seconds","yolo_window_complete","yolo_sample_age_ms","camera_fps","temperature_c","gt_faults","chat_allowed","reason","messages","sequence","conversation_id","role","content","status","job_id","error","has_more","before","seq","type","payload"]
    let safePath = path.map { $0.intValue != nil ? "[]" : allowed.contains($0.stringValue) ? $0.stringValue : "field" }.joined(separator:".")
    return category + " " + (safePath.isEmpty ? "response root" : safePath) + "."
}
public struct ConnectionFailure: Codable, Equatable {
    public let category: String
    public let code: Int?
    public let summary: String
    public init(_ error: Error) {
        if let e = error as? HTTPFailure { category = "HTTP"; code = e.status }
        else if let e = error as? URLError { category = "URLSession"; code = e.errorCode }
        else if error is DecodingError { category = "JSON decoding"; code = nil }
        else if error is ClientError { category = "Client validation"; code = nil }
        else { category = "Local operation"; code = nil }
        summary = safeError(error)
    }
}
