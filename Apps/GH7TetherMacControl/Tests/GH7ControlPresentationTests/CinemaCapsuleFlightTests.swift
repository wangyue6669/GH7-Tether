import AppKit
import SwiftUI
import XCTest
@testable import GH7ControlPresentation
import GH7MacControlKit

final class CinemaCapsuleFlightTests: XCTestCase {
    func testConnectionContentSlidesRightAndBatteryLandsFromLeft() {
        let start = CinemaConnectCapsuleFlight(progress: 0, reducedMotion: false)
        let mid = CinemaConnectCapsuleFlight(progress: 0.45, reducedMotion: false)
        let end = CinemaConnectCapsuleFlight(progress: 1, reducedMotion: false)
        XCTAssertEqual(start.connectX, 0)
        XCTAssertEqual(start.batteryX, -48)
        XCTAssertEqual(end.connectX, 52)
        XCTAssertEqual(end.batteryX, 0)
        XCTAssertGreaterThan(mid.connectX, 0)
        XCTAssertGreaterThan(mid.connectOpacity, 0)
        XCTAssertGreaterThan(mid.batteryOpacity, 0)
        XCTAssertLessThan(mid.fill, end.fill)
        let a = CGRect(x: 620, y: 520, width: 146, height: 42)
        let b = CGRect(x: 105, y: 17, width: 72, height: 25)
        XCTAssertEqual(start.frame(from: a, to: b), a)
        XCTAssertEqual(end.frame(from: a, to: b), b)
        XCTAssertLessThan(mid.frame(from: a, to: b).midY, a.midY + 0.45 * (b.midY - a.midY))
    }

    func testReducedMotionUsesOpacityWithoutContentTranslationOrBlur() {
        let mid = CinemaConnectCapsuleFlight(progress: 0.4, reducedMotion: true)
        XCTAssertEqual(mid.connectOpacity, 0.6)
        XCTAssertEqual(mid.batteryOpacity, 0.4)
        XCTAssertEqual(mid.connectX, 0)
        XCTAssertEqual(mid.batteryX, 0)
        XCTAssertEqual(mid.connectBlur, 0)
        XCTAssertEqual(mid.batteryBlur, 0)
        XCTAssertEqual(mid.fill, 1)
    }

    @MainActor func testSharedTransparentStandbyCapsuleWorksAtCenterAndBothEdges() async throws {
        _ = NSApplication.shared
        var presses = 0
        let label = Color.clear.frame(width: 146, height: 42)
        let content = ZStack {
            Color.black
            CinemaStandbyCapsuleButton(label: label) { presses += 1 }.buttonStyle(.plain)
            Capsule().fill(.white.opacity(0.09))
                .frame(width: 146, height: 42)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: content)
        host.frame = rect
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }

        for (index, x) in [150.0, 81.0, 219.0].enumerated() {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 100),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: index + 1,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                // Only the test's own window receives these events.
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(35))
            }
            XCTAssertEqual(presses, index + 1, "Missed shared capsule hit point at x=\(x)")
        }
        XCTAssertEqual(GH7MacControlSession.offlineCounters.transportInstances, 0)
        XCTAssertEqual(GH7MacControlSession.offlineBrowserInstances, 0)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.hardwareRequests, 0)
    }
}
