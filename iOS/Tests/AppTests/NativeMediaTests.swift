import XCTest
import CoreVideo
@preconcurrency import WebRTC
@testable import TE0950Vision
import TE0950Core

/// Local libwebrtc peers with generated pixels. This is explicitly NOT board acceptance.
@MainActor final class NativeMediaTests: XCTestCase {
    func testRealH264DecodeChangingPixelsResolutionAndStall() async throws {
        let data = Data(#"{"schema":"te0950.vision-media.v1","transport":"webrtc-direct","offer_path":"/api/v1/vision/webrtc/sessions","ice_servers":[{"urls":["stun:stun.cloudflare.com:3478"]}],"video_codec":"H264","max_viewers":2,"keepalive_seconds":20,"lease_seconds":75,"max_session_seconds":1800,"paid_relay":false}"#.utf8)
        let receiver = try WebRTCPeer(descriptor: MediaDescriptor.decode(data), ipv4Only: true, discoveryServersForTesting: [])
        defer { receiver.close() }
        let factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
        let config = RTCConfiguration(); config.sdpSemantics = .unifiedPlan; config.iceServers = []
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let sender = try XCTUnwrap(factory.peerConnection(with: config, constraints: constraints, delegate: nil))
        RTCSetMinDebugLogLevel(.none)
        defer { sender.close() }
        let source = factory.videoSource()
        let capturer = RTCVideoCapturer(delegate: source) // Generated buffers only; no camera device.
        let track = factory.videoTrack(with: source, trackId: "generated-test-video")
        _ = sender.add(track, streamIds: ["generated-test-stream"])
        let transceiver = try XCTUnwrap(sender.transceivers.first)
        let h264 = factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs.filter { $0.name == "H264" }
        try transceiver.setCodecPreferences(h264, error: ())
        let offer = try await receiver.makeOffer()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            sender.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer)) { error in
                if error == nil { c.resume() } else { c.resume(throwing: DirectVideoError.negotiation) }
            }
        }
        let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { c in
            sender.answer(for: constraints) { value, _ in
                if let value { c.resume(returning: value) } else { c.resume(throwing: DirectVideoError.negotiation) }
            }
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            sender.setLocalDescription(answer) { error in
                if error == nil { c.resume() } else { c.resume(throwing: DirectVideoError.negotiation) }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while sender.iceGatheringState != .complete && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(sender.iceGatheringState, .complete)
        try await receiver.applyAnswer(try XCTUnwrap(sender.localDescription?.sdp))
        var ordinal: Int64 = 1
        for (width, height) in [(640, 360), (320, 240)] {
            source.adaptOutputFormat(toWidth: Int32(width), height: Int32(height), fps: 15)
            for index in 0..<45 {
                var buffer: CVPixelBuffer?
                XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                    kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer), kCVReturnSuccess)
                let pixels = try XCTUnwrap(buffer)
                CVPixelBufferLockBaseAddress(pixels, [])
                for plane in 0..<CVPixelBufferGetPlaneCount(pixels) {
                    let address = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(pixels, plane))
                    memset(address, plane == 0 ? Int32(30 + (index % 10) * 20) : 128,
                           CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane))
                }
                CVPixelBufferUnlockBaseAddress(pixels, [])
                let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                          timeStampNs: ordinal * 66_666_667)
                ordinal += 1
                source.capturer(capturer, didCapture: frame)
                _ = receiver.snapshot()
                try await Task.sleep(for: .milliseconds(67))
            }
            let sample = receiver.snapshot()
            XCTAssertGreaterThan(sample.frames, 10)
            XCTAssertEqual(sample.width, width); XCTAssertEqual(sample.height, height)
            XCTAssertEqual(sample.codec, "H264")
        }
        let before = receiver.snapshot()
        XCTAssertGreaterThan(before.changingSamples, 0)
        XCTAssertGreaterThan(before.largestFrameGapSeconds,0)
        XCTAssertLessThan(before.largestFrameGapSeconds,2)
        XCTAssertGreaterThan(before.framesDecoded, 0)
        XCTAssertGreaterThan(before.bytesReceived, 0)
        XCTAssertEqual(before.dtlsState, "connected")
        XCTAssertGreaterThan(before.iceResponsesReceived, 0)
        XCTAssertTrue(["connected", "completed"].contains(before.iceState))
        try await Task.sleep(for: .milliseconds(400))
        let stopped = receiver.snapshot()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(receiver.snapshot().frameReceivedAt, stopped.frameReceivedAt)
        receiver.close(); XCTAssertEqual(receiver.snapshot().state, .closed)
    }
}
