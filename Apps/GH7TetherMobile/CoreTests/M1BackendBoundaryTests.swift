import Foundation
import XCTest
@testable import GH7TetherCore

/// Synthetic, manually released callbacks model SDK re-entry. No camera is used.
private actor M1LaneFixtureTransport: PTPTransport {
    nonisolated let kind = CameraTransportKind.usb
    let device = CameraDeviceDescriptor(id: "SYNTHETIC_M1_LANE", name: "Synthetic Fixture", transport: .usb, canAcceptPTPCommands: true)
    var commands: [Data] = []
    var blockNext = false
    var failStop = false
    var pending: CheckedContinuation<Void, Never>?
    func discover() -> [CameraDeviceDescriptor] { [device] }
    func openSession(device: CameraDeviceDescriptor) {}
    func closeSession() {}
    func blockNextReply() { blockNext = true }
    func failStopReply() { failStop = true }
    func waitForPending() async {
        while pending == nil { await Task.yield() }
    }
    func releasePending() { pending?.resume(); pending = nil }
    func opcodeCount(_ opcode: UInt16) -> Int { commands.filter { (try? PTPCodec.uint16($0, at: 6)) == opcode }.count }
    func totalCommands() -> Int { commands.count }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        commands.append(command)
        if blockNext {
            blockNext = false
            await withCheckedContinuation { pending = $0 }
        }
        let opcode = try PTPCodec.uint16(command, at: 6)
        let transaction = try PTPCodec.uint32(command, at: 8)
        if failStop, opcode == 0x9412, try PTPCodec.uint32(command, at: 12) == 0x0d000011 { throw GH7CameraError.timeout }
        var response = Data([12, 0, 0, 0, 3, 0, 1, 0x20]); PTPCodec.append(transaction, to: &response)
        let payload = opcode == 0x1001 ? makeDeviceInfo() : (opcode == 0x9706 ? makeLiveView(image: Data()) : Data())
        return PTPTransportReply(inData: payload, responseData: response)
    }
}

final class M1BackendBoundaryTests: XCTestCase {
    func testOptionalVendorSessionOnlyOnceAndOnlyBeforeStart() async throws {
        let transport = M1LaneFixtureTransport()
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        let permit = try LiveViewAuthorization(scope: .singleFrame, allowVendorSession: true, humanAuthorizationNote: "SYNTHETIC TEST")
        _ = try await service.submitLiveView(ControlledLiveViewSession.vendorSessionRecipe, authorization: permit)
        do { _ = try await service.submitLiveView(ControlledLiveViewSession.vendorSessionRecipe, authorization: permit); XCTFail("Repeated vendor session") } catch {}
        _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: permit)
        do { _ = try await service.submitLiveView(ControlledLiveViewSession.vendorSessionRecipe, authorization: permit); XCTFail("Vendor session after Start") } catch {}
        let vendorCount = await transport.opcodeCount(0x9102); XCTAssertEqual(vendorCount, 1)
        _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: false), authorization: permit)
        let commands = await transport.totalCommands(); XCTAssertEqual(commands, 4)
    }

    func testBusyStopDoesNotConsumeCleanupOrFrameBudget() async throws {
        let transport = M1LaneFixtureTransport()
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        let permit = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC TEST")
        _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: permit)
        await transport.blockNextReply()
        let frame = Task { try await service.submitLiveView(GH7CommandRecipes.liveViewFrame, authorization: permit) }
        await transport.waitForPending()
        do { _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: false), authorization: permit); XCTFail("Stop must not re-enter") }
        catch { XCTAssertEqual(error as? GH7CameraError, .busy) }
        do { _ = try await service.submitLiveView(GH7CommandRecipes.liveViewFrame, authorization: permit); XCTFail("Frame must not re-enter") }
        catch { XCTAssertEqual(error as? GH7CameraError, .busy) }
        await transport.releasePending(); _ = try await frame.value
        _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: false), authorization: permit)
        let commands = await transport.totalCommands(); XCTAssertEqual(commands, 4)
        let state = await service.snapshot(); XCTAssertEqual(state.liveView, .stopped)
        do { _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: permit); XCTFail("Consumed intent reused") } catch {}
        let after = await transport.totalCommands(); XCTAssertEqual(after, commands)
    }

    func testStopTimeoutConsumesAttemptAndWhitelistRejectsConfigWrites() async throws {
        let transport = M1LaneFixtureTransport()
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        let permit = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC TEST")
        let unsafe = GH7CommandRecipe(opcode: 0x9415, parameters: [0x0d800011], outData: Data([0]), isReadOnly: false)
        do { _ = try await service.submitLiveView(unsafe, authorization: permit); XCTFail("Configuration write leaked") } catch {}
        _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: permit)
        await transport.failStopReply()
        do { _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: false), authorization: permit); XCTFail("Expected timeout") }
        catch { guard case .timeout = error as? LiveViewExperimentError else { return XCTFail("Unexpected \(error)") } }
        do { _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: false), authorization: permit); XCTFail("Stop replay leaked") } catch {}
        let commands = await transport.totalCommands(); XCTAssertEqual(commands, 3)
        let state = await service.snapshot(); XCTAssertEqual(state.liveView, .failed)
    }

    func testDisconnectConsumesOldIntentAndLateCallbackCannotChangeNewState() async throws {
        let transport = M1LaneFixtureTransport()
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        let oldBinding = await service.liveViewSessionBinding()
        let secondTransport = M1LaneFixtureTransport()
        let secondService = TransportGH7CameraService(transport: secondTransport)
        _ = try await secondService.connect(to: secondTransport.device)
        let secondInstanceBinding = await secondService.liveViewSessionBinding()
        XCTAssertNotEqual(oldBinding, secondInstanceBinding)
        let permit = try LiveViewAuthorization(scope: .singleFrame, humanAuthorizationNote: "SYNTHETIC TEST")
        await transport.blockNextReply()
        let start = Task { try await service.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: permit) }
        await transport.waitForPending(); await service.disconnect(); await transport.releasePending()
        do { _ = try await start.value; XCTFail("Old Start result survived disconnect") }
        catch { XCTAssertEqual(error as? GH7CameraError, .cancelled) }
        let disconnected = await service.snapshot(); XCTAssertEqual(disconnected.connection, .disconnected)
        XCTAssertEqual(disconnected.liveView, .unavailable)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        let newBinding = await service.liveViewSessionBinding(); XCTAssertNotEqual(oldBinding, newBinding)
        do { _ = try await service.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: permit); XCTFail("Old intent survived reconnect") } catch {}
        let commands = await transport.totalCommands(); XCTAssertEqual(commands, 3)
    }
}
