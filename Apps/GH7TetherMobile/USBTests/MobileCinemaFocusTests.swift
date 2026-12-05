import Foundation
import GH7TetherCore
import XCTest
@testable import GH7MobileWireless

final class MobileCinemaFocusTests: XCTestCase {
    func testTouchActionsSetOverwriteAndClearActiveBookmark() throws {
        var focus = GH7CinemaFocusScheduler()
        focus.setManualFocusMode(true)
        XCTAssertEqual(focus.state.visibleBookmarkSlots, [.a, .b])

        focus.confirm(1150)
        MobileFocusAction.set(.a).apply(to: &focus, at: 0)
        focus.confirm(1200)
        MobileFocusAction.set(.a).apply(to: &focus, at: 1)
        XCTAssertEqual(focus.state.bookmarks[.a], 1200)

        for _ in 0..<4 { MobileFocusAction.add.apply(to: &focus, at: 2) }
        XCTAssertEqual(focus.state.visibleBookmarkSlots, [.a, .b, .c, .d, .e])
        focus.confirm(2650)
        MobileFocusAction.set(.e).apply(to: &focus, at: 2)
        MobileFocusAction.rack(.a).apply(to: &focus, at: 3)
        XCTAssertEqual(focus.state.rackTargetSlot, .a)
        XCTAssertEqual(try XCTUnwrap(focus.state.activeRack).target, 1200)
        XCTAssertFalse(MobileFocusAction.clear(.e).interrupts(focus.state))
        XCTAssertTrue(MobileFocusAction.clear(.a).interrupts(focus.state))

        MobileFocusAction.clear(.a).apply(to: &focus, at: 4)
        XCTAssertNil(focus.state.bookmarks[.a])
        XCTAssertNil(focus.nextCommand(at: 5))
        XCTAssertFalse(focus.state.isRacking)

        focus.confirm(1300)
        MobileFocusAction.set(.a).apply(to: &focus, at: 5)
        XCTAssertEqual(focus.state.bookmarks[.a], 1300)
        MobileFocusAction.removeLast.apply(to: &focus, at: 6)
        XCTAssertNil(focus.state.bookmarks[.e])
        XCTAssertEqual(focus.state.visibleBookmarkSlots, [.a, .b, .c, .d])
    }

    func testAbsoluteFocusWriteUsesBoundedKnownRecipe() throws {
        let recipe = try MobileUSBCommand.focusEncoderPosition(1600, speed: 1)
        XCTAssertEqual(recipe.opcode, 0x9416)
        XCTAssertEqual(recipe.parameters, [0x03010032])
        XCTAssertEqual(recipe.outData, Data([0x32, 0x00, 0x01, 0x03, 8, 0, 0, 0, 0x40, 0x06, 0, 0, 1, 0, 0, 0]))
        XCTAssertTrue(MobileUSBCommand.permitted(recipe))
        XCTAssertThrowsError(try MobileUSBCommand.focusEncoderPosition(499, speed: 1))
        XCTAssertThrowsError(try MobileUSBCommand.focusEncoderPosition(3201, speed: 1))
        XCTAssertThrowsError(try MobileUSBCommand.focusEncoderPosition(1600, speed: 6))
    }
}
