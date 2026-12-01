import Foundation
import XCTest
@testable import GH7TetherCore

/// All exchanges, scene digests and authorization notes here are SYNTHETIC tests.
/// No fixture may be exported as a GH7 hardware acceptance receipt.
private actor SyntheticExperimentBackend: LiveViewExperimentBackend {
    nonisolated let transportKind = CameraTransportKind.usb
    let payload: Data
    let failStart: Bool
    var commands: [GH7CommandRecipe] = []
    var active = 0
    var maximumActive = 0
    init(payload: Data, failStart: Bool = false) { self.payload = payload; self.failStart = failStart }
    func liveViewSessionBinding() async -> String { "SYNTHETIC_SESSION_1" }
    func readDeviceInfo() throws -> CameraDeviceInfo { try CameraDeviceInfo.parse(makeDeviceInfo()) }
    func submitLiveView(_ recipe: GH7CommandRecipe, authorization: LiveViewAuthorization) async throws -> LiveViewExperimentExchange {
        try authorization.validate(recipe: recipe, info: CameraDeviceInfo.parse(makeDeviceInfo()))
        commands.append(recipe); active += 1; maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: 5_000_000)
        if failStart, recipe == GH7CommandRecipes.liveView(start: true) { throw LiveViewExperimentError.timeout }
        let transaction = UInt32(commands.count)
        let command = try PTPCodec.command(opcode: recipe.opcode, transactionID: transaction, parameters: recipe.parameters)
        var response = Data([12, 0, 0, 0, 3, 0, 1, 0x20])
        PTPCodec.append(transaction, to: &response)
        return LiveViewExperimentExchange(commandData: command, outData: recipe.outData,
            inData: recipe == GH7CommandRecipes.liveViewFrame ? payload : Data(), responseData: response,
            requestTransactionID: transaction, correlation: "SYNTHETIC_WIRE_ID", elapsedMilliseconds: 5,
            origin: .synthetic)
    }
    func observedCommands() -> [GH7CommandRecipe] { commands }
    func observedMaximumActive() -> Int { maximumActive }
}

private struct SyntheticImageDecoder: LiveViewImageDecoding {
    func decode(_ frame: LiveViewFrame) throws -> LiveViewDecodedImage {
        // Artificial output to exercise orchestration only. Not platform decoding.
        LiveViewDecodedImage(encodedImageData: frame.imageData, width: 2, height: 2,
            pixelDigest: "SYNTHETIC_PIXEL_DIGEST", decodeMilliseconds: 1, residentMemoryBytes: 123_456)
    }
}
private actor SyntheticDeliveryCounter {
    var count = 0
    func delivered() -> Int { count += 1; return count }
}

final class M1SessionTests: XCTestCase {
    func test2001MetadataOnly308FailsImageAcceptanceAndStopsOnce() async throws {
        var payload = makeLiveView(image: Data())
        payload[12] = 0x34; payload[13] = 1 // image offset = 308, length field = 12.
        payload.append(Data(repeating: 0xa5, count: 276))
        let backend = SyntheticExperimentBackend(payload: payload)
        let session = ControlledLiveViewSession(backend: backend, decoder: SyntheticImageDecoder())
        let permit = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC TEST ONLY")
        let report = await session.run(authorization: permit)
        XCTAssertEqual(report.failureLayer, .noImagePayload)
        XCTAssertEqual(report.lastParseDiagnostics?.imageByteCount, 0)
        XCTAssertEqual(report.metrics.emptyImagePayloads, 1)
        XCTAssertFalse(report.decodedFirstFrame)
        XCTAssertEqual(report.metrics.elapsedSeconds, 0)
        XCTAssertEqual(report.metrics.framesPerSecond, 0)
        XCTAssertGreaterThanOrEqual(report.metrics.runElapsedSeconds, 0.2)
        XCTAssertEqual(report.stages.last?.stage, .stop)
        XCTAssertEqual(report.stages.last?.outcome, .completed)
        let commands = await backend.observedCommands()
        XCTAssertEqual(commands, [GH7CommandRecipes.liveView(start: true), GH7CommandRecipes.liveViewFrame, GH7CommandRecipes.liveView(start: false)])
        XCTAssertThrowsError(try report.confirmFirstFrameScene(humanNote: "cannot accept synthetic empty data"))
        XCTAssertNoThrow(try JSONEncoder().encode(report))
    }

    func testStartTimeoutIsAmbiguousNeverRetriedOrFollowedByGuessedStop() async throws {
        let backend = SyntheticExperimentBackend(payload: Data(), failStart: true)
        let session = ControlledLiveViewSession(backend: backend, decoder: SyntheticImageDecoder())
        let permit = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC TEST ONLY")
        let report = await session.run(authorization: permit)
        XCTAssertEqual(report.failureLayer, .startCommand)
        XCTAssertEqual(report.metrics.timeoutCount, 1)
        XCTAssertEqual(report.stages.last?.outcome, .skipped)
        let consumed = await session.run(authorization: permit)
        XCTAssertEqual(consumed.failureLayer, .authorization)
        let commands = await backend.observedCommands()
        XCTAssertEqual(commands, [GH7CommandRecipes.liveView(start: true)])
    }

    func testExplicitUncertainStartCleanupStopsOnceWithoutFrameOrReplay() async throws {
        let backend = SyntheticExperimentBackend(payload: Data(), failStart: true)
        let session = ControlledLiveViewSession(backend: backend, decoder: SyntheticImageDecoder())
        let permit = try LiveViewAuthorization(scope: .singleFrame, allowStopAfterUncertainStart: true,
            humanAuthorizationNote: "SYNTHETIC EXPLICIT UNCERTAIN STOP TEST")
        let report = await session.run(authorization: permit)
        XCTAssertEqual(report.failureLayer, .startCommand)
        XCTAssertEqual(report.metrics.requestedFrames, 0)
        XCTAssertEqual(report.stages.last?.stage, .stop)
        XCTAssertEqual(report.stages.last?.outcome, .completed)
        let commands = await backend.observedCommands()
        XCTAssertEqual(commands, [GH7CommandRecipes.liveView(start: true), GH7CommandRecipes.liveView(start: false)])
        let second = await session.run(authorization: permit)
        XCTAssertEqual(second.failureLayer, .authorization)
    }

    func testContinuousHasExplicitSceneReceiptGateBeforeStateChangingCommands() async throws {
        let backend = SyntheticExperimentBackend(payload: makeLiveView(image: Data([0xff, 0xd8, 0xff, 0xd9])))
        let session = ControlledLiveViewSession(backend: backend, decoder: SyntheticImageDecoder())
        let single = await session.run(authorization: try LiveViewAuthorization(scope: .singleFrame,
            humanAuthorizationNote: "SYNTHETIC TEST ONLY"))
        XCTAssertTrue(single.decodedFirstFrame)
        XCTAssertEqual(single.firstDecodedImage?.fetchMilliseconds, 5)
        XCTAssertNotNil(single.firstDecodedImage?.receivedAt)
        XCTAssertEqual(single.metrics.peakResidentMemoryBytes, 123_456)
        XCTAssertEqual(single.metrics.elapsedSeconds, 0)
        XCTAssertEqual(single.metrics.framesPerSecond, 0)
        XCTAssertThrowsError(try single.confirmFirstFrameScene(humanNote: "SYNTHETIC output cannot authorize hardware"))
        let priorCommands = await backend.observedCommands()
        let continuous = await session.run(authorization: try LiveViewAuthorization(scope: .continuous60,
            humanAuthorizationNote: "SYNTHETIC TEST ONLY"))
        XCTAssertEqual(continuous.failureLayer, .authorization)
        let staleSyntheticGate = LiveViewFirstFrameReceipt(experimentID: UUID(), model: "DC-GH7", firmware: "1.0",
            serialNumber: "TEST", pixelDigest: "SYNTHETIC", humanSceneConfirmation: "SYNTHETIC STALE GATE",
            confirmedAt: Date(), sessionBinding: "SYNTHETIC_OLD_SESSION")
        let stale = await session.run(authorization: try LiveViewAuthorization(scope: .continuous60,
            humanAuthorizationNote: "SYNTHETIC TEST ONLY"), continuousReceipt: staleSyntheticGate)
        XCTAssertEqual(stale.failureLayer, .authorization)
        let afterCommands = await backend.observedCommands()
        XCTAssertEqual(priorCommands, afterCommands)
    }

    func testAwaitedDeliverySerializesFramesAndStopCancelsLoopWithOneCleanup() async throws {
        let backend = SyntheticExperimentBackend(payload: makeLiveView(image: Data([0xff, 0xd8, 0xff, 0xd9])))
        let session = ControlledLiveViewSession(backend: backend, decoder: SyntheticImageDecoder())
        let counter = SyntheticDeliveryCounter()
        // Internal test initializer: fake precondition exercises scheduling, never hardware acceptance.
        let syntheticGate = LiveViewFirstFrameReceipt(experimentID: UUID(), model: "DC-GH7", firmware: "1.0",
            serialNumber: "TEST", pixelDigest: "SYNTHETIC", humanSceneConfirmation: "SYNTHETIC GATE FIXTURE", confirmedAt: Date(),
            sessionBinding: "SYNTHETIC_SESSION_1")
        let report = await session.run(authorization: try LiveViewAuthorization(scope: .continuous60,
            humanAuthorizationNote: "SYNTHETIC TEST ONLY"), continuousReceipt: syntheticGate) { _ in
                try? await Task.sleep(nanoseconds: 20_000_000)
                if await counter.delivered() == 2 { await session.requestStop() }
            }
        XCTAssertEqual(report.failureLayer, .cancelled)
        XCTAssertEqual(report.metrics.decodedFrames, 2)
        XCTAssertEqual(report.metrics.requestedFrames, 2)
        XCTAssertGreaterThanOrEqual(report.metrics.maxDeliveryMilliseconds, 15)
        XCTAssertEqual(report.metrics.uniquePixelDigests, 1)
        XCTAssertGreaterThan(report.metrics.runElapsedSeconds, report.metrics.elapsedSeconds + 0.2)
        XCTAssertFalse(report.continuousDurationReached)
        let commands = await backend.observedCommands()
        XCTAssertEqual(commands.filter { $0 == GH7CommandRecipes.liveView(start: true) }.count, 1)
        XCTAssertEqual(commands.filter { $0 == GH7CommandRecipes.liveView(start: false) }.count, 1)
        let maximumActive = await backend.observedMaximumActive()
        XCTAssertEqual(maximumActive, 1)
        XCTAssertEqual(report.origin, .synthetic)
    }
}
