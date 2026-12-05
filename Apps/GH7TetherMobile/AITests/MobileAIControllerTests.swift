import CoreGraphics
import Foundation
import XCTest
@testable import GH7MobileAI

@MainActor final class MobileAIControllerTests: XCTestCase {
    func testOpeningWithLiveFrameStartsOnceAndReopeningShowsCachedResult() async throws {
        let frame = try makeFrame()
        var requests = 0
        let assistant = MobileAIController(diagnoseFrame: { received, _, context, preset in
            requests += 1
            XCTAssertTrue(received === frame)
            XCTAssertEqual(context.metadata["机型"], "DC-GH7")
            XCTAssertEqual(preset, .productBRoll)
            return .init(items: [])
        }, canRenderPreview: { false })
        XCTAssertFalse(assistant.enabled)
        XCTAssertFalse(assistant.pending)
        XCTAssertEqual(requests, 0)
        assistant.toggle(frame: frame) { .init(metadata: ["机型": "DC-GH7"]) }
        XCTAssertTrue(assistant.pending)
        try await waitForResult(assistant)
        XCTAssertEqual(assistant.result?.items, [])
        XCTAssertEqual(requests, 1)
        assistant.toggle(frame: frame) { XCTFail("closing should not capture"); return .init() }
        assistant.toggle(frame: frame) { XCTFail("cached result should not capture"); return .init() }
        XCTAssertTrue(assistant.enabled)
        XCTAssertFalse(assistant.pending)
        XCTAssertEqual(requests, 1)
    }

    func testOpeningWithoutFrameSkipsRequestAndMissingKeyOffersSettings() async throws {
        var requests = 0
        let assistant = MobileAIController(diagnoseFrame: { _, _, _, _ in
            requests += 1
            throw GH7AIError.missingKey
        }, canRenderPreview: { false })
        assistant.toggle(frame: nil) { XCTFail("missing frame"); return .init() }
        XCTAssertTrue(assistant.enabled)
        XCTAssertFalse(assistant.pending)
        XCTAssertEqual(requests, 0)
        assistant.close()
        assistant.toggle(frame: try makeFrame()) { .init() }
        try await waitForResult(assistant)
        XCTAssertTrue(assistant.needsSettings)
        XCTAssertNil(assistant.notice)
        XCTAssertEqual(requests, 1)
        assistant.close()
        assistant.toggle(frame: try makeFrame()) { XCTFail("Reopen must not repeat a failed request"); return .init() }
        XCTAssertFalse(assistant.pending)
    }

    func testSuccessfulConnectionPersistsConfigurationAndNewKey() async throws {
        let suite = "GH7AISettings." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = GH7AIConfiguration(backend: .openAICompatible, model: "vision", baseURL: "http://127.0.0.1:8317/v1")
        let service = GH7AIAssistantService(transport: TestTransport(status: 200, expectedKey: "test-key"))
        var savedKeys: [String] = []
        try await AIConfigurationStorage.testAndSave(configuration, newKey: " test-key\n", service: service,
            defaults: defaults, loadKey: { _ in XCTFail("new key should be used"); return nil },
            saveKey: { key, target in
                XCTAssertEqual(target, configuration)
                savedKeys.append(key)
            })
        XCTAssertEqual(savedKeys, ["test-key"])
        XCTAssertEqual(AIConfigurationStorage.load(defaults), configuration)
        XCTAssertFalse((defaults.persistentDomain(forName: suite) ?? [:]).values.contains { $0 as? String == "test-key" })
    }

    func testFailedConnectionKeepsSavedConfigurationAndKey() async throws {
        let suite = "GH7AISettings." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = GH7AIConfiguration()
        try AIConfigurationStorage.save(original, newKey: "", defaults: defaults, saveKey: { _, _ in XCTFail("no new key") })
        let candidate = GH7AIConfiguration(backend: .openAICompatible, model: "missing")
        let service = GH7AIAssistantService(transport: TestTransport(status: 401, expectedKey: "test-key"))
        do {
            try await AIConfigurationStorage.testAndSave(candidate, newKey: "test-key", service: service,
                defaults: defaults, saveKey: { _, _ in XCTFail("failed request must not save") })
            XCTFail("connection unexpectedly succeeded")
        } catch let error as GH7AIError {
            XCTAssertEqual(error, .httpStatus(401))
        }
        XCTAssertEqual(AIConfigurationStorage.load(defaults), original)
    }

    func testCancelledConnectionSkipsCredentialAccessAndSaving() async throws {
        let suite = "GH7AISettings." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = GH7AIConfiguration(backend: .openAICompatible, model: "vision")
        let service = GH7AIAssistantService(transport: TestTransport(status: 200, expectedKey: "mock"))
        let connection = Task { @MainActor in
            try await AIConfigurationStorage.testAndSave(configuration, newKey: "", service: service,
                defaults: defaults, loadKey: { _ in XCTFail("cancelled test must not load a key"); return "mock" },
                saveKey: { _, _ in XCTFail("cancelled test must not save a key") })
        }
        connection.cancel()

        do {
            try await connection.value
            XCTFail("connection unexpectedly succeeded")
        } catch is CancellationError {
            XCTAssertNil(defaults.string(forKey: "ai.backend"))
        }
    }

    private struct TestTransport: GH7AIHTTPTransport {
        let status: Int
        let expectedKey: String

        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(expectedKey)")
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("image_url"))
            return (Data(#"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#.utf8), status)
        }
    }

    private func makeFrame() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func waitForResult(_ assistant: MobileAIController) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while assistant.pending, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertFalse(assistant.pending)
    }
}

extension MobileAIControllerTests {
    func testPreviewAppearsAt55BeforeGeneratingAlignedPins() async throws {
        let live = try makeFrame()
        let preview = try makeFrame()
        let review = Gate<GH7AIDiagnosisResult>()
        var order: [String] = []
        let assistant = MobileAIController(diagnoseFrame: { frame, comparison, _, _ in
            order.append("diagnose")
            XCTAssertTrue(frame === live)
            guard case .generatedTarget(let target) = comparison else {
                XCTFail("Expected picture pair")
                return .init(items: [])
            }
            XCTAssertTrue(target === preview)
            return await review.wait()
        }, renderPreview: { frame, _ in
            order.append("render")
            XCTAssertTrue(frame === live)
            return preview
        }, canRenderPreview: { true })
        assistant.toggle(frame: live) { .init() }
        try await waitUntil { review.started }
        XCTAssertEqual(order, ["render", "diagnose"])
        XCTAssertTrue(assistant.ghostFrame === preview)
        XCTAssertEqual(assistant.ghostPercentage, "55%")
        XCTAssertEqual(assistant.phase, .comparingPreview)
        XCTAssertFalse(assistant.showsDiagnosis)
        review.resume(.init(items: [pin("新布光点")]))
        try await waitUntil { assistant.result != nil }
        XCTAssertEqual(assistant.selection?.title, "新布光点")
        assistant.setGhostOpacity(1)
        assistant.close()
        assistant.toggle(frame: live) { XCTFail("Reopening must use the cache"); return .init() }
        XCTAssertTrue(assistant.ghostFrame === preview)
        XCTAssertEqual(assistant.ghostPercentage, "100%")
        XCTAssertEqual(assistant.selection?.title, "新布光点")
        XCTAssertEqual(order, ["render", "diagnose"])
    }

    func testPreviewFailurePreservesOldOverlayAndUsesOnlyTheLiveFrame() async throws {
        let live = try makeFrame()
        let old = try makeFrame()
        let assistant = MobileAIController(showcase: .init(result: .init(items: [pin("旧布光点")]), ghostFrame: old),
            diagnoseFrame: { frame, comparison, _, _ in
                XCTAssertTrue(frame === live)
                guard case .liveFrame = comparison else { XCTFail("Expected live-only fallback"); return .init(items: []) }
                return .init(items: [self.pin("实拍布光点")])
            }, renderPreview: { _, _ in throw GH7AIError.network }, canRenderPreview: { true })
        assistant.diagnose(live, context: .init())
        try await waitForResult(assistant)
        XCTAssertTrue(assistant.ghostFrame === old)
        XCTAssertEqual(assistant.result?.items.first?.title, "实拍布光点")
        XCTAssertTrue(assistant.notice?.contains("叠图生成失败") == true)
    }

    func testCancellingStageOnePreservesOldImageAndPins() async throws {
        let live = try makeFrame()
        let old = try makeFrame()
        let preview = try makeFrame()
        let rendering = Gate<CGImage>()
        let assistant = MobileAIController(showcase: .init(result: .init(items: [pin("旧布光点")]), ghostFrame: old),
            diagnoseFrame: { _, _, _, _ in XCTFail("Cancelled render must not lead to diagnosis"); return .init(items: []) },
            renderPreview: { _, _ in await rendering.wait() }, canRenderPreview: { true })
        assistant.setGhostOpacity(0.72)
        assistant.diagnose(live, context: .init())
        try await waitUntil { rendering.started }
        assistant.cancelDiagnosis()
        rendering.resume(preview)
        try await waitUntil { rendering.returned }
        XCTAssertTrue(assistant.ghostFrame === old)
        XCTAssertEqual(assistant.result?.items.first?.title, "旧布光点")
        XCTAssertEqual(assistant.ghostPercentage, "72%")
    }

    func testCancellingStageTwoRetainsNewPictureAndDiscardsOldAndLatePins() async throws {
        let live = try makeFrame()
        let old = try makeFrame()
        let preview = try makeFrame()
        let review = Gate<GH7AIDiagnosisResult>()
        let assistant = MobileAIController(showcase: .init(result: .init(items: [pin("旧布光点")]), ghostFrame: old),
            diagnoseFrame: { _, _, _, _ in await review.wait() },
            renderPreview: { _, _ in preview }, canRenderPreview: { true })
        assistant.diagnose(live, context: .init())
        try await waitUntil { review.started }
        assistant.close()
        review.resume(.init(items: [pin("过期布光点")]))
        try await waitUntil { review.returned }
        assistant.toggle(frame: live) { XCTFail("Reopening must not recapture"); return .init() }
        XCTAssertTrue(assistant.ghostFrame === preview)
        XCTAssertEqual(assistant.ghostPercentage, "55%")
        XCTAssertNil(assistant.result)
        XCTAssertNil(assistant.selection)
    }

    func testDemoRefreshNeverUsesServices() throws {
        let live = try makeFrame()
        let assistant = MobileAIController(previewOnly: true, diagnoseFrame: { _, _, _, _ in
            XCTFail("Demo must never call diagnosis"); return .init(items: [])
        }, renderPreview: { _, _ in XCTFail("Demo must never call image generation"); return live },
            canRenderPreview: { XCTFail("Demo must never look up a backend"); return true })
        assistant.useShowcase(.init(result: .init(items: [pin("预设布光点")]), ghostFrame: live, initiallyEnabled: false))
        assistant.toggle(frame: live) { .init() }
        assistant.setGhostOpacity(1)
        assistant.diagnose(live, context: .init())
        XCTAssertEqual(assistant.ghostPercentage, "55%")
        XCTAssertEqual(assistant.selection?.title, "预设布光点")
        XCTAssertEqual(GH7AIAudit.snapshot.requests, 0)
        XCTAssertEqual(GH7AIAudit.snapshot.keychainAccesses, 0)
    }

    private func pin(_ title: String) -> GH7AIDiagnosisItem {
        .init(index: 1, severity: .medium, title: title, advice: "使用柔光。", region: .init(x: 0.3, y: 0.4, width: 0.2, height: 0.2))
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !predicate(), clock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        try XCTUnwrap(predicate() ? true : nil, "AI phase did not settle")
    }

    @MainActor private final class Gate<Value> {
        private var slot: CheckedContinuation<Value, Never>?
        private(set) var returned = false
        var started: Bool { slot != nil }

        func wait() async -> Value {
            let value = await withCheckedContinuation { slot = $0 }
            returned = true
            return value
        }

        func resume(_ value: Value) {
            slot?.resume(returning: value)
            slot = nil
        }
    }
}
