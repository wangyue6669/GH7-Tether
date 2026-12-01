import CoreGraphics
import XCTest
@testable import GH7ControlPresentation

final class CinemaOpticsTests: XCTestCase {
    private func raster(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8,
                                          bytesPerRow: 32, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        return try XCTUnwrap(ctx.makeImage())
    }

    func testVImageHistogramReadsActualRGBAndLuminance() throws {
        let red = try raster(red: 1, green: 0, blue: 0)
        let result = try XCTUnwrap(CinemaHistogram.measure(red))
        XCTAssertEqual(CinemaHistogram.binCount, 48)
        XCTAssertEqual(result.red.count, 48)
        XCTAssertEqual(result.red[47], 48)
        XCTAssertEqual(result.green[0], 48)
        XCTAssertEqual(result.blue[0], 48)
        XCTAssertEqual(result.luminance[9], 48)
        let blue = try raster(red: 0, green: 0, blue: 1)
        let cold = try XCTUnwrap(CinemaHistogram.measure(blue))
        XCTAssertEqual(cold.red[0], 48)
        XCTAssertEqual(cold.blue[47], 48)
        XCTAssertLessThan(try XCTUnwrap(cold.luminance.firstIndex(of: 48)),
                          try XCTUnwrap(result.luminance.firstIndex(of: 48)))
    }

    func testApertureAndShutterRespondToCameraValuesAndRank() {
        XCTAssertEqual(CinemaOptics.bladeCount, 9)
        XCTAssertEqual(CinemaOptics.apertureBladeCount, 7)
        let lens: [UInt32] = [220, 56, 28]
        XCTAssertEqual(CinemaOptics.aperture(value: 28, choices: lens), 1)
        XCTAssertEqual(CinemaOptics.aperture(value: 56, choices: lens), 0.5)
        XCTAssertEqual(CinemaOptics.aperture(value: 220, choices: lens), 0)
        XCTAssertEqual(CinemaOptics.shutter(angle: 18000, speed: nil, choices: []), 180)
        XCTAssertEqual(CinemaOptics.shutter(angle: 40000, speed: nil, choices: []), 357)
        let speeds: [UInt32] = [250_000, 48_000, 0x8000_03e8]
        XCTAssertEqual(CinemaOptics.shutter(angle: nil, speed: 0x8000_03e8, choices: speeds), 357)
        XCTAssertEqual(CinemaOptics.shutter(angle: nil, speed: 48_000, choices: speeds), 184)
        XCTAssertEqual(CinemaOptics.shutter(angle: nil, speed: 250_000, choices: speeds), 11)
    }

    func testTemperatureTrackKeepsWhiteAt5600K() {
        XCTAssertEqual(CinemaOptics.temperature(2500), 0)
        XCTAssertEqual(CinemaOptics.temperature(5600), CinemaOptics.whiteBalanceAnchor)
        XCTAssertEqual(CinemaOptics.temperature(10000), 1)
        XCTAssertEqual(CinemaOptics.temperature(20000), 1)
    }

    func testLaserFollowsRightAnglesFromRightToLeftMidpoints() {
        let rect = CGRect(x: 8, y: 20, width: 200, height: 100)
        let halves = CinemaOptics.laserVertices(in: rect)
        XCTAssertEqual(halves, [
            [CGPoint(x: 206.75, y: 70), CGPoint(x: 206.75, y: 21.25),
             CGPoint(x: 9.25, y: 21.25), CGPoint(x: 9.25, y: 70)],
            [CGPoint(x: 206.75, y: 70), CGPoint(x: 206.75, y: 118.75),
             CGPoint(x: 9.25, y: 118.75), CGPoint(x: 9.25, y: 70)]
        ])
    }

    func testFilmRollRetainsOnlyLastFrameAndMovesAboveStraightPath() throws {
        let first = try raster(red: 1, green: 0, blue: 0)
        let second = try raster(red: 0, green: 0, blue: 1)
        var film = PreviewFilmRoll()
        film.capture(first)
        film.capture(second)
        XCTAssertEqual(film.count, 2)
        XCTAssertTrue(film.latest === second)
        XCTAssertTrue(CinemaOptics.filmSlotVisible(hasFrame: true, panel: nil, menu: false, clean: false))
        XCTAssertFalse(CinemaOptics.filmSlotVisible(hasFrame: true, panel: .dial(.iris), menu: false, clean: false))
        let start = CGPoint(x: 100, y: 100)
        let end = CGPoint(x: 400, y: 250)
        XCTAssertEqual(CinemaOptics.filmPath(progress: 0, from: start, to: end), start)
        XCTAssertEqual(CinemaOptics.filmPath(progress: 1, from: start, to: end), end)
        XCTAssertLessThan(CinemaOptics.filmPath(progress: 0.5, from: start, to: end).y, 175)
        film.reset()
        XCTAssertNil(film.latest)
        XCTAssertEqual(film.count, 0)
    }

    func testMenuAndCleanModeSuppressPeakAndLoupe() {
        XCTAssertTrue(CinemaOptics.allowsMonitoring(menu: false, clean: false))
        XCTAssertFalse(CinemaOptics.allowsMonitoring(menu: true, clean: false))
        XCTAssertFalse(CinemaOptics.allowsMonitoring(menu: false, clean: true))
        XCTAssertEqual(CinemaOptics.loupeScale, 2.5)
        XCTAssertEqual(CinemaShortcut(characters: "p", shift: false, usesSystemModifier: false), .peaking)
        XCTAssertEqual(CinemaShortcut(characters: "z", shift: false, usesSystemModifier: false), .loupe)
    }
}
