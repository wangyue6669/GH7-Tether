import GH7TetherCore
import XCTest
@testable import GH7ControlPresentation
@testable import GH7MacControlKit

final class CinemaExposureDialTests: XCTestCase {
    func testSliderReachesEveryDiscreteApertureISOAndTemperatureIndex() {
        for count in [18, 76, 85] {
            let choices = (0..<count).map { UInt32($0 * 3 + 21) }
            let dial = CinemaExposureDial(choices: choices, selected: choices[0])
            for (index, choice) in choices.enumerated() {
                XCTAssertEqual(dial.value(at: Double(index) / Double(count - 1)), choice)
            }
            XCTAssertEqual(dial.value(at: -1), choices.first)
            XCTAssertEqual(dial.value(at: 2), choices.last)
            XCTAssertEqual(dial.value(at: 0.5), choices[count / 2])
        }
        XCTAssertNil(CinemaExposureDial(choices: [], selected: nil).value(at: 0.5))
        XCTAssertNil(CinemaExposureDial(choices: [1], selected: nil).value(at: .nan))
    }

    func testSliderDragPreviewsEveryMoveAndWritesOnlyOnRelease() {
        let dial = CinemaExposureDial(choices: [320, 400, 500, 640, 800], selected: 320)
        for position in 0...120 {
            let fraction = Double(position) / 120
            let event = dial.slider(at: fraction, released: false)
            XCTAssertEqual(event.preview, dial.value(at: fraction))
            XCTAssertNil(event.write)
        }
        let released = dial.slider(at: 1.4, released: true)
        XCTAssertEqual(released.write, 800)
        XCTAssertNil(released.preview)
        XCTAssertNil(dial.slider(at: 0, released: true).write)
        XCTAssertNil(dial.commit(777))
    }

    func testArrowKeysStepOnceThroughActualCameraOrder() throws {
        let dial = CinemaExposureDial(choices: [UInt32.max, 320, 400], selected: 320)
        for arrow in ["\u{F702}", "\u{F701}"] {
            let key = try XCTUnwrap(CinemaDialStep(arrow: arrow))
            XCTAssertEqual(dial.step(key), UInt32.max)
        }
        for arrow in ["\u{F703}", "\u{F700}"] {
            let key = try XCTUnwrap(CinemaDialStep(arrow: arrow))
            XCTAssertEqual(dial.step(key), 400)
        }
        XCTAssertNil(CinemaDialStep(arrow: " "))
        XCTAssertNil(CinemaExposureDial(choices: [320], selected: 320).step(.next))
        let unknown = CinemaExposureDial(choices: [320, 400], selected: nil)
        XCTAssertEqual(unknown.step(.next), 320)
        XCTAssertEqual(unknown.step(.previous), 400)
    }

    func testLockedParametersExplainCauseAndPartialWhiteBalanceStaysAdjustable() throws {
        for parameter in CinemaParameter.allCases {
            let locked = try XCTUnwrap(parameter.lockNotice(in: [:]))
            XCTAssertTrue(locked.contains("未提供可调"))
            XCTAssertTrue(locked.contains("重新读取"))
        }
        XCTAssertTrue(try XCTUnwrap(CinemaParameter.iris.lockNotice(in: [:])).contains("镜头光圈环"))
        let capabilities: [GH7ControlParameter: GH7Capability] = [
            .shutterAngle: GH7Capability(current: 18_000, choices: []),
            .shutterSpeed: GH7Capability(current: 60_000, choices: [60_000, 80_000]),
            .whiteBalance: GH7Capability(current: 2, choices: [2, 4]),
            .colorTemperature: GH7Capability(current: 5600, choices: [])
        ]
        XCTAssertEqual(CinemaParameter.shutter.adjustableKeys(in: capabilities), [.shutterSpeed])
        XCTAssertEqual(CinemaParameter.whiteBalance.adjustableKeys(in: capabilities), [.whiteBalance])
        XCTAssertNil(CinemaParameter.shutter.lockNotice(in: capabilities))
        XCTAssertNil(CinemaParameter.whiteBalance.lockNotice(in: capabilities))
    }

    func testHighRateShortSwipeStaysWithinTwoAndAHalfDetents() {
        let displacement = preciseSwipe(frames: 36, frequency: 120, delta: -80)
        XCTAssertLessThanOrEqual(displacement, 2.5)
        XCTAssertEqual(displacement, 3.6 * (1.0 / 60 + 35.0 / 120), accuracy: 1e-9)
        print(String(format: "WHEEL_120HZ_SHORT=%.4f detents", displacement))
    }

    func testSlowPreciseSwipeCanReachOneDetent() {
        let displacement = preciseSwipe(frames: 15, frequency: 60, delta: -18)
        XCTAssertEqual(displacement, 15 * 20 * log1p(18.0 / 20) / 340, accuracy: 1e-9)
        XCTAssertLessThan(displacement, 1.1)
        XCTAssertEqual(displacement.rounded(), 1)
        print(String(format: "WHEEL_60HZ_FINE=%.4f detents", displacement))
    }

    func testLongSwipeDampsAfterTwoStopsAndCannotFlyAcrossTheBarrel() {
        let linear = preciseSwipe(frames: 30, frequency: 60, delta: -200)
        XCTAssertEqual(linear, 1.8, accuracy: 1e-9)
        let brief = preciseSwipe(frames: 96, frequency: 120, delta: -800)
        XCTAssertLessThan(brief, 3.6 * (1.0 / 60 + 95.0 / 120))
        XCTAssertGreaterThan(brief, 2)
        let sustained = preciseSwipe(frames: 900, frequency: 120, delta: -4_000)
        XCTAssertLessThanOrEqual(sustained, 4.5)
        XCTAssertGreaterThan(sustained, 4.49)
        XCTAssertEqual(sustained.rounded(), 4, "The half-detent snap must not add a fifth step")
        print(String(format: "WHEEL_120HZ_800MS=%.4f WHEEL_120HZ_MAX=%.6f", brief, sustained))
    }

    func testReverseMovementIsAvailableAtTheHydraulicCap() {
        var damper = CinemaWheelDamper()
        for index in 0..<400 {
            _ = damper.receive(x: -400, y: 0, precise: true, momentum: false,
                phase: index == 0 ? .began : .changed, timestamp: Double(index) * 0.008)
        }
        XCTAssertEqual(damper.receive(x: -400, y: 0, precise: true, momentum: false,
            phase: .changed, timestamp: 3.200), .ignored)
        guard case let .move(reversed, _) = damper.receive(x: 400, y: 0, precise: true,
            momentum: false, phase: .changed, timestamp: 3.208) else { return XCTFail("Expected reversal") }
        XCTAssertEqual(reversed, -3.6 * 0.008, accuracy: 1e-9)
    }

    func testEndedAndCancelledSettleImmediatelyAndRejectMomentumTails() {
        for phase: CinemaWheelDamper.Phase in [.ended, .cancelled] {
            var damper = CinemaWheelDamper()
            let dial = CinemaExposureDial(choices: [28, 32, 35], selected: 28)
            var motion = CinemaBarrelMotion(index: 0)
            for index in 0..<15 {
                switch damper.receive(x: -18, y: 0, precise: true, momentum: false,
                                       phase: index == 0 ? .began : .changed, timestamp: Double(index) / 60) {
                case let .move(step, settleOnIdle):
                    XCTAssertFalse(settleOnIdle)
                    motion.preview(motion.position + step, count: dial.choices.count)
                default: XCTFail("Expected phased movement without an idle timer")
                }
            }
            let released = damper.receive(x: -800, y: 0, precise: true, momentum: false, phase: phase, timestamp: 0.25)
            XCTAssertEqual(released, .settle)
            if released == .settle { XCTAssertEqual(motion.snap(using: dial), 32) }
            XCTAssertFalse(damper.isTrackingPreciseGesture)
            for index in 0..<24 {
                XCTAssertEqual(damper.receive(x: -900, y: 0, precise: true, momentum: true,
                    phase: .unphased, timestamp: 0.26 + Double(index) / 120), .ignored)
            }
            XCTAssertEqual(motion.position, 1)
            XCTAssertNil(motion.snap(using: dial))
            guard case let .move(first, _) = damper.receive(x: -80, y: 0, precise: true,
                momentum: false, phase: .began, timestamp: 0.5) else { return XCTFail("Expected new gesture") }
            XCTAssertEqual(first, 3.6 / 60, accuracy: 1e-9)
        }
    }

    func testMechanicalWheelThrottlesFastNotchesAndPreservesDirection() {
        var damper = CinemaWheelDamper()
        for (index, expected) in [CinemaWheelDamper.Effect.notch(.next), .ignored, .ignored, .notch(.next)].enumerated() {
            let time = [0, 0.085, 0.114, 0.115][index]
            XCTAssertEqual(damper.receive(x: 0, y: -120, precise: false, momentum: false,
                phase: .unphased, timestamp: time), expected)
        }
        XCTAssertEqual(damper.receive(x: 0, y: 120, precise: false, momentum: true,
            phase: .unphased, timestamp: 0.4), .ignored)
        XCTAssertEqual(damper.receive(x: 0, y: 120, precise: false, momentum: false,
            phase: .unphased, timestamp: 0.4), .notch(.previous))
    }

    func testPreciseWheelClampsSparseAndDenseContactIntervals() {
        var damper = CinemaWheelDamper()
        let events: [(CinemaWheelDamper.Phase, Double, Double, Double)] = [
            (.began, 0, -400, 1.0 / 60), (.changed, 0.001, 400, 0.001),
            (.changed, 0.1, -2000, 0.05), (.changed, 0.3, -120, 1.0 / 60)
        ]
        for (phase, time, delta, dt) in events {
            guard case let .move(step, _) = damper.receive(x: delta, y: 0, precise: true, momentum: false,
                phase: phase, timestamp: time) else { return XCTFail("Expected movement") }
            XCTAssertEqual(step, (delta < 0 ? 1 : -1) * 3.6 * dt, accuracy: 1e-9)
        }
    }

    private func preciseSwipe(frames: Int, frequency: Double, delta: Double) -> Double {
        var damper = CinemaWheelDamper()
        var position = 0.0
        for index in 0..<frames {
            guard case let .move(step, settleOnIdle) = damper.receive(x: delta, y: 0, precise: true, momentum: false,
                phase: index == 0 ? .began : .changed, timestamp: Double(index) / frequency) else { continue }
            XCTAssertFalse(settleOnIdle)
            XCTAssertLessThanOrEqual(abs(step), 3.6 / (index == 0 ? 60 : frequency) + 1e-9)
            position += step
        }
        return position
    }
}

extension CinemaExposureDialTests {
    func testLensClampWaitsForReadbackLeaseThenReanchorsNearWideEnd() {
        let choices: [UInt32] = [220, 180, 35, 32, 28]
        let dial = CinemaExposureDial(choices: choices, selected: 31, domain: .aperture)
        var motion = CinemaBarrelMotion(index: dial.index(of: 28))
        var commit = CinemaDialCommit()
        commit.offer(28, at: 7)
        XCTAssertEqual(commit.take(confirmed: 32, at: 7, final: true), 28)
        XCTAssertFalse(commit.allowsSynchronization(confirmed: 31, at: 7.449))
        XCTAssertEqual(motion.position, 4)
        XCTAssertTrue(commit.allowsSynchronization(confirmed: 31, at: 7.450))
        motion.synchronize(index: dial.index(of: 31), count: choices.count)
        XCTAssertEqual(motion.position, 3)
    }

    func testZoomApertureBetweenDescendingDetentsKeepsWideEndReference() {
        let choices: [UInt32] = [220, 200, 180, 160, 140, 130, 110, 100, 90, 80, 71, 63, 56, 50, 45, 40, 35, 32, 28]
        let dial = CinemaExposureDial(choices: choices, selected: 31, domain: .aperture)
        let index = dial.index(of: 31)
        XCTAssertEqual(index, choices.count - 2)
        XCTAssertEqual(dial.step(.next), 28)
        XCTAssertEqual(dial.step(.previous), 35)
        XCTAssertEqual(CinemaExposureDial(choices: [220, 32, 28], selected: 30, domain: .aperture).index(of: 30), 2)

        var motion = CinemaBarrelMotion(index: index)
        XCTAssertEqual(motion.position, Double(choices.count - 2))
        motion.synchronize(index: nil, count: choices.count)
        XCTAssertEqual(motion.detent(count: choices.count), index)
        motion.synchronize(index: dial.index(of: 31), count: choices.count)
        XCTAssertEqual(motion.detent(count: choices.count), index)
        motion.reset(index: nil, count: 3)
        XCTAssertEqual(motion.position, 2)

        var unknown = CinemaBarrelMotion(index: nil)
        unknown.preview(0.1, count: choices.count)
        XCTAssertFalse(unknown.hasReference)
        XCTAssertNil(unknown.snap(using: dial))
        unknown.synchronize(index: index, count: choices.count)
        XCTAssertTrue(unknown.hasReference)
        XCTAssertEqual(unknown.detent(count: choices.count), index)

        let opening = CinemaOptics.aperture(value: 31, choices: choices)
        XCTAssertGreaterThan(opening, 0.95)
        XCTAssertGreaterThan(opening, CinemaOptics.aperture(value: 32, choices: choices))
        XCTAssertLessThan(opening, CinemaOptics.aperture(value: 28, choices: choices))
    }

    func testDialUsesPhysicalDistancesAndKeepsSentinelsOutOfApproximation() {
        let shutter = CinemaExposureDial(choices: [0, 1_000, 0x8000_07d0, .max], selected: 0x8000_05dc,
                                         domain: .shutterSpeed)
        XCTAssertEqual(shutter.index(of: shutter.selected), 2) // 1.5s is closer to 2s than to 1s in log space.
        XCTAssertEqual(shutter.index(of: 800), 1) // 1.25s is closer to 1s in the same domain.
        XCTAssertNil(shutter.index(of: 0x8000_0000))
        XCTAssertEqual(shutter.index(of: .max), 3)

        let iso = CinemaExposureDial(choices: [.max, 320, 400, 500], selected: 430, domain: .iso)
        XCTAssertEqual(iso.index(of: 430), 2)
        XCTAssertEqual(iso.index(of: .max), 0)
        XCTAssertNil(CinemaExposureDial(choices: [320, 400], selected: .max, domain: .iso).index(of: .max))
        let kelvin = CinemaExposureDial(choices: [0x8010, 2_500, 5_600, 10_000], selected: 5_710, domain: .colorTemperature)
        XCTAssertEqual(kelvin.index(of: 5_710), 2)
        XCTAssertNil(kelvin.index(of: 0x8011))
        XCTAssertEqual(CinemaExposureDial(choices: [0, 17_000, 18_000], selected: 17_800, domain: .shutterAngle).index(of: 17_800), 2)
        XCTAssertEqual(GH7DialValueDomain.exposureCompensation.nearestIndex(to: UInt32(bitPattern: -70),
            in: [UInt32(bitPattern: -100), UInt32(UInt16(bitPattern: -50)), 0]), 1)
        XCTAssertNil(CinemaExposureDial(choices: [2, 4], selected: 3, domain: .discrete).index(of: 3))
    }
}
