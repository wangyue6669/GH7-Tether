import CoreGraphics
import Foundation
import GH7MacControlKit
import XCTest
@testable import GH7ControlPresentation

@MainActor final class CinemaPreviewModeTests: XCTestCase {
    func testUnifiedRefreshDoesNotWaitForPreviewAndKeepsCacheOnCancelAndReopen() async throws {
        let frame = try makeFrame()
        let ghost = try makeFrame()
        let result = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .high, title: "主光", advice: "左前 45°，略高，强柔光。", region: .init(x: 0.2, y: 0.2, width: 0.3, height: 0.3))
        ])
        var diagnostics = 0
        var previews: [CheckedContinuation<CGImage, Never>] = []
        let assistant = AIAssistantController(diagnoseFrame: { received, _, _, preset in
            XCTAssertTrue(received === frame)
            XCTAssertEqual(preset, .talkingHead)
            diagnostics += 1
            return result
        }, renderPreview: { received, preset in
            XCTAssertTrue(received === frame)
            XCTAssertEqual(preset, .talkingHead)
            return await withCheckedContinuation { previews.append($0) }
        }, canRenderPreview: { true })
        assistant.preset = .talkingHead
        assistant.toggle(frame: frame) { .init() }
        try await until { previews.count == 1 && assistant.result == result }
        XCTAssertTrue(assistant.previewPending)
        XCTAssertFalse(assistant.pending)
        previews[0].resume(returning: ghost)
        try await until { !assistant.previewPending }
        XCTAssertTrue(assistant.ghostFrame === ghost)
        XCTAssertEqual(assistant.ghostPercentage, "55%")
        assistant.setGhostOpacity(0.24)
        assistant.diagnose(frame, context: .init())
        try await until { previews.count == 2 }
        assistant.cancelPreview()
        previews[1].resume(returning: frame)
        try await until { !assistant.pending }
        assistant.close()
        assistant.toggle(frame: frame) { XCTFail("Cached reopen must not request"); return .init() }
        XCTAssertTrue(assistant.ghostFrame === ghost)
        XCTAssertEqual(assistant.ghostPercentage, "24%")
        XCTAssertEqual(assistant.selection?.index, 1)
        XCTAssertEqual(diagnostics, 2)
        XCTAssertEqual(previews.count, 2)
        assistant.resetSession()
        XCTAssertNil(assistant.ghostFrame)
        XCTAssertNil(assistant.result)
    }

    func testMissingImageModelSkipsPreviewAndDiagnosisStillCompletes() async throws {
        let assistant = AIAssistantController(diagnoseFrame: { _, _, _, _ in .init(items: []) },
            renderPreview: { _, _ in XCTFail("Unconfigured preview must not run"); throw GH7AIError.unavailable },
            canRenderPreview: { false })
        assistant.toggle(frame: try makeFrame()) { .init() }
        try await until { !assistant.pending }
        XCTAssertNotNil(assistant.result)
        XCTAssertFalse(assistant.previewPending)
        XCTAssertFalse(assistant.needsSettings)
        XCTAssertNil(assistant.notice)
    }

    func testImageFailureKeepsCachedGhostAndDoesNotCoverNewPins() async throws {
        let frame = try makeFrame()
        let previous = try makeFrame()
        let result = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .medium, title: "清理画边", advice: "移走画面右侧反光杂物。", region: nil)
        ])
        let assistant = AIAssistantController(showcase: .init(result: .init(items: []), ghostFrame: previous, ghostOpacity: 0.48),
            diagnoseFrame: { _, _, _, _ in result },
            renderPreview: { _, _ in throw GH7AIError.invalidResponse }, canRenderPreview: { true })
        assistant.diagnose(frame, context: .init())
        try await until { !assistant.pending && !assistant.previewPending }
        XCTAssertEqual(assistant.selection, result.items.first)
        XCTAssertEqual(assistant.notice, "叠图生成失败：模型未返回可用结果，请重试或更换模型。")
        XCTAssertTrue(assistant.ghostFrame === previous)
        XCTAssertEqual(assistant.ghostPercentage, "48%")
    }

    func testPreviewFailurePreservesDiagnosisError() async throws {
        let frame = try makeFrame()
        let (release, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        let assistant = AIAssistantController(diagnoseFrame: { _, _, _, _ in throw GH7AIError.network },
            renderPreview: { _, _ in
                var iterator = release.makeAsyncIterator()
                _ = await iterator.next()
                throw GH7AIError.invalidResponse
            }, canRenderPreview: { true })
        assistant.toggle(frame: frame) { .init() }
        try await until { !assistant.pending }
        XCTAssertEqual(assistant.notice, GH7AIError.network.localizedDescription)
        finish.finish()
        try await until { !assistant.previewPending }
        XCTAssertEqual(assistant.notice, GH7AIError.network.localizedDescription)
    }

    func testOpacityClampsAndFormatsPercentWithoutBreaks() {
        let assistant = AIAssistantController()
        assistant.setGhostOpacity(-1)
        XCTAssertEqual(assistant.ghostOpacity, 0)
        XCTAssertEqual(assistant.ghostPercentage, "0%")
        assistant.setGhostOpacity(1.2)
        XCTAssertEqual(assistant.ghostOpacity, 1)
        XCTAssertEqual(assistant.ghostPercentage, "100%")
        assistant.setGhostOpacity(.nan)
        XCTAssertEqual(assistant.ghostPercentage, "55%")
    }

    func testFailedInitialDiagnosisKeepsSettingsPromptAndDoesNotRetryOnReopen() async throws {
        let live = try makeFrame()
        var requests = 0
        let assistant = AIAssistantController(diagnoseFrame: { _, _, _, _ in
            requests += 1
            throw GH7AIError.missingKey
        }, canRenderPreview: { false })
        assistant.toggle(frame: live) { .init() }
        try await until { !assistant.pending }
        assistant.close()
        assistant.toggle(frame: live) { XCTFail("reopening must not retry"); return .init() }
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(assistant.needsSettings)
    }

    func testResetCancelsInFlightChangeAndDropsItsLateCompletion() async throws {
        let item = GH7AIDiagnosisItem(index: 1, severity: .medium, title: "降低 ISO", advice: "降低一档。",
            region: nil, cameraAction: .init(parameter: .iso, value: 400))
        let assistant = AIAssistantController(showcase: .init(result: .init(items: [item])))
        var began = false
        var cancelled = false
        assistant.change(item, original: 800) { parameter, old, new in
            XCTAssertEqual(parameter, .iso)
            XCTAssertEqual(old, 800)
            XCTAssertEqual(new, 400)
            began = true
            do { try await Task.sleep(for: .seconds(30)) }
            catch { cancelled = Task.isCancelled }
        }
        try await until { began }
        XCTAssertTrue(assistant.writing)
        assistant.resetSession()
        XCTAssertFalse(assistant.writing)
        try await until { cancelled }
        XCTAssertTrue(assistant.receipts.isEmpty)
        XCTAssertNil(assistant.notice)
    }

    func testGeminiImageDefaultAndExplicitOptOut() throws {
        let suite = "GH7AIImageDefault." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AIConfigurationStorage.imagePreviewConfiguration(defaults)?.imageModel, "gemini-2.5-flash-image")
        defaults.set("", forKey: "ai.imageModel.gemini")
        XCTAssertNil(AIConfigurationStorage.imagePreviewConfiguration(defaults))
        defaults.set("other-image-model", forKey: "ai.imageModel.gemini")
        XCTAssertEqual(AIConfigurationStorage.imagePreviewConfiguration(defaults)?.imageModel, "other-image-model")
        defaults.set("openAICompatible", forKey: "ai.backend")
        XCTAssertNil(AIConfigurationStorage.imagePreviewConfiguration(defaults))
    }

    func testSettingsPersistImageModelPerBackendWhenConnectionSucceeds() async throws {
        let suite = "GH7AIImageSettings." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AIConfigurationStorage.load(defaults).imageModel, "gemini-2.5-flash-image")
        let configuration = GH7AIConfiguration(backend: .openAICompatible, model: "vision", imageModel: "custom/image-model")
        try await AIConfigurationStorage.testAndSave(configuration, newKey: "mock", service: .init(transport: TestTransport()),
            defaults: defaults, saveKey: { _, _ in })
        XCTAssertEqual(AIConfigurationStorage.load(defaults), configuration)
        XCTAssertEqual(AIConfigurationStorage.imagePreviewConfiguration(defaults), configuration)
        XCTAssertEqual(defaults.string(forKey: "ai.imageModel.openAICompatible"), "custom/image-model")
        XCTAssertEqual(AIConfigurationStorage.imagePreviewConfiguration(defaults), configuration)
        XCTAssertEqual(AIConfigurationStorage.configuration(for: .gemini, defaults: defaults).imageModel, "gemini-2.5-flash-image")
        XCTAssertNil(AIConfigurationStorage.configuration(for: .localLoopback, defaults: defaults).imageModel)
    }

    private struct TestTransport: GH7AIHTTPTransport {
        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            (Data(#"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#.utf8), 200)
        }
    }

    private func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw GH7AIError.unavailable }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func makeFrame() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }
}
