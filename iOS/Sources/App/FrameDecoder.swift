import Foundation
import ImageIO
import CoreGraphics
import TE0950Core

struct DecodedFrame: @unchecked Sendable {
    let image: CGImage
    let width: Int
    let height: Int
    let pixelSample: UInt64?
}

actor FrameDecoder {
    func decode(_ data: Data, sampleChanges: Bool = false) throws -> DecodedFrame {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 8192, height <= 8192,
              width * height <= 16_777_216,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            throw VisionError.protocolViolation("JPEG cannot be decoded or exceeds the pixel limit")
        }
        return DecodedFrame(image: image, width: width, height: height,
                            pixelSample:sampleChanges ? sample(image) : nil)
    }
    /// A 192-byte grayscale change probe, not recognition. Only a change count is persisted.
    private func sample(_ image: CGImage) -> UInt64? {
        var pixels = [UInt8](repeating:0,count:16 * 12)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data:bytes.baseAddress,width:16,height:12,bitsPerComponent:8,
                bytesPerRow:16,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return nil }
            context.interpolationQuality = .low
            context.draw(image,in:CGRect(x:0,y:0,width:16,height:12))
            return bytes.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        }
    }
}
