import SwiftUI
import AppKit
import GH7MacLabKit

@main enum MacLabEntry {
    @MainActor static func main() {
        guard CommandLine.arguments.contains("--offline-app-audit") else {
            GH7TetherMacLabApp.main()
            return
        }
        let app = NSApplication.shared
        Task { @MainActor in
            do {
                try await OfflineAppAudit.run()
                exit(0)
            } catch {
                fputs("SIGNED_APP_OFFLINE_AUDIT_ERROR: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
}

struct GH7TetherMacLabApp: App {
    @StateObject private var model = LabModel()
    @NSApplicationDelegateAdaptor(LabLifecycleDelegate.self) private var lifecycle
    var body: some Scene {
        WindowGroup {
            LabView(model:model).background(LabWindowGuard(lifecycle:lifecycle)).onAppear {
                lifecycle.bind(model:model)
            }
        }
    }
}
