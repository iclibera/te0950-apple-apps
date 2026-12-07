import Foundation

public protocol VisionSessionService: Sendable {
    func media() async throws -> MediaDescriptor
    func offer(_ sdp: String) async throws -> WebRTCAnswer
    func keepalive(_ id: UUID) async throws -> KeepaliveReply
    func delete(_ id: UUID) async throws
}

public enum DirectPeerState: String, Codable, Sendable { case starting, connecting, connected, disconnected, failed, securityFailed, closed }

public struct ReceiverSnapshot: Sendable, Codable {
    public var state: DirectPeerState = .starting
    public var frames: UInt64 = 0
    public var changingSamples: UInt64 = 0
    public var decodedLumaMinimum: Int?
    public var decodedLumaMaximum: Int?
    public var decodedBufferFormat: String?
    public var largestFrameGapSeconds: TimeInterval = 0
    public var frameReceivedAt: TimeInterval?
    public var width: Int = 0
    public var height: Int = 0
    public var bytesReceived: UInt64 = 0
    public var framesDecoded: UInt64 = 0
    public var codec = "Unverified"
    public var gathering = "new"
    public var iceState = "new"
    public var dtlsState = "new"
    public var iceChecksSent: UInt64 = 0
    public var iceResponsesReceived: UInt64 = 0
    public var localCandidates = 0
    public var reflexiveIPv4 = 0
    public var reflexiveIPv6 = 0
    public var discoveryErrors: [Int] = []
    public var directCandidateTypes = ""
    public init() {}
}

@MainActor public protocol DirectPeer: AnyObject {
    func makeOffer() async throws -> String
    func applyAnswer(_ sdp: String) async throws
    func snapshot() -> ReceiverSnapshot
    func close()
}

/// A single allocation owns one peer, one keepalive task, and one cleanup path.
/// The caller serializes runs, including waiting for DELETE before reconnecting.
@MainActor public final class DirectSession {
    public private(set) var activeID: UUID?
    public private(set) var deletionSucceeded: Bool?
    /// True only when an offer might have reached the server but no allocation ID returned.
    public private(set) var mayHaveUnknownAllocation = false
    private var peer: (any DirectPeer)?
    private var keeper: Task<Void, Never>?
    private var lease: SessionLease?
    private var keepaliveFailure: Error?
    private let now: @Sendable () -> TimeInterval
    private let pause: @Sendable (TimeInterval) async throws -> Void
    public init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.now = now; self.pause = pause
    }

    public func run(service: any VisionSessionService, descriptor supplied: MediaDescriptor? = nil,
                    establishmentSeconds: TimeInterval = 25,
                    makePeer: @MainActor (MediaDescriptor) throws -> any DirectPeer,
                    onSnapshot: @MainActor (ReceiverSnapshot) -> Void,
                    shouldRestart: @MainActor () -> Bool = { false }) async throws {
        guard peer == nil, activeID == nil else { throw DirectVideoError.negotiation }
        keepaliveFailure = nil; deletionSucceeded = nil; mayHaveUnknownAllocation = false
        do {
            let descriptor: MediaDescriptor
            if let supplied { descriptor = supplied } else { descriptor = try await service.media() }
            try Task.checkCancellation()
            let pc = try makePeer(descriptor); peer = pc
            let offer = try await pc.makeOffer()
            try SDPPolicy.validate(offer, offer: true)
            try Task.checkCancellation()
            let offeredAt = now()
            mayHaveUnknownAllocation = true
            let answer: WebRTCAnswer
            do { answer = try await service.offer(offer) }
            catch {
                // Contract-defined rejections have not allocated a usable session.
                if let failure = error as? DirectVideoError {
                    switch failure {
                    case .api, .negotiationInProgress, .edgeDenied, .redirect: mayHaveUnknownAllocation = false
                    default: break
                    }
                }
                throw error
            }
            mayHaveUnknownAllocation = false
            // Retain the ID before checking cancellation: a known allocation must be deleted.
            activeID = answer.session_id
            lease = SessionLease(id: answer.session_id, now: offeredAt,
                                 leaseSeconds: answer.lease_seconds, maximumSeconds: answer.max_session_seconds)
            try Task.checkCancellation()
            try await pc.applyAnswer(answer.sdp)
            let answeredAt = now()
            let renewable = descriptor.continuity != nil && answer.renewable
            keeper = Task { [weak self] in
                guard let self else { return }
                while !Task.isCancelled {
                    do {
                        try await self.pause(Double(descriptor.keepalive_seconds))
                        try Task.checkCancellation()
                        let started = self.now()
                        let reply = try await service.keepalive(answer.session_id)
                        guard self.activeID == answer.session_id, !Task.isCancelled else { return }
                        self.lease?.acknowledge(requestStartedAt: started)
                        if reply.connection_state == "failed" || reply.ice_state == "failed" {
                            self.keepaliveFailure = DirectVideoError.iceFailed; return
                        }
                        if reply.connection_state == "closed" { self.keepaliveFailure = DirectVideoError.leaseExpired; return }
                    } catch {
                        if Task.isCancelled { return }
                        if let error = error as? DirectVideoError,
                           error == .api(404) || error.stopsAutomaticRetries {
                            self.keepaliveFailure = error == .api(404) ? DirectVideoError.leaseExpired : error
                            return
                        }
                        // A transient lost acknowledgement cannot extend the local lease.
                    }
                }
            }
            var disconnectedAt: TimeInterval?
            while true {
                try Task.checkCancellation()
                let time = now()
                let sample = pc.snapshot(); onSnapshot(sample)
                if let keepaliveFailure { throw keepaliveFailure }
                if lease?.expired(now: time) == true { throw DirectVideoError.leaseExpired }
                if !renewable && lease?.rotationDue(now: time) == true { throw DirectVideoError.rotateSession }
                if shouldRestart() { throw DirectVideoError.sourceChanged }
                if sample.state == .securityFailed { throw DirectVideoError.secureMediaFailed }
                if sample.state == .failed { throw DirectVideoError.iceFailed }
                if sample.state == .closed { throw DirectVideoError.negotiation }
                if sample.state == .disconnected {
                    disconnectedAt = disconnectedAt ?? time
                    if time - disconnectedAt! >= 3 { throw DirectVideoError.iceFailed }
                } else { disconnectedAt = nil }
                if sample.frameReceivedAt == nil && time - answeredAt >= establishmentSeconds {
                    throw sample.state == .connected ? DirectVideoError.mediaUnavailable : DirectVideoError.iceFailed
                }
                if let last = sample.frameReceivedAt, time - last >= 10 { throw DirectVideoError.mediaStalled }
                try await pause(0.25)
            }
        } catch {
            await cleanup(service: service)
            throw error
        }
    }

    private func cleanup(service: any VisionSessionService) async {
        keeper?.cancel()
        await keeper?.value
        keeper = nil
        if let id = activeID {
            // Fresh task is intentionally not cancelled with its departing viewer.
            let deletion = Task { () -> Bool in
                do { try await service.delete(id); return true } catch { return false }
            }
            deletionSucceeded = await deletion.value
        }
        activeID = nil; lease = nil
        peer?.close(); peer = nil
    }
}
