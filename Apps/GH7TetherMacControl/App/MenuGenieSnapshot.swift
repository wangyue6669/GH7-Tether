import CoreGraphics
import Foundation
import MetalKit

enum MenuGenieSnapshot {
    static func render(menu: CGImage, viewport: CGSize, outlet: CGPoint, rect: CGRect,
                       progress: Double, scale: CGFloat) throws -> CGImage {
        try snapshot(image: menu, width: Int(ceil(viewport.width * scale)), height: Int(ceil(viewport.height * scale)),
                     functionName: "menuGenieSnapshot") { encoder in
            var bounds = SIMD4<Float>(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))
            var parameters = SIMD4<Float>(Float(progress), Float(outlet.x), Float(outlet.y), Float(scale))
            encoder.setBytes(&bounds, length: MemoryLayout.size(ofValue: bounds), index: 0)
            encoder.setBytes(&parameters, length: MemoryLayout.size(ofValue: parameters), index: 1)
        }
    }

    static func peaking(image: CGImage, tint: SIMD4<Float>) throws -> CGImage {
        try snapshot(image: image, width: image.width, height: image.height, functionName: "focusPeakingSnapshot") { encoder in
            var value = tint
            value.w = 0.89
            encoder.setBytes(&value, length: MemoryLayout.size(ofValue: value), index: 0)
        }
    }

    private static func snapshot(image: CGImage, width: Int, height: Int, functionName: String,
                                 uniforms: (MTLComputeCommandEncoder) -> Void) throws -> CGImage {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let function = try device.makeDefaultLibrary(bundle: .main).makeFunction(name: functionName) else {
            throw CocoaError(.featureUnsupported)
        }
        let pipeline = try device.makeComputePipelineState(function: function)
        let input = try MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
            .SRGB: false, .origin: MTKTextureLoader.Origin.topLeft
        ])
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                   width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderWrite
        guard let output = device.makeTexture(descriptor: descriptor),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            throw CocoaError(.featureUnsupported)
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        uniforms(encoder)
        let threads = MTLSize(width: pipeline.threadExecutionWidth, height: 4, depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: threads)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? CocoaError(.fileWriteUnknown) }

        let rowBytes = width * 4
        var bytes = Data(count: rowBytes * height)
        bytes.withUnsafeMutableBytes {
            if let address = $0.baseAddress {
                output.getBytes(address, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }
}
