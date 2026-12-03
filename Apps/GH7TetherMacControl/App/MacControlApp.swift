import AppKit
import Combine
import GH7MacControlKit
import SwiftUI

@main enum MacControlEntry {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        let showcase = arguments.firstIndex(of: "--offline-ui-showcase")
        guard showcase != nil || arguments.contains("--offline-app-audit") else {
            if !CinemaDemoLaunch.requested(), !arguments.contains("--offline"),
               ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] != "1" {
                UserDefaults.standard.removeObject(forKey: "gh7FrameInterpolation")
            }
            if ProcessInfo.processInfo.environment["GH7_CONTROL_VERIFY_STARTUP"] == "1" {
                NSApplication.shared.setActivationPolicy(.accessory)
            }
            MacControlApp.main()
            return
        }
        if let showcase,
           !arguments.indices.contains(showcase + 1) || arguments[showcase + 1].hasPrefix("--") {
            fputs("Usage: GH7TetherMacControl --offline-ui-showcase <output-dir>\n", stderr)
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                if let showcase {
                    let requested = URL(fileURLWithPath: arguments[showcase + 1], isDirectory: true)
                    let folder = FileManager.default.temporaryDirectory
                        .appendingPathComponent("GH7MacControl-showcase-\(UUID())", isDirectory: true)
                    let output = folder.appendingPathComponent(requested.lastPathComponent, isDirectory: true)
                    try await ControlShowcase.run(output: output)
                } else {
                    try ControlAppAudit.run()
                }
                exit(0)
            } catch {
                let failure = showcase == nil ? "OFFLINE_APP_AUDIT_FAILED" : "OFFLINE_UI_SHOWCASE_FAILED"
                fputs("\(failure): \(String(reflecting: error))\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
}

struct MacControlApp: App {
    static let windowTitle = "LUMIX Control"
    static let demoWindowTitle = "LUMIX Control · 预览"

    @NSApplicationDelegateAdaptor(ControlWindowLifecycle.self) private var lifecycle
    @State private var monitorWindowVisible = true
    @State private var demoEnabled = CinemaDemoLaunch.requested()

    private var offline: Bool {
        CommandLine.arguments.contains("--offline") || ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] == "1"
    }

    var body: some Scene {
        Window(Self.windowTitle, id: "control") {
            Group {
                if demoEnabled {
                    CinemaDemoWindow()
                } else {
                    ControlView(session: lifecycle.session, offline: offline,
                        bootReplay: lifecycle.bootReplay.eraseToAnyPublisher(),
                        proxyRecorder: lifecycle.proxyRecorder, displayWakeLock: lifecycle.displayWakeLock)
                        .task { await ControlAppAudit.verifyWindowStartup(mode: "normal", session: lifecycle.session) }
                }
            }
            .environment(\.gh7MonitorWindowVisible, monitorWindowVisible)
            .background(WindowAttachment(lifecycle: lifecycle, visible: $monitorWindowVisible))
        }
        .defaultSize(width: CinemaMonitorWidth.defaultWindow, height: 840)
        .commands {
            CommandGroup(after: .toolbar) {
                ReplayBootItem(session: lifecycle.session) { lifecycle.bootReplay.send(()) }
                SafeDisconnectItem(session: lifecycle.session)
            }
            CinemaFocusCommands()
            CinemaDemoCommands(enabled: $demoEnabled, session: lifecycle.session)
        }
        Settings {
            AISettingsView(offline: offline || demoEnabled)
                .id(demoEnabled)
                .navigationTitle("LUMIX Control 设置")
                .preferredColorScheme(.dark)
        }
    }
}

private struct CinemaDemoAvailableKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var canToggleCinemaDemo: Bool? {
        get { self[CinemaDemoAvailableKey.self] }
        set { self[CinemaDemoAvailableKey.self] = newValue }
    }
}

private struct CinemaDemoCommands: Commands {
    @FocusedValue(\.canToggleCinemaDemo) private var canToggle
    @Binding var enabled: Bool
    @ObservedObject var session: GH7MacControlSession

    private var available: Bool { session.phase == .disconnected && session.canExit && (enabled || canToggle == true) }

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Toggle("无相机 UI 预览", isOn: Binding(get: { enabled }, set: { if available { enabled = $0 } }))
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(!available)
        }
    }
}

@MainActor private struct CinemaDemoWindow: View {
    @StateObject private var session = GH7MacControlSession.demoSession()
    @State private var demo = try? ControlShowcase.demoFixture()

    var body: some View {
        if let demo {
            ControlView(session: session, offline: true, demo: demo)
                .navigationTitle(MacControlApp.demoWindowTitle)
                .task { await ControlAppAudit.verifyWindowStartup(mode: "demo", session: session) }
        } else {
            ContentUnavailableView("预览暂不可用", systemImage: "camera",
                description: Text("未能读取示例素材。可从菜单关闭预览后再试。"))
                .frame(minWidth: CinemaMonitorWidth.minimumWindow, minHeight: 590)
                .focusedSceneValue(\.canToggleCinemaDemo, true)
                .task {
                    if ProcessInfo.processInfo.environment["GH7_CONTROL_VERIFY_STARTUP"] == "1" { exit(1) }
                }
        }
    }
}

@MainActor struct CinemaFocusCommandContext {
    let rackNumbers: Set<Int>
    let canStop: Bool
    let rack: (Int) -> Void
    let stop: () -> Void
}

private struct CinemaFocusCommandsKey: FocusedValueKey {
    typealias Value = CinemaFocusCommandContext
}

extension FocusedValues {
    var cinemaFocusCommands: CinemaFocusCommandContext? {
        get { self[CinemaFocusCommandsKey.self] }
        set { self[CinemaFocusCommandsKey.self] = newValue }
    }
}

private struct CinemaFocusCommands: Commands {
    @FocusedValue(\.cinemaFocusCommands) private var context

    var body: some Commands {
        CommandMenu("跟焦") {
            ForEach(Array(GH7FocusBookmarkSlot.allCases.enumerated()), id: \.element) { index, slot in
                let number = index + 1
                Button("移焦至 \(slot.rawValue) 点") { context?.rack(number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                    .disabled(context?.rackNumbers.contains(number) != true)
            }
            Divider()
            Button("停止移焦") { context?.stop() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(context?.canStop != true)
        }
    }
}

/// Keep priority Escape available while any control in the monitor window has focus.
struct CinemaEscapeKeyMonitor: NSViewRepresentable {
    let handle: () -> Bool

    static var acceptsShortcuts: Bool {
        guard NSApp.modalWindow == nil, let window = NSApp.keyWindow, window.attachedSheet == nil else { return false }
        return !(window.firstResponder is NSTextInputClient || window.firstResponder is NSTextField)
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }

    static func dismantleNSView(_ view: KeyView, coordinator: Void) { view.stopMonitoring() }

    final class KeyView: NSView {
        var handle: () -> Bool = { false }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window === event.window, window.isKeyWindow,
                      event.keyCode == 53,
                      event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
                      !event.isARepeat, CinemaEscapeKeyMonitor.acceptsShortcuts else { return event }
                return self.handle() ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct SafeDisconnectItem: View {
    @ObservedObject var session: GH7MacControlSession

    var body: some View {
        Button("安全断开相机") { session.disconnect() }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(session.phase == .disconnected || session.phase == .disconnecting)
    }
}

private struct ReplayBootItem: View {
    @ObservedObject var session: GH7MacControlSession
    let replay: () -> Void

    var body: some View {
        Button("重播开机动画", action: replay)
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(session.recordingStartedAt != nil)
    }
}

@MainActor final class ControlWindowLifecycle: NSObject, NSApplicationDelegate {
    let session = GH7MacControlSession()
    let bootReplay = PassthroughSubject<Void, Never>()
    let displayWakeLock = CinemaDisplayWakeLock()
    let proxyRecorder = CinemaProxyRecorder(automaticCleanup: !CinemaDemoLaunch.requested() &&
        !CommandLine.arguments.contains("--offline") && ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] != "1" &&
        ProcessInfo.processInfo.environment["GH7_CONTROL_VERIFY_STARTUP"] != "1")
    private var terminating = false
    private var closing = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if session.canExit { return .terminateNow }
        if !terminating {
            terminating = true
            session.disconnect { [weak self] confirmed in
                self?.terminating = false
                sender.reply(toApplicationShouldTerminate: confirmed)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.flowPlayback.clearLibrary()
        displayWakeLock.update(false)
        proxyRecorder.clearOnExit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if session.canExit { return true }
        if !closing {
            closing = true
            session.disconnect { [weak self, weak sender] confirmed in
                self?.closing = false
                if confirmed { sender?.performClose(nil) }
            }
        }
        return false
    }
}

private struct WindowAttachment: NSViewRepresentable {
    let lifecycle: ControlWindowLifecycle
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Attachment {
        let view = Attachment()
        view.lifecycle = lifecycle
        view.visibility = $visible
        return view
    }

    func updateNSView(_ view: Attachment, context: Context) {
        view.lifecycle = lifecycle
        view.visibility = $visible
        view.attachWindow()
    }

    static func dismantleNSView(_ view: Attachment, coordinator: Void) {
        view.detachWindow()
    }

    final class Attachment: NSView {
        weak var lifecycle: ControlWindowLifecycle?
        var visibility: Binding<Bool>?
        private weak var attachedWindow: NSWindow?
        private var closeProxy: CinemaWindowDelegateProxy?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachWindow()
        }

        func attachWindow() {
            guard let window else { detachWindow(); return }
            if attachedWindow !== window {
                detachWindow()
                attachedWindow = window
                closeProxy = CinemaWindowDelegateProxy { [weak self] sender in
                    self?.lifecycle?.windowShouldClose(sender) ?? true
                }
                let center = NotificationCenter.default
                for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                             NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
                    center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: window)
                }
                for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: NSApp)
                }
                scheduleVisibilityUpdate(closing: false)
            }
            if let closeProxy, window.delegate !== closeProxy {
                closeProxy.original = window.delegate
                window.delegate = closeProxy
            }
        }

        func detachWindow() {
            NotificationCenter.default.removeObserver(self)
            if let window = attachedWindow, let closeProxy, window.delegate === closeProxy {
                window.delegate = closeProxy.original
            }
            attachedWindow = nil
            closeProxy = nil
        }

        @objc private func visibilityChanged(_ note: Notification) {
            scheduleVisibilityUpdate(closing: note.name == NSWindow.willCloseNotification)
        }

        private func scheduleVisibilityUpdate(closing: Bool) {
            guard let window = attachedWindow else { return }
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.attachedWindow === window else { return }
                // Key-window changes and SwiftUI scenePhase do not stop a visible monitor.
                let visible = !closing && window.isVisible && !window.isMiniaturized && !NSApp.isHidden
                if self.visibility?.wrappedValue != visible { self.visibility?.wrappedValue = visible }
            }
        }
    }
}
