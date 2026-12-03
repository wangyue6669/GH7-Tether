import CoreGraphics
import Foundation
import GH7MacControlKit
import XCTest
@testable import GH7ControlPresentation

@MainActor final class CinemaPreviewModeTests: XCTestCase {
    func testPreviewCommitsAt55BeforeDiagnosisReceivesTheGeneratedTarget() async throws {
        let live = try makeFrame()
        let ghost = try makeFrame()
        let result = diagnosis("符合预演")
        let (renderGate, releaseRender) = AsyncStream<Void>.makeStream()
        let (diagnosisGate, releaseDiagnosis) = AsyncStream<Void>.makeStream()
        defer { releaseRender.finish(); releaseDiagnosis.finish() }
        var order: [String] = []
        weak var current: AIAssistantController?
        let assistant = AIAssistantController(diagnoseFrame: { received, comparison, _, preset in
            order.append("diagnose")
            XCTAssertTrue(received === live)
            XCTAssertEqual(preset, .talkingHead)
            if case .generatedTarget(let target) = comparison { XCTAssertTrue(target === ghost) }
            else { XCTFail("comparison must use the freshly generated target") }
            XCTAssertTrue(current?.ghostFrame === ghost)
            XCTAssertEqual(current?.ghostOpacity, 0.55)
            XCTAssertEqual(current?.phase, .comparingPreview)
            var gate = diagnosisGate.makeAsyncIterator()
            _ = await gate.next()
            return result
        }, renderPreview: { received, preset in
            order.append("preview")
            XCTAssertTrue(received === live)
            XCTAssertEqual(preset, .talkingHead)
            var gate = renderGate.makeAsyncIterator()
            _ = await gate.next()
            return ghost
        }, canRenderPreview: { true })
        current = assistant
        assistant.preset = .talkingHead
        assistant.setReference(try makeFrame())
        assistant.toggle(frame: live) { .init() }
        try await until { order == ["preview"] }
        XCTAssertTrue(assistant.previewPending)
        XCTAssertNil(assistant.result)
        releaseRender.finish()
        try await until { order == ["preview", "diagnose"] }
        XCTAssertTrue(assistant.pending)
        XCTAssertNil(assistant.result)
        releaseDiagnosis.finish()
        try await until { !assistant.pending }
        XCTAssertEqual(assistant.result, result)
        XCTAssertTrue(assistant.showsDiagnosis)
        assistant.setGhostOpacity(0.24)
        assistant.close()
        assistant.toggle(frame: live) { XCTFail("Cached reopen must not request"); return .init() }
        XCTAssertTrue(assistant.ghostFrame === ghost)
        XCTAssertEqual(assistant.ghostPercentage, "24%")
        XCTAssertEqual(assistant.result, result)
        XCTAssertEqual(order, ["preview", "diagnose"])
    }

    func testCancellingPhaseOneKeepsOldGhostAndPinsWithoutCallingDiagnosis() async throws {
        let live = try makeFrame()
        let previousGhost = try makeFrame()
        let formerPins = diagnosis("原有布光点")
        var continuation: CheckedContinuation<CGImage, Never>?
        var returned = false
        var diagnostics = 0
        let assistant = AIAssistantController(
            showcase: .init(result: formerPins, ghostFrame: previousGhost, ghostOpacity: 0.37),
            diagnoseFrame: { _, _, _, _ in diagnostics += 1; return .init(items: []) },
            renderPreview: { _, _ in
                let image = await withCheckedContinuation { continuation = $0 }
                returned = true
                return image
            }, canRenderPreview: { true })
        assistant.diagnose(live, context: .init())
        try await until { continuation != nil }
        assistant.cancelPreview()
        XCTAssertFalse(assistant.pending)
        continuation?.resume(returning: live)
        try await until { returned }
        await Task.yield()
        XCTAssertEqual(diagnostics, 0)
        XCTAssertTrue(assistant.ghostFrame === previousGhost)
        XCTAssertEqual(assistant.ghostOpacity, 0.37)
        XCTAssertEqual(assistant.result, formerPins)
        XCTAssertTrue(assistant.showsDiagnosis)
        XCTAssertNil(assistant.notice)
    }

    func testClosingInPhaseTwoKeepsNewGhostAndDiscardsLatePins() async throws {
        let live = try makeFrame()
        let target = try makeFrame()
        let previous = diagnosis("旧建议")
        let late = diagnosis("过期建议")
        var continuation: CheckedContinuation<GH7AIDiagnosisResult, Never>?
        var returned = false
        let assistant = AIAssistantController(showcase: .init(result: previous),
            diagnoseFrame: { _, _, _, _ in
                let result = await withCheckedContinuation { continuation = $0 }
                returned = true
                return result
            }, renderPreview: { _, _ in target }, canRenderPreview: { true })
        assistant.diagnose(live, context: .init())
        try await until { continuation != nil }
        XCTAssertEqual(assistant.phase, .comparingPreview)
        XCTAssertFalse(assistant.showsDiagnosis)
        assistant.setGhostOpacity(0.66)
        assistant.close()
        continuation?.resume(returning: late)
        try await until { returned }
        await Task.yield()
        assistant.toggle(frame: live) { XCTFail("Reopening must not retry"); return .init() }
        XCTAssertTrue(assistant.ghostFrame === target)
        XCTAssertEqual(assistant.ghostOpacity, 0.66)
        XCTAssertEqual(assistant.result, previous)
        XCTAssertFalse(assistant.showsDiagnosis, "Old pins do not describe the new target")
        XCTAssertEqual(assistant.phase, .idle)
        assistant.resetSession()
        XCTAssertNil(assistant.ghostFrame)
        XCTAssertNil(assistant.result)
    }

    func testMissingImageModelSkipsPreviewAndUsesSavedReference() async throws {
        let live = try makeFrame()
        weak var current: AIAssistantController?
        let assistant = AIAssistantController(diagnoseFrame: { _, comparison, _, _ in
            if case .savedReference(let saved) = comparison { XCTAssertTrue(saved === current?.reference) }
            else { XCTFail("Manual reference should still be used") }
            return self.diagnosis("已完成")
        }, renderPreview: { _, _ in XCTFail("Unconfigured preview must not run"); throw GH7AIError.unavailable },
            canRenderPreview: { false })
        current = assistant
        assistant.setReference(try makeFrame())
        assistant.toggle(frame: live) { .init() }
        XCTAssertEqual(assistant.phase, .diagnosing)
        try await until { !assistant.pending }
        XCTAssertNotNil(assistant.result)
        XCTAssertFalse(assistant.needsSettings)
        XCTAssertNil(assistant.notice)
    }

    func testImageFailureKeepsCachedGhostAndFallsBackToSingleLiveFrame() async throws {
        let frame = try makeFrame()
        let previous = try makeFrame()
        let result = diagnosis("清理画边")
        let assistant = AIAssistantController(showcase: .init(result: .init(items: []), ghostFrame: previous, ghostOpacity: 0.48),
            diagnoseFrame: { received, comparison, _, _ in
                XCTAssertTrue(received === frame)
                guard case .liveFrame = comparison else { XCTFail("Fallback should only use the live frame"); return result }
                return result
            }, renderPreview: { _, _ in throw GH7AIError.invalidResponse }, canRenderPreview: { true })
        assistant.setReference(try makeFrame())
        assistant.diagnose(frame, context: .init())
        try await until { !assistant.pending }
        XCTAssertEqual(assistant.selection, result.items.first)
        XCTAssertTrue(assistant.notice?.hasPrefix("叠图生成失败") == true)
        XCTAssertTrue(assistant.notice?.contains("本次布光点以实拍画面为准") == true)
        XCTAssertTrue(assistant.ghostFrame === previous)
        XCTAssertEqual(assistant.ghostPercentage, "48%")
    }

    func testFallbackDiagnosisErrorTakesPrecedence() async throws {
        let assistant = AIAssistantController(diagnoseFrame: { _, _, _, _ in throw GH7AIError.network },
            renderPreview: { _, _ in throw GH7AIError.invalidResponse }, canRenderPreview: { true })
        assistant.toggle(frame: try makeFrame()) { .init() }
        try await until { !assistant.pending }
        XCTAssertEqual(assistant.notice, GH7AIError.network.localizedDescription)
    }

    private func diagnosis(_ title: String) -> GH7AIDiagnosisResult {
        .init(items: [.init(index: 1, severity: .medium, title: title, advice: "调整镜头左前的柔光。", region: nil)])
    }

    func testCancelledPreviewFailureLeavesReplacementPending() async throws {
        let frame = try makeFrame()
        let ghost = try makeFrame()
        let (releaseFirst, first) = AsyncStream<Void>.makeStream()
        let (releaseSecond, second) = AsyncStream<Void>.makeStream()
        defer {
            first.finish()
            second.finish()
        }
        var attempts = 0
        var firstFinished = false
        let assistant = AIAssistantController(diagnoseFrame: { _, _, _, _ in .init(items: []) },
            renderPreview: { _, _ in
                attempts += 1
                if attempts == 1 {
                    var iterator = releaseFirst.makeAsyncIterator()
                    _ = await iterator.next()
                    firstFinished = true
                    throw GH7AIError.invalidResponse
                }
                var iterator = releaseSecond.makeAsyncIterator()
                _ = await iterator.next()
                return ghost
            }, canRenderPreview: { true })
        assistant.toggle(frame: frame) { .init() }
        try await until { attempts == 1 }
        assistant.diagnose(frame, context: .init())
        try await until { firstFinished && attempts == 2 }
        XCTAssertTrue(assistant.previewPending)
        XCTAssertNil(assistant.notice)
        second.finish()
        try await until { !assistant.previewPending }
        XCTAssertTrue(assistant.ghostFrame === ghost)
        XCTAssertNil(assistant.notice)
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
