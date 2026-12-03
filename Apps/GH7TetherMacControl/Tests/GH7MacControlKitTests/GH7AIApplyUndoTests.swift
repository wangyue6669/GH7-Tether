import GH7TetherCore
import XCTest
@testable import GH7MacControlKit

@MainActor final class GH7AIApplyUndoTests: XCTestCase {
    func testDiagnosisDoesNotWriteUntilConfirmedAndUndoRestoresReadback() async throws {
        let mock = SessionMock()
        mock.echoesISOAdjustments = true
        let (session, output) = makeSession(mock)
        defer { session.disconnect(); try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until { session.aiChoices(for: .iso).count > 1 }
        let original = try XCTUnwrap(session.parameters[.iso])
        let target = try XCTUnwrap(session.aiChoices(for: .iso).first(where: { $0 != original }))
        let json = """
        {"items":[{"index":1,"severity":"high","title":"补光","advice":"微调感光度。","cameraAction":{"parameter":"iso","value":\(target)}}]}
        """
        let diagnosis = try GH7AIResponseParser.parse(json, allowedValues: [.iso: session.aiChoices(for: .iso)])
        let action = try XCTUnwrap(diagnosis.items.first?.cameraAction)
        let write: (GH7AIParameter, UInt32, UInt32) async throws -> Void = { parameter, expected, value in
            try await session.writeAIParameter(parameter, expected: expected, value: value)
        }
        XCTAssertEqual(mock.calls.filter { $0.request.opcode == 0x9403 }.count, 0)
        let receipt = try await GH7AIAdjustmentReceipt.apply(action, originalValue: original, write: write)
        XCTAssertEqual(receipt.originalValue, original)
        XCTAssertEqual(session.parameters[.iso], target)
        try await receipt.undo(write: write)
        XCTAssertEqual(session.parameters[.iso], original)
        XCTAssertEqual(mock.calls.map(\.request).filter { $0.opcode == 0x9403 }, [
            try GH7ControlCommandBuilder.write(.iso, value: target),
            try GH7ControlCommandBuilder.write(.iso, value: original)
        ])
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until { session.canExit && mock.isFullyClosed }
    }

    func testChecksLatestChoiceAndRequiresConfirmedReadback() async throws {
        let mock = SessionMock()
        let (session, output) = makeSession(mock)
        defer { session.disconnect(); try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until { session.aiChoices(for: .iso).count > 1 }
        let current = try XCTUnwrap(session.parameters[.iso])
        let target = try XCTUnwrap(session.aiChoices(for: .iso).first(where: { $0 != current }))
        do {
            try await session.writeAIParameter(.iso, expected: target, value: current)
            XCTFail("accepted stale value")
        } catch let error as GH7AIError { XCTAssertEqual(error, .staleAdjustment) }
        do {
            try await session.writeAIParameter(.iso, expected: current, value: 0x123456)
            XCTFail("accepted unadvertised value")
        } catch let error as GH7AIError { XCTAssertEqual(error, .staleAdjustment) }
        XCTAssertEqual(mock.calls.filter { $0.request.opcode == 0x9403 }.count, 0)
        do {
            try await session.writeAIParameter(.iso, expected: current, value: target)
            XCTFail("confirmed an unchanged readback")
        } catch let error as GH7AIError { XCTAssertEqual(error, .unconfirmedWrite) }
        XCTAssertEqual(session.parameters[.iso], current)
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until { session.canExit && mock.isFullyClosed }
    }

    private func makeSession(_ mock: SessionMock) -> (GH7MacControlSession, URL) {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gh7-ai-\(UUID())")
        return (GH7MacControlSession(makeTransport: { mock }, logRoot: { output },
            cardCacheRoot: { output.appendingPathComponent("cache") },
            flowPlayback: GH7FlowPlayback(legacyLibraryDirectory: output.appendingPathComponent("clips")),
            now: { mock.time }, sleep: { await mock.wait($0) }), output)
    }

    private func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw GH7AIError.unavailable }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
