import CoreImage
import CryptoKit
import Foundation
import Metal

actor MenuRetinaEnhancer {
    private lazy var context: CIContext? = MTLCreateSystemDefaultDevice().map {
        CIContext(mtlDevice: $0, options: [.cacheIntermediates: false])
    }

    private var previousSource: CGImage?
    private var previousDigest: SHA256.Digest?
    private var previousResult: CGImage?
    private(set) var cacheHits = 0
    private(set) var renders = 0

    func enhance(_ source: CGImage) -> CGImage? {
        guard source.width == 960, source.height == 640 else { return nil }
        if source === previousSource, let previousResult {
            cacheHits += 1
            return previousResult
        }
        // The decoder emits immutable pixel buffers. Include their layout in the digest.
        guard let bytes = source.dataProvider?.data else { return nil }
        var fingerprint = SHA256()
        fingerprint.update(data: bytes as Data)
        let layout = [source.width, source.height, source.bytesPerRow, source.bitsPerPixel,
                      Int(source.bitmapInfo.rawValue), Int(source.renderingIntent.rawValue)]
        layout.withUnsafeBytes { fingerprint.update(bufferPointer: $0) }
        if let profile = source.colorSpace?.copyICCData() { fingerprint.update(data: profile as Data) }
        let digest = fingerprint.finalize()
        if digest == previousDigest, let previousResult {
            previousSource = source
            cacheHits += 1
            return previousResult
        }

        guard let context else { return nil }
        let input = CIImage(cgImage: source)
        let cleaned = input.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": 0.015, kCIInputSharpnessKey: 0.45
        ]).cropped(to: input.extent)
        let larger = cleaned.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: 2.0, kCIInputAspectRatioKey: 1.0
        ])
        let sharpened = larger.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
            kCIInputRadiusKey: 0.75, kCIInputIntensityKey: 0.28
        ]).cropped(to: larger.extent)
        guard let result = context.createCGImage(sharpened, from: larger.extent),
              result.width == 1920, result.height == 1280 else { return nil }
        previousSource = source
        previousDigest = digest
        previousResult = result
        renders += 1
        return result
    }
}
