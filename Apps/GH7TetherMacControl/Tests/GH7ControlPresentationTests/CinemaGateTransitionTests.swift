import CoreGraphics
import XCTest
@testable import GH7ControlPresentation

final class CinemaGateTransitionTests: XCTestCase {
    private let openGate = CinemaGateFormat(
        aspectRatio: 4.0 / 3, title: "OPEN GATE · MOV", primary: "5.8K · 4:3 · 29.97p",
        secondary: "4:2:0 10-bit LongGOP · 200 Mbps", isProRes: false
    )
    private let proRes = CinemaGateFormat(
        aspectRatio: 17.0 / 9, title: "APPLE PRORES RAW", primary: "5.7K · 17:9 · 29.97p",
        secondary: "ProRes RAW HQ · 4,153 Mbps", isProRes: true
    )

    func testClickAnticipatesBeforeDeviceFrameAndSettlesAfterAck() throws {
        var transition = CinemaGateTransitionState()
        transition.anticipate(fromAspect: 16.0 / 9, to: openGate, at: 1)

        let anticipation = try XCTUnwrap(transition.sample(at: 1.1, reduceMotion: false))
        XCTAssertEqual(anticipation.phase, .anticipation)
        XCTAssertEqual(anticipation.aspectRatio, 16.0 / 9, accuracy: 1e-12)
        XCTAssertLessThan(anticipation.scale, 1)
        XCTAssertGreaterThan(anticipation.blur, 0)
        XCTAssertGreaterThan(anticipation.plaqueOpacity, 0)
        XCTAssertTrue(transition.awaitingFrame)
        XCTAssertFalse(transition.needsFrames(at: 3))
        XCTAssertNotNil(transition.sample(at: 3, reduceMotion: false))

        transition.confirm(openGate, at: 3)
        XCTAssertFalse(transition.awaitingFrame)
        let flying = try XCTUnwrap(transition.sample(at: 3.1, reduceMotion: false))
        XCTAssertEqual(flying.phase, .locking)
        XCTAssertLessThan(flying.aspectRatio, 16.0 / 9)
        XCTAssertGreaterThan(flying.calibrationOpacity, 0)
        XCTAssertNil(transition.sample(at: 4.5, reduceMotion: false))
    }

    func testInterruptionPreservesInstantaneousPositionAndVelocity() throws {
        var transition = CinemaGateTransitionState()
        transition.begin(fromAspect: 16.0 / 9, to: openGate, at: 1)
        let interrupt = 1.073
        let before = try XCTUnwrap(transition.sample(at: interrupt, reduceMotion: false))
        XCTAssertLessThan(before.aspectVelocity, 0)
        transition.anticipate(fromAspect: openGate.aspectRatio, to: proRes, at: interrupt)
        let after = try XCTUnwrap(transition.sample(at: interrupt, reduceMotion: false))
        XCTAssertEqual(after.aspectRatio, before.aspectRatio, accuracy: 1e-12)
        XCTAssertEqual(after.aspectVelocity, before.aspectVelocity, accuracy: 1e-12)
        XCTAssertEqual(after.blur, before.blur, accuracy: 1e-12)
        XCTAssertEqual(after.scale, before.scale, accuracy: 1e-12)
        transition.confirm(proRes, at: interrupt)
        let confirmed = try XCTUnwrap(transition.sample(at: interrupt, reduceMotion: false))
        XCTAssertEqual(confirmed.aspectVelocity, before.aspectVelocity, accuracy: 1e-12)
        let continued = try XCTUnwrap(transition.sample(at: interrupt + 0.001, reduceMotion: false))
        XCTAssertLessThan(continued.aspectRatio, before.aspectRatio, "Momentum continues briefly while the force reverses.")
    }

    func testReduceMotionKeepsGeometryStableWhileWaitingAndFades() throws {
        var transition = CinemaGateTransitionState()
        transition.anticipate(fromAspect: proRes.aspectRatio, to: openGate, at: 0)
        let waiting = try XCTUnwrap(transition.sample(at: 0.19, reduceMotion: true))
        XCTAssertEqual(waiting.aspectRatio, proRes.aspectRatio)
        XCTAssertEqual(waiting.scale, 1)
        XCTAssertEqual(waiting.blur, 0)
        XCTAssertEqual(waiting.calibrationOpacity, 0)
        XCTAssertLessThan(waiting.imageOpacity, 1)
        transition.confirm(openGate, at: 0.21)
        let confirmed = try XCTUnwrap(transition.sample(at: 0.22, reduceMotion: true))
        XCTAssertEqual(confirmed.aspectRatio, openGate.aspectRatio)
        XCTAssertEqual(confirmed.aspectVelocity, 0)
        XCTAssertEqual(confirmed.plaqueScale, 1)
    }

    func testShowcaseUsesTheSameDeterministicFrameAsPlayback() throws {
        let showcase = CinemaGateShowcase(fromAspect: openGate.aspectRatio, to: proRes, elapsed: 0.1)
        var transition = CinemaGateTransitionState()
        transition.begin(fromAspect: openGate.aspectRatio, to: proRes, at: 0)
        let frame = try XCTUnwrap(showcase.frame())
        XCTAssertEqual(frame, transition.sample(at: 0.1, reduceMotion: false))
        XCTAssertEqual(frame.format, proRes)
        let bounds = frame.fittedRect(in: CGSize(width: 1440, height: 755))
        XCTAssertEqual(bounds.width / bounds.height, CGFloat(frame.aspectRatio), accuracy: 1e-6)
        XCTAssertEqual(bounds.midX, 720, accuracy: 1e-6)
        XCTAssertEqual(bounds.midY, 377.5, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(bounds.maxX, 1440)
        XCTAssertLessThanOrEqual(bounds.maxY, 755)
        XCTAssertEqual(frame.fittedRect(in: .zero), .zero)
    }

    func testClearAndInvalidGeometryDoNotLeaveAnActiveGate() {
        var transition = CinemaGateTransitionState()
        XCTAssertNil(transition.sample(at: 0, reduceMotion: false))
        transition.begin(fromAspect: .nan, to: openGate, at: 0)
        XCTAssertEqual(transition.sample(at: 0.05, reduceMotion: false)?.aspectRatio, openGate.aspectRatio)
        transition.clear()
        XCTAssertNil(transition.sample(at: 0.05, reduceMotion: false))
        transition.begin(fromAspect: openGate.aspectRatio, to: proRes, at: .infinity)
        XCTAssertNil(transition.sample(at: 0.05, reduceMotion: false))
    }
}
