import XCTest
@testable import GH7MobileWireless

final class MobileFluidSpringTests: XCTestCase {
    func testFluidSpringRetargetKeepsPositionAndMomentum() {
        let motion = MobileFluidSpring(position: 16.0 / 9, target: 4.0 / 3, started: 1)
        let sampled = motion.sample(at: 1.055)
        XCTAssertNotEqual(sampled.velocity, 0)
        let reversed = motion.retarget(1.92, at: 1.055)
        XCTAssertEqual(reversed.sample(at: 1.055).position, sampled.position, accuracy: 1e-12)
        XCTAssertEqual(reversed.sample(at: 1.055).velocity, sampled.velocity, accuracy: 1e-12)
        XCTAssertEqual(reversed.sample(at: 2.055).position, 1.92, accuracy: 0.0001)
    }

    func testGateHoldsExistingAspectUntilFreshCameraFrame() throws {
        let destination = CinemaGateFormat(aspectRatio: 4.0 / 3, title: "OPEN GATE",
                                           primary: "29.97 fps", secondary: "200 Mbps", isProRes: false)
        let initialAspect = 16.0 / 9
        var gate = CinemaGateTransitionState()
        gate.anticipate(fromAspect: initialAspect, to: destination, at: 1)
        let held = try XCTUnwrap(gate.sample(at: 1.24, reduceMotion: false))
        XCTAssertEqual(held.phase, .close)
        XCTAssertEqual(held.aspectRatio, initialAspect, accuracy: 1e-12)
        XCTAssertLessThan(held.scale, 1)
        XCTAssertGreaterThan(held.blur, 0)
        gate.begin(fromAspect: initialAspect, to: destination, at: 1.24)
        let confirmed = try XCTUnwrap(gate.sample(at: 1.24, reduceMotion: false))
        XCTAssertEqual(confirmed.scale, held.scale, accuracy: 1e-12)
        XCTAssertEqual(confirmed.blur, held.blur, accuracy: 1e-12)
        let returning = try XCTUnwrap(gate.sample(at: 1.34, reduceMotion: false))
        XCTAssertLessThan(returning.aspectRatio, initialAspect)
        XCTAssertGreaterThan(returning.calibrationOpacity, 0)
        XCTAssertNil(gate.sample(at: 2.1, reduceMotion: false))
        XCTAssertEqual(gate.sample(at: 1.3, reduceMotion: true)?.calibrationOpacity, 0)
    }
}
