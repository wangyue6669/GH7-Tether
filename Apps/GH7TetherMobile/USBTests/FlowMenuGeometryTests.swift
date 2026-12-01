import CoreGraphics
import Foundation
import XCTest
@testable import GH7MobileWireless

final class FlowMenuGeometryTests: XCTestCase {
    func testExplicitOpeningIsAuthoritativeUntilCloseOrAnObservedMenuFrameDisappears() {
        var menu = GH7MenuObservation()
        menu.confirm(open: true)
        XCTAssertTrue(menu.observe(width: 640, height: 480))
        XCTAssertFalse(menu.observe(width: 1280, height: 720))
        XCTAssertTrue(menu.isOpen)
        XCTAssertTrue(GH7MenuObservation.alreadyInRequestedState(open: true, code: 0x201d))
        XCTAssertFalse(GH7MenuObservation.alreadyInRequestedState(open: true, code: 0x2002))
        XCTAssertTrue(GH7MenuObservation.alreadyInRequestedState(open: false, code: 0x201d))
        XCTAssertTrue(GH7MenuObservation.alreadyInRequestedState(open: false, code: 0x2002))
        menu.confirm(open: false)
        XCTAssertFalse(menu.isOpen)
        for _ in 0..<90 { XCTAssertFalse(menu.observe(width: 960, height: 640)) }
        XCTAssertFalse(menu.isOpen)
        _ = menu.observe(width: 640, height: 480)
        XCTAssertTrue(menu.observe(width: 960, height: 640))
        XCTAssertTrue(menu.isOpen)
        _ = menu.observe(width: 640, height: 480)
        XCTAssertFalse(menu.isOpen)
    }

    func testFeatheredMenuHitTestsUseTheRenderedAspectFitIncludingAllEdges() throws {
        for compact in [false, true] {
            let viewport = CGSize(width: 760, height: 370)
            for image in [CGSize(width: 640, height: 480), CGSize(width: 960, height: 640)] {
                let rect = try XCTUnwrap(GH7MenuGeometry.rect(viewport: viewport, image: image, compact: compact))
                XCTAssertEqual(rect.midX, 380, accuracy: 0.001)
                XCTAssertEqual(rect.midY, 185, accuracy: 0.001)
                XCTAssertEqual(rect.width / rect.height, image.width / image.height, accuracy: 0.001)
                XCTAssertLessThanOrEqual(rect.height, viewport.height * 0.80 + 0.001)
                let corners: [(CGPoint, GH7OpticalPoint)] = [
                    (.init(x: rect.minX, y: rect.minY), .init(x: 0, y: 0)),
                    (.init(x: rect.maxX, y: rect.minY), .init(x: 1000, y: 0)),
                    (.init(x: rect.minX, y: rect.maxY), .init(x: 0, y: 1000)),
                    (.init(x: rect.maxX, y: rect.maxY), .init(x: 1000, y: 1000)),
                    (.init(x: rect.midX, y: rect.midY), .center)
                ]
                for (point, expected) in corners { XCTAssertEqual(GH7MenuGeometry.menuPoint(point, in: rect), expected) }
                XCTAssertNil(GH7MenuGeometry.menuPoint(.init(x: rect.maxX + 0.01, y: rect.midY), in: rect))
                XCTAssertNil(GH7MenuGeometry.menuPoint(.init(x: rect.midX, y: rect.minY - 0.01), in: rect))
            }
        }
    }
}
