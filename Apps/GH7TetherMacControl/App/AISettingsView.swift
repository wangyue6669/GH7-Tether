import GH7MacControlKit
import SwiftUI

struct AISettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var configuration: GH7AIConfiguration
    @State private var apiKey = ""
    @State private var testing = false
    @State private var notice: String?
    @State private var failed = false
    @State private var test: Task<Void, Never>?
    @State private var testID: UUID?
    let offline: Bool

    init(offline: Bool = false, configuration: GH7AIConfiguration? = nil) {
        self.offline = offline
        _configuration = State(initialValue: configuration ?? AIConfigurationStorage.load())
    }

    private var local: Bool { configuration.backend == .localLoopback }

    private var imageModelHint: String {
        switch configuration.backend {
        case .gemini: return "gemini-2.5-flash-image"
        case .openAICompatible: return "如 gpt-image-2.5-flare"
        case .localLoopback: return "填写本机接口支持的生图模型"
        }
    }

    private var formMotion: Animation { reduceMotion ? CinemaMotion.fade : CinemaMotion.panel }
    private var statusTransition: AnyTransition {
        reduceMotion ? .opacity : .offset(y: 5).combined(with: .opacity)
    }

    var body: some View {
        Form {
            Section {
                Picker("后端", selection: Binding(get: { configuration.backend }, set: select)) {
                    ForEach(GH7AIBackendKind.allCases) { backend in Text(backend.title).tag(backend) }
                }
                if configuration.backend == .gemini {
                    Picker("模型", selection: $configuration.model) {
                        Text("gemini-2.5-flash").tag("gemini-2.5-flash")
                        Text("gemini-2.5-pro").tag("gemini-2.5-pro")
                    }
                    .transition(.opacity)
                } else {
                    TextField("模型", text: $configuration.model, prompt: Text(local ? "本地视觉模型名称" : "模型 ID"))
                        .transition(.opacity)
                }
                TextField("生图模型", text: Binding(get: { configuration.imageModel ?? "" },
                    set: { configuration.imageModel = $0 }), prompt: Text(imageModelHint))
                if configuration.backend != .gemini {
                    TextField("服务地址", text: $configuration.baseURL)
                        .transition(.opacity)
                }
                if !local {
                    SecureField("API Key", text: $apiKey, prompt: Text("留空则沿用钥匙串中的密钥"))
                        .transition(.opacity)
                }
            } header: {
                Label("AI 副导设置", systemImage: "sparkle")
            } footer: {
                Text(local
                    ? "仅支持本机地址（如 127.0.0.1）。请在 Ollama 或 LM Studio 中启动支持图像输入的模型。"
                    : "诊断会将当前取景帧和已保存的参考帧发送给所选服务。API Key 存在 macOS 钥匙串中。")
            }
            .disabled(testing)
            Section {
                HStack(spacing: 12) {
                    Button("测试连接", action: testConnection).disabled(offline || testing)
                    if !local {
                        Button("移除密钥", role: .destructive, action: removeKey).disabled(offline || testing)
                    }
                    Spacer()
                    if testing { ProgressView().controlSize(.small) }
                    Button("保存", action: save).buttonStyle(.borderedProminent).disabled(offline || testing)
                }
                if let notice {
                    Text(notice)
                        .font(.callout)
                        .foregroundStyle(failed ? CinemaColor.red : .secondary)
                        .id(notice)
                        .transition(statusTransition)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 530)
        .fixedSize(horizontal: false, vertical: true)
        .animation(formMotion, value: configuration.backend)
        .animation(formMotion, value: notice)
        .animation(formMotion, value: testing)
        .onDisappear { cancelTest() }
    }

    private func select(_ backend: GH7AIBackendKind) {
        cancelTest()
        apiKey = ""
        notice = nil
        configuration = AIConfigurationStorage.configuration(for: backend)
    }

    private func save() {
        guard !offline else { return }
        do {
            try AIConfigurationStorage.save(configuration, newKey: apiKey)
            apiKey = ""
            show("配置已保存")
        } catch { show(error.localizedDescription, failed: true) }
    }

    private func removeKey() {
        guard !offline else { return }
        do {
            try GH7AIKeychainStore().remove(for: configuration)
            apiKey = ""
            show("已移除该后端的密钥")
        } catch { show(error.localizedDescription, failed: true) }
    }

    private func testConnection() {
        guard !offline else { return }
        cancelTest()
        let id = UUID()
        let configuration = configuration
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        testID = id
        testing = true
        notice = nil
        test = Task { @MainActor in
            defer {
                if testID == id {
                    testID = nil
                    testing = false
                    test = nil
                }
            }
            do {
                try await AIConfigurationStorage.testAndSave(configuration, newKey: key)
                guard testID == id, !Task.isCancelled else { return }
                apiKey = ""
                show("连接成功，配置已自动保存")
            } catch is CancellationError {
                return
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
        testing = false
    }

    private func show(_ message: String, failed: Bool = false) {
        notice = message
        self.failed = failed
    }
}
