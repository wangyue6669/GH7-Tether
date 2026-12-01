import AppKit
import SwiftUI

/// A normal Quit/close is deferred while physical cleanup is unresolved. Never force-kills USB work.
@MainActor public final class LabLifecycleDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    public weak var model: LabModel?
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model?.canExitSafely != false else { model?.requestStop(); return .terminateCancel }
        return .terminateNow
    }
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model?.canExitSafely != false else { model?.requestStop(); return false }
        return true
    }
    public func bind(model: LabModel) {
        self.model = model
        for window in NSApplication.shared.windows where window.title == "GH7 Tether Mac Lab" { window.delegate = self }
    }
}
public struct LabWindowGuard: NSViewRepresentable {
    let lifecycle: LabLifecycleDelegate
    public init(lifecycle: LabLifecycleDelegate) { self.lifecycle = lifecycle }
    public func makeNSView(context: Context) -> GuardView {
        let view = GuardView(); view.lifecycle = lifecycle; return view
    }
    public func updateNSView(_ view: GuardView, context: Context) { view.lifecycle = lifecycle; view.window?.delegate = lifecycle }
    public final class GuardView: NSView {
        weak var lifecycle: LabLifecycleDelegate?
        public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.delegate = lifecycle }
    }
}
