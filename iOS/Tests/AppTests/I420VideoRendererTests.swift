import XCTest
import CoreVideo
@preconcurrency import WebRTC
@testable import TE0950Vision

final class I420VideoRendererTests: XCTestCase {
    private func frame(width: Int = 34, height: Int = 18, timestamp: Int64 = 10) throws -> RTCVideoFrame {
        var pixels: CVPixelBuffer?
        let attributes = [kCVPixelBufferBytesPerRowAlignmentKey: 128] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &pixels), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixels)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let y = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let uv = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for row in 0..<height {
            for x in 0..<width { y[row * yStride + x] = UInt8(16 + x + row % 10) }
        }
        for row in 0..<(height / 2) {
            for x in stride(from: 0, to: width, by: 2) {
                uv[row * uvStride + x] = 80; uv[row * uvStride + x + 1] = 190
            }
        }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._90, timeStampNs: timestamp)
        frame.timeStamp = 12345
        return frame
    }

    func testStridedNV12ConversionPreservesPixelsMetadataAndResolution() throws {
        for (width, height) in [(34, 18), (64, 32)] {
            let input = try frame(width: width, height: height)
            let converted = I420VideoRenderer.planarFrame(input)
            XCTAssertFalse(converted.buffer is RTCCVPixelBuffer)
            XCTAssertEqual(converted.width, Int32(width)); XCTAssertEqual(converted.height, Int32(height))
            XCTAssertEqual(converted.rotation, ._90)
            XCTAssertEqual(converted.timeStampNs, input.timeStampNs); XCTAssertEqual(converted.timeStamp, 12345)
            let planar = converted.buffer.toI420()
            for y in 0..<height {
                for x in 0..<width { XCTAssertEqual(planar.dataY[y * Int(planar.strideY) + x], UInt8(16 + x + y % 10)) }
            }
            for y in 0..<(height / 2) {
                for x in 0..<(width / 2) {
                    XCTAssertEqual(planar.dataU[y * Int(planar.strideU) + x], 80)
                    XCTAssertEqual(planar.dataV[y * Int(planar.strideV) + x], 190)
                }
            }
        }
    }

    func testOrderingClearAndDeactivation() throws {
        let sink = FrameSink(), adapter = I420VideoRenderer(target: FrameSink())
        adapter.deactivate() // An expired weak target must also be safe.
        let renderer = I420VideoRenderer(target: sink)
        renderer.renderFrame(try frame(timestamp: 20))
        renderer.renderFrame(try frame(timestamp: 10))
        XCTAssertEqual(sink.read().timestamps, [20])
        renderer.renderFrame(nil)
        renderer.renderFrame(try frame(timestamp: 1))
        XCTAssertEqual(sink.read().timestamps, [20, 1])
        XCTAssertEqual(sink.read().clears, 1)
        renderer.deactivate()
        renderer.renderFrame(try frame(timestamp: 30)); renderer.renderFrame(nil)
        XCTAssertEqual(sink.read().timestamps, [20, 1]); XCTAssertEqual(sink.read().clears, 1)
    }

    func testConversionFinishingAfterClearOrDetachCannotReachView() throws {
        for detach in [false, true] {
            let sink = FrameSink(), entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            let renderer = I420VideoRenderer(target: sink) { frame in
                entered.signal(); _ = resume.wait(timeout: .now() + 3)
                return I420VideoRenderer.planarFrame(frame)
            }
            let input = SendableFrame(try frame())
            DispatchQueue.global().async { renderer.renderFrame(input.frame); finished.signal() }
            XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
            if detach { renderer.deactivate() } else { renderer.renderFrame(nil) }
            resume.signal()
            XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(sink.read().timestamps, [])
            XCTAssertEqual(sink.read().clears, detach ? 0 : 1)
        }
    }

    func testProbeReportsDecodedRangeAndFormatWithoutRetainingPixels() throws {
        let probe = FrameProbe()
        probe.renderFrame(try frame())
        let value = probe.snapshot()
        XCTAssertEqual(value.decodedLumaMinimum, 16)
        XCTAssertEqual(value.decodedLumaMaximum, 58)
        XCTAssertEqual(value.decodedBufferFormat, "CV-NV12-video")
        XCTAssertEqual(value.frames, 1)
    }
}

private final class SendableFrame: @unchecked Sendable {
    let frame: RTCVideoFrame
    init(_ frame: RTCVideoFrame) { self.frame = frame }
}

private final class FrameSink: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var timestamps: [Int64] = []
    private var clears = 0
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        lock.lock(); defer { lock.unlock() }
        if let frame { timestamps.append(frame.timeStampNs) } else { clears += 1 }
    }
    func read() -> (timestamps: [Int64], clears: Int) {
        lock.lock(); defer { lock.unlock() }; return (timestamps, clears)
    }
}
