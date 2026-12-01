import XCTest
@testable import GH7ControlPresentation

final class CinemaIslandSpringTests: XCTestCase {
    func testWidthLeadsHeightAndOvershootsBeforeSettling() {
        var spring = CinemaIslandSpring(expanded: false, raised: false)
        XCTAssertTrue(spring.isSettled)
        spring.retarget(expanded: true, raised: false, reduceMotion: false)
        spring.advance(by: 0.035)
        XCTAssertGreaterThan(spring.frame.widthProgress, 0)
        XCTAssertEqual(spring.frame.heightProgress, 0)
        XCTAssertFalse(spring.isSettled)

        var peak = 0.0
        for _ in 0..<240 {
            spring.advance(by: CinemaIslandSpring.frameInterval)
            peak = max(peak, spring.frame.widthProgress)
        }
        XCTAssertTrue((1.06...1.10).contains(peak), "Observed width peak was \(peak)")
        XCTAssertEqual(spring.frame.widthProgress, 1)
        XCTAssertEqual(spring.frame.heightProgress, 1)
        XCTAssertTrue(spring.isSettled)
    }

    func testCollapseStartsHeightThenWidthAndMovesToRaisedAnchor() {
        var spring = CinemaIslandSpring(expanded: true, raised: false)
        spring.retarget(expanded: false, raised: true, reduceMotion: false)
        spring.advance(by: 0.030)
        XCTAssertLessThan(spring.frame.heightProgress, spring.frame.widthProgress)
        XCTAssertEqual(spring.frame.widthProgress, 1)
        XCTAssertGreaterThan(spring.frame.raisedProgress, 0)
        spring.advance(by: 1.75)
        XCTAssertTrue(spring.isSettled)
        XCTAssertEqual(spring.frame.raisedProgress, 1)
        XCTAssertEqual(spring.frame.heightProgress, 0)
    }

    func testShellDoesNotClipProgressAndReduceMotionIsMonotonic() {
        let shape = CinemaIslandMorph(frame: .init(widthProgress: 1.075, heightProgress: 1.05, raisedProgress: 0),
                                     reducedMotion: false)
        XCTAssertGreaterThan(shape.width, 248)
        XCTAssertGreaterThan(shape.height, 108)
        XCTAssertEqual(shape.radius, 20)
        var spring = CinemaIslandSpring(expanded: false, raised: false)
        spring.retarget(expanded: true, raised: true, reduceMotion: true)
        var prior = 0.0
        for _ in 0..<120 {
            spring.advance(by: CinemaIslandSpring.frameInterval)
            XCTAssertTrue((prior...1).contains(spring.frame.widthProgress))
            XCTAssertEqual(spring.frame.widthProgress, spring.frame.heightProgress)
            prior = spring.frame.widthProgress
        }
        XCTAssertTrue(spring.isSettled)
        let reduced = CinemaIslandMorph(progress: 0.4, reducedMotion: true)
        XCTAssertEqual(reduced.compactBlur, 0)
        XCTAssertEqual(reduced.fullBlur, 0)
        XCTAssertEqual(reduced.compactScale, 1)
        XCTAssertEqual(reduced.fullScale, 1)
    }

    func testWaveformReplacementDoesNotRetargetAnimationMidFlight() {
        var spring = CinemaIslandSpring(expanded: false, raised: false)
        spring.retarget(expanded: true, raised: false, reduceMotion: false)
        spring.advance(by: 0.030)
        let before = spring.frame
        spring.retarget(expanded: true, raised: false, reduceMotion: false)
        XCTAssertEqual(spring.frame, before)
        spring.advance(by: 0.017)
        XCTAssertGreaterThan(spring.frame.heightProgress, 0, "An unchanged target must not restart the height delay.")
        spring.retarget(expanded: false, raised: false, reduceMotion: false)
        spring.advance(by: 2)
        XCTAssertTrue(spring.isSettled)
    }
}
