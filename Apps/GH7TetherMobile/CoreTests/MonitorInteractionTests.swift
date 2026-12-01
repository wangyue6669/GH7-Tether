import GH7TetherCore
import XCTest

final class MonitorInteractionTests: XCTestCase {
    func testShortPressTogglesExactlyOnce() {
        for time in [0.10, 0.17] {
            var press = GH7RailPress()
            press.begin(at: 0)
            XCTAssertEqual(press.chargeProgress(at: time), 0)
            XCTAssertNil(press.hold(at: time))
            XCTAssertEqual(press.release(at: time), .toggle)
            XCTAssertNil(press.release(at: 0.58))
        }
    }

    func testChargeStartsAt180MillisecondsAndHalfRingStillToggles() {
        var press = GH7RailPress()
        press.begin(at: 2)
        press.begin(at: 2.10)
        XCTAssertEqual(GH7RailPress.chargeDuration, 0.40, accuracy: 1e-12)
        XCTAssertEqual(press.chargeProgress(at: 2.18), 0)
        XCTAssertEqual(press.chargeProgress(at: 2.38), 0.5, accuracy: 1e-12)
        XCTAssertNil(press.hold(at: 2.38))
        XCTAssertEqual(press.release(at: 2.38), .toggle)
        XCTAssertEqual(press.chargeProgress(at: 2.58), 0)
    }

    func testLongPressOpensWhileHeldAndConsumesRelease() {
        var press = GH7RailPress()
        press.begin(at: 0)
        XCTAssertNil(press.hold(at: 0.579))
        XCTAssertEqual(press.chargeProgress(at: 0.58), 1)
        XCTAssertEqual(press.hold(at: 0.58), .openPanel)
        XCTAssertNil(press.hold(at: 0.65))
        XCTAssertNil(press.release(at: 0.8))
        XCTAssertFalse(press.isPressed)
    }

    func testOverdueReleaseStillOpensAndCancelledPressDoesNothing() {
        var press = GH7RailPress()
        press.begin(at: 0)
        XCTAssertEqual(press.release(at: 0.581), .openPanel)
        press.begin(at: 1)
        press.cancel()
        XCTAssertEqual(press.chargeProgress(at: 1.38), 0)
        XCTAssertNil(press.hold(at: 1.7))
        XCTAssertNil(press.release(at: 1.7))
    }

    func testTwoHoldsToggleEachRailPanelWithoutAShortAction() {
        enum Panel: CaseIterable { case guides, peaking, focus }
        for target in Panel.allCases {
            var panel: Panel?
            var press = GH7RailPress()
            for time in [0.0, 1.0] {
                press.begin(at: time)
                XCTAssertEqual(press.hold(at: time + 0.58), .openPanel)
                panel = GH7MonitorFeedback.toggledPanel(target, current: panel)
                XCTAssertEqual(panel, time == 0 ? target : nil)
                XCTAssertNil(press.release(at: time + 0.7))
            }
        }
    }

    func testFeedbackDurationAndEscapePriority() {
        XCTAssertEqual(GH7MonitorFeedback.Notice.quick.duration, 1.5)
        XCTAssertEqual(GH7MonitorFeedback.Notice.warning.duration, 3)
        typealias Layer = GH7MonitorFeedback.EscapeLayer
        XCTAssertEqual(Layer.top(menu: true, magnified: true, panel: true, wireless: true), .cameraMenu)
        XCTAssertEqual(Layer.top(menu: false, magnified: true, panel: true, wireless: true), .magnification)
        XCTAssertEqual(Layer.top(menu: false, magnified: false, panel: true, wireless: true), .bottomPanel)
        XCTAssertEqual(Layer.top(menu: false, magnified: false, panel: false, wireless: true), .wireless)
        XCTAssertNil(Layer.top(menu: false, magnified: false, panel: false, wireless: false))
    }

    func testMountedMeterStartsAtCurrentSignalWithoutAnimatingFromZero() {
        let sample = GH7AudioMeterBallistics.normalized(level: 0, peak: 8, db: -15, scale: 25)
        var meter = GH7AudioMeterBallistics(initialLevel: sample)
        XCTAssertEqual(meter.level(at: 1), 33.0 / 48, accuracy: 1e-9)
        XCTAssertNil(meter.receive(sample, at: 1))
        XCTAssertEqual(GH7AudioMeterBallistics(initialLevel: .nan).level(at: 1), 0)
    }

    func testColdSilenceDoesNotStartAnAnimationAndAttackIsImmediate() throws {
        var meter = GH7AudioMeterBallistics()
        XCTAssertNil(meter.receive(0, at: 0))
        XCTAssertEqual(meter.level(at: 1), 0)
        let attack = try XCTUnwrap(meter.receive(0.75, at: 2))
        XCTAssertEqual(attack.duration, 0)
        XCTAssertEqual(meter.level(at: 2), 0.75)
        XCTAssertNil(meter.receive(0.75, at: 3))
    }

    func testOneSilentFrameDecaysSmoothlyAndReturnsToStrongInput() throws {
        var meter = GH7AudioMeterBallistics()
        _ = meter.receive(1, at: 0)
        let release = try XCTUnwrap(meter.receive(0, at: 1))
        XCTAssertEqual(release.duration, 1 / 1.2, accuracy: 1e-9)
        XCTAssertEqual(meter.level(at: 1), 1)
        XCTAssertEqual(meter.level(at: 1 + 1.0 / 30), 1 - 1.2 / 30, accuracy: 1e-9)
        let recovered = try XCTUnwrap(meter.receive(1, at: 1 + 1.0 / 30))
        XCTAssertEqual(recovered.duration, 0)
        XCTAssertEqual(meter.level(at: 1 + 1.0 / 30), 1)
    }

    func testRetargetedReleaseRemainsContinuousThenSettlesAtZero() throws {
        var meter = GH7AudioMeterBallistics()
        _ = meter.receive(1, at: 0)
        _ = meter.receive(0.2, at: 0.2)
        let current = meter.level(at: 0.4)
        let retarget = try XCTUnwrap(meter.receive(0, at: 0.4))
        XCTAssertEqual(retarget.from, current)
        XCTAssertEqual(meter.level(at: 2), 0)
        XCTAssertNil(meter.receive(0, at: 3))

        for sample in 0...240 {
            let level = Double(sample) / 240
            let segments = (0..<12).map { GH7AudioMeterBallistics.coverage(of: $0, level: level) }
            XCTAssertTrue(zip(segments, segments.dropFirst()).allSatisfy { $0 >= $1 })
            XCTAssertEqual(segments.reduce(0, +), level * 12, accuracy: 1e-9)
        }
    }
}
