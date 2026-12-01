import Accelerate
import Combine
import CoreGraphics
import Foundation
import Metal
import MetalKit

struct CinemaHistogram: Equatable, Sendable {
    enum Backend: String, Sendable {
        case cpu, metal
    }

    static let binCount = 48
    static let waveformColumns = 640
    static let waveformLevels = 256
    fileprivate static let maximumRows = 360
    fileprivate static let rasterPixels = waveformColumns * waveformLevels
    private static let emptyWaveform = [UInt8](repeating: 0, count: rasterPixels)
    private static let intensityForHits = (0...maximumRows).map { hits in
        UInt8((min(1, log2(1 + Float(hits) * 2) / 8.5) * 255).rounded())
    }

    let red: [UInt]
    let green: [UInt]
    let blue: [UInt]
    let luminance: [UInt]
    /// Logarithmic hit intensity, row-major from luma 0 at the bottom to 255 at the top.
    let waveformLuma: [UInt8]
    let waveformClipped: Bool
    let backend: Backend
    private let waveformRaster: CGImage?

    init(red: [UInt], green: [UInt], blue: [UInt], luminance: [UInt],
         waveformLuma: [UInt8]? = nil, waveformClipped: Bool = false) {
        let density = waveformLuma.flatMap { $0.count == Self.rasterPixels ? $0 : nil } ?? Self.emptyWaveform
        self.init(red: red, green: green, blue: blue, luminance: luminance, density: density,
                  clipped: waveformClipped, raster: Self.makeRaster(Self.renderWaveform(density)), backend: .cpu)
    }

    private init(red: [UInt], green: [UInt], blue: [UInt], luminance: [UInt], density: [UInt8],
                 clipped: Bool, raster: CGImage?, backend: Backend) {
        self.red = red
        self.green = green
        self.blue = blue
        self.luminance = luminance
        self.waveformLuma = density
        self.waveformClipped = clipped
        self.waveformRaster = raster
        self.backend = backend
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.red == rhs.red && lhs.green == rhs.green && lhs.blue == rhs.blue &&
            lhs.luminance == rhs.luminance && lhs.waveformLuma == rhs.waveformLuma &&
            lhs.waveformClipped == rhs.waveformClipped
    }

    func waveformImage() -> CGImage? { waveformRaster }

    static func measure(_ frame: CGImage, sampleWidth: Int = waveformColumns, preferMetal: Bool = true) -> Self? {
        guard (1...waveformColumns).contains(sampleWidth), frame.width > 0, frame.height > 0 else { return nil }
        let width = min(sampleWidth, frame.width)
        let height = min(maximumRows, max(1, Int((Double(frame.height) * Double(width) / Double(frame.width)).rounded())))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let histograms = pixels.withUnsafeMutableBytes { buffer -> [[UInt]]? in
            guard let base = buffer.baseAddress, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.interpolationQuality = .low
            context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
            var image = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                      rowBytes: width * 4)
            var samples = [vImagePixelCount](repeating: 0, count: 4 * 256)
            let status = samples.withUnsafeMutableBufferPointer { target in
                guard let first = target.baseAddress else { return vImage_Error(kvImageNullPointerArgument) }
                var planes: [UnsafeMutablePointer<vImagePixelCount>?] = (0..<4).map { first + $0 * 256 }
                return vImageHistogramCalculation_ARGB8888(&image, &planes, vImage_Flags(kvImageNoFlags))
            }
            guard status == kvImageNoError else { return nil }
            return (1...3).map { channel in compress(samples[(channel * 256)..<((channel + 1) * 256)]) }
        }
        guard let histograms else { return nil }
        let metalResult = preferMetal ? MetalWaveformScope.shared?.measure(pixels, width: width, height: height) : nil
        let waveform = metalResult ?? measureCPU(pixels, width: width, height: height)
        let clipped = waveform.levelTotals[253...255].reduce(0, +)
        return Self(red: histograms[0], green: histograms[1], blue: histograms[2],
                    luminance: compress(waveform.levelTotals), density: waveform.density,
                    clipped: clipped >= 12 || UInt64(clipped) * 10_000 >= UInt64(width * height * 35),
                    raster: makeRaster(waveform.rgba), backend: metalResult == nil ? .cpu : .metal)
    }

    private static func compress<S: Sequence>(_ samples: S) -> [UInt] where S.Element: BinaryInteger {
        var bins = [UInt](repeating: 0, count: binCount)
        for (index, count) in samples.enumerated() { bins[index * binCount / 256] += UInt(count) }
        return bins
    }

    private static func measureCPU(_ pixels: [UInt8], width: Int, height: Int) -> WaveformResult {
        var counts = [UInt16](repeating: 0, count: width * waveformLevels)
        var totals = [UInt32](repeating: 0, count: waveformLevels)
        counts.withUnsafeMutableBufferPointer { hits in
            totals.withUnsafeMutableBufferPointer { levels in
                pixels.withUnsafeBufferPointer { argb in
                    for row in 0..<height {
                        var offset = row * width * 4 + 1
                        for x in 0..<width {
                            let luma = (54 * Int(argb[offset]) + 183 * Int(argb[offset + 1]) + 19 * Int(argb[offset + 2])) >> 8
                            hits[luma * width + x] += 1
                            levels[luma] += 1
                            offset += 4
                        }
                    }
                }
            }
        }
        var density = [UInt8](repeating: 0, count: rasterPixels)
        let sourceColumns = (0..<waveformColumns).map { $0 * width / waveformColumns }
        for level in 0..<waveformLevels {
            let row = level * waveformColumns
            for x in 0..<waveformColumns {
                density[row + x] = intensityForHits[Int(counts[level * width + sourceColumns[x]])]
            }
        }
        return WaveformResult(density: density, rgba: renderWaveform(density), levelTotals: totals)
    }

    private static func renderWaveform(_ density: [UInt8]) -> Data {
        var rgba = [UInt32](repeating: 0xFF00_0000, count: rasterPixels)
        for level in 0..<waveformLevels {
            let row = level * waveformColumns
            let imageRow = (waveformLevels - 1 - level) * waveformColumns
            let (red, green, blue) = level >= 253 ? (255, 78, 68) : (248, 250, 255)
            for x in 0..<waveformColumns {
                let intensity = Int(density[row + x])
                guard intensity > 0 else { continue }
                let r = UInt32((red * intensity + 127) / 255)
                let g = UInt32((green * intensity + 127) / 255)
                let b = UInt32((blue * intensity + 127) / 255)
                rgba[imageRow + x] = (0xFF00_0000 | b << 16 | g << 8 | r).littleEndian
            }
        }
        return rgba.withUnsafeBytes { Data($0) }
    }

    private static func makeRaster(_ rgba: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: waveformColumns, height: waveformLevels, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: waveformColumns * 4, space: space,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

private struct WaveformResult {
    let density: [UInt8]
    let rgba: Data
    let levelTotals: [UInt32]
}

private final class MetalWaveformScope: @unchecked Sendable {
    // This is initialized on the measurement worker only when the Metal path is requested.
    static let shared = MetalWaveformScope()

    private let queue: MTLCommandQueue
    private let accumulate: MTLComputePipelineState
    private let resolve: MTLComputePipelineState
    private let input: MTLBuffer
    private let counts: MTLBuffer
    private let density: MTLBuffer
    private let rgba: MTLBuffer
    private let totals: MTLBuffer
    private let lock = NSLock()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = MobileMetalLibrary.load("WaveformScope", requiring: "waveformAccumulate", device: device),
              let accumulate = library.makeFunction(name: "waveformAccumulate"),
              let resolve = library.makeFunction(name: "waveformResolve"),
              let accumulatePipeline = try? device.makeComputePipelineState(function: accumulate),
              let resolvePipeline = try? device.makeComputePipelineState(function: resolve),
              let queue = device.makeCommandQueue(),
              let input = device.makeBuffer(length: CinemaHistogram.waveformColumns * CinemaHistogram.maximumRows * 4,
                                            options: .storageModeShared),
              let counts = device.makeBuffer(length: CinemaHistogram.rasterPixels * 4, options: .storageModePrivate),
              let density = device.makeBuffer(length: CinemaHistogram.rasterPixels, options: .storageModeShared),
              let rgba = device.makeBuffer(length: CinemaHistogram.rasterPixels * 4, options: .storageModeShared),
              let totals = device.makeBuffer(length: CinemaHistogram.waveformLevels * 4, options: .storageModeShared) else { return nil }
        self.queue = queue
        self.accumulate = accumulatePipeline
        self.resolve = resolvePipeline
        self.input = input
        self.counts = counts
        self.density = density
        self.rgba = rgba
        self.totals = totals
    }

    func measure(_ pixels: [UInt8], width: Int, height: Int) -> WaveformResult? {
        lock.lock()
        defer { lock.unlock() }
        pixels.withUnsafeBufferPointer { source in
            if let baseAddress = source.baseAddress {
                input.contents().copyMemory(from: baseAddress, byteCount: source.count)
            }
        }
        guard let command = queue.makeCommandBuffer(),
              let reset = command.makeBlitCommandEncoder() else { return nil }
        reset.fill(buffer: counts, range: 0..<counts.length, value: 0)
        reset.endEncoding()

        var sampleWidth = UInt32(width)
        guard let counter = command.makeComputeCommandEncoder() else { return nil }
        counter.setComputePipelineState(accumulate)
        counter.setBuffer(input, offset: 0, index: 0)
        counter.setBuffer(counts, offset: 0, index: 1)
        counter.setBytes(&sampleWidth, length: MemoryLayout<UInt32>.size, index: 2)
        Self.dispatch(counter, pipeline: accumulate, width: width, height: height)
        counter.endEncoding()

        guard let renderer = command.makeComputeCommandEncoder() else { return nil }
        renderer.setComputePipelineState(resolve)
        renderer.setBuffer(counts, offset: 0, index: 0)
        renderer.setBuffer(density, offset: 0, index: 1)
        renderer.setBuffer(rgba, offset: 0, index: 2)
        renderer.setBuffer(totals, offset: 0, index: 3)
        renderer.setBytes(&sampleWidth, length: MemoryLayout<UInt32>.size, index: 4)
        Self.dispatch(renderer, pipeline: resolve, width: CinemaHistogram.waveformColumns, height: CinemaHistogram.waveformLevels)
        renderer.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }

        let densityBytes = UnsafeBufferPointer(start: density.contents().assumingMemoryBound(to: UInt8.self),
                                               count: CinemaHistogram.rasterPixels)
        let levelTotals = UnsafeBufferPointer(start: totals.contents().assumingMemoryBound(to: UInt32.self),
                                              count: CinemaHistogram.waveformLevels)
        return WaveformResult(density: Array(densityBytes), rgba: Data(bytes: rgba.contents(), count: rgba.length),
                              levelTotals: Array(levelTotals))
    }

    private static func dispatch(_ encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState,
                                 width: Int, height: Int) {
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 4, depth: 1))
    }
}

struct CinemaWaveformQueue<Frame> {
    private var pending: Frame?
    private var isMeasuring = false

    mutating func submit(_ frame: Frame) -> Frame? {
        guard !isMeasuring else {
            pending = frame
            return nil
        }
        isMeasuring = true
        return frame
    }

    mutating func complete() -> Frame? {
        let next = pending
        pending = nil
        isMeasuring = next != nil
        return next
    }

    mutating func discardPending() { pending = nil }
}

private enum MobileMetalLibrary {
    static func load(_ sourceName: String, requiring function: String, device: MTLDevice) -> MTLLibrary? {
        if let compiled = try? device.makeDefaultLibrary(bundle: .main), compiled.makeFunction(name: function) != nil {
            return compiled
        }
        guard let url = Bundle.main.url(forResource: sourceName, withExtension: "metal"),
              var source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        if sourceName == "FocusPeaking" {
            // The pure compute kernel shares the Sobel filter with the shipped SwiftUI stitchable shader.
            // A source build only needs the compute entry point and has no SwiftUI SDK headers.
            source = source.replacingOccurrences(of: "#include <SwiftUI/SwiftUI_Metal.h>", with: "")
            if let start = source.range(of: "[[ stitchable ]]"),
               let end = source.range(of: "// Offline readback", range: start.lowerBound..<source.endIndex) {
                source.removeSubrange(start.lowerBound..<end.lowerBound)
            }
        }
        return try? device.makeLibrary(source: source, options: nil)
    }
}

enum MobilePeaking {
    static func apply(to image: CGImage, tint: SIMD4<Float> = SIMD4(0.96, 0.77, 0.26, 0.89)) -> CGImage? {
        processor?.apply(to: image, tint: tint)
    }

    private static let processor = Processor()

    private final class Processor: @unchecked Sendable {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLComputePipelineState

        init?() {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue(),
                  let library = MobileMetalLibrary.load("FocusPeaking", requiring: "focusPeakingSnapshot", device: device),
                  let function = library.makeFunction(name: "focusPeakingSnapshot"),
                  let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
            self.device = device
            self.queue = queue
            self.pipeline = pipeline
        }

        func apply(to image: CGImage, tint: SIMD4<Float>) -> CGImage? {
            let width = image.width
            let height = image.height
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                       width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .shaderWrite
            guard let input = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
                .SRGB: false, .origin: MTKTextureLoader.Origin.topLeft
            ]), let output = device.makeTexture(descriptor: descriptor),
                let command = queue.makeCommandBuffer(),
                let encoder = command.makeComputeCommandEncoder() else { return nil }

            var tint = tint
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.setBytes(&tint, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 4, depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed,
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

            let stride = width * 4
            var bytes = Data(count: stride * height)
            bytes.withUnsafeMutableBytes {
                if let base = $0.baseAddress {
                    output.getBytes(base, bytesPerRow: stride, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                }
            }
            guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: stride, space: space,
                           bitmapInfo: CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}

@MainActor
final class MobileWaveformFeed: ObservableObject {
    @Published private(set) var histogram: CinemaHistogram?
    @Published private(set) var peakedFrame: CGImage?

    private struct Sample {
        let frame: CGImage
        let generation: UInt64
        let tint: SIMD4<Float>?
    }

    private var queue = CinemaWaveformQueue<Sample>()
    private var generation: UInt64 = 0
    private var requestedTint: SIMD4<Float>?

    func submit(_ frame: CGImage, peaking: Bool = false,
                tint: SIMD4<Float> = SIMD4(0.96, 0.77, 0.26, 0.89)) {
        let requested = peaking ? tint : nil
        if requestedTint != requested {
            requestedTint = requested
            peakedFrame = nil
        }
        if let next = queue.submit(Sample(frame: frame, generation: generation, tint: requested)) {
            measure(next)
        }
    }

    func reset() {
        generation &+= 1
        queue.discardPending()
        histogram = nil
        requestedTint = nil
        peakedFrame = nil
    }

    private func measure(_ sample: Sample) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = CinemaHistogram.measure(sample.frame)
            let peaked = sample.tint.flatMap { MobilePeaking.apply(to: sample.frame, tint: $0) }
            await self?.finish(result, peaked: peaked, tint: sample.tint, generation: sample.generation)
        }
    }

    private func finish(_ result: CinemaHistogram?, peaked: CGImage?, tint: SIMD4<Float>?, generation: UInt64) {
        if self.generation == generation {
            if histogram != result { histogram = result }
            if requestedTint == tint && (peakedFrame != nil || peaked != nil) { peakedFrame = peaked }
        }
        if let next = queue.complete() { measure(next) }
    }
}
