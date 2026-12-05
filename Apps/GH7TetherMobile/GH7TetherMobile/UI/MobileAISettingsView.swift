import SwiftUI

@MainActor
struct MobileAISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let offline: Bool
    @State private var configuration = GH7AIConfiguration()
    @State private var apiKey = ""
    @State private var test: Task<Void, Never>?
    @State private var testID: UUID?
    @State private var notice: String?
    @State private var failed = false

    private var backend: Binding<GH7AIBackendKind> {
        Binding(get: { configuration.backend }, set: { kind in
            apiKey = ""
            notice = nil
            configuration = offline ? GH7AIConfiguration(backend: kind) : AIConfigurationStorage.configuration(for: kind)
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("后端", selection: backend) {
                        ForEach(GH7AIBackendKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    TextField("视觉模型名称", text: $configuration.model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("生图模型名称（可选）", text: Binding(
                        get: { configuration.imageModel ?? "" }, set: { configuration.imageModel = $0 }
                    ))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()

                    if configuration.backend != .gemini {
                        TextField("服务地址", text: $configuration.baseURL)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if configuration.backend != .localLoopback {
                        SecureField("API Key", text: $apiKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } header: {
                    Text("模型服务")
                } footer: {
                    if configuration.backend == .localLoopback {
                        Text("填写与此设备同一局域网的 Ollama 或兼容服务地址。本机地址指这台 iPhone 或 iPad。")
                    } else {
                        Text("诊断时，当前取景画面会发送到配置的服务。API Key 保存在此设备的钥匙串。")
                    }
                }
                .disabled(testID != nil)

                Section {
                    Button(action: testConnection) {
                        if testID == nil { Text("测试连接并保存") }
                        else { HStack { ProgressView(); Text("正在测试连接…") } }
                    }
                    .disabled(offline || testID != nil)
                    if testID != nil {
                        Button("取消测试") { cancelTest() }
                    }
                    Button("保存设置") { updateSettings(removeKey: false) }
                        .disabled(offline || testID != nil)
                    if configuration.backend != .localLoopback {
                        Button("移除密钥", role: .destructive) { updateSettings(removeKey: true) }
                            .disabled(offline || testID != nil)
                    }
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(failed ? MobileCinemaGlass.red : .secondary)
                            .transition(.opacity)
                    }
                    if offline {
                        Text("离线预览可查看配置选项。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("AI 副导设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .tint(MobileCinemaGlass.blue)
            .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: configuration.backend)
            .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: notice)
        }
        .onAppear { if !offline { configuration = AIConfigurationStorage.load() } }
        .onDisappear { cancelTest() }
    }

    private func updateSettings(removeKey: Bool) {
        guard !offline else { return }
        do {
            if removeKey {
                try GH7AIKeychainStore().remove(for: configuration)
                show("已移除此服务的密钥")
            } else {
                try AIConfigurationStorage.save(configuration, newKey: apiKey)
                show("配置已保存")
            }
            apiKey = ""
        } catch { show(error.localizedDescription, failed: true) }
    }

    private func testConnection() {
        guard !offline, testID == nil else { return }
        let id = UUID()
        let configuration = configuration
        let key = apiKey
        testID = id
        notice = nil
        test = Task { @MainActor in
            defer {
                if testID == id { test = nil; testID = nil }
            }
            do {
                try await AIConfigurationStorage.testAndSave(configuration, newKey: key)
                guard testID == id, !Task.isCancelled else { return }
                apiKey = ""
                show("连接成功，配置已自动保存")
            } catch {
                guard testID == id, !Task.isCancelled else { return }
                show((error as? GH7AIError)?.localizedDescription ?? "连接测试未完成，请重试。", failed: true)
            }
        }
    }

    private func cancelTest() {
        testID = nil
        test?.cancel()
        test = nil
    }

    private func show(_ message: String, failed: Bool = false) {
        notice = message
        self.failed = failed
    }
}
