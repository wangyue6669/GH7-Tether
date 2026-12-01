import Foundation
import CoreGraphics
import ImageIO
import GH7TetherCore
/// Platform rendering only. Wire parsing remains the exact shared iOS package source.
public actor MacJPEGDecoder: LiveViewImageDecoding {
    public init() {}
    private var raster: CGImage?
    public func image() -> CGImage? { raster }
    public func decode(_ frame: LiveViewFrame) async throws -> LiveViewDecodedImage {
        try Task.checkCancellation()
        return try autoreleasepool {
            guard !frame.isSimulated, frame.imageData.count > 0, frame.imageData.count <= 1_048_576,
                  let src = CGImageSourceCreateWithData(frame.imageData as CFData, nil), CGImageSourceGetCount(src) == 1,
                  CGImageSourceGetType(src) as String? == "public.jpeg", CGImageSourceGetStatus(src) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else { throw LabError.rejected("未确认完整单张JPEG，禁止marker补救。") }
            let started = ProcessInfo.processInfo.systemUptime
            guard let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0, width <= 8192, height <= 8192, height <= 8_388_608 / width,
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw LabError.rejected("JPEG尺寸或光栅化失败。") }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let pixels = ctx.data, let decoded = ctx.makeImage() else { throw LabError.rejected("没有实际解码像素。") }
            raster = decoded
            return LiveViewDecodedImage(encodedImageData: frame.imageData, width: width, height: height,
                pixelDigest: LabJSON.sha(Data(bytes: pixels, count: width * height * 4)),
                decodeMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000)
        }
    }
}
