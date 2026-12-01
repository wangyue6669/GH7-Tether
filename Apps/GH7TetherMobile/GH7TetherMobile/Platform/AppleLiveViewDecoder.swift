import Foundation
import ImageIO
import CoreGraphics
import CryptoKit
import Darwin

/// Immutable decoded raster. CGImage is retained, never mutated after creation.
struct LiveViewDisplayImage: @unchecked Sendable {
    let image: CGImage
    let pixelDigest: String
    let receivedAt: Date
}

/// Runs on its own executor, not MainActor. Only one decoded display image is retained.
actor AppleLiveViewDecoder: LiveViewImageDecoding {
    private var latest: LiveViewDisplayImage?
    private let maximumPixels = 8_388_608

    func decode(_ frame: LiveViewFrame) async throws -> LiveViewDecodedImage {
        try Task.checkCancellation()
        guard !frame.isSimulated, frame.imageData.count > 0, frame.imageData.count <= 1_048_576 else {
            throw GH7CameraError.malformed("没有有界真实编码图像候选。")
        }
        let began = ProcessInfo.processInfo.systemUptime
        return try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(frame.imageData as CFData, nil),
                  CGImageSourceGetCount(source) == 1,
                  CGImageSourceGetType(source) as String? == "public.jpeg",
                  CGImageSourceGetStatus(source) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw GH7CameraError.malformed("ImageIO 未确认完整单张 JPEG；不会仅依据 JPEG 标记判成功。")
            }
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0, width <= 8_192, height <= 8_192,
                  height <= maximumPixels / width else {
                throw GH7CameraError.malformed("图像尺寸缺失或超出当前取景解码预算。")
            }
            let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true, kCGImageSourceShouldCache: true]
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary),
                  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
                throw GH7CameraError.malformed("JPEG 完整像素解码失败。")
            }
            // Force actual rasterization off the UI thread; UIImage will not lazily decode again.
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let pixels = context.data, let raster = context.makeImage() else {
                throw GH7CameraError.malformed("没有可显示的完整解码像素。")
            }
            let digest = SHA256.hash(data: Data(bytes: pixels, count: width * height * 4)).map { String(format: "%02x", $0) }.joined()
            latest = LiveViewDisplayImage(image: raster, pixelDigest: digest, receivedAt: frame.receivedAt)
            return LiveViewDecodedImage(encodedImageData: frame.imageData, width: width, height: height,
                pixelDigest: digest, decodeMilliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1000,
                residentMemoryBytes: Self.memoryFootprint(), receivedAt: frame.receivedAt)
        }
    }

    func displayImage(matching digest: String) -> LiveViewDisplayImage? {
        latest?.pixelDigest == digest ? latest : nil
    }
    func clear() { latest = nil }

    private static func memoryFootprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}
