import Foundation
@preconcurrency import WebRTC

/// Keep hardware H264 decoding, but use a single explicit planar format for Metal.
/// Conversion is synchronous: no Task, retained frame queue, or image history.
final class I420VideoRenderer: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private weak var target: (any RTCVideoRenderer)?
    private var active = true
    private var generation: UInt64 = 0
    private var lastTimestamp: Int64?
    private let normalize: @Sendable (RTCVideoFrame) -> RTCVideoFrame

    init(target: any RTCVideoRenderer,
         normalize: @escaping @Sendable (RTCVideoFrame) -> RTCVideoFrame = I420VideoRenderer.planarFrame) {
        self.target = target
        self.normalize = normalize
    }

    static func planarFrame(_ frame: RTCVideoFrame) -> RTCVideoFrame {
        let result = RTCVideoFrame(buffer: frame.buffer.toI420(), rotation: frame.rotation,
                                   timeStampNs: frame.timeStampNs)
        result.timeStamp = frame.timeStamp
        return result
    }

    func setSize(_ size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        if active { target?.setSize(size) }
    }

    func renderFrame(_ frame: RTCVideoFrame?) {
        lock.lock()
        guard active else { lock.unlock(); return }
        guard let frame else {
            generation &+= 1; lastTimestamp = nil
            target?.renderFrame(nil)
            lock.unlock(); return
        }
        let capturedGeneration = generation
        lock.unlock()
        let converted = normalize(frame)
        lock.lock(); defer { lock.unlock() }
        // A clear, track replacement, or newer frame may have won during conversion.
        guard active, capturedGeneration == generation,
              lastTimestamp == nil || converted.timeStampNs > lastTimestamp! else { return }
        lastTimestamp = converted.timeStampNs
        target?.renderFrame(converted)
    }

    func deactivate() {
        lock.lock(); defer { lock.unlock() }
        active = false; generation &+= 1; target = nil
    }
}
