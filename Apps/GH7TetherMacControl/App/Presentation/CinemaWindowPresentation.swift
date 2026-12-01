import AppKit
import SwiftUI

private struct CinemaMonitorWindowVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var gh7MonitorWindowVisible: Bool {
        get { self[CinemaMonitorWindowVisibleKey.self] }
        set { self[CinemaMonitorWindowVisibleKey.self] = newValue }
    }
}

/// Intercept only safe close. AppKit must still see the original delegate's
/// optional callbacks for SwiftUI's scene and window controller.
final class CinemaWindowDelegateProxy: NSObject, NSWindowDelegate {
    weak var original: (any NSWindowDelegate)?
    private let allowClose: @MainActor (NSWindow) -> Bool

    init(allowClose: @escaping @MainActor (NSWindow) -> Bool) {
        self.allowClose = allowClose
    }

    @MainActor func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard allowClose(sender) else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if let original, original.responds(to: selector) { return original }
        return super.forwardingTarget(for: selector)
    }
}
