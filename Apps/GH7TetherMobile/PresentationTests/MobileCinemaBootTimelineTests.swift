import XCTest
@testable import GH7MobilePresentation

final class MobileCinemaBootTimelineTests: XCTestCase {
    func testFullAndReducedPlaybackUseSpecifiedDurations() {
        let cinematic = MobileCinemaBootPlayback(motion: .cinematic, startedAt: 10)
        let reduced = MobileCinemaBootPlayback(motion: .reduced, startedAt: 10)
        XCTAssertEqual(cinematic.endsAt - cinematic.startedAt, 3.80, accuracy: 0.0001)
        XCTAssertEqual(reduced.endsAt - reduced.startedAt, 1.20, accuracy: 0.0001)
        XCTAssertFalse(cinematic.isFinished(at: 13.79))
        XCTAssertTrue(cinematic.isFinished(at: cinematic.endsAt))
        XCTAssertEqual(reduced.frame(at: 10.58).optics, 0)
        XCTAssertNil(reduced.frame(at: 10.58).sweepProgress)
    }

    func testMidflightContainsBothApertureAndIceSweep() {
        let frame = MobileCinemaBootFrame(progress: 0.48)
        XCTAssertGreaterThan(frame.optics, 0)
        XCTAssertGreaterThan(frame.wordmark, 0.99)
        XCTAssertEqual(frame.sweepProgress ?? -1, (0.48 - 0.32) / 0.38, accuracy: 0.0001)
        XCTAssertGreaterThan(frame.dotPulse, 0)
    }

    func testSkipFreezesOpticsAndRevealsStandbyWithin180Milliseconds() {
        var playback = MobileCinemaBootPlayback(motion: .cinematic, startedAt: 10)
        let skip = 11.2
        let progress = playback.progress(at: skip)
        XCTAssertTrue(playback.skip(at: skip))
        XCTAssertFalse(playback.skip(at: skip + 0.03))
        XCTAssertEqual(playback.progress(at: skip + 0.09), progress, accuracy: 0.0001)
        XCTAssertEqual(playback.frame(at: skip + 0.09).skipOpacity, 0.5, accuracy: 0.0001)
        XCTAssertEqual(playback.endsAt - skip, 0.18, accuracy: 0.0001)
        XCTAssertEqual(playback.connectionOpacity(at: playback.endsAt), 1, accuracy: 0.0001)
    }

    func testLateSkipDoesNotExtendNaturalPlayback() {
        var playback = MobileCinemaBootPlayback(motion: .reduced, startedAt: 10)
        let end = playback.endsAt
        XCTAssertTrue(playback.skip(at: end - 0.02))
        XCTAssertEqual(playback.endsAt, end)
    }

    func testOrbKeepsItsStandbyGeometryAndMaterialThroughBothNaturalCompletions() {
        for motion: MobileCinemaBootMotion in [.cinematic, .reduced] {
            let playback = MobileCinemaBootPlayback(motion: motion, startedAt: 10)
            XCTAssertEqual(playback.orb(at: 10 + 0.80 * motion.duration), .standby)
            XCTAssertEqual(playback.orb(at: playback.endsAt - 0.001), .standby)
            XCTAssertEqual(playback.orb(at: playback.endsAt), .standby)
            XCTAssertGreaterThan(playback.orb(at: 10).radius, 0)
            XCTAssertEqual(playback.orb(at: 10).opacity, 0)
        }
    }

    func testOrbSkipBlendsTheSameDotFromItsCurrentSampleWithoutOvershoot() {
        var playback = MobileCinemaBootPlayback(motion: .cinematic, startedAt: 10)
        let skipAt = 11.56
        let before = playback.orb(at: skipAt)
        XCTAssertTrue(playback.skip(at: skipAt))
        XCTAssertEqual(playback.orb(at: skipAt), before)
        let mid = playback.orb(at: skipAt + 0.09)
        XCTAssertEqual(mid.opacity, (before.opacity + 1) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.radius, (before.radius + MobileCinemaBootOrb.standby.radius) / 2, accuracy: 0.0001)
        XCTAssertGreaterThan(mid.radius, 0)
        XCTAssertEqual(playback.orb(at: playback.endsAt), .standby)
    }

    func testAuditAndShowcaseDoNotAutoplay() {
        XCTAssertTrue(MobileCinemaBootPlayback.shouldAutoplay(arguments: ["GH7TetherMobile"]))
        XCTAssertTrue(MobileCinemaBootPlayback.shouldAutoplay(arguments: ["--offline"]))
        XCTAssertFalse(MobileCinemaBootPlayback.shouldAutoplay(arguments: ["--offline-app-audit"]))
        XCTAssertFalse(MobileCinemaBootPlayback.shouldAutoplay(arguments: ["--offline-ui-showcase", "iphone-boot-midflight"]))
    }
}
