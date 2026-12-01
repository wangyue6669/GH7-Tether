import XCTest
@testable import GH7ControlPresentation

final class CinemaBootTimelineTests: XCTestCase {
    func testCinematicPlaybackUsesThreePointEightSecondsAndClampsProgress() {
        let playback = CinemaBootPlayback(motion: .cinematic, startedAt: 100)
        XCTAssertEqual(playback.progress(at: 99), 0)
        XCTAssertEqual(playback.progress(at: 101.064), 0.28, accuracy: 0.000_001)
        XCTAssertEqual(playback.progress(at: 101.824), 0.48, accuracy: 0.000_001)
        XCTAssertEqual(playback.progress(at: 102.812), 0.74, accuracy: 0.000_001)
        XCTAssertEqual(playback.endsAt, 103.8, accuracy: 0.000_001)
        XCTAssertFalse(playback.isFinished(at: 103.799))
        XCTAssertTrue(playback.isFinished(at: 103.8))
        XCTAssertEqual(playback.progress(at: 106), 1)
    }

    func testDemoOpticalKeyframeUsesSpecifiedRadiusAlphaAndTypography() {
        let first = CinemaBootFrame(progress: 0)
        XCTAssertEqual(first.opticalRadius, 68)
        XCTAssertEqual(first.opticalRotation, -0.32)
        XCTAssertEqual(first.optics, 0)

        let optical = CinemaBootFrame(progress: 0.28)
        XCTAssertEqual(optical.opticalRadius, 83.148413, accuracy: 0.000_001)
        XCTAssertEqual(optical.opticalRotation, -0.005576, accuracy: 0.000_001)
        XCTAssertEqual(optical.optics, 0.90)
        XCTAssertEqual(optical.wordmark, 0.727902, accuracy: 0.000_001)
        XCTAssertEqual(optical.wordmarkScale, 1.012244, accuracy: 0.000_001)
        XCTAssertEqual(optical.tracking, 13.032211, accuracy: 0.000_001)
        XCTAssertNil(optical.sweepProgress)
        XCTAssertEqual(optical.dot, 0)
    }

    func testDemoSweepAndRedJewelFollowTheirOwnCurves() throws {
        XCTAssertNil(CinemaBootFrame(progress: 0.319).sweepProgress)
        XCTAssertEqual(CinemaBootFrame(progress: 0.32).sweepProgress, 0)
        XCTAssertEqual(try XCTUnwrap(CinemaBootFrame(progress: 0.70).sweepProgress), 1, accuracy: 0.000_001)
        XCTAssertNil(CinemaBootFrame(progress: 0.701).sweepProgress)

        let sweep = CinemaBootFrame(progress: 0.48)
        XCTAssertEqual(sweep.opticalRadius, 84)
        XCTAssertEqual(sweep.optics, 0.501821, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(sweep.sweepProgress), 0.421053, accuracy: 0.000_001)
        XCTAssertEqual(sweep.dot, 0.927483, accuracy: 0.000_001)
        XCTAssertEqual(sweep.dotRadius, 4.660768, accuracy: 0.000_001)
        XCTAssertEqual(sweep.dotPulse, 0.673696, accuracy: 0.000_001)
        XCTAssertEqual(sweep.rule, 0.009882, accuracy: 0.000_001)
        XCTAssertEqual(sweep.caption, 0)
    }

    func testHeroSettlesBeforeTheExistingCurtainExit() {
        let hero = CinemaBootFrame(progress: 0.74)
        XCTAssertEqual(hero.optics, 0)
        XCTAssertNil(hero.sweepProgress)
        XCTAssertEqual(hero.wordmarkScale, 1, accuracy: 0.000_001)
        XCTAssertEqual(hero.tracking, 11)
        XCTAssertEqual(hero.dot, 1)
        XCTAssertEqual(hero.dotRadius, 4.8)
        XCTAssertEqual(hero.dotPulse, 0, accuracy: 0.000_001)
        XCTAssertEqual(hero.rule, 1)
        XCTAssertEqual(hero.caption, 1)
        XCTAssertEqual(hero.curtain, 1)
        XCTAssertEqual(CinemaBootFrame(progress: 0.92).curtain, 0.417, accuracy: 0.001)
        XCTAssertEqual(CinemaBootFrame(progress: 1).curtain, 0)
    }

    func testSkipFreezesMotionAndFadesOnce() {
        var playback = CinemaBootPlayback(motion: .cinematic, startedAt: 0)
        let original = playback.frame(at: 1).curtain
        XCTAssertTrue(playback.skip(at: 1))
        XCTAssertFalse(playback.skip(at: 1.04))
        XCTAssertEqual(playback.endsAt, 1.18, accuracy: 0.000_001)
        XCTAssertEqual(playback.progress(at: 1), playback.progress(at: 1.09))
        XCTAssertEqual(playback.frame(at: 1).curtain, original)
        XCTAssertEqual(playback.frame(at: 1.09).curtain, original / 2, accuracy: 0.000_001)
        XCTAssertTrue(playback.isFinished(at: 1.18))
        XCTAssertEqual(playback.frame(at: 1.18).curtain, 0)
    }

    func testLateSkipContinuesTheCurrentFadeWithoutExtendingPlayback() {
        var playback = CinemaBootPlayback(motion: .cinematic, startedAt: 0)
        let alreadyFaded = playback.frame(at: 3.72).curtain
        XCTAssertTrue(playback.skip(at: 3.72))
        XCTAssertEqual(playback.frame(at: 3.72).curtain, alreadyFaded)
        XCTAssertEqual(playback.endsAt, 3.80, accuracy: 0.000_001)
        XCTAssertEqual(playback.frame(at: 3.80).curtain, 0)
        var finished = CinemaBootPlayback(motion: .cinematic, startedAt: 0)
        XCTAssertFalse(finished.skip(at: 4))
    }

    func testReducedMotionLastsOnePointTwoSecondsAndKeepsGeometryStill() {
        let playback = CinemaBootPlayback(motion: .reduced, startedAt: 15)
        XCTAssertEqual(playback.endsAt, 16.2, accuracy: 0.000_001)
        for time in [15, 15.24, 15.72, 16.1, 16.2] {
            let frame = playback.frame(at: time)
            XCTAssertEqual(frame.optics, 0)
            XCTAssertNil(frame.sweepProgress)
            XCTAssertEqual(frame.dotPulse, 0)
            XCTAssertEqual(frame.dotRadius, 4.8)
            XCTAssertEqual(frame.tracking, 11)
            XCTAssertEqual(frame.wordmarkScale, 1)
            XCTAssertEqual(frame.rule, 1)
        }
        XCTAssertEqual(playback.frame(at: 15).wordmark, 0)
        XCTAssertEqual(playback.frame(at: 15.6).wordmark, 1)
        XCTAssertEqual(playback.frame(at: 16.2).curtain, 0, accuracy: 0.000_001)
    }

    func testOnlyUnmodifiedSpaceEscapeOrReturnSkip() {
        for characters in [" ", "\u{1b}", "\r", "\n"] {
            XCTAssertTrue(CinemaBootPlayback.isSkipKey(characters, usesSystemModifier: false))
            XCTAssertFalse(CinemaBootPlayback.isSkipKey(characters, usesSystemModifier: true))
        }
        XCTAssertFalse(CinemaBootPlayback.isSkipKey("b", usesSystemModifier: false))
    }
}
