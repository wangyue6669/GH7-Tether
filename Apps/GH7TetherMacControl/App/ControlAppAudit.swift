import AppKit
import Foundation
import GH7MacControlKit
import Security
import SwiftUI

@MainActor enum ControlAppAudit {
    static func run() throws {
        let rights = try signatureRights()
        let session = GH7MacControlSession()
        let view = NSHostingView(rootView: ControlView(session: session, offline: true))
        view.frame = NSRect(x: 0, y: 0, width: 1280, height: 880)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let report = try zeroActivityReport(session: session, rights: rights, origin: "OFFLINE_SIGNED_STARTUP_AUDIT")
        try write(report, png: png)
    }

    // This opt-in only samples the normal or demo window after it has started.
    static func verifyWindowStartup(mode: String, session: GH7MacControlSession) async {
        guard ProcessInfo.processInfo.environment["GH7_CONTROL_VERIFY_STARTUP"] == "1" else { return }
        do {
            try await Task.sleep(for: .milliseconds(500))
            var report = try zeroActivityReport(session: session, rights: signatureRights(), origin: "SIGNED_WINDOW_STARTUP_AUDIT")
            report["launchMode"] = mode
            try write(report)
            exit(0)
        } catch {
            fputs("WINDOW_STARTUP_AUDIT_FAILED: \(String(reflecting: error))\n", stderr)
            exit(1)
        }
    }

    private static func signatureRights() throws -> [String: Any] {
        guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileReadNoSuchFile) }
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let rights = values[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              !rights.keys.contains(where: { $0.hasPrefix("com.apple.security.temporary-exception.") }),
              rights["com.apple.security.device.usb"] as? Bool == true,
              rights["com.apple.security.app-sandbox"] as? Bool == true,
              rights["com.apple.security.network.server"] as? Bool == true,
              rights["com.apple.security.network.client"] as? Bool == true,
              Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] == ["_gh7tether._tcp"],
              Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == MacControlApp.windowTitle,
              Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String != nil,
              let flags = values[kSecCodeInfoFlags as String] as? NSNumber, flags.uint32Value & 0x10000 != 0,
              Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return rights
    }

    private static func zeroActivityReport(session: GH7MacControlSession, rights: [String: Any],
                                           origin: String) throws -> [String: Any] {
        let counters = GH7MacControlSession.offlineCounters
        let network = GH7WirelessHub.offlineCounters
        let ai = GH7AIAudit.snapshot
        let standbyUSBScans = MacStandbyUSBProbe.scans
        let displayWakeLocks = CinemaDisplayWakeLock.activeCount
        guard ai.requests == 0, ai.keychainAccesses == 0, displayWakeLocks == 0, standbyUSBScans == 0, session.phase == .disconnected,
              session.canExit, session.logURL == nil, session.frame == nil,
              counters.transportInstances == 0, counters.hardwareRequests == 0,
              GH7MacControlSession.offlineBrowserInstances == 0,
              network.listenerStarts == 0, network.browserStarts == 0, network.connectionStarts == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }

        return [
            "origin": origin,
            "bundleID": Bundle.main.bundleIdentifier ?? "",
            "displayName": Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "",
            "signatureGatePassed": true,
            "temporaryExceptionEntitlements": rights.keys.filter { $0.hasPrefix("com.apple.security.temporary-exception.") }.sorted(),
            "displayWakeLocks": displayWakeLocks,
            "usbEntitlement": true,
            "transportInstances": counters.transportInstances,
            "deviceBrowsers": GH7MacControlSession.offlineBrowserInstances,
            "hardwareRequests": counters.hardwareRequests + standbyUSBScans,
            "standbyUSBScans": standbyUSBScans,
            "networkEntitlements": true,
            "aiNetworkRequests": ai.requests,
            "aiKeychainAccesses": ai.keychainAccesses,
            "networkListeners": network.listenerStarts,
            "networkBrowsers": network.browserStarts,
            "networkConnections": network.connectionStarts,
            "sessionConnected": false,
            "startupLogCreated": false
        ]
    }

    private static func write(_ report: [String: Any], png: Data? = nil) throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("GH7MacControl-audit-\(UUID())")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try png?.write(to: output.appendingPathComponent("offline-launch.png"))
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("app-audit.json"))
        print("SIGNED_CONTROL_APP_AUDIT_PATH=\(output.path)")
        fflush(stdout)
    }
}
