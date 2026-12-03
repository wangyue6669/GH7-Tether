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

    func testEscapeStopsRackBeforeClosingAIAndFallsThroughWhenIdle() {
        var state = GH7CinemaFocusState(currentPosition: 1200, bookmarks: [.a: 800], isManualFocusMode: true)
        state.activeRack = .init(start: 1200, target: 800, beganAt: 10, duration: 3)
        XCTAssertEqual(CinemaFocusShortcutPolicy(focus: state, usbControllable: true, aiExpanded: true).escapeAction, .stopRack)
        state.activeRack = nil
        XCTAssertEqual(CinemaFocusShortcutPolicy(focus: state, usbControllable: true, aiExpanded: true).escapeAction, .closeAI)
        XCTAssertNil(CinemaFocusShortcutPolicy(focus: state, usbControllable: true, aiExpanded: false).escapeAction)
    }
}
