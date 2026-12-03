import GH7MacControlKit
import SwiftUI

@MainActor final class AIAssistantController: ObservableObject {
    nonisolated static let defaultGhostOpacity = 0.55

    @Published private(set) var ghostFrame: CGImage?
    @Published private(set) var ghostOpacity = defaultGhostOpacity
    @Published private(set) var previewPending = false
    @Published private(set) var enabled: Bool
    @Published var preset: GH7AIShootingPreset = .productBRoll
    @Published var selected: Int? = 1
    @Published private(set) var result: GH7AIDiagnosisResult?
    @Published private(set) var pending = false
    @Published private(set) var reference: CGImage?
    @Published private(set) var needsSettings = false
    @Published private(set) var notice: String?
    @Published private(set) var receipts: [Int: GH7AIAdjustmentReceipt] = [:]
    @Published private(set) var writing = false

    private var hasRequestedDiagnosis = false
    private var request: Task<Void, Never>?
    private var requestID = UUID()
    private var writeTask: Task<Void, Never>?
    private var writeID = UUID()
    private var previewRequest: Task<Void, Never>?
    private var previewID = UUID()

    typealias Diagnose = (CGImage, CGImage?, GH7AISceneContext, GH7AIShootingPreset) async throws -> GH7AIDiagnosisResult
    typealias RenderPreview = (CGImage, GH7AIShootingPreset) async throws -> CGImage
    private let diagnoseFrame: Diagnose
    private let renderPreview: RenderPreview
    private let canRenderPreview: () -> Bool

    init(showcase: AIShowcase? = nil, diagnoseFrame: Diagnose? = nil, renderPreview: RenderPreview? = nil,
         canRenderPreview: (() -> Bool)? = nil) {
        self.renderPreview = renderPreview ?? Self.requestPreview
        self.canRenderPreview = canRenderPreview ?? {
            AIConfigurationStorage.imagePreviewConfiguration() != nil
        }
        ghostFrame = showcase?.ghostFrame
        self.diagnoseFrame = diagnoseFrame ?? Self.requestDiagnosis
        enabled = showcase != nil
        setGhostOpacity(showcase?.ghostOpacity ?? Self.defaultGhostOpacity)
        result = showcase?.result
        if let receipt = showcase?.receipt { receipts[1] = receipt }
    }

    var showsDiagnosis: Bool { enabled }
    var selection: GH7AIDiagnosisItem? { result?.items.first { $0.index == selected } }

    func toggle(frame: CGImage?, context: () -> GH7AISceneContext) {
        if enabled {
            close()
            return
        }
        enabled = true
        if !hasRequestedDiagnosis, result == nil, ghostFrame == nil, let frame { diagnose(frame, context: context()) }
    }

    func close() { enabled = false }

    func resetSession() {
        close()
        cancelAll()
        ghostFrame = nil
        setGhostOpacity(Self.defaultGhostOpacity)
        hasRequestedDiagnosis = false
        needsSettings = false
        notice = nil
        selected = nil
        result = nil
        reference = nil
        receipts = [:]
    }

    func cancelAll() {
        cancelRequest()
        cancelPreview()
        cancelWrite()
    }

    func setReference(_ frame: CGImage?) {
        reference = frame.flatMap(GH7AIFrameEncoding.reference)
    }

    func diagnose(_ frame: CGImage, context: GH7AISceneContext) {
        guard showsDiagnosis, !writing else { return }
        hasRequestedDiagnosis = true
        let preset = preset
        let reference = reference
        let diagnoseFrame = diagnoseFrame
        startRequest({
            try await diagnoseFrame(frame, reference, context, preset)
        }, receive: { assistant, response in
            assistant.result = response
            assistant.receipts = [:]
            assistant.selected = response.items.first?.index
        })
        refreshPreview(frame, preset: preset)
    }

    private func refreshPreview(_ frame: CGImage, preset: GH7AIShootingPreset) {
        cancelPreview()
        guard canRenderPreview() else { return }
        let id = previewID
        let renderPreview = renderPreview
        previewPending = true
        previewRequest = Task(priority: .utility) { [weak self] in
            defer {
                if let self, self.previewID == id {
                    self.previewPending = false
                    self.previewRequest = nil
                }
            }
            do {
                try Task.checkCancellation()
                let image = try await renderPreview(frame, preset)
                guard let self, self.previewID == id, !Task.isCancelled else { return }
                self.ghostFrame = image
                self.setGhostOpacity(Self.defaultGhostOpacity)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.previewID == id, !Task.isCancelled,
                      self.notice == nil, !self.needsSettings else { return }
                let detail = (error as? GH7AIError)?.localizedDescription ?? "请稍后再试。"
                self.notice = "叠图生成失败：\(detail)"
            }
        }
    }

    func cancelPreview() {
        previewID = UUID()
        previewRequest?.cancel()
        previewRequest = nil
        previewPending = false
    }

    var ghostPercentage: String { "\(Int((ghostOpacity * 100).rounded()))%" }

    func setGhostOpacity(_ value: Double) {
        ghostOpacity = value.isNaN ? Self.defaultGhostOpacity : min(1, max(0, value))
    }

    private func startRequest<Result>(_ operation: @escaping () async throws -> Result,
        receive: @escaping (AIAssistantController, Result) -> Void) {
        cancelRequest()
        let id = requestID
        needsSettings = false
        notice = nil
        pending = true
        request = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let result = try await operation()
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                receive(self, result)
            } catch {
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                let requestError = error as? GH7AIError
                self.needsSettings = requestError == .missingKey
                self.notice = self.needsSettings ? nil :
                    (requestError?.localizedDescription ?? "暂时无法获取诊断结果，请重试。")
            }
            if let self, self.requestID == id {
                self.pending = false
                self.request = nil
            }
        }
    }

    private static func requestPreview(_ frame: CGImage, _ preset: GH7AIShootingPreset) async throws -> CGImage {
        guard let configuration = AIConfigurationStorage.imagePreviewConfiguration() else { throw GH7AIError.missingImageModel }
        let key = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try GH7AIKeychainStore().key(for: configuration)
        }.value
        return try await GH7AIImagePreviewService().render(configuration: configuration, key: key, frame: frame, preset: preset)
    }

    private static func requestDiagnosis(_ frame: CGImage, _ reference: CGImage?, _ context: GH7AISceneContext,
                                         _ preset: GH7AIShootingPreset) async throws -> GH7AIDiagnosisResult {
        let configuration = AIConfigurationStorage.load()
        let key = try await Task.detached(priority: .userInitiated) {
            try GH7AIKeychainStore().key(for: configuration)
        }.value
        try Task.checkCancellation()
        if configuration.backend != .localLoopback && (key ?? "").isEmpty {
            throw GH7AIError.missingKey
        }
        let (prompt, jpeg) = try await Task.detached(priority: .userInitiated) {
            guard let jpeg = GH7AIFrameEncoding.jpeg(current: frame, reference: reference) else {
                throw GH7AIError.frameEncoding
            }
            let prompt = context.prompt(preset: preset, luma: GH7AILumaSummary.measure(frame), compareReference: reference != nil)
            return (prompt, jpeg)
        }.value
        return try await GH7AIAssistantService().diagnose(configuration: configuration, key: key,
            prompt: prompt, jpeg: jpeg, allowedValues: context.allowedValues)
    }

    func change(_ item: GH7AIDiagnosisItem, original: UInt32,
                write: @escaping (GH7AIParameter, UInt32, UInt32) async throws -> Void) {
        guard showsDiagnosis, !pending, let adjustment = item.cameraAction, selection == item else { return }
        cancelWrite()
        let id = writeID
        let prior = receipts[item.index]
        if prior == nil, original == adjustment.value { return }
        writing = true
        notice = nil
        writeTask = Task { [weak self] in
            defer {
                if let self, self.writeID == id {
                    self.writeTask = nil
                    self.writing = false
                }
            }
            do {
                try Task.checkCancellation()
                if let prior {
                    try await prior.undo(write: write)
                    guard let self, self.writeID == id, !Task.isCancelled else { return }
                    self.receipts[item.index] = nil
                } else {
                    let receipt = try await GH7AIAdjustmentReceipt.apply(adjustment, originalValue: original, write: write)
                    guard let self, self.writeID == id, !Task.isCancelled else { return }
                    self.receipts[item.index] = receipt
                }
            } catch {
                guard let self, self.writeID == id, !Task.isCancelled else { return }
                self.notice = (error as? GH7AIError)?.localizedDescription ?? GH7UserNotice.camera(error)
            }
        }
    }

    private func cancelWrite() {
        writeID = UUID()
        writeTask?.cancel()
        writeTask = nil
        writing = false
    }

    private func cancelRequest() {
        requestID = UUID()
        request?.cancel()
        request = nil
        pending = false
    }
}

struct AIShowcase {
    let result: GH7AIDiagnosisResult
    var receipt: GH7AIAdjustmentReceipt?
    var ghostFrame: CGImage?
    var ghostOpacity = AIAssistantController.defaultGhostOpacity
}

enum AIConfigurationStorage {
    static func imagePreviewConfiguration(_ defaults: UserDefaults = .standard) -> GH7AIConfiguration? {
        let configuration = load(defaults)
        guard (try? GH7AIImagePreviewService.validate(configuration)) != nil else { return nil }
        return configuration
    }

    static func load(_ defaults: UserDefaults = .standard) -> GH7AIConfiguration {
        let backend = defaults.string(forKey: "ai.backend").flatMap(GH7AIBackendKind.init) ?? .gemini
        return configuration(for: backend, defaults: defaults)
    }

    static func configuration(for backend: GH7AIBackendKind, defaults: UserDefaults = .standard) -> GH7AIConfiguration {
        GH7AIConfiguration(backend: backend, model: defaults.string(forKey: "ai.model.\(backend.rawValue)"),
                           baseURL: defaults.string(forKey: "ai.baseURL.\(backend.rawValue)"),
                           imageModel: defaults.string(forKey: "ai.imageModel.\(backend.rawValue)"))
    }

    static func save(_ configuration: GH7AIConfiguration, newKey: String, defaults: UserDefaults = .standard,
                     saveKey: (String, GH7AIConfiguration) throws -> Void = { try GH7AIKeychainStore().save($0, for: $1) }) throws {
        try GH7AIAssistantService.validate(configuration)
        let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if configuration.backend != .localLoopback && !key.isEmpty { try saveKey(key, configuration) }
        let backend = configuration.backend.rawValue
        defaults.set(backend, forKey: "ai.backend")
        defaults.set(configuration.model, forKey: "ai.model.\(backend)")
        defaults.set(configuration.baseURL, forKey: "ai.baseURL.\(backend)")
        defaults.set(configuration.imageModel, forKey: "ai.imageModel.\(backend)")
    }

    @MainActor static func testAndSave(_ configuration: GH7AIConfiguration, newKey: String,
        service: GH7AIAssistantService = GH7AIAssistantService(), defaults: UserDefaults = .standard,
        loadKey: @escaping @Sendable (GH7AIConfiguration) throws -> String? = { try GH7AIKeychainStore().key(for: $0) },
        saveKey: (String, GH7AIConfiguration) throws -> Void = { try GH7AIKeychainStore().save($0, for: $1) }
    ) async throws {
        let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential: String?
        if configuration.backend == .localLoopback {
            credential = nil
        } else if key.isEmpty {
            credential = try await Task.detached(priority: .userInitiated) { try loadKey(configuration) }.value
        } else {
            credential = key
        }
        try await service.testConnection(configuration: configuration, key: credential)
        try Task.checkCancellation()
        try save(configuration, newKey: key, defaults: defaults, saveKey: saveKey)
    }
}
