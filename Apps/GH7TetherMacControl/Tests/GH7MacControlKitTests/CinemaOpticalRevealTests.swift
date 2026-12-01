import GH7TetherCore
import Metal
import XCTest

final class CinemaOpticalRevealTests: XCTestCase {
    func testSharedPresetOnMacUsesBlackAndNeutralEndpoints() throws {
        var screen = CinemaOpticalRevealState()
        screen.start(.opening, at: 8, reduceMotion: false)
        let opening = try XCTUnwrap(screen.flight)
        let black = opening.sample(at: 8)
        XCTAssertEqual(opening.duration, 0.95)
        XCTAssertEqual(black.mediaScale, 0.87)
        XCTAssertEqual(black.contrast, 2.55, accuracy: 0.000001)
        XCTAssertEqual(black.blurRadius, 4.5)
        XCTAssertEqual(black.hudOpacity, 0)
        let lit = opening.sample(at: opening.deadline)
        XCTAssertEqual(lit.mediaScale, 1)
        XCTAssertEqual(lit.contrast, 1)
        XCTAssertEqual(lit.saturation, 1)
        XCTAssertEqual(lit.blurRadius, 0)
        XCTAssertEqual(lit.edgeAlpha, 0)
        XCTAssertEqual(lit.hudOpacity, 1)
        XCTAssertFalse(lit.hasIris)
    }

    func testSharedPresetReversesWithoutJumpAndRejectsOldCleanupOnMac() throws {
        var screen = CinemaOpticalRevealState(initiallyLit: true)
        let cached = CinemaOpticalFrameCache<Int>()
        cached.remember(42)
        screen.start(.closing, at: 8, reduceMotion: false)
        let closing = try XCTUnwrap(screen.flight)
        XCTAssertEqual(closing.duration, 0.72)
        XCTAssertGreaterThan(closing.progress(at: 8.12), closing.progress(at: 8.36))
        let midpoint = closing.sample(at: 8.36)
        XCTAssertEqual(midpoint.progress, 0.5, accuracy: 1e-12)
        screen.start(.opening, at: 8.36, reduceMotion: false)
        let reopening = try XCTUnwrap(screen.flight)
        XCTAssertEqual(reopening.sample(at: 8.36), midpoint)
        if screen.finish(closing) { cached.clear() }
        XCTAssertEqual(cached.lastLiveFrame, 42)

        screen.start(.closing, at: reopening.deadline, reduceMotion: true)
        let fade = try XCTUnwrap(screen.flight)
        XCTAssertEqual(fade.duration, 0.25)
        let sample = fade.sample(at: fade.startedAt + 0.125)
        XCTAssertEqual(sample.mediaOpacity, 0.5)
        XCTAssertEqual(sample.mediaScale, 1)
        XCTAssertEqual(sample.blurRadius, 0)
        XCTAssertFalse(sample.hasIris)
        XCTAssertTrue(screen.finish(fade))
        cached.clear()
        XCTAssertNil(cached.lastLiveFrame)
        XCTAssertFalse(screen.isLit)
    }

    func testOpticalShaderLoadsFromSignedAppMetalLibrary() throws {
        guard let appPath = ProcessInfo.processInfo.environment["GH7_OPTICAL_METAL_TEST_APP"] else {
            throw XCTSkip("Signed app fixture is provided by the offline release checks.")
        }
        let app = try XCTUnwrap(Bundle(path: appPath))
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let library = try device.makeDefaultLibrary(bundle: app)
        XCTAssertEqual(Set(library.functionNames), ["cinemaOpticalReveal", "focusPeaking", "focusPeakingSnapshot",
            "menuGenie", "menuGenieSnapshot", "waveformAccumulate", "waveformResolve"])
        XCTAssertNotNil(library.makeFunction(name: "cinemaOpticalReveal"))
    }


    func testConnectionHeroOverlayStaysOutsideChromeFade() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App")
        let source = try String(contentsOf: app.appendingPathComponent("ControlView.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "if let hero, !capturesStageHeroFrames"))
        let end = try XCTUnwrap(source.range(of: ".coordinateSpace(name: \"cinemaStage\")", range: start.upperBound..<source.endIndex))
        let overlay = source[start.lowerBound..<end.lowerBound]
        for hero in ["heroOrb(", "heroConnectBattery(", "heroConnectionAccessories("] {
            XCTAssertTrue(overlay.contains(hero))
        }
        XCTAssertFalse(overlay.contains("CinemaOpticalRevealHUD"))
    }
}
