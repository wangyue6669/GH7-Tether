import CoreGraphics
import ImageIO
import XCTest
@testable import GH7MacControlKit

final class GH7AISceneContextTests: XCTestCase {
    func testMeasureTracksClippingAndAverageFromCurrentPixels() throws {
        let image = try makeFrame(width: 32, height: 16, left: 0, right: 255)
        let summary = try XCTUnwrap(GH7AILumaSummary.measure(image))
        XCTAssertEqual(summary.shadowFraction, 0.5, accuracy: 0.001)
        XCTAssertEqual(summary.highlightFraction, 0.5, accuracy: 0.001)
        XCTAssertEqual(summary.average, 127.5, accuracy: 0.001)
        let mid = try makeFrame(width: 32, height: 16, left: 12, right: 245)
        let thresholds = try XCTUnwrap(GH7AILumaSummary.measure(mid))
        XCTAssertEqual(thresholds.highlightFraction, 0)
        XCTAssertEqual(thresholds.shadowFraction, 0)
    }

    func testReferenceLeftCurrentRightAndJPEGBounded() throws {
        let reference = try makeFrame(width: 1920, height: 1080, left: 255, right: 255)
        let current = try makeFrame(width: 1920, height: 1080, left: 0, right: 0)
        let jpeg = try XCTUnwrap(GH7AIFrameEncoding.jpeg(current: current, reference: reference))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 1600)
        XCTAssertEqual(image.height, 450)
        let left = try XCTUnwrap(image.cropping(to: CGRect(x: 100, y: 0, width: 100, height: 100)))
        let right = try XCTUnwrap(image.cropping(to: CGRect(x: 1000, y: 0, width: 100, height: 100)))
        XCTAssertGreaterThan(try XCTUnwrap(GH7AILumaSummary.measure(left)).average, 250)
        XCTAssertLessThan(try XCTUnwrap(GH7AILumaSummary.measure(right)).average, 5)
    }

    func testPresetPromptIncludesContextAndReferenceCoordinateSystem() throws {
        let context = GH7AISceneContext(metadata: ["机型": "DC-GH7"], allowedValues: [.iso: [320, 400]])
        let frame = try makeFrame(width: 2, height: 2, left: 0, right: 255)
        let luma = GH7AILumaSummary.measure(frame)
        let product = context.prompt(preset: .productBRoll, luma: luma, comparison: .savedReference(frame))
        let portrait = context.prompt(preset: .talkingHead, luma: luma, comparison: .liveFrame)
        XCTAssertTrue(product.contains("不要按普通亮调审美盲目提亮"))
        XCTAssertTrue(product.contains("左边是参考帧，右边是当前帧"))
        XCTAssertTrue(product.contains("50.00%"))
        XCTAssertTrue(product.contains("DC-GH7"))
        XCTAssertTrue(product.contains("400=ISO 400"))
        XCTAssertTrue(portrait.contains("眼神光"))
        XCTAssertFalse(portrait.contains("左边是参考帧"))
    }

    func testGeneratedComparisonJPEGUsesLiveGeometryAndOrdersLiveBeforeTarget() throws {
        let live = try makeFrame(width: 1920, height: 1080, left: 0, right: 0)
        // A model may return a different aspect ratio from the live feed.
        let target = try makeFrame(width: 512, height: 512, left: 255, right: 255)
        let comparison = GH7AIDiagnosisComparison.generatedTarget(target)
        let jpeg = try XCTUnwrap(GH7AIFrameEncoding.diagnosisJPEG(frame: live, comparison: comparison))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let pair = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(pair.width, 1600)
        XCTAssertEqual(pair.height, 450)
        let left = try XCTUnwrap(pair.cropping(to: CGRect(x: 0, y: 0, width: 800, height: 450)))
        let right = try XCTUnwrap(pair.cropping(to: CGRect(x: 800, y: 0, width: 800, height: 450)))
        XCTAssertLessThan(try XCTUnwrap(GH7AILumaSummary.measure(left)).average, 5)
        XCTAssertGreaterThan(try XCTUnwrap(GH7AILumaSummary.measure(right)).average, 250)

        let prompt = GH7AISceneContext().prompt(preset: .general, luma: nil, comparison: comparison)
        XCTAssertTrue(prompt.contains("左图是实拍原图，右图是刚生成的目标预演图"))
        XCTAssertTrue(prompt.contains("所有 region 坐标只以左侧实拍原图为基准"))
        XCTAssertTrue(prompt.contains("严禁建议与右图相反的光向"))
        for cue in ["主光方向", "轮廓光位置", "被压暗的区域", "穿帮位置"] { XCTAssertTrue(prompt.contains(cue)) }
    }

    private func makeFrame(width: Int, height: Int, left: UInt8, right: UInt8) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let leftValue = CGFloat(left) / 255
        context.setFillColor(red: leftValue, green: leftValue, blue: leftValue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let rightValue = CGFloat(right) / 255
        context.setFillColor(red: rightValue, green: rightValue, blue: rightValue, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}
