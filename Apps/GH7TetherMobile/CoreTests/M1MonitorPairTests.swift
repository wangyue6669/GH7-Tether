import Foundation
import XCTest
@testable import GH7TetherCore

/// SYNTHETIC callback fixture; these results are not GH7 evidence.
private actor MonitorFixture: PTPTransport {
    nonisolated let kind = CameraTransportKind.usb
    let device = CameraDeviceDescriptor(id: "SYNTHETIC_MONITOR", name: "Synthetic", transport: .usb, canAcceptPTPCommands: true)
    let rejectF0: Bool
    let timeoutF0: Bool
    let failOrdinaryStop: Bool
    let f0Delay: UInt64
    var commands: [GH7CommandRecipe] = []
    init(rejectF0: Bool = false, timeoutF0: Bool = false, failOrdinaryStop: Bool = false, f0Delay: UInt64 = 1_000_000) {
        self.rejectF0 = rejectF0; self.timeoutF0 = timeoutF0; self.failOrdinaryStop = failOrdinaryStop; self.f0Delay = f0Delay
    }
    func discover() -> [CameraDeviceDescriptor] { [device] }
    func openSession(device: CameraDeviceDescriptor) {}
    func closeSession() {}
    func captured() -> [GH7CommandRecipe] { commands }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        let op = try PTPCodec.uint16(command, at: 6)
        let parameters = try stride(from: 12, to: command.count, by: 4).map { try PTPCodec.uint32(command, at: $0) }
        let recipe = GH7CommandRecipe(opcode: op, parameters: parameters, outData: outData, isReadOnly: op == 0x1001 || op == 0x9706)
        commands.append(recipe)
        if recipe == ControlledLiveViewSession.monitorStartRecipe {
            try await Task.sleep(nanoseconds: f0Delay)
            if timeoutF0 { throw GH7CameraError.timeout }
        }
        if recipe == GH7CommandRecipes.liveView(start: false), failOrdinaryStop { throw GH7CameraError.timeout }
        let code: UInt16 = recipe == ControlledLiveViewSession.monitorStartRecipe && rejectF0 ? 0x2005 : 0x2001
        var response = Data(); PTPCodec.append(UInt32(12), to: &response); PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response); PTPCodec.append(try PTPCodec.uint32(command, at: 8), to: &response)
        return PTPTransportReply(inData: op == 0x1001 ? makeDeviceInfo() : (op == 0x9706 ? makeLiveView(image: Data()) : Data()), responseData: response)
    }
}
private struct NoImageDecoder: LiveViewImageDecoding {
    func decode(_ frame: LiveViewFrame) throws -> LiveViewDecodedImage { throw GH7CameraError.malformed("SYNTHETIC no image") }
}
final class M1MonitorPairTests: XCTestCase {
    private func execute(_ transport: MonitorFixture) async throws -> LiveViewExperimentReport {
        let backend = TransportGH7CameraService(transport: transport)
        _ = try await backend.connect(to: transport.device)
        let controller = ControlledLiveViewSession(backend: backend, decoder: NoImageDecoder())
        let permit = try LiveViewAuthorization(scope: .singleFrame, allowStopAfterUncertainStart: true,
            allowMonitorPair: true, humanAuthorizationNote: "SYNTHETIC monitor test, NOT HUMAN HARDWARE ACCEPTANCE")
        return await controller.run(authorization: permit)
    }
    func testMonitorPairRunsExactlyOnceAndUsesRemainderOf200ms() async throws {
        let transport = MonitorFixture(f0Delay: 80_000_000)
        let report = try await execute(transport)
        let commands = await transport.captured()
        XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, GH7CommandRecipes.liveView(start: true),
            ControlledLiveViewSession.monitorStartRecipe, GH7CommandRecipes.liveViewFrame,
            GH7CommandRecipes.liveView(start: false), ControlledLiveViewSession.monitorStopRecipe])
        XCTAssertEqual(report.failureLayer, .noImagePayload)
        XCTAssertEqual(report.metrics.requestedFrames, 1)
        XCTAssertEqual(report.stages.last?.stage, .monitorStop)
        XCTAssertEqual(report.stages.last?.outcome, .completed)
        XCTAssertLessThan(report.timing?.remainingWaitMilliseconds ?? 200, 140)
        XCTAssertLessThan(report.timing?.startAckToFrameRequestMilliseconds ?? 999, 260)
    }
    func testF0RejectedSkipsFrameAndF1ButStopsOrdinaryOnce() async throws {
        let transport = MonitorFixture(rejectF0: true)
        let report = try await execute(transport)
        let commands = await transport.captured()
        XCTAssertEqual(report.failureLayer, .monitorStartCommand)
        XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, GH7CommandRecipes.liveView(start: true),
            ControlledLiveViewSession.monitorStartRecipe, GH7CommandRecipes.liveView(start: false)])
        XCTAssertEqual(report.metrics.requestedFrames, 0)
        XCTAssertEqual(report.stages.last?.outcome, .skipped)
    }
    func testF0TimeoutSkipsFrameAndPermitsIndependentF1AfterStopFailure() async throws {
        let transport = MonitorFixture(timeoutF0: true, failOrdinaryStop: true)
        let report = try await execute(transport)
        let commands = await transport.captured()
        XCTAssertEqual(report.failureLayer, .monitorStartCommand)
        XCTAssertEqual(report.metrics.requestedFrames, 0)
        XCTAssertNotNil(report.stopFailureMessage)
        XCTAssertNil(report.monitorStopFailureMessage)
        XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, GH7CommandRecipes.liveView(start: true),
            ControlledLiveViewSession.monitorStartRecipe, GH7CommandRecipes.liveView(start: false), ControlledLiveViewSession.monitorStopRecipe])
        XCTAssertEqual(report.stages.last?.outcome, .completed)
    }
    func testDefaultAuthorizationRejectsMonitorAndMixedExperiments() throws {
        let identity = try CameraDeviceInfo.parse(makeDeviceInfo())
        let normal = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC")
        XCTAssertThrowsError(try normal.validate(recipe: ControlledLiveViewSession.monitorStartRecipe, info: identity))
        XCTAssertThrowsError(try LiveViewAuthorization(scope: .continuous60, allowMonitorPair: true, humanAuthorizationNote: "SYNTHETIC"))
        XCTAssertThrowsError(try LiveViewAuthorization(scope: .singleFrame, allowVendorSession: true, allowMonitorPair: true, humanAuthorizationNote: "SYNTHETIC"))
    }
}
