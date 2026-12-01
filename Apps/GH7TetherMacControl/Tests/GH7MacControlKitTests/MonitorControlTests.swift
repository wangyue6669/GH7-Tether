import GH7TetherCore
import XCTest
@testable import GH7ControlPresentation

final class MonitorControlTests: XCTestCase {
    func testGuideShortPressCyclesAndLongPressDoesNotCycleOnRelease() {
        var interaction = CinemaInteraction()
        var press = GH7RailPress()
        press.begin(at: 0)
        XCTAssertEqual(press.chargeProgress(at: 0.1), 0)
        if press.release(at: 0.1) == .toggle { interaction.apply(.guides) }
        XCTAssertEqual(interaction.guide, .thirds)
        XCTAssertNil(interaction.panel)
        press.begin(at: 1)
        XCTAssertEqual(press.chargeProgress(at: 1.17), 0)
        XCTAssertEqual(press.chargeProgress(at: 1.38), 0.5, accuracy: 1e-12)
        XCTAssertNil(press.hold(at: 1.38))
        XCTAssertEqual(press.chargeProgress(at: 1.58), 1)
        if press.hold(at: 1.58) == .openPanel { interaction.toggle(.workflow(.guides)) }
        XCTAssertNil(press.release(at: 1.6))
        XCTAssertEqual(interaction.guide, .thirds)
        XCTAssertEqual(interaction.panel, .workflow(.guides))
    }

    func testReleasingWhileChargeRingIsHalfFullDoesNotOpenPeakingPanel() {
        var press = GH7RailPress()
        press.begin(at: 0)
        XCTAssertEqual(press.chargeProgress(at: 0.38), 0.5, accuracy: 1e-12)
        XCTAssertEqual(press.release(at: 0.38), .toggle)
        XCTAssertEqual(press.chargeProgress(at: 0.58), 0)
        XCTAssertNil(press.hold(at: 0.58))
    }

    func testEachRailPanelOpensThenClosesOnTwoHolds() {
        for target in [CinemaPanel.workflow(.guides), .peaking, .focus] {
            var interaction = CinemaInteraction()
            var press = GH7RailPress()
            for time in [0.0, 1.0] {
                press.begin(at: time)
                if press.hold(at: time + 0.58) == .openPanel { interaction.toggle(target) }
                XCTAssertEqual(interaction.panel, time == 0 ? target : nil)
                XCTAssertNil(press.release(at: time + 0.7))
            }
        }
    }

    func testBothAudioChannelsUseTheSharedContinuousRelease() {
        var left = GH7AudioMeterBallistics()
        var right = GH7AudioMeterBallistics()
        XCTAssertNil(left.receive(0, at: 0))
        _ = left.receive(1, at: 0.1)
        _ = right.receive(0.5, at: 0.1)
        _ = left.receive(0, at: 0.5)
        _ = right.receive(0, at: 0.5)
        XCTAssertEqual(left.level(at: 0.7), 0.76, accuracy: 1e-9)
        XCTAssertEqual(right.level(at: 0.7), 0.26, accuracy: 1e-9)
        for level in [left.level(at: 0.71), right.level(at: 0.71)] {
            let opacities = (0..<12).map { GH7AudioMeterBallistics.coverage(of: $0, level: level) }
            XCTAssertEqual(opacities, opacities.sorted(by: >))
            XCTAssertTrue(opacities.contains { $0 > 0 && $0 < 1 })
        }
        XCTAssertEqual(left.level(at: 1.4), 0)
        XCTAssertEqual(right.level(at: 1.4), 0)
    }
}
