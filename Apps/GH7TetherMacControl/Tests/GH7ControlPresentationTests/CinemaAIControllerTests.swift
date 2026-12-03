import CoreGraphics
import Foundation
import GH7MacControlKit
import XCTest
@testable import GH7ControlPresentation

@MainActor final class CinemaAIControllerTests: XCTestCase {
    func testOpeningWithLiveFrameStartsOnceAndReopeningShowsCachedResult() async throws {
        let frame = try makeFrame()
        var requests = 0
        let assistant = AIAssistantController(diagnoseFrame: { received, _, context, preset in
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
        let assistant = AIAssistantController(diagnoseFrame: { _, _, _, _ in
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

    private func waitForResult(_ assistant: AIAssistantController) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while assistant.pending, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertFalse(assistant.pending)
    }
}
