import Foundation
import TE0950Core

/// One reader and one decoder, with a latest-frame-only transport buffer.
/// Cancelling any child cancels the GET and heartbeat. Legacy streams keep their age cap.
@MainActor final class HTTPSRelaySession {
    private var progress: RelayProgress
    private let decoder = FrameDecoder()
    private let renew: (@Sendable (UUID) async throws -> Void)?
    private let now: @Sendable () -> TimeInterval
    private let pause: @Sendable (TimeInterval) async throws -> Void
    init(maximumSeconds: Int, continuity: Bool = false,
         renew: (@Sendable (UUID) async throws -> Void)? = nil,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.renew = renew; self.now = now; self.pause = pause
        progress = RelayProgress(now: now(), maximumSeconds: maximumSeconds, requestedContinuity: continuity)
    }
    func run(stream: AsyncThrowingStream<VisionEvent, Error>,
             shouldRestart: @escaping @MainActor @Sendable () -> Bool,
             onFrame: @escaping @MainActor @Sendable (DecodedFrame, ReceiverSnapshot) -> Void) async throws {
        guard !progress.requestedContinuity || renew != nil else { throw DirectVideoError.invalidDescriptor }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.read(stream: stream, shouldRestart: shouldRestart, onFrame: onFrame) }
            group.addTask { try await self.watch(shouldRestart: shouldRestart) }
            if progress.requestedContinuity { group.addTask { try await self.keepAlive() } }
            defer { group.cancelAll() }
            try await group.next()
        }
    }
    private func read(stream: AsyncThrowingStream<VisionEvent, Error>,
                      shouldRestart: @MainActor @Sendable () -> Bool,
                      onFrame: @MainActor @Sendable (DecodedFrame, ReceiverSnapshot) -> Void) async throws {
        var sample = ReceiverSnapshot()
        sample.codec = "JPEG"; sample.state = .connected
        var lastSampleAt = -TimeInterval.infinity
        var lastPixelSample: UInt64?
        var lastDecodedAt: TimeInterval?
        for try await event in stream {
            try Task.checkCancellation()
            guard case .frame(let frame) = event else { continue }
            try progress.confirm(frame.streamMetadata)
            let probing = now() - lastSampleAt >= 1
            let decoded = try await decoder.decode(frame.jpeg,sampleChanges:probing)
            try Task.checkCancellation()
            let time = now()
            if probing {
                lastSampleAt = time
                if let pixelSample = decoded.pixelSample {
                    if let lastPixelSample, lastPixelSample != pixelSample { sample.changingSamples += 1 }
                    lastPixelSample = pixelSample
                }
            }
            if let lastDecodedAt { sample.largestFrameGapSeconds = max(sample.largestFrameGapSeconds,time - lastDecodedAt) }
            lastDecodedAt = time
            if shouldRestart() { throw DirectVideoError.sourceChanged }
            progress.decoded(at: frame.receivedAt)
            sample.frames = progress.frames; sample.framesDecoded = progress.frames
            sample.frameReceivedAt = frame.receivedAt
            sample.width = decoded.width; sample.height = decoded.height
            sample.bytesReceived += UInt64(frame.jpeg.count)
            onFrame(decoded, sample)
        }
        throw VisionError.disconnected
    }
    private func keepAlive() async throws {
        while progress.streamLeaseID == nil { try await pause(0.1); try Task.checkCancellation() }
        guard let id = progress.streamLeaseID, let renew else { throw DirectVideoError.invalidResponse }
        while true {
            try await pause(20)
            try Task.checkCancellation()
            let started = now()
            do {
                try await renew(id)
                try Task.checkCancellation()
                guard progress.acknowledge(leaseID: id, requestStartedAt: started) else { throw DirectVideoError.leaseExpired }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if let error = error as? DirectVideoError,
                   error == .api(404) || error == .api(409) || error.stopsAutomaticRetries { throw error }
                // A lost or delayed heartbeat cannot extend the bounded local lease.
                try progress.check(now: now())
            }
        }
    }
    private func watch(shouldRestart: @MainActor @Sendable () -> Bool) async throws {
        while true {
            try Task.checkCancellation()
            if shouldRestart() { throw DirectVideoError.sourceChanged }
            try progress.check(now: now())
            try await pause(0.25)
        }
    }
}
