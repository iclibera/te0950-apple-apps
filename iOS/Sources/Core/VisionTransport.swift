import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum VisionEvent: Sendable { case frame(JPEGFrame), state(VisionState) }

public struct VisionTransport: Sendable {
    public init() {}
    public func stream(endpoint: ServerEndpoint, key: String, limits: MJPEGLimits = .legacy, clientID: UUID? = nil,
                       path: String = "/api/v1/vision/stream.mjpeg", continuity: Bool = false) throws -> AsyncThrowingStream<VisionEvent, Error> {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), path.utf8.count <= 192,
              path.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,47,95].contains($0) }),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !continuity || clientID != nil else { throw VisionError.invalidURL }
        var request = try endpoint.request(path: String(path.dropFirst()), key: key)
        if continuity { request.setValue("lease-v1", forHTTPHeaderField: "X-Vision-Continuity") }
        if let clientID { request.setValue(clientID.uuidString.lowercased(), forHTTPHeaderField: "X-Vision-Client-ID") }
        return RequestOperation.events(request: request, video: true, limits: limits, expectsContinuity: continuity)
    }
    public func state(endpoint: ServerEndpoint, key: String) async throws -> VisionState {
        let request = try endpoint.request(path: "api/v1/vision/state", key: key)
        for try await event in RequestOperation.events(request: request, video: false) {
            if case .state(let state) = event { return state }
        }
        try Task.checkCancellation()
        throw VisionError.invalidResponse
    }
}

/// Parsing and delegate-owned state stay on one serial queue; cancellation is locked.
/// Video uses URLSessionStreamTask to avoid CFNetwork's automatic multipart decoder.
final class RequestOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let video: Bool
    private let expectsContinuity: Bool
    private var wire: HTTPVideoParser
    private let work = DispatchQueue(label: "vision.multipart.serial")
    private var body = Data()
    private var failure: Error?
    private var finished = false
    private var continuation: AsyncThrowingStream<VisionEvent, Error>.Continuation?
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var session: URLSession?
    private var cancelled = false

    private init(video: Bool, limits: MJPEGLimits, expectsContinuity: Bool) { self.video = video; self.expectsContinuity = expectsContinuity; self.wire = HTTPVideoParser(limits: limits, expectsContinuity: expectsContinuity) }
    static func events(request: URLRequest, video: Bool, limits: MJPEGLimits = .legacy, expectsContinuity: Bool = false) -> AsyncThrowingStream<VisionEvent, Error> {
        let operation = RequestOperation(video: video, limits: limits, expectsContinuity: expectsContinuity)
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            operation.continuation = continuation
            continuation.onTermination = { @Sendable _ in operation.cancel() }
            operation.work.async { operation.start(request: request) }
        }
    }

    private func start(request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = video ? 10 : 5
        // Healthy explicitly leased media has no resource-age deadline. Its
        // reads, decoded-frame watchdog, lease and cancellation stay bounded.
        config.timeoutIntervalForResource = video ? (expectsContinuity ? .infinity : 24 * 60 * 60) : 6
        #if !os(Linux)
        config.waitsForConnectivity = false
        #endif
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        queue.underlyingQueue = work
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        let task: URLSessionTask
        #if !os(Linux)
        if video, let url = request.url, let rawHost = url.host {
            let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let secure = url.scheme == "https"
            let stream = session.streamTask(withHostName: host, port: url.port ?? (secure ? 443 : 80))
            task = stream
            if secure { stream.startSecureConnection() }
            let authority = (host.contains(":") ? "[\(host)]" : host) + (url.port.map { ":\($0)" } ?? "")
            // Validated rooted path; credentials only in the Authorization header.
            let clientHeader = request.value(forHTTPHeaderField: "X-Vision-Client-ID").map { "X-Vision-Client-ID: \($0)\r\n" } ?? ""
            let continuityHeader = request.value(forHTTPHeaderField: "X-Vision-Continuity") == "lease-v1" ? "X-Vision-Continuity: lease-v1\r\n" : ""
            let wirePath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
            let headers = "GET \(wirePath) HTTP/1.1\r\nHost: \(authority)\r\nAuthorization: \(request.value(forHTTPHeaderField: "Authorization") ?? "")\r\nUser-Agent: TE0950-Vision/1.0\r\n\(clientHeader)\(continuityHeader)Accept: multipart/x-mixed-replace\r\nAccept-Encoding: identity\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            stream.write(Data(headers.utf8), timeout: 10) { [self] error in
                work.async { [self] in
                    if let error { finish(session: session, error: error) }
                    else { read(stream, session: session) }
                }
            }
        } else { task = session.dataTask(with: request) }
        #else
        task = session.dataTask(with: request)
        #endif
        lock.lock()
        self.session = session
        self.task = task
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { task.cancel() } else { task.resume() }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    #if !os(Linux)
    private func read(_ stream: URLSessionStreamTask, session: URLSession) {
        guard !finished else { return }
        stream.readData(ofMinLength: 1, maxLength: 64 * 1024, timeout: 25) { [self] data, eof, error in
            work.async { [self] in
            guard !finished else { return }
            do {
                if let data, let frame = try wire.feed(data) { continuation?.yield(.frame(frame)) }
                if let error { throw error }
                if eof { throw VisionError.disconnected }
                read(stream, session: session)
            } catch { finish(session: session, error: error) }
            }
        }
    }
    #endif

    // Default system trust validation, including hostname checks; no trust bypass.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        failure = VisionError.redirect
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard failure == nil else { throw VisionError.redirect }
            guard let http = response as? HTTPURLResponse else { throw VisionError.invalidResponse }
            guard http.statusCode == 200 else { throw VisionError.http(http.statusCode) }
            guard !video, http.mimeType?.lowercased() == "application/json" else { throw VisionError.invalidResponse }
            if http.expectedContentLength > 64 * 1024 { throw VisionError.oversizedState }
            completionHandler(.allow)
        } catch { failure = error; completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard body.count + data.count <= 64 * 1024 else {
            failure = VisionError.oversizedState
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if video {
            finish(session: session, error: failure ?? error ?? VisionError.disconnected)
        } else if let error = failure ?? error {
            finish(session: session, error: error)
        } else {
            do {
                continuation?.yield(.state(try VisionState.decode(body)))
                finish(session: session, error: nil)
            } catch { finish(session: session, error: error) }
        }
    }

    private func finish(session: URLSession, error: Error?) {
        guard !finished else { return }
        finished = true
        if let error {
            // StreamTask exposes POSIX errors directly on iOS, unlike dataTask.
            let raw = error as NSError
            var normalized: Error = error
            #if canImport(Darwin)
            if raw.domain == NSPOSIXErrorDomain {
                switch raw.code {
                case Int(ETIMEDOUT): normalized = URLError(.timedOut)
                case Int(ECONNREFUSED): normalized = URLError(.cannotConnectToHost)
                case Int(ECONNRESET), Int(ENETDOWN), Int(EPIPE): normalized = URLError(.networkConnectionLost)
                default: break
                }
            }
            #endif
            continuation?.finish(throwing: normalized)
        }
        else { continuation?.finish() }
        continuation = nil
        body = Data()
        wire = HTTPVideoParser()
        lock.lock()
        task = nil
        self.session = nil
        lock.unlock()
        session.invalidateAndCancel()
    }
}
