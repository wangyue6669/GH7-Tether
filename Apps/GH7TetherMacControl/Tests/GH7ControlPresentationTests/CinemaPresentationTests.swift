import CoreGraphics
import GH7MacControlKit
import XCTest
@testable import GH7ControlPresentation

final class CinemaPresentationTests: XCTestCase {
    func testCameraReadoutsFormatConfirmedUnitsAndAvoidSentinels() {
        XCTAssertEqual(CinemaReadout.value(.shutterSpeed, 62_500), "1/62.5")
        XCTAssertEqual(CinemaReadout.value(.shutterSpeed, 0x8000_09c4), "2.5″")
        XCTAssertEqual(CinemaReadout.value(.shutterAngle, 18_000), "180.0°")
        XCTAssertEqual(CinemaReadout.value(.shutterAngle, 0xffff), "—")
        XCTAssertEqual(CinemaReadout.value(.aperture, 28), "F2.8")
        XCTAssertEqual(CinemaReadout.value(.aperture, 0xfffe), "—")
        XCTAssertEqual(CinemaReadout.value(.iso, UInt32.max), "AUTO")
        XCTAssertEqual(CinemaReadout.remaining(6_660), "111m")
        XCTAssertEqual(CinemaReadout.remaining(59), "59s")
        XCTAssertEqual(CinemaReadout.remaining(UInt32.max), "—")
    }

    func testCameraParameterReadoutsUseAvailableMode() {
        let values: [GH7ControlParameter: UInt32] = [.whiteBalance: 0x8011, .colorTemperature: 5600]
        let manual = CinemaParameter.whiteBalance.readout(values, capabilities: [:])
        XCTAssertEqual(manual.value, "5600K")
        XCTAssertEqual(manual.detail, "K2")
        let automatic = CinemaParameter.whiteBalance.readout([.whiteBalance: 2, .colorTemperature: 5600], capabilities: [:])
        XCTAssertEqual(automatic.value, "AWB")
        XCTAssertNil(automatic.detail)
        let invalidAngle = CinemaParameter.shutter.readout([.shutterAngle: 0xffff, .shutterSpeed: 60_000], capabilities: [:])
        XCTAssertEqual(invalidAngle.value, "1/60")
    }

    func testTimecodeAndExposureStepRespectBoundaries() {
        XCTAssertEqual(CinemaReadout.timecode(0), "00:00:00")
        XCTAssertEqual(CinemaReadout.timecode(84), "00:01:24")
        XCTAssertEqual(CinemaReadout.timecode(3665), "01:01:05")
        let choices: [UInt32] = [.max, 320, 400]
        XCTAssertEqual(CinemaReadout.adjacent(in: choices, selected: 320, offset: -1), .max)
        XCTAssertEqual(CinemaReadout.adjacent(in: choices, selected: 320, offset: 1), 400)
        XCTAssertNil(CinemaReadout.adjacent(in: choices, selected: 400, offset: 1))
        XCTAssertNil(CinemaReadout.adjacent(in: choices, selected: 360, offset: 1))
    }

    func testGuideShapesUseImageBoundsAndCycleBackToOff() {
        let image = CGRect(x: 48, y: 23, width: 960, height: 540)
        XCTAssertEqual(CinemaGuide.thirds.area(in: image), image)
        let scope = CinemaGuide.scope.area(in: image)
        XCTAssertEqual(scope.width / scope.height, 2.39, accuracy: 0.0001)
        XCTAssertEqual(scope.midY, image.midY, accuracy: 0.001)
        XCTAssertEqual(CinemaGuide.safe.area(in: image), CGRect(x: 96, y: 50, width: 864, height: 486))
        XCTAssertEqual(CinemaGuide.off.next.next.next.next, .off)
    }

    func testGuidesAndPeakingAnchorToTheirRailButtons() {
        XCTAssertEqual(CinemaPanel.workflow(.guides).railAnchor, .guides)
        XCTAssertEqual(CinemaPanel.peaking.railAnchor, .peaking)
        XCTAssertTrue(CinemaRailPanelAnchor.guides.alignsTop)
        XCTAssertFalse(CinemaRailPanelAnchor.peaking.alignsTop)
        XCTAssertNil(CinemaPanel.dial(.iso).railAnchor)
        XCTAssertNil(CinemaPanel.workflow(.body).railAnchor)
    }

    func testShortcutStateKeepsOnlyOnePanelOpen() {
        var state = CinemaInteraction()
        state.toggle(.dial(.iso))
        XCTAssertEqual(state.panel, .dial(.iso))
        XCTAssertTrue(state.apply(.focus))
        XCTAssertEqual(state.panel, .focus)
        XCTAssertTrue(state.apply(.escape))
        XCTAssertNil(state.panel)
        XCTAssertFalse(state.apply(.escape))
        state.toggle(.peaking)
        XCTAssertTrue(state.apply(.clean))
        XCTAssertTrue(state.clean)
        XCTAssertNil(state.panel)
        XCTAssertTrue(state.apply(.guides))
        XCTAssertEqual(state.guide, .thirds)
        XCTAssertTrue(state.apply(.clean))
        XCTAssertFalse(state.clean)
    }

    func testShortcutParsingDistinguishesShiftedKeysAndSystemCombinations() {
        XCTAssertEqual(CinemaShortcut(characters: "H", shift: true, usesSystemModifier: false), .clean)
        XCTAssertEqual(CinemaShortcut(characters: "[", shift: false, usesSystemModifier: false), .farSlow)
        XCTAssertEqual(CinemaShortcut(characters: "[", shift: true, usesSystemModifier: false), .farFast)
        XCTAssertEqual(CinemaShortcut(characters: "}", shift: true, usesSystemModifier: false), .nearFast)
        XCTAssertEqual(CinemaShortcut(characters: "\u{1b}", shift: false, usesSystemModifier: false), .escape)
        XCTAssertNil(CinemaShortcut(characters: "h", shift: false, usesSystemModifier: true))
    }

    func testDisconnectClearsActiveControlPanel() {
        var state = CinemaInteraction()
        state.toggle(.focus)
        state.disconnect()
        XCTAssertNil(state.panel)
        state.toggle(.peaking)
        state.disconnect()
        XCTAssertNil(state.panel)
    }
}

final class CinemaWorkspaceTests: XCTestCase {
    func testMediaUnreadDotClearsOnMediaAndOnlyNewTakeCanSetItAgain() {
        var navigation = CinemaNavigationState()
        let first = UUID()
        let second = UUID()
        XCTAssertEqual(navigation.workspace, .camera)
        navigation.observeNewestTake(first)
        XCTAssertTrue(navigation.unreadMedia)
        navigation.select(.settings)
        XCTAssertTrue(navigation.unreadMedia)
        navigation.select(.media)
        XCTAssertFalse(navigation.unreadMedia)
        navigation.observeNewestTake(second)
        XCTAssertFalse(navigation.unreadMedia)
        navigation.select(.camera)
        navigation.observeNewestTake(second)
        XCTAssertFalse(navigation.unreadMedia)
        navigation.observeNewestTake(UUID())
        XCTAssertTrue(navigation.unreadMedia)
    }

    func testPreviewTapOnlyAllowsSmallPointerMovement() {
        XCTAssertTrue(CinemaPreviewPress.isTapMovement(.zero))
        XCTAssertTrue(CinemaPreviewPress.isTapMovement(CGSize(width: 6, height: 8)))
        XCTAssertFalse(CinemaPreviewPress.isTapMovement(CGSize(width: 11, height: 4)))
    }

    func testShootingTimecodeUsesFrameRateAndFourFields() {
        XCTAssertEqual(CinemaReadout.shootingTimecode(elapsed: 0, fpsLabel: "29.97"), "00:00:00:00")
        XCTAssertEqual(CinemaReadout.shootingTimecode(elapsed: 1.5, fpsLabel: "24"), "00:00:01:12")
        XCTAssertEqual(CinemaReadout.shootingTimecode(elapsed: 1.5, fpsLabel: "60"), "00:00:01:30")
        XCTAssertEqual(CinemaReadout.shootingTimecode(elapsed: .nan, fpsLabel: nil), "00:00:00:00")
    }
}

final class CinemaCardPaginationTests: XCTestCase {
    func testOnlyUnfilteredLibraryChainsAutomaticallyAsNewPagesArrive() {
        for count in [0, 25, 50, 100] {
            XCTAssertEqual(CinemaCardPagination.automaticTrigger(filter: .all, objectCount: count), count)
            for filter in GH7CardMediaFilter.allCases where filter != .all {
                XCTAssertNil(CinemaCardPagination.automaticTrigger(filter: filter, objectCount: count))
            }
        }
    }
}
