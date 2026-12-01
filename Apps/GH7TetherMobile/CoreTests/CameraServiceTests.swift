import Foundation
import XCTest
@testable import GH7TetherCore

actor FixtureTransport: PTPTransport {
    nonisolated let kind = CameraTransportKind.usb
    let device = CameraDeviceDescriptor(id: "fixture", name: "Test Fixture", transport: .usb, canAcceptPTPCommands: true)
    private(set) var commands: [Data] = []
    private(set) var opens = 0
    var wrongTransaction = false
    var delayNanoseconds: UInt64 = 0
    var responseCode: UInt16 = 0x2001
    var advertisesRecording = false
    var frameworkCorrelationEnabled = false
    var frameworkRequestIDOverride: UInt32?
    func discover() -> [CameraDeviceDescriptor] { [device] }
    func openSession(device: CameraDeviceDescriptor) { opens += 1 }
    func closeSession() {}
    func setWrongTransaction() { wrongTransaction = true }
    func setDelay(_ delay: UInt64) { delayNanoseconds = delay }
    func setResponseCode(_ code: UInt16) { responseCode = code }
    func enableRecordingOperation() { advertisesRecording = true }
    func enableFrameworkCorrelation(requestIDOverride: UInt32? = nil) {
        frameworkCorrelationEnabled = true; frameworkRequestIDOverride = requestIDOverride
    }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        commands.append(command)
        if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds) }
        let localRequestID = try PTPCodec.uint32(command, at: 8)
        let tid = localRequestID + (wrongTransaction ? 1 : 0)
        var response = Data([12,0,0,0, 3,0]); PTPCodec.append(responseCode, to: &response); PTPCodec.append(tid, to: &response)
        let correlation: PTPReplyCorrelation = frameworkCorrelationEnabled
            ? .frameworkCallback(requestTransactionID: frameworkRequestIDOverride ?? localRequestID) : .wireTransaction
        return PTPTransportReply(inData: makeDeviceInfo(includeRecording: advertisesRecording),
                                 responseData: response, correlation: correlation)
    }
}

final class CameraServiceTests: XCTestCase {
    func testConnectionOpensFrameworkSessionAndDoesNotSendPTP() async throws {
        let transport = FixtureTransport(); let service = TransportGH7CameraService(transport: transport)
        let devices = try await service.discover(); let snapshot = try await service.connect(to: devices[0])
        XCTAssertTrue(snapshot.connection.isRealConnection); XCTAssertNil(snapshot.deviceInfo)
        XCTAssertTrue(snapshot.parameters.isEmpty); XCTAssertNil(snapshot.observedAt)
        let commands = await transport.commands; XCTAssertTrue(commands.isEmpty)
        let identity = try await service.readDeviceInfo(); XCTAssertEqual(identity.model, "DC-GH7")
        let after = await service.snapshot(); XCTAssertTrue(after.parameters.isEmpty)
        let readCommands = await transport.commands; XCTAssertEqual(readCommands.count, 1)
        XCTAssertEqual(try PTPCodec.uint16(readCommands[0], at: 6), 0x1001)
    }
    func testUnverifiedVendorOperationIsNeverDispatched() async throws {
        let transport = FixtureTransport(); let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        do { _ = try await service.perform(.startRecording); XCTFail("Should gate unverified vendor command") }
        catch { guard case .unverified = error as? GH7CameraError else { return XCTFail("Unexpected \(error)") } }
        do { _ = try await service.refreshSnapshot(); XCTFail("Should gate unverified read") } catch {}
        let commands = await transport.commands; XCTAssertEqual(commands.count, 1)
    }
    func testRealResponseTransactionMustMatch() async throws {
        let transport = FixtureTransport(); await transport.setWrongTransaction()
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device)
        do { _ = try await service.readDeviceInfo(); XCTFail("Expected transaction mismatch") }
        catch { XCTAssertEqual(error as? GH7CameraError, .transactionMismatch(expected: 1, received: 2)) }
        let snapshot = await service.snapshot(); XCTAssertNil(snapshot.deviceInfo)
    }
    func testFrameworkCallbackAllowsRawResponseIDDifferenceWithoutClaimingWireMapping() async throws {
        let transport = FixtureTransport(); await transport.setWrongTransaction()
        await transport.enableFrameworkCorrelation()
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device)
        let info = try await service.readDeviceInfo(); XCTAssertEqual(info.model, "DC-GH7")
        let snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.lastPTPExchange?.requestTransactionID, 1)
        XCTAssertEqual(snapshot.lastPTPExchange?.rawResponseTransactionID, 2)
        XCTAssertEqual(snapshot.lastPTPExchange?.correlation, .frameworkCallback(requestTransactionID: 1))
    }
    func testFrameworkCallbackStillRejectsIncorrectLocalRequestIdentity() async throws {
        let transport = FixtureTransport(); await transport.setWrongTransaction()
        await transport.enableFrameworkCorrelation(requestIDOverride: 99)
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device)
        do { _ = try await service.readDeviceInfo(); XCTFail("Wrong local callback must not be accepted") }
        catch { XCTAssertEqual(error as? GH7CameraError, .transactionMismatch(expected: 1, received: 99)) }
        let snapshot = await service.snapshot()
        XCTAssertNil(snapshot.deviceInfo); XCTAssertNil(snapshot.lastPTPExchange)
    }
    func testCommandIsNotReplayedAndConcurrentIntentIsRejected() async throws {
        let transport = FixtureTransport(); await transport.setDelay(100_000_000)
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device)
        let pending = Task { try await service.readDeviceInfo() }
        for _ in 0..<100 {
            if await transport.commands.count > 0 { break }; await Task.yield()
        }
        do { _ = try await service.readDeviceInfo(); XCTFail("Second command should be busy") }
        catch { XCTAssertEqual(error as? GH7CameraError, .busy) }
        _ = try await pending.value
        let commands = await transport.commands; XCTAssertEqual(commands.count, 1)
    }
    func testDisconnectDiscardsInFlightResultAndAllObservedValues() async throws {
        let transport = FixtureTransport(); await transport.setDelay(50_000_000)
        let service = TransportGH7CameraService(transport: transport)
        _ = try await service.connect(to: transport.device)
        let pending = Task { try await service.readDeviceInfo() }
        for _ in 0..<100 {
            if await transport.commands.count > 0 { break }; await Task.yield()
        }
        await service.disconnect()
        do { _ = try await pending.value; XCTFail("Old result should be dropped") }
        catch { XCTAssertEqual(error as? GH7CameraError, .cancelled) }
        let snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.connection, .disconnected); XCTAssertNil(snapshot.deviceInfo)
        XCTAssertTrue(snapshot.parameters.isEmpty)
    }
    func testDemoIsDistinctAndOnlyClaimsSaveAfterSuccessfulUIWrite() async throws {
        let demo = DemoGH7CameraService(now: { Date(timeIntervalSince1970: 0) })
        let snapshot = try await demo.connect(to: DemoGH7CameraService.device)
        XCTAssertEqual(snapshot.connection, .demo); XCTAssertFalse(snapshot.connection.isRealConnection)
        XCTAssertTrue(snapshot.parameters.values.allSatisfy { $0.isSimulated })
        XCTAssertTrue(snapshot.features.allSatisfy { $0.implementation == .demo })
        let recording = try await demo.perform(.startRecording); XCTAssertEqual(recording.recording, .recording)
        _ = try await demo.perform(.capturePhoto)
        let photos = await demo.photoAssets(); XCTAssertEqual(photos.count, 1)
        XCTAssertTrue(photos[0].isSimulated); XCTAssertFalse(photos[0].isSavedLocally)
        try await demo.markDemoAssetSaved(id: photos[0].id)
        let saved = await demo.photoAssets(); XCTAssertTrue(saved[0].isSavedLocally)
        await demo.disconnect(); let disconnected = await demo.snapshot()
        XCTAssertTrue(disconnected.parameters.isEmpty); XCTAssertEqual(disconnected.recording, .unknown)
    }
    func testLANRemainsExplicitCandidateWithoutNetworkBehavior() async {
        let service = TransportGH7CameraService(transport: LANPTPCandidateTransport())
        do { _ = try await service.discover(); XCTFail("LAN is not implemented") } catch {}
        let snapshot = await service.snapshot()
        if case .unsupported = snapshot.connection {} else { XCTFail("Expected unsupported state") }
        XCTAssertTrue(snapshot.parameters.isEmpty)
    }
    func testValidatedFeatureStillRequiresReportedOrExplicitlyAcceptedOperation() async throws {
        let transport = FixtureTransport()
        // Test-fixture policy is injected in tests only, not shipped as GH7 acceptance evidence.
        let policy = GH7ValidatedPolicy(model: "DC-GH7", firmware: "1.0", features: [.recording])
        let service = TransportGH7CameraService(transport: transport, policy: policy)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        // Neither reported operations nor a recorded vendor acceptance include 0x940c.
        do { _ = try await service.perform(.startRecording); XCTFail("Should require advertised operation") }
        catch { guard case .unverified = error as? GH7CameraError else { return XCTFail("Unexpected \(error)") } }
        let commands = await transport.commands; XCTAssertEqual(commands.count, 1)
        let snapshot = await service.snapshot(); XCTAssertEqual(snapshot.recording, .unknown)
    }
    func testVendorWriteFailureDoesNotReplayOrSynthesizeRecordingState() async throws {
        let transport = FixtureTransport(); await transport.enableRecordingOperation()
        let policy = GH7ValidatedPolicy(model: "DC-GH7", firmware: "1.0", features: [.recording])
        let service = TransportGH7CameraService(transport: transport, policy: policy)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        await transport.setResponseCode(0x2019)
        do { _ = try await service.perform(.startRecording); XCTFail("Expected busy response") }
        catch { XCTAssertEqual(error as? GH7CameraError, .responseCode(0x2019)) }
        let commands = await transport.commands; XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(try PTPCodec.uint16(commands[1], at: 6), 0x940c)
        let snapshot = await service.snapshot(); XCTAssertEqual(snapshot.recording, .unknown)
    }
    func testSuccessfulVendorWriteStillNeedsPhysicalStatusObservation() async throws {
        let transport = FixtureTransport(); await transport.enableRecordingOperation()
        let policy = GH7ValidatedPolicy(model: "DC-GH7", firmware: "1.0", features: [.recording])
        let service = TransportGH7CameraService(transport: transport, policy: policy)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        let snapshot = try await service.perform(.startRecording)
        XCTAssertEqual(snapshot.recording, .unknown)
        do { _ = try await service.perform(.stopRecording); XCTFail("Selector was not validated") }
        catch { guard case .unverified = error as? GH7CameraError else { return XCTFail("Unexpected \(error)") } }
        let commands = await transport.commands; XCTAssertEqual(commands.count, 2)
    }
    func testExplicitVendorAcceptanceCanSupplementIncompleteDeviceInfoOperations() async throws {
        let transport = FixtureTransport()
        let policy = GH7ValidatedPolicy(model: "DC-GH7", firmware: "1.0", features: [.recording],
                                        acceptedVendorOpcodes: [0x940c])
        let service = TransportGH7CameraService(transport: transport, policy: policy)
        _ = try await service.connect(to: transport.device); let info = try await service.readDeviceInfo()
        XCTAssertFalse(info.operationsSupported.contains(0x940c))
        let snapshot = try await service.perform(.startRecording)
        XCTAssertEqual(snapshot.recording, .unknown)
        let commands = await transport.commands; XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(try PTPCodec.uint16(commands[1], at: 6), 0x940c)
    }
    func testVendorAcceptanceForDifferentFirmwareCannotEnableCommand() async throws {
        let transport = FixtureTransport()
        let policy = GH7ValidatedPolicy(model: "DC-GH7", firmware: "different", features: [.recording],
                                        acceptedVendorOpcodes: [0x940c])
        let service = TransportGH7CameraService(transport: transport, policy: policy)
        _ = try await service.connect(to: transport.device); _ = try await service.readDeviceInfo()
        do { _ = try await service.perform(.startRecording); XCTFail("Acceptance does not match this firmware") }
        catch { guard case .unverified = error as? GH7CameraError else { return XCTFail("Unexpected \(error)") } }
        let commands = await transport.commands; XCTAssertEqual(commands.count, 1)
    }
}
