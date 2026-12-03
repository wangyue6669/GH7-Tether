import XCTest
@testable import GH7ControlPresentation
@testable import GH7MacControlKit

final class CinemaFocusShortcutTests: XCTestCase {
    func testCommandNumbersRequireVisibleBookmarkedUSBSlotsInManualFocus() {
        var focus = GH7CinemaFocusState(bookmarks: [.a: 100, .e: 500], isManualFocusMode: true, visibleBookmarkCount: 5)
        func policy(usb: Bool = true) -> CinemaFocusShortcutPolicy {
            .init(focus: focus, usbControllable: usb, aiExpanded: false)
        }
        XCTAssertEqual((1...5).compactMap { policy().rackSlot(for: $0) }, [.a, .e])
        XCTAssertEqual(policy().rackSlot(for: 1), .a)
        XCTAssertEqual(policy().rackSlot(for: 5), .e)
        focus.visibleBookmarkCount = 4
        XCTAssertNil(policy().rackSlot(for: 5)) // A stale hidden bookmark never gets a motor command.
        focus.visibleBookmarkCount = 5
        focus.bookmarks[.b] = 200
        focus.bookmarks[.c] = 300
        focus.bookmarks[.d] = 400
        XCTAssertEqual((1...5).map { policy().rackSlot(for: $0) }, [.a, .b, .c, .d, .e])
        XCTAssertNil(policy().rackSlot(for: 0))
        XCTAssertNil(policy().rackSlot(for: 6))
        XCTAssertNil(policy(usb: false).rackSlot(for: 1))
        focus.isManualFocusMode = false
        XCTAssertNil(policy().rackSlot(for: 1))
    }

    func testBookmarkSlotTapOverwriteAndHoverDeleteUseTheSameLocalActions() {
        var scheduler = GH7CinemaFocusScheduler()
        scheduler.setManualFocusMode(true)
        scheduler.confirm(1400)
        let empty = CinemaFocusBookmarkControls(slot: .a, focus: scheduler.state)
        XCTAssertFalse(empty.showsDelete(hovered: true))
        guard case .focusSetBookmark(.a) = empty.primaryAction else { return XCTFail("Expected first tap to set A") }
        scheduler.setBookmark(.a)

        var stored = CinemaFocusBookmarkControls(slot: .a, focus: scheduler.state)
        XCTAssertTrue(stored.active)
        XCTAssertFalse(stored.showsDelete(hovered: false))
        XCTAssertTrue(stored.showsDelete(hovered: true))
        guard case .focusRack(.a) = stored.primaryAction else { return XCTFail("Expected stored tap to move to A") }
        guard case .focusSetBookmark(.a) = stored.overwriteAction else { return XCTFail("Expected context action to update A") }
        scheduler.confirm(1900)
        scheduler.setBookmark(.a)
        XCTAssertEqual(scheduler.state.bookmarks[.a], 1900)
        scheduler.confirm(1600)
        scheduler.startRack(to: .a, at: 10)
        XCTAssertTrue(scheduler.state.isRacking)

        guard case .focusClearBookmark(.a) = stored.clearAction else { return XCTFail("Expected delete to clear A") }
        scheduler.clearBookmark(.a)
        XCTAssertFalse(scheduler.state.isRacking)
        XCTAssertEqual(scheduler.state.visibleBookmarkSlots, [.a, .b])
        XCTAssertNil(scheduler.state.bookmarks[.a])
        stored = CinemaFocusBookmarkControls(slot: .a, focus: scheduler.state)
        XCTAssertFalse(stored.showsDelete(hovered: true))
        guard case .focusSetBookmark(.a) = stored.primaryAction else { return XCTFail("Expected cleared A to be reusable") }
        scheduler.confirm(1800)
        scheduler.setBookmark(.a)
        for slot in [GH7FocusBookmarkSlot.c, .d, .e] {
            scheduler.addBookmarkSlot()
            scheduler.setBookmark(slot)
        }
        XCTAssertEqual(scheduler.state.visibleBookmarkSlots, [.a, .b, .c, .d, .e])
        XCTAssertEqual(scheduler.state.bookmarks[.e], 1800)
        guard case .focusScrubPosition(let target) = CinemaFocusBookmarkControls.farFocus else {
            return XCTFail("Far focus must use absolute scrubbing")
        }
        XCTAssertEqual(target, GH7FocusEncoderScale.travel.upperBound)
    }

    func testEscapeStopsRackBeforeClosingAIAndFallsThroughWhenIdle() {
        var state = GH7CinemaFocusState(currentPosition: 1200, bookmarks: [.a: 800], isManualFocusMode: true)
        state.activeRack = .init(start: 1200, target: 800, beganAt: 10, duration: 3)
        XCTAssertEqual(CinemaFocusShortcutPolicy(focus: state, usbControllable: true, aiExpanded: true).escapeAction, .stopRack)
        state.activeRack = nil
        XCTAssertEqual(CinemaFocusShortcutPolicy(focus: state, usbControllable: true, aiExpanded: true).escapeAction, .closeAI)
        XCTAssertNil(CinemaFocusShortcutPolicy(focus: state, usbControllable: true, aiExpanded: false).escapeAction)
    }
}
