import CoreGraphics
import Foundation
import XCTest
@testable import GH7ControlPresentation

final class CinemaWaveformTests: XCTestCase {
    private let columns = CinemaHistogram.waveformColumns
    private let levels = CinemaHistogram.waveformLevels

    private func raster(width: Int = 640, height: Int = 360, bright: Range<Int>, level: CGFloat) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: level, green: level, blue: level, alpha: 1)
        context.fill(CGRect(x: bright.lowerBound, y: 0, width: bright.count, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func highEnergy(_ histogram: CinemaHistogram, columns: Range<Int>) -> Int {
        (204..<levels).reduce(0) { total, level in
            total + columns.reduce(0) { $0 + Int(histogram.waveformLuma[level * self.columns + $1]) }
        }
    }

    private func pixel(_ raster: Data, x: Int, level: Int) -> [UInt8] {
        let row = levels - 1 - level
        let offset = (row * columns + x) * 4
        return Array(raster[offset..<(offset + 4)])
    }

    private func measure(_ image: CGImage, sampleWidth: Int = 640) throws -> CinemaHistogram {
        try XCTUnwrap(CinemaHistogram.measure(image, sampleWidth: sampleWidth, preferMetal: false))
    }

    func testLeftHighlightStaysOnTheLeftOfTheWaveform() throws {
        let sample = try measure(raster(bright: 0..<320, level: 0.88))
        XCTAssertEqual(sample.waveformLuma.count, 640 * 256)
        XCTAssertEqual(sample.luminance.reduce(0, +), 640 * 360)
        XCTAssertGreaterThan(highEnergy(sample, columns: 0..<288), 50_000)
        XCTAssertEqual(highEnergy(sample, columns: 340..<640), 0)
        XCTAssertEqual(sample.waveformLuma[560], 255, "Black lands in the lowest luma row.")
        XCTAssertFalse(sample.waveformClipped)
        XCTAssertEqual(sample.backend, .cpu)
    }

    func testCenterHighlightProducesASpatialPeakBetweenDarkEdges() throws {
        let sample = try measure(raster(bright: 232..<408, level: 0.94))
        XCTAssertGreaterThan(highEnergy(sample, columns: 240..<400), 32_000)
        XCTAssertEqual(highEnergy(sample, columns: 0..<160), 0)
        XCTAssertEqual(highEnergy(sample, columns: 480..<640), 0)
    }

    func testClippingIsRedOnlyAtLevels253To255() throws {
        let bright = try measure(raster(bright: 260..<380, level: 1))
        let belowClip = try measure(raster(bright: 260..<380, level: 252.0 / 255))
        XCTAssertTrue(bright.waveformClipped)
        XCTAssertFalse(belowClip.waveformClipped)
        XCTAssertEqual(bright.waveformLuma[255 * columns + 320], 255)
        XCTAssertEqual(bright.waveformLuma[255 * columns + 80], 0)

        let image = try XCTUnwrap(bright.waveformImage())
        XCTAssertEqual(image.width, 640)
        XCTAssertEqual(image.height, 256)
        let rgba = try XCTUnwrap(image.dataProvider?.data) as Data
        let nearWhite = try XCTUnwrap(belowClip.waveformImage()?.dataProvider?.data) as Data
        XCTAssertEqual(pixel(rgba, x: 320, level: 255), [255, 78, 68, 255])
        XCTAssertEqual(pixel(rgba, x: 80, level: 255), [0, 0, 0, 255])
        XCTAssertEqual(pixel(nearWhite, x: 320, level: 252), [248, 250, 255, 255])
    }

    func testEveryLumaCodeStaysInItsOwnRowAtLogarithmicIntensity() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let pixels = (0...255).flatMap { level -> [UInt8] in
            let luma = UInt8(level)
            return [luma, luma, luma, 255]
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let source = try XCTUnwrap(CGImage(width: 256, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 1024, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let scope = try measure(source, sampleWidth: 256)
        let expected = UInt8((log2(3.0) / 8.5 * 255).rounded())
        for level in 0...255 {
            let firstColumn = (level * columns + 255) / 256
            XCTAssertEqual(scope.waveformLuma[level * columns + firstColumn], expected)
            if level > 0 { XCTAssertEqual(scope.waveformLuma[(level - 1) * columns + firstColumn], 0) }
            if level < 255 { XCTAssertEqual(scope.waveformLuma[(level + 1) * columns + firstColumn], 0) }
        }
        let rgba = try XCTUnwrap(scope.waveformImage()?.dataProvider?.data) as Data
        let silk = [248, 250, 255].map { UInt8(($0 * Int(expected) + 127) / 255) } + [255]
        XCTAssertEqual(pixel(rgba, x: 320, level: 128), silk)
        XCTAssertEqual(pixel(rgba, x: 320, level: 127), [0, 0, 0, 255])
    }

    func testNarrowSamplesFillTheScopeAndLegacyInitializersStillWork() throws {
        let small = try raster(width: 8, height: 6, bright: 4..<8, level: 0.93)
        let sample = try measure(small, sampleWidth: 8)
        XCTAssertEqual(highEnergy(sample, columns: 0..<320), 0)
        XCTAssertTrue((320..<640).allSatisfy { highEnergy(sample, columns: $0..<$0 + 1) > 0 })
        XCTAssertEqual(sample.luminance.reduce(0, +), 48)
        let old = CinemaHistogram(red: [], green: [], blue: [], luminance: [])
        XCTAssertEqual(old.waveformLuma, [UInt8](repeating: 0, count: 640 * 256))
        XCTAssertFalse(old.waveformClipped)
    }

    func testEveryFrameAtThirtyFramesPerSecondCanStartWithoutATimer() {
        var queue = CinemaWaveformQueue<Int>()
        for frame in 0..<30 {
            XCTAssertEqual(queue.submit(frame), frame)
            XCTAssertNil(queue.complete())
        }
    }

    func testBusyQueueKeepsOnlyNewestAndDropsSuspendedFrame() {
        var queue = CinemaWaveformQueue<Int>()
        XCTAssertEqual(queue.submit(0), 0)
        for frame in 1...5 { XCTAssertNil(queue.submit(frame)) }
        XCTAssertEqual(queue.complete(), 5)
        XCTAssertNil(queue.submit(6))
        queue.discardPending()
        XCTAssertNil(queue.submit(7))
        XCTAssertEqual(queue.complete(), 7)
        XCTAssertNil(queue.complete())
        XCTAssertEqual(queue.submit(8), 8)
    }
}
