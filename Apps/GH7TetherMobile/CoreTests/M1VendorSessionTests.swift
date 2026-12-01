import Foundation
import XCTest
@testable import GH7TetherCore

/// SYNTHETIC only. Varying raw response TID deliberately models ICC callback
/// ownership without asserting a fixed wire offset. No camera or SDK is invoked.
private actor VendorFixture: PTPTransport {
    nonisolated let kind = CameraTransportKind.usb
    let device = CameraDeviceDescriptor(id: "SYNTHETIC_VENDOR", name: "Synthetic", transport: .usb, canAcceptPTPCommands: true)
    let openCode: UInt16
    let openTimeout: Bool
    let stopTimeout: Bool
    let rejectStart: Bool
    var sent: [GH7CommandRecipe] = []
    init(openCode: UInt16 = 0x2001, openTimeout: Bool = false, stopTimeout: Bool = false, rejectStart: Bool = false) {
        self.openCode = openCode; self.openTimeout = openTimeout; self.stopTimeout = stopTimeout; self.rejectStart = rejectStart
    }
    func discover() -> [CameraDeviceDescriptor] { [device] }
    func openSession(device: CameraDeviceDescriptor) {}
    func closeSession() {}
    func commands() -> [GH7CommandRecipe] { sent }
    func send(command: Data, outData: Data?, timeout: TimeInterval) throws -> PTPTransportReply {
        let opcode = try PTPCodec.uint16(command, at: 6); let tid = try PTPCodec.uint32(command, at: 8)
        let params = try stride(from: 12, to: command.count, by: 4).map { try PTPCodec.uint32(command, at: $0) }
        let recipe = GH7CommandRecipe(opcode: opcode, parameters: params, outData: outData, isReadOnly: opcode == 0x1001 || opcode == 0x9706)
        sent.append(recipe)
        if opcode == 0x9102 && openTimeout { throw GH7CameraError.timeout }
        if recipe == GH7CommandRecipes.liveView(start: false) && stopTimeout { throw GH7CameraError.timeout }
        let code: UInt16 = opcode == 0x9102 ? openCode : (recipe == GH7CommandRecipes.liveView(start: true) && rejectStart ? 0x2005 : 0x2001)
        let replyParams: [UInt32] = opcode == 0x9102 ? [0x12345678, 1] : []
        var response = Data(); PTPCodec.append(UInt32(12 + replyParams.count * 4), to: &response)
        PTPCodec.append(UInt16(3), to: &response); PTPCodec.append(code, to: &response)
        PTPCodec.append(tid + UInt32(sent.count % 3 + 1), to: &response)
        for p in replyParams { PTPCodec.append(p, to: &response) }
        return PTPTransportReply(inData: opcode == 0x1001 ? makeDeviceInfo() : (opcode == 0x9706 ? makeLiveView(image: Data()) : Data()),
            responseData: response, correlation: .frameworkCallback(requestTransactionID: tid))
    }
}
private struct VendorNoDecoder: LiveViewImageDecoding {
    func decode(_ frame: LiveViewFrame) throws -> LiveViewDecodedImage { throw GH7CameraError.malformed("SYNTHETIC no JPEG") }
}
final class M1VendorSessionTests: XCTestCase {
    private func run(_ transport: VendorFixture) async throws -> LiveViewExperimentReport {
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device)
        let controller = ControlledLiveViewSession(backend: service, decoder: VendorNoDecoder())
        let permit = try LiveViewAuthorization(scope: .singleFrame, allowVendorSession: true,
            allowStopAfterUncertainStart: true, allowVendorCleanup: true, humanAuthorizationNote: "SYNTHETIC VENDOR FIXTURE")
        return await controller.run(authorization: permit)
    }
    func testVendorAckParamsPreservedAndCloseRunsAfterStopFailure() async throws {
        let t = VendorFixture(stopTimeout: true); let report = try await run(t); let commands = await t.commands()
        XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, ControlledLiveViewSession.vendorSessionRecipe,
            GH7CommandRecipes.liveView(start: true), GH7CommandRecipes.liveViewFrame,
            GH7CommandRecipes.liveView(start: false), ControlledLiveViewSession.vendorCloseRecipe])
        XCTAssertEqual(report.vendorOpenResponseParameters, [0x12345678, 1])
        XCTAssertEqual(report.failureLayer, .noImagePayload)
        XCTAssertNotNil(report.stopFailureMessage); XCTAssertNil(report.vendorCloseFailureMessage)
        XCTAssertEqual(report.stages.last?.stage, .vendorClose); XCTAssertEqual(report.stages.last?.outcome, .completed)
        XCTAssertEqual(report.metrics.requestedFrames, 1)
    }
    func testVendorExplicitRejectionNeverStartsOrFetches() async throws {
        let t = VendorFixture(openCode: 0x2005); let report = try await run(t); let commands = await t.commands()
        XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, ControlledLiveViewSession.vendorSessionRecipe])
        XCTAssertEqual(report.failureLayer, .vendorInitialization); XCTAssertEqual(report.metrics.requestedFrames, 0)
        XCTAssertEqual(report.stages.last?.outcome, .skipped)
    }
    func testVendorTimeoutOrAlreadyOpenRemainsUncertainAndOnlyCloses() async throws {
        for t in [VendorFixture(openTimeout: true), VendorFixture(openCode: 0x201e)] {
            let report = try await run(t); let commands = await t.commands()
            XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, ControlledLiveViewSession.vendorSessionRecipe, ControlledLiveViewSession.vendorCloseRecipe])
            XCTAssertEqual(report.failureLayer, .vendorInitialization); XCTAssertEqual(report.metrics.requestedFrames, 0)
            XCTAssertEqual(report.stages.last?.outcome, .completed)
        }
    }
    func testStartRejectionStillAllowsVendorCloseWithoutGuessedOrdinaryStop() async throws {
        let t = VendorFixture(rejectStart: true); let report = try await run(t); let commands = await t.commands()
        XCTAssertEqual(commands, [GH7CommandRecipes.deviceInfo, ControlledLiveViewSession.vendorSessionRecipe,
            GH7CommandRecipes.liveView(start: true), ControlledLiveViewSession.vendorCloseRecipe])
        XCTAssertEqual(report.failureLayer, .startCommand); XCTAssertEqual(report.metrics.requestedFrames, 0)
        XCTAssertNil(report.vendorCloseFailureMessage)
    }
    func testVendorCleanupRequiresExplicitSingleVariableAuthorization() throws {
        let info = try CameraDeviceInfo.parse(makeDeviceInfo())
        let defaultPermit = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC")
        XCTAssertThrowsError(try defaultPermit.validate(recipe: ControlledLiveViewSession.vendorCloseRecipe, info: info))
        XCTAssertThrowsError(try LiveViewAuthorization(scope: .singleFrame, allowVendorCleanup: true, humanAuthorizationNote: "SYNTHETIC"))
        XCTAssertThrowsError(try LiveViewAuthorization(scope: .continuous60, allowVendorSession: true, allowVendorCleanup: true, humanAuthorizationNote: "SYNTHETIC"))
    }
}
