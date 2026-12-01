import GH7TetherCore
import Metal
import XCTest

final class CinemaOpticalRevealTests: XCTestCase {
    func testPresetHasBlackAndNeutralEndpoints() {
        let black = CinemaOpticalRevealCurve(progress: 0)
        XCTAssertEqual(black.mediaScale, 0.87, accuracy: 0.000001)
        XCTAssertEqual(black.brightnessOffset, -0.98)
        XCTAssertEqual(black.contrast, 2.55, accuracy: 0.000001)
        XCTAssertEqual(black.blurRadius, 4.5)
        XCTAssertEqual(black.mediaOpacity, 0)
        XCTAssertEqual(black.hudOpacity, 0)
        XCTAssertEqual(black.hudScale, 1.03)
        XCTAssertTrue(black.hasIris)
        XCTAssertEqual(black.coreStop, 0.12)
        XCTAssertEqual(black.coreAlpha, 1)
        XCTAssertEqual(black.edgeAlpha, 1)

        let lit = CinemaOpticalRevealCurve(progress: 1)
        XCTAssertEqual(lit.mediaScale, 1)
        XCTAssertEqual(lit.brightnessOffset, 0)
        XCTAssertEqual(lit.contrast, 1)
        XCTAssertEqual(lit.saturation, 1)
        XCTAssertEqual(lit.blurRadius, 0)
        XCTAssertEqual(lit.mediaOpacity, 1)
        XCTAssertEqual(lit.coreStop, 1.32, accuracy: 0.000001)
        XCTAssertEqual(lit.outerStop, 1.65)
        XCTAssertEqual(lit.coreAlpha, 0)
        XCTAssertEqual(lit.edgeAlpha, 0)
        XCTAssertFalse(lit.hasIris)
        XCTAssertEqual(lit.hudOpacity, 1)
        XCTAssertEqual(lit.hudScale, 1)
    }

    func testOpeningAndClosingMirrorAllOpticalParameters() throws {
        var state = CinemaOpticalRevealState()
        state.start(.opening, at: 0, reduceMotion: false)
        let opening = try XCTUnwrap(state.flight)
        state.start(.opening, at: 0.1, reduceMotion: false)
        XCTAssertEqual(state.flight, opening, "New frames do not restart the opening")
        XCTAssertTrue(state.finish(opening))
        state.start(.closing, at: 1, reduceMotion: false)
        let closing = try XCTUnwrap(state.flight)
        XCTAssertEqual(opening.duration, 0.95)
        XCTAssertEqual(closing.duration, 0.72)
        XCTAssertEqual(closing.standbyHeroHandoff, 1.2232, accuracy: 1e-12)
        XCTAssertLessThan(closing.standbyHeroHandoff, closing.deadline)

        var lastOpeningScale = 0.87
        var lastClosingScale = 1.0
        for index in 0...100 {
            let fraction = Double(index) / 100
            let advancing = opening.sample(at: fraction * opening.duration)
            let matching = closing.sample(at: closing.startedAt + (1 - fraction) * closing.duration)
            let retreating = closing.sample(at: closing.startedAt + fraction * closing.duration)
            XCTAssertEqual(advancing.progress, matching.progress, accuracy: 1e-12)
            for (forward, reverse) in zip(values(advancing), values(matching)) {
                XCTAssertEqual(forward, reverse, accuracy: 1e-10)
            }
            XCTAssertGreaterThanOrEqual(advancing.mediaScale, lastOpeningScale)
            XCTAssertLessThanOrEqual(retreating.mediaScale, lastClosingScale)
            lastOpeningScale = advancing.mediaScale
            lastClosingScale = retreating.mediaScale
        }

        let early = opening.sample(at: 0.3 * opening.duration)
        XCTAssertGreaterThan(early.highlightLift, early.shadowLift)
        XCTAssertEqual(early.hudOpacity, 0)
        XCTAssertGreaterThan(early.saturation, 1)
    }

    func testInterruptedCloseRestartsFromTheSameOpticalSample() throws {
        var state = CinemaOpticalRevealState(initiallyLit: true)
        state.start(.closing, at: 4, reduceMotion: false)
        let closing = try XCTUnwrap(state.flight)
        let turn = 4.29
        let sample = closing.sample(at: turn)
        state.start(.opening, at: turn, reduceMotion: false)
        let reopening = try XCTUnwrap(state.flight)
        XCTAssertEqual(reopening.sample(at: turn), sample)
        XCTAssertEqual(reopening.duration, (1 - sample.progress) * 0.95, accuracy: 1e-12)
        XCTAssertFalse(state.finish(closing))
        XCTAssertEqual(state.flight, reopening)
        XCTAssertTrue(state.finish(reopening))
        XCTAssertNil(state.flight)
        XCTAssertTrue(state.isLit)
    }

    func testReducedMotionOnlyFadesAndClosingCompletionClearsTheFrame() throws {
        var state = CinemaOpticalRevealState(initiallyLit: true)
        let cache = CinemaOpticalFrameCache<NSObject>()
        var image: NSObject? = NSObject()
        weak var retained = image
        cache.remember(image)
        image = nil
        cache.remember(nil)
        XCTAssertNotNil(retained)

        state.start(.closing, at: 3, reduceMotion: true)
        let closing = try XCTUnwrap(state.flight)
        XCTAssertEqual(closing.duration, 0.25)
        let midway = closing.sample(at: 3.125)
        XCTAssertEqual(midway.mediaOpacity, 0.5)
        XCTAssertEqual(midway.hudOpacity, 0.5)
        XCTAssertEqual(midway.mediaScale, 1)
        XCTAssertEqual(midway.hudScale, 1)
        XCTAssertEqual(midway.blurRadius, 0)
        XCTAssertEqual(midway.brightnessOffset, 0)
        XCTAssertEqual(midway.contrast, 1)
        XCTAssertEqual(midway.saturation, 1)
        XCTAssertFalse(midway.hasIris)
        XCTAssertTrue(state.finish(closing))
        cache.clear()

        XCTAssertNil(retained)
        XCTAssertNil(cache.lastLiveFrame)
        XCTAssertNil(state.flight)
        XCTAssertFalse(state.isLit)
    }

    private func values(_ sample: CinemaOpticalRevealCurve) -> [Double] {
        [sample.mediaScale, sample.highlightLift, sample.shadowLift, sample.brightnessOffset, sample.contrast,
         sample.saturation, sample.blurRadius, sample.mediaOpacity, sample.coreStop, sample.outerStop,
         sample.coreAlpha, sample.edgeAlpha, sample.hudOpacity, sample.hudScale]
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


    func testMonitorHeroEndpointsStayOutsideChromeAndArtworkFade() throws {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("GH7TetherMobile/UI")
        let root = try String(contentsOf: ui.appendingPathComponent("MobileCinemaView.swift"), encoding: .utf8)
        let splash = try String(contentsOf: ui.appendingPathComponent("MobileCinemaBootSplashView.swift"), encoding: .utf8)
        for line in root.split(separator: "\n") where line.contains("CinemaOpticalRevealHUD(") {
            for endpoint in ["makeHUD", "makeActionRail", "makeDock", "connectCapsule"] {
                XCTAssertFalse(line.contains(endpoint), String(line))
            }
        }
        XCTAssertTrue(root.contains(".modifier(heroAnchor(.connectBattery, enabled: matching))"))
        XCTAssertTrue(root.contains(".modifier(MobileHeroArc(progress: progress"))
        XCTAssertTrue(splash.contains("MobileStandbyArtworkFade(flight: opticalFlight, content: artwork(at: now, preview: preview))"))
        XCTAssertTrue(splash.contains("tally(in: proxy.size"))
    }
}
