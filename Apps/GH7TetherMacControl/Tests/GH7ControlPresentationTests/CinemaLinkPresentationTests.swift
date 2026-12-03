import CoreGraphics
import XCTest
@testable import GH7ControlPresentation

final class CinemaLinkPresentationTests: XCTestCase {
    func testLinkCardRecognizesWireModesAndBucketsPreviewHeights() {
        XCTAssertEqual(CinemaLinkTransport.usb.rawValue, "cable.connector")
        XCTAssertEqual(CinemaLinkTransport.wifi.rawValue, "wifi")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: 360), "360p")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: 540), "540p")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: 544), "540p")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: 719), "540p")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: 720), "720p")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: 960), "720p")
        XCTAssertEqual(CinemaLinkTransport.resolution(for: nil), "—")
        XCTAssertEqual(CinemaLinkTransport.latency(for: 25.18), "25 ms")
        XCTAssertEqual(CinemaLinkTransport.latency(for: 36), "36 ms")
        XCTAssertEqual(CinemaLinkTransport.latency(for: -.infinity), "—")
    }

    func testTwoMetersExposeOnlyMeasuredLinkPressure() {
        let healthy = CinemaLinkHealth(latency: 25, framesPerSecond: 30)
        XCTAssertEqual(healthy.latencySegments, 3)
        XCTAssertEqual(healthy.cadenceSegments, 1)
        let poor = CinemaLinkHealth(latency: 90, framesPerSecond: 6)
        XCTAssertEqual(poor.latencySegments, 11)
        XCTAssertEqual(poor.cadenceSegments, 10)
        let unavailable = CinemaLinkHealth(latency: .infinity, framesPerSecond: nil)
        XCTAssertEqual(unavailable.latencySegments, 0)
        XCTAssertEqual(unavailable.cadenceSegments, 0)
    }

    func testCameraModelAndStageControlsUseDistinctHeroAnchorsAndLandInTheirSlots() {
        let anchors = CinemaConnectionHero.allCases
        XCTAssertEqual(Set(anchors), [.record, .camera, .cameraGlyph, .battery, .transport])
        XCTAssertEqual(Set(anchors.map(\.rawValue)).count, anchors.count)
        let settle = CinemaConnectCapsuleFlight(progress: 1, reducedMotion: false)
        for (index, anchor) in anchors.enumerated() {
            let start = CGRect(x: 80 + index * 20, y: 210, width: 20, height: 18)
            let end = CGRect(x: index * 120, y: 50 + index * 20, width: 20, height: 18)
            XCTAssertEqual(settle.frame(from: start, to: end), end, anchor.rawValue)
        }
    }
}
