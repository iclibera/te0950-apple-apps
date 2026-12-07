import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public actor VisionAPI: VisionSessionService {
    public static let appUserAgent = "TE0950-Vision/1.0"
    public let endpoint: ServerEndpoint
    private let key: String
    private let clientID: UUID?
    private var allowsClientID = false
    private var allowsContinuity = false
    public init(endpoint: ServerEndpoint, key: String, clientID: UUID? = nil) {
        self.endpoint = endpoint; self.key = key; self.clientID = clientID
    }
    public func health() async throws {
        let data = try await send(path: "health", authenticated: false)
        struct Health: Decodable { let service: String; let api_version: Int }
        let value = try JSONDecoder().decode(Health.self, from: data)
        guard value.service == "te0950-vision", value.api_version == 1 else { throw DirectVideoError.invalidResponse }
    }
    public func state() async throws -> VisionState {
        try VisionState.decode(await send(path: "api/v1/vision/state"))
    }
    public func media() async throws -> MediaDescriptor {
        // Fail closed on a failed refresh or a legacy descriptor. DirectSession serializes
        // descriptor/offer pairs; the actor also protects this capability from state polling.
        allowsClientID = false; allowsContinuity = false
        #if DEBUG && targetEnvironment(simulator)
        let mock = true
        #else
        let mock = false
        #endif
        let descriptor = try MediaDescriptor.decode(await send(path: "api/v1/vision/media"), trustedOrigin: endpoint.baseURL, allowLocalMock: mock)
        allowsContinuity = descriptor.continuity != nil && clientID != nil
        allowsClientID = (descriptor.client_id_header == "X-Vision-Client-ID" &&
            descriptor.resume_replaces_previous_session == true) || allowsContinuity
        return descriptor
    }
    public func offer(_ sdp: String) async throws -> WebRTCAnswer {
        let requested = allowsContinuity
        let data = try await send(path: "api/v1/vision/webrtc/sessions", method: "POST", body: SDPPolicy.offerBody(sdp), includeClientID:allowsClientID, continuity:requested)
        do { return try WebRTCAnswer.decode(data, requestedContinuity:requested) }
        catch {
            struct Allocation: Decodable { let session_id: UUID }
            if let allocation = try? JSONDecoder().decode(Allocation.self, from: data) {
                let cleanup = Task { try? await delete(allocation.session_id) }
                await cleanup.value
            }
            throw error
        }
    }
    public func keepalive(_ id: UUID) async throws -> KeepaliveReply {
        try JSONDecoder().decode(KeepaliveReply.self, from: await send(path: sessionPath(id) + "/keepalive", method: "POST", body: Data("{}".utf8)))
    }
    public func delete(_ id: UUID) async throws {
        _ = try await send(path: sessionPath(id), method: "DELETE", timeout: 5, allowMissing: true)
    }
    public func streamKeepalive(fallback: HTTPSFallback, clientID: UUID, leaseID: UUID) async throws {
        #if DEBUG && targetEnvironment(simulator)
        let mock = true
        #else
        let mock = false
        #endif
        guard fallback.validated(discoveredAt: endpoint.baseURL, allowLocalMock: mock) != nil,
              let continuity = fallback.continuity, let path = continuity.keepalive_path else { throw DirectVideoError.invalidDescriptor }
        let media = try ServerEndpoint(fallback.base_url, allowLocalMock: mock)
        var request = try media.request(path:String(path.dropFirst()),key:key)
        request.httpMethod = "POST"; request.httpBody = Data("{}".utf8); request.timeoutInterval = 5
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue(clientID.uuidString.lowercased(),forHTTPHeaderField:"X-Vision-Client-ID")
        request.setValue(leaseID.uuidString.lowercased(),forHTTPHeaderField:"X-Vision-Lease-ID")
        let data = try await BoundedJSONRequest.perform(request,allowMissing:false)
        struct Reply: Decodable { let renewed: Bool; let lease_seconds: Int }
        let reply = try JSONDecoder().decode(Reply.self,from:data)
        guard reply.renewed, reply.lease_seconds == continuity.lease_seconds else { throw DirectVideoError.invalidResponse }
    }
    private func sessionPath(_ id: UUID) -> String { "api/v1/vision/webrtc/sessions/" + id.uuidString.lowercased() }
    private func send(path: String, method: String = "GET", body: Data? = nil,
                      timeout: TimeInterval = 30, authenticated: Bool = true, allowMissing: Bool = false,
                      includeClientID: Bool = false, continuity: Bool = false) async throws -> Data {
        var request: URLRequest
        if authenticated { request = try endpoint.request(path:path,key:key) }
        else { request = URLRequest(url:endpoint.baseURL.appendingPathComponent(path)) }
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        request.setValue(Self.appUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpMethod = method; request.httpBody = body; request.timeoutInterval = timeout
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if includeClientID, let clientID { request.setValue(clientID.uuidString.lowercased(),forHTTPHeaderField:"X-Vision-Client-ID") }
        if continuity { request.setValue("lease-v1",forHTTPHeaderField:"X-Vision-Continuity") }
        return try await BoundedJSONRequest.perform(request, allowMissing: allowMissing)
    }
}

/// One bounded request; cancellation terminates the underlying URLSession task.
final class BoundedJSONRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let allowMissing: Bool
    private var data = Data()
    private var response: HTTPURLResponse?
    private var failure: Error?
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false
    private init(allowMissing: Bool) { self.allowMissing = allowMissing }

    static func perform(_ request: URLRequest, allowMissing: Bool) async throws -> Data {
        let operation = BoundedJSONRequest(allowMissing: allowMissing)
        let stream = AsyncThrowingStream<Data, Error>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            operation.continuation = continuation
            continuation.onTermination = { @Sendable _ in operation.cancel() }
            operation.start(request)
        }
        for try await data in stream { return data }
        try Task.checkCancellation()
        throw DirectVideoError.invalidResponse
    }
    private func start(_ request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = request.timeoutInterval
        config.timeoutIntervalForResource = request.timeoutInterval
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: request)
        lock.lock(); self.task = task; let cancelled = self.cancelled; lock.unlock()
        if cancelled { task.cancel() } else { task.resume() }
    }
    private func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock(); task?.cancel()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failure = DirectVideoError.redirect; completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            failure = DirectVideoError.invalidResponse; completionHandler(.cancel); return
        }
        self.response = http
        if http.expectedContentLength > 65_536 {
            failure = DirectVideoError.responseTooLarge; completionHandler(.cancel)
        } else { completionHandler(.allow) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        guard data.count + chunk.count <= 65_536 else {
            failure = DirectVideoError.responseTooLarge; dataTask.cancel(); return
        }
        data.append(chunk)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            continuation = nil; data = Data()
            lock.lock(); self.task = nil; lock.unlock()
            session.invalidateAndCancel()
        }
        do {
            if let failure { throw failure }
            if let error { throw error }
            guard let response else { throw DirectVideoError.invalidResponse }
            if response.statusCode == 404 && allowMissing { continuation?.yield(Data()); continuation?.finish(); return }
            let json = response.mimeType?.lowercased() == "application/json"
            if response.statusCode == 403 && !json { throw DirectVideoError.edgeDenied }
            if response.statusCode == 409, json,
               let object = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
               let issue = object["error"] as? [String:Any], issue["code"] as? String == "negotiation_in_progress" {
                throw DirectVideoError.negotiationInProgress
            }
            guard (200...299).contains(response.statusCode) else { throw DirectVideoError.api(response.statusCode) }
            guard json || response.statusCode == 204 else { throw DirectVideoError.invalidResponse }
            continuation?.yield(data); continuation?.finish()
        } catch { continuation?.finish(throwing: error) }
    }
}
