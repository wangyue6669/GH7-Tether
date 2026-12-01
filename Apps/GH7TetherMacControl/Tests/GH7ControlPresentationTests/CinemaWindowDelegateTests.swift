import AppKit
import XCTest
@testable import GH7ControlPresentation

final class CinemaWindowDelegateTests: XCTestCase {
    @MainActor func testCloseProxyKeepsOriginalOptionalCallbacksAndCloseVeto() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 64),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let original = WindowDelegateFixture()
        var safeToClose = false
        let proxy = CinemaWindowDelegateProxy { _ in safeToClose }
        proxy.original = original
        window.delegate = proxy

        let resize = #selector(NSWindowDelegate.windowDidResize(_:))
        XCTAssertTrue(proxy.responds(to: resize))
        let note = Notification(name: NSWindow.didResizeNotification, object: window)
        _ = proxy.perform(resize, with: note)
        XCTAssertEqual(original.resizeCount, 1)

        XCTAssertFalse(proxy.windowShouldClose(window))
        XCTAssertEqual(original.closeCount, 0)
        safeToClose = true
        original.allowsClose = false
        XCTAssertFalse(proxy.windowShouldClose(window))
        original.allowsClose = true
        XCTAssertTrue(proxy.windowShouldClose(window))
        XCTAssertEqual(original.closeCount, 2)
        window.delegate = nil
    }
}

private final class WindowDelegateFixture: NSObject, NSWindowDelegate {
    var resizeCount = 0
    var closeCount = 0
    var allowsClose = true

    func windowDidResize(_ notification: Notification) { resizeCount += 1 }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        closeCount += 1
        return allowsClose
    }
}
