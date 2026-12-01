import XCTest
@testable import GH7ControlPresentation

final class FlowLayoutTests: XCTestCase {
    func testDefaultAndMinimumWidthsReserveBothRightRailsAndDockCards() {
        for width in [CinemaMonitorWidth.minimumWindow, CinemaMonitorWidth.defaultWindow] {
            let viewfinder = CinemaMonitorWidth.content(in: width, clean: false)
            XCTAssertEqual(viewfinder + CinemaMonitorWidth.actionRail + CinemaMonitorWidth.navigationRail, width)
            let summary = CinemaMonitorWidth.showsDockSummary(in: viewfinder)
            let scope = CinemaMonitorWidth.maximumScope(in: viewfinder, summary: summary)
            let gapCount = summary ? 5.0 : 4.0
            let reserved = 2 * CinemaMonitorWidth.dockCard + 2 * CinemaMonitorWidth.dockInset
                + gapCount * CinemaMonitorWidth.dockSpacing + (summary ? 166 : 0)
            XCTAssertGreaterThanOrEqual(scope, CinemaMonitorWidth.dockCard)
            XCTAssertLessThanOrEqual(scope + reserved, viewfinder)
            XCTAssertEqual(CinemaMonitorWidth.content(in: width, clean: true), width)
        }
    }
}
