import XCTest
@testable import GH7ControlPresentation

final class CinemaBarrelTests: XCTestCase {
    func testDragAndWheelPreviewSettleOnlyOneWrite() {
        let dial = CinemaExposureDial(choices: [28, 35, 40, 44, 56], selected: 35)
        var motion = CinemaBarrelMotion(index: 1)
        XCTAssertNil(motion.snap(using: dial))
        for point in [1.1, 1.7, 2.3, 2.9, 3.63] { motion.preview(point, count: dial.choices.count) }
        XCTAssertTrue(motion.editing)
        XCTAssertEqual(motion.detent(count: 5), 4)
        XCTAssertEqual(motion.snap(using: dial), 56)
        XCTAssertEqual(motion.position, 4)
        XCTAssertFalse(motion.editing)
        XCTAssertNil(motion.snap(using: dial))
        motion.preview(12, count: 5)
        XCTAssertEqual(motion.detent(count: 5), 4)
        XCTAssertLessThan(motion.position, 4.8)
        motion.preview(-100, count: 5)
        XCTAssertEqual(motion.detent(count: 5), 0)
    }

    func testDragReleaseSnapsMeasuredTravelWithoutCoasting() {
        let dial = CinemaExposureDial(choices: [28, 35, 40, 44, 56], selected: 35)
        var motion = CinemaBarrelMotion(index: 1)
        XCTAssertEqual(CinemaBarrelMotion.pointsPerStop, 116)
        let actual = CinemaBarrelMotion.draggedPosition(from: 1, translation: -175)
        motion.preview(actual, count: dial.choices.count)
        XCTAssertEqual(motion.snap(using: dial), 44)
        XCTAssertEqual(motion.position, 3)
        XCTAssertNil(motion.snap(using: dial))
    }

    func testTrailingSlotAndReadbackLeaseHoldTheLatestWrite() {
        var commit = CinemaDialCommit()
        commit.offer(35, at: 1)
        commit.offer(40, at: 1.060)
        let first = commit.deadline!
        XCTAssertEqual(first, 1.120, accuracy: 1e-9)
        XCTAssertNil(commit.take(confirmed: 28, at: first - 0.001))
        XCTAssertEqual(commit.take(confirmed: 28, at: first), 40)
        XCTAssertEqual(commit.pendingCommitValue, 40)
        XCTAssertFalse(commit.allowsSynchronization(confirmed: 28, at: first + 0.449))
        commit.offer(40, at: first + 0.02)
        XCTAssertNil(commit.take(confirmed: 28, at: first + 0.03, final: true))
        XCTAssertTrue(commit.allowsSynchronization(confirmed: 40, at: first + 0.04))

        commit.offer(44, at: 2)
        XCTAssertEqual(commit.take(confirmed: 40, at: 2, final: true), 44)
        commit.offer(40, at: 2.01)
        XCTAssertEqual(commit.take(confirmed: 40, at: 2.02, final: true), 40,
                       "Returning to the stale confirmed value must supersede an in-flight adjustment")
        XCTAssertFalse(commit.allowsSynchronization(confirmed: 40, at: 2.03, acceptsAcknowledgement: false),
                       "A cached value cannot acknowledge a new write")
        XCTAssertFalse(commit.allowsSynchronization(confirmed: 44, at: 2.04))
        XCTAssertTrue(commit.allowsSynchronization(confirmed: 40, at: 2.05))
        commit.offer(56, at: 3)
        XCTAssertEqual(commit.take(confirmed: 40, at: 3, final: true), 56)
        XCTAssertTrue(commit.allowsSynchronization(confirmed: 40, at: 3.450))
        XCTAssertNil(commit.pendingCommitValue)
    }

    func testRubberBandHasDiminishingTravelAndReturnsToDetent() {
        let first = CinemaBarrelMotion.rubberBand(0.5)
        let second = CinemaBarrelMotion.rubberBand(1)
        let third = CinemaBarrelMotion.rubberBand(1.5)
        XCTAssertGreaterThan(first, 0)
        XCTAssertGreaterThan(second - first, third - second)
        XCTAssertLessThan(CinemaBarrelMotion.rubberBand(100), 0.8)
        let dial = CinemaExposureDial(choices: [10, 20, 30], selected: 20)
        var motion = CinemaBarrelMotion(index: 1)
        motion.preview(-8, count: dial.choices.count)
        XCTAssertEqual(motion.snap(using: dial), 10)
        XCTAssertEqual(motion.position, 0)
    }

    func testReleaseDoesNotResendFinalDetentAfterPendingLeaseExpires() {
        var commit = CinemaDialCommit()
        commit.beginGesture()
        commit.offer(35, at: 1)
        XCTAssertEqual(commit.take(confirmed: 28, at: 1.13), 35)
        XCTAssertTrue(commit.allowsSynchronization(confirmed: 28, at: 1.7))
        commit.offer(35, at: 1.8)
        XCTAssertNil(commit.take(confirmed: 28, at: 1.8, final: true))
        commit.beginGesture()
        commit.offer(35, at: 2)
        XCTAssertEqual(commit.take(confirmed: 28, at: 2, final: true), 35)
    }

    func testBarrelProjectsMirroredSoftOpticalNeighbors() {
        let center = CinemaBarrelMotion.projection(delta: 0)
        let left = CinemaBarrelMotion.projection(delta: -1)
        let right = CinemaBarrelMotion.projection(delta: 1)
        XCTAssertEqual(center.x, 0)
        XCTAssertEqual(center.opacity, 1)
        XCTAssertEqual(left.x, -right.x, accuracy: 0.0001)
        XCTAssertEqual(left.rotation, -right.rotation)
        XCTAssertEqual(right.y, center.y)
        XCTAssertEqual(left.y, 0)
        XCTAssertLessThan(CinemaBarrelMotion.projection(delta: 2).opacity, right.opacity)
    }

    func testFocusAndApertureProjectionStayContinuousPastHalfAStop() {
        for center in [-0.5, 0.5] {
            let left = CinemaBarrelMotion.projection(delta: center - 0.0001)
            let right = CinemaBarrelMotion.projection(delta: center + 0.0001)
            XCTAssertEqual(left.scale, right.scale, accuracy: 0.001)
            XCTAssertEqual(left.opacity, right.opacity, accuracy: 0.001)
        }
        let first = CinemaBarrelMotion.projection(delta: 0.5)
        let farther = CinemaBarrelMotion.projection(delta: 1)
        XCTAssertGreaterThan(first.scale, farther.scale)
        XCTAssertGreaterThan(first.opacity, farther.opacity)
        XCTAssertEqual(CinemaBarrelMotion.interpolate(position: 0.5, count: 2) { [0.4, 0.8][$0] }!, 0.6, accuracy: 1e-12)
    }

    func testWhiteBalanceDefaultsToEffectiveAvailableMode() {
        XCTAssertEqual(CinemaWhiteBalanceMode.resolved(current: 0x8011, kelvin: true, preset: true), .kelvin)
        XCTAssertEqual(CinemaWhiteBalanceMode.resolved(current: 0x0002, kelvin: true, preset: true), .preset)
        XCTAssertEqual(CinemaWhiteBalanceMode.resolved(current: 0x8010, kelvin: false, preset: true), .preset)
        XCTAssertEqual(CinemaWhiteBalanceMode.resolved(current: 0x0002, kelvin: true, preset: false), .kelvin)
    }

    func testIslandMorphIntermediatesKeepBothLayersAndFadeOnlyWhenReduced() {
        let small = CinemaIslandMorph(progress: 0, reducedMotion: false)
        let large = CinemaIslandMorph(progress: 1, reducedMotion: false)
        let mid = CinemaIslandMorph(progress: 0.36, reducedMotion: false)
        XCTAssertEqual(small.width, 104)
        XCTAssertEqual(small.height, 30)
        XCTAssertEqual(large.width, 248)
        XCTAssertEqual(large.height, 108)
        XCTAssertEqual(large.radius, 20)
        XCTAssertTrue((104...248).contains(mid.width))
        XCTAssertTrue((0..<1).contains(mid.compactOpacity) && (0..<1).contains(mid.fullOpacity))
        XCTAssertNotEqual(mid.compactBlur, 0)
        let reduced = CinemaIslandMorph(progress: 0.4, reducedMotion: true)
        XCTAssertEqual(reduced.fullBlur, 0)
        XCTAssertEqual(reduced.compactBlur, 0)
        XCTAssertEqual(reduced.compactScale, 1)
        XCTAssertEqual(reduced.fullScale, 1)
    }
}
