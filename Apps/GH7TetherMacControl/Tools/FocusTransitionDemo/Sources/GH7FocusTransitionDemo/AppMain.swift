import AppKit
import SwiftUI

@main
struct AppMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = DemoAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class DemoAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let session = DemoSession()
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var closing = false
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 GH7 对焦实验", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 754),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "GH7 Focus Transition Demo"
        window.contentMinSize = NSSize(width: 833, height: 610)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: DemoView(session: session))
        window.delegate = self
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.session.canStop else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard modifiers.isEmpty, event.keyCode == 49 || event.keyCode == 53 else { return event }
            if !event.isARepeat { self.session.stop() }
            return nil
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if session.canCloseWindow { return true }
        if !closing && !quitting {
            closing = true
            session.disconnect { [weak self, weak sender] success in
                self?.closing = false
                if success, self?.quitting != true { sender?.close() }
            }
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if session.canCloseWindow { return .terminateNow }
        if !quitting {
            quitting = true
            session.disconnect { [weak self] success in
                self?.quitting = false
                sender.reply(toApplicationShouldTerminate: success)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}
