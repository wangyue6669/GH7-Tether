import CoreGraphics
import Foundation
import GH7MacControlKit
import XCTest
@testable import GH7ControlPresentation

final class CinemaMenuTransitionTests: XCTestCase {
    func testOnePendingRequestAndOnePointTwoSecondDeadline() throws {
        var transition = CinemaMenuTransition()
        XCTAssertTrue(transition.begin(opens: true, at: 40, previousLogID: nil))
        let request = try XCTUnwrap(transition.request)
        XCTAssertEqual(request.deadline, 41.2, accuracy: 0.000_001)
        XCTAssertFalse(transition.begin(opens: false, at: 40.1, previousLogID: nil))
        transition.expire(id: request.id, at: 41.199)
        XCTAssertEqual(transition.menuTransitioningTo, true)
        transition.expire(id: request.id, at: 41.2)
        XCTAssertNil(transition.menuTransitioningTo)
    }

    func testMenuAcknowledgementWaitsForMatchingFrameInBothDirections() {
        for opens in [true, false] {
            var transition = CinemaMenuTransition()
            transition.begin(opens: opens, at: 10, previousLogID: nil)
            transition.observe(menuIsOpen: opens, frameIsMenu: !opens)
            XCTAssertEqual(transition.request?.acknowledged, true)
            XCTAssertNil(transition.menuTransitioningTo)
            XCTAssertEqual(transition.presentationTarget, opens)
            XCTAssertFalse(transition.canSendPreviewTap(menuIsOpen: opens, frameIsMenu: !opens, viewportMoving: false))
            transition.observe(menuIsOpen: opens, frameIsMenu: opens)
            XCTAssertNil(transition.presentationTarget)
            XCTAssertTrue(transition.canSendPreviewTap(menuIsOpen: opens, frameIsMenu: opens, viewportMoving: false))
        }
    }

    func testIncomingMenuFrameSettlesBeforeFlagButTapWaitsForAgreement() {
        var transition = CinemaMenuTransition()
        transition.begin(opens: true, at: 1, previousLogID: nil)
        transition.observe(menuIsOpen: false, frameIsMenu: true)
        XCTAssertNil(transition.menuTransitioningTo)
        XCTAssertFalse(transition.canSendPreviewTap(menuIsOpen: false, frameIsMenu: true, viewportMoving: false))
        XCTAssertFalse(transition.canSendPreviewTap(menuIsOpen: true, frameIsMenu: true, viewportMoving: true))
        XCTAssertTrue(transition.canSendPreviewTap(menuIsOpen: true, frameIsMenu: true, viewportMoving: false))
    }

    func testRefusalIgnoresPreviousLogAndOtherDirection() {
        let previous = UUID()
        var transition = CinemaMenuTransition()
        transition.begin(opens: false, at: 1, previousLogID: previous)
        transition.reject(opens: false, logID: previous)
        transition.reject(opens: true, logID: UUID())
        XCTAssertEqual(transition.menuTransitioningTo, false)
        transition.reject(opens: false, logID: UUID())
        XCTAssertNil(transition.menuTransitioningTo)
    }

    func testResetAndStaleTimeoutCannotClearNewRequest() throws {
        var transition = CinemaMenuTransition()
        transition.begin(opens: true, at: 2, previousLogID: nil)
        let old = try XCTUnwrap(transition.request)
        transition.reset()
        XCTAssertNil(transition.request)
        transition.begin(opens: false, at: 3, previousLogID: nil)
        transition.expire(id: old.id, at: 10)
        XCTAssertEqual(transition.menuTransitioningTo, false)
    }

    func testSharpFrameUsesExistingNormalizedMappingForMenuAndTouchAF() throws {
        let transition = CinemaMenuTransition()
        let viewport = CGSize(width: 1200, height: 800)
        for menu in [false, true] {
            let image = menu ? CGSize(width: 960, height: 640) : CGSize(width: 640, height: 360)
            let target = try XCTUnwrap(GH7TouchCoordinates.imageRect(in: viewport, image: image))
            let location = CGPoint(x: target.minX + target.width * 0.125, y: target.minY + target.height * 0.625)
            XCTAssertTrue(transition.canSendPreviewTap(menuIsOpen: menu, frameIsMenu: menu, viewportMoving: false))
            let mapped = try XCTUnwrap(GH7TouchCoordinates.map(location, view: viewport, image: image))
            XCTAssertEqual(mapped.x, 125)
            XCTAssertEqual(mapped.y, 625)
            let route = CinemaPreviewTap.route(streaming: true, menuIsOpen: menu, panel: nil, point: mapped)
            XCTAssertEqual(route, menu ? .menu(mapped) : .autofocus(mapped))
        }
        XCTAssertFalse(transition.canSendPreviewTap(menuIsOpen: false, frameIsMenu: nil, viewportMoving: false))
    }
}
