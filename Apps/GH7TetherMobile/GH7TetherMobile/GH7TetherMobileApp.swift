import ImageIO
import Metal
import SwiftUI
import UIKit

@main @MainActor
struct GH7TetherMobileApp: App {
    @UIApplicationDelegateAdaptor(MobileLandscapeDelegate.self) private var landscapeDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var demo = MobileCinemaDemoLaunch.requested(
        arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)
    private let arguments = ProcessInfo.processInfo.arguments

    private var showcase: MobileCinemaShowcase? {
        guard let flag = arguments.firstIndex(of: "--offline-ui-showcase"),
              arguments.indices.contains(flag + 1) else { return nil }
        return MobileCinemaShowcase(rawValue: arguments[flag + 1])
    }

    private var offline: Bool {
        demo || arguments.contains("--offline") || arguments.contains("--offline-app-audit") ||
            arguments.contains("--offline-ui-showcase") || ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] == "1"
    }

    private var stagedLandscape: Bool { showcase == .ipadM1Focus || showcase?.ai == true }
    private var portraitShowcase: Bool { showcase == .ipadPortrait }
    private var tablet: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var forAudit: Bool {
        arguments.contains("--offline-app-audit") || arguments.contains("--offline-ui-showcase") ||
            ProcessInfo.processInfo.environment["GH7_CONTROL_VERIFY_STARTUP"] == "1"
    }

    var body: some Scene {
        WindowGroup {
            MobileCinemaView(showcase: showcase, offline: offline, demo: demo, toggleDemo: { demo.toggle() })
                .id(demo)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { requestOrientation() }
                }
                .task {
                    requestOrientation()
                    let retiredPreference = "gh7FrameInterpolation"
                    if !offline, UserDefaults.standard.object(forKey: retiredPreference) != nil {
                        UserDefaults.standard.removeObject(forKey: retiredPreference)
                    }
                    guard forAudit else { return }
                    // Record after the root view's initial appearance.
                    for _ in 0..<12 {
                        try? await Task.sleep(for: .milliseconds(150))
                        if tablet && !portraitShowcase && !stagedLandscape && !demo, activeScene?.keyWindow != nil { break }
                        if let orientation = activeScene?.interfaceOrientation,
                           portraitShowcase ? orientation == .portrait : orientation.isLandscape { break }
                    }
                    let metalFunctions = Self.packagedMetalFunctions()
                    let shaders = await Task.detached(priority: .utility) { Self.probeBundledShaders() }.value
                    var localProxyClips = 0
                    if showcase?.media == true {
                        let clips = await MobileProxyRecorder.prepareShowcase()
                        guard !clips.isEmpty else { return }
                        localProxyClips = clips.count
                        // The media room consumes the same completed local fixture.
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    if showcase == .phoneMenuGenie || stagedLandscape || showcase?.settings == true {
                        try? await Task.sleep(for: .milliseconds(550))
                    }
                    if showcase != nil { captureShowcaseWindow() }
                    writeOfflineAudit(shaders: shaders, localProxyClips: localProxyClips, metalFunctions: metalFunctions)
                }
        }
    }

    private var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    private func requestOrientation() {
        guard !tablet || portraitShowcase || stagedLandscape || demo, let scene = activeScene else { return }
        if portraitShowcase ? scene.interfaceOrientation == .portrait : scene.interfaceOrientation.isLandscape { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let requested: UIInterfaceOrientationMask = portraitShowcase ? .portrait : .landscapeRight
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: requested)) { error in
            print("GH7_ORIENTATION_REQUEST_FAILED \(error.localizedDescription)")
        }
    }

    private static func packagedMetalFunctions() -> [String] {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeDefaultLibrary(bundle: .main),
              library.makeFunction(name: "menuGenie") != nil,
              let stencil = library.makeFunction(name: "menuGenieSnapshot"),
              (try? device.makeComputePipelineState(function: stencil)) != nil else { return [] }
        return library.functionNames.sorted()
    }

    private nonisolated static func probeBundledShaders() -> (waveform: String, peaking: Bool) {
        guard let url = Bundle.main.url(forResource: "declared-image", withExtension: "jpg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return ("unavailable", false) }
        let waveform = CinemaHistogram.measure(image)?.backend.rawValue ?? "unavailable"
        return (waveform, MobilePeaking.apply(to: image) != nil)
    }

    private func captureShowcaseWindow() {
        guard let window = activeScene?.keyWindow else { return }
        if portraitShowcase && window.bounds.height <= window.bounds.width { return }
        if (!tablet || stagedLandscape) && window.bounds.width <= window.bounds.height { return }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        format.opaque = true
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let url = URL.documentsDirectory.appendingPathComponent("showcase-window.png")
        do { try png.write(to: url, options: .atomic) }
        catch { print("OFFLINE_SHOWCASE_CAPTURE_FAILED \(error.localizedDescription)") }
    }

    private func writeOfflineAudit(shaders: (waveform: String, peaking: Bool), localProxyClips: Int, metalFunctions: [String]) {
        let receiver = GH7MobileWirelessSession.offlineCounters
        let transmitter = GH7MobileWirelessTransmitter.offlineCounters
        let usb = GH7MobileUSBSession.offlineCounters
        let listeners = receiver.listenerStarts + transmitter.listenerStarts
        let connections = receiver.connectionStarts + transmitter.connectionStarts
        let displayWakeLocks = UIApplication.shared.isIdleTimerDisabled ? 1 : 0
        let ai = GH7AIAudit.snapshot
        let passed = listeners == 0 && receiver.browserStarts == 0 && connections == 0 &&
            usb.transportInstances == 0 && usb.deviceBrowsers == 0 && usb.hardwareRequests == 0 &&
            displayWakeLocks == 0 && ai.requests == 0 && ai.keychainAccesses == 0
        let report: [String: Any] = [
            "origin": "OFFLINE_MOBILE_STARTUP_AUDIT",
            "processIdentifier": ProcessInfo.processInfo.processIdentifier,
            "showcase": showcase?.rawValue ?? (demo ? "demo" : "standby"),
            "passed": passed,
            "aiRequests": ai.requests, "keychainAccesses": ai.keychainAccesses,
            "displayWakeLocks": displayWakeLocks,
            "transportInstances": usb.transportInstances, "deviceBrowsers": usb.deviceBrowsers,
            "hardwareRequests": usb.hardwareRequests,
            "networkListeners": listeners, "networkBrowsers": receiver.browserStarts,
            "networkConnections": connections,
            "transmitterListeners": transmitter.listenerStarts, "transmitterConnections": transmitter.connectionStarts,
            "waveformBackend": shaders.waveform, "peakingRendered": shaders.peaking,
            "localProxyClips": localProxyClips,
            "metalFunctions": metalFunctions, "menuGeniePackaged": metalFunctions.contains("menuGenie"),
            "landscape": activeScene?.interfaceOrientation.isLandscape == true,
            "tablet": tablet,
            "windowPoints": [activeScene?.keyWindow?.bounds.width ?? 0, activeScene?.keyWindow?.bounds.height ?? 0],
            "safeAreaLeading": activeScene?.keyWindow?.safeAreaInsets.left ?? 0,
            "safeAreaTrailing": activeScene?.keyWindow?.safeAreaInsets.right ?? 0
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            let url = URL.documentsDirectory.appendingPathComponent("app-audit.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            print("OFFLINE_MOBILE_STARTUP_AUDIT_FAILED \(error.localizedDescription)")
        }
    }
}

@MainActor private final class MobileLandscapeDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .landscape
    }
}
