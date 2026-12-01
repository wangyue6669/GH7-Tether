import CoreGraphics
import CryptoKit
import Foundation
import GH7TetherCore
import ImageIO
import XCTest
@testable import FlowProbeKit

final class FlowProbeKitTests: XCTestCase {
    func testStrictReadOnlyGateRejectsEveryForbiddenOpcodeDataPhaseAndUnexpectedParameter() throws {
        let forbidden: [UInt16] = [
            0x100b, 0x100c, 0x100d, 0x100e, 0x100f, 0x1010, 0x1012, 0x1013, 0x1016, 0x1017,
            0x1019, 0x101a, 0x101c, 0x9403, 0x9404, 0x9405, 0x9406, 0x9409, 0x940b, 0x940c,
            0x940d, 0x940e, 0x940f, 0x9410, 0x9411, 0x9415, 0x9416, 0x9418, 0x9419, 0x9422, 0x9423,
            0x9605, 0x9606, 0x9607, 0x9708, 0x9801, 0x9802, 0x9902, 0x9903, 0x9904, 0x9905,
            0x9911, 0x9916, 0x9918, 0x9922, 0x9923, 0x9924, 0x1009, 0x100a
        ]
        for opcode in forbidden {
            XCTAssertThrowsError(try FlowCommand(opcode).validate(outData: nil), hex(opcode))
            XCTAssertThrowsError(try FlowCommand(opcode, [0]).packet(transactionID: 1), hex(opcode))
        }
        let bare = (UInt16.min...UInt16.max).filter { (try? FlowCommand($0).validate(outData: nil)) != nil }
        XCTAssertEqual(bare, [0x1001, 0x1003, 0x1004, 0x1020, 0x1021, 0x1023, 0x1024, 0x1025,
                              0x9103, 0x9104, 0x9105, 0x9106, 0x9109, 0x910a, 0x9114, 0x9417, 0x9421,
                              0x9706, 0x9707, 0x9709, 0x9901, 0x9906, 0x9907, 0x9912, 0x9913, 0x9914,
                              0x9915, 0x9917, 0x9921, 0x9931])
        for command in [FlowCommand.identity, .vendorOpen, .vendorClose, .start, .stop, .monitorOn, .monitorOff, .frame, .flowInfo,
                        FlowCommand(0x1002, [1]), FlowCommand(0x1007, [0x10001, 0, 0])] + FlowCommand.compatibility
                        + ExtendedBatch.allCases.flatMap(\.queries) + ExtendedBatch.objectQueries(for: [1, 2, 3]) {
            XCTAssertNoThrow(try command.validate(outData: nil))
            XCTAssertThrowsError(try command.validate(outData: Data()))
            XCTAssertThrowsError(try command.validate(outData: Data([1])))
        }
        for bad in [FlowCommand(0x9412, [0x0d000012]), FlowCommand(0x9705, [0x800500f2]),
                    FlowCommand(0x9102, [0x00010002]), FlowCommand(0x9901, [2]), FlowCommand(0x9707, [1]), FlowCommand(0x9917, [1]),
                    FlowCommand(0x1008, [0x07000021]), FlowCommand(0x9110, [0x07000022]),
                    FlowCommand(0x9108, [0x02000050, 1, 0]), FlowCommand(0x9402, [0x07000022]),
                    FlowCommand(0x1007, [0x10001, 0x300d, 0]), FlowCommand(0x1007, [0x10001, 0])] {
            XCTAssertThrowsError(try bad.validate(outData: nil), bad.display)
        }
    }

    func testDeviceInfoDecodesFlowBackupTetherAndEveryAdditionalVendorOpcode() throws {
        let info = try DeviceInfo.parse(Fixtures.identity())
        XCTAssertTrue(info.isGH7)
        XCTAssertEqual(info.firmware, "1.8")
        XCTAssertEqual(info.eventsSupported, ["0x4002", "0xC102"])
        XCTAssertEqual(info.devicePropertiesSupported, ["0x5001", "0xD000"])
        XCTAssertEqual(info.flow.count, 7)
        XCTAssertEqual(info.flow.filter(\.advertised).map(\.opcode), ["0x9901", "0x9904", "0x9907"])
        XCTAssertEqual(info.configurationBackup.filter(\.advertised).map(\.opcode), ["0x9421", "0x9423"])
        XCTAssertEqual(info.tether.filter(\.advertised).map(\.opcode), ["0x9402", "0x9706"])
        XCTAssertEqual(info.otherVendorOpcodes, ["0x9130", "0x99FF"])
        XCTAssertThrowsError(try DeviceInfo.parse(Data(Fixtures.identity().dropLast())))
    }

    func testFlowAndTetherHeadersBoundTheScanBeforeJPEGPixels() throws {
        let flow = try LiveInspection.scan(Fixtures.live(flow: true))
        XCTAssertEqual(flow.entries.map(\.tag), (0...8).map { hex(UInt32(0x17000000 + $0)) })
        XCTAssertNil(flow.headerIssue)
        XCTAssertEqual(flow.jpegWidth, 32)
        XCTAssertEqual(flow.jpegHeight, 18)
        XCTAssertEqual(flow.audio?.left, -11)
        XCTAssertEqual(flow.audio?.right, 19)
        XCTAssertEqual(flow.audio?.leftPeak, -2)
        XCTAssertEqual(flow.audio?.rightPeak, 26)
        XCTAssertEqual(flow.pts.first?.rawHex, "78 56 34 12")
        XCTAssertEqual(flow.recordState.first?.rawHex, "02 00 00 00")
        XCTAssertTrue(flow.entries.first { $0.tag == "0x17000003" }?.sampleTruncated == true)
        XCTAssertEqual(flow.entries.first { $0.tag == "0x17000003" }?.sampleHex.split(separator: " ").count, 32)
        let tether = try LiveInspection.scan(Fixtures.live(flow: false))
        XCTAssertEqual(tether.entries.map(\.tag), (0...5).map { hex(UInt32(0x17000000 + $0)) })
        XCTAssertNil(tether.audio)
        XCTAssertTrue(tether.pts.isEmpty)
        XCTAssertTrue(tether.recordState.isEmpty)
        XCTAssertEqual(tether.jpegWidth, 32)
        let invalid = Data([0x05, 0, 0, 0x17, 0xff, 0xff, 0xff, 0xff])
        XCTAssertNotNil(LiveInspection.scan(invalid).headerIssue)
    }

    func testBoundedHandlesOnlyDecodeFiveAndCapabilitySubRecordsUseTheirBlockLengths() throws {
        let all = Array(UInt32(1)...35)
        let bytes = Fixtures.counted(all)
        XCTAssertEqual(CountedPTPList.inspect(bytes, limit: 5)?.count, 35)
        XCTAssertEqual(CountedPTPList.inspect(bytes, limit: 5)?.prefix, [1, 2, 3, 4, 5])
        XCTAssertNil(CountedPTPList.inspect(Data(bytes.dropLast()), limit: 5))
        let leaf = Fixtures.dwords([0x02000053, 20, 20, 0, 0, 0, 0])
        let root = Fixtures.dwords([0x02000050, 20, 20, 0, 0, 1, UInt32(leaf.count)]) + leaf
        XCTAssertEqual(SubRecords.inspect(root, command: FlowCommand(0x9108, [0x02000050, 0, 0])), ["0x02000053"])
        XCTAssertEqual(SubRecords.inspect(Data(root.dropLast()), command: FlowCommand(0x9108, [0x02000050, 0, 0])), [])
    }

    @MainActor func testDryRunExportsBothReportsWithZeroActivityAndNoSimulatedCameraFacts() throws {
        let report = try FlowProbe.dryRun()
        let output = try FlowReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        try report.write(to: output)
        let json = try Data(contentsOf: output.appendingPathComponent("flow-probe.json"))
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(data["status"] as? String, "dry_run")
        XCTAssertEqual(data["profile"] as? String, "extended")
        XCTAssertTrue(report.allowedPlan.contains("0x9913[0x00000001, 0x00000000, 0x00000000, 0x00000000, 0x0000000A]"))
        XCTAssertTrue(report.allowedPlan.contains("0x9110[0x00000003]"))
        let baseline = try FlowProbe.dryRun(profile: .baseline)
        XCTAssertEqual(baseline.profile, .baseline)
        XCTAssertFalse(baseline.allowedPlan.contains("0x9421"))
        XCTAssertNil(data["identity"])
        XCTAssertNil(data["liveView"])
        XCTAssertEqual(data["counters"] as? [String: Int],
                       ["usbEnumerations": 0, "hardwareRequests": 0, "deviceBrowsers": 0, "transportInstances": 0])
        let markdown = try String(contentsOf: output.appendingPathComponent("flow-probe-report.md"))
        XCTAssertTrue(markdown.contains("Flow vs Tether 兼容性结论"))
        XCTAssertTrue(markdown.contains("实机兼容性尚未测量"))
        XCTAssertThrowsError(try report.write(to: output))
        XCTAssertThrowsError(try FlowReport.outputDirectory(path: "/private/tmp/outside-flow"))
        XCTAssertNoThrow(try FlowReport.outputDirectory(path: "/tmp/GH7TetherMacControl/flow-probe/alias"))
        let link = output.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        XCTAssertThrowsError(try FlowReport.outputDirectory(path: link.appendingPathComponent("child").path))
    }

    @MainActor func testSequentialProbeContinuesAfterRefusalAndTimeoutAndClosesInOrder() async throws {
        let transport = try FixtureTransport()
        let report = await FlowProbe(transport: transport, profile: .baseline).run(usb: USBInventory(devices: [], error: nil))
        XCTAssertEqual(report.status, "complete")
        XCTAssertEqual(transport.sent.filter { $0 == .frame }.count, 12)
        XCTAssertEqual(transport.sent.filter { $0 == .flowInfo }.count, 1)
        XCTAssertEqual(report.liveView?.decodedFrameCount, 12)
        XCTAssertEqual(report.liveView?.audioRanges?.left.minimum, -11)
        XCTAssertEqual(report.liveView?.audioRanges?.left.maximum, 0)
        XCTAssertEqual(report.liveView?.averageFrameIntervalMilliseconds ?? -1, 33, accuracy: 0.001)
        XCTAssertTrue(report.steps.contains { $0.outcome == "timeout" && $0.opcode == "0x9108" })
        XCTAssertTrue(report.steps.contains { $0.responseCode == "0x2005" && $0.opcode == "0x940A" })
        let queries = report.steps.filter { $0.section == "compatibility" }
        XCTAssertEqual(queries.count, FlowCommand.compatibility.count)
        XCTAssertEqual(report.storage.first?.handleCount, 8)
        XCTAssertEqual(report.storage.first?.firstFiveHandles.count, 5)
        XCTAssertEqual(report.cleanup.liveViewStopConfirmed, true)
        XCTAssertEqual(report.cleanup.monitorOffConfirmed, true)
        XCTAssertEqual(report.cleanup.iccCloseAcknowledged, true)
        let end = try XCTUnwrap(transport.sent.firstIndex(of: .stop))
        XCTAssertEqual(Array(transport.sent.dropFirst(end).prefix(2)), [.stop, .monitorOff])
        XCTAssertEqual(transport.sent.last, .vendorClose)
        XCTAssertTrue(transport.closed)
    }

    @MainActor func testPendingPhysicalCallbackBlocksFurtherPacketsAndCannotClaimCleanClosure() async throws {
        let transport = try FixtureTransport()
        transport.stallOnStart = true
        let report = await FlowProbe(transport: transport, profile: .baseline).run(usb: USBInventory(devices: [], error: nil))
        XCTAssertEqual(report.status, "cleanup_unconfirmed")
        XCTAssertEqual(report.cleanup.callbackDrained, false)
        XCTAssertEqual(report.cleanup.sessionClosed, false)
        XCTAssertEqual(report.liveView?.submittedFrameCount, 0)
        XCTAssertEqual(transport.sent, [.identity, .vendorOpen, .start])
        XCTAssertTrue(report.steps.contains { $0.opcode == "0x9901" && $0.outcome == "not_submitted_pending_callback" })
    }

    @MainActor func testNonGH7IdentityNeverSendsVendorOrStreamingCommands() async throws {
        let transport = try FixtureTransport()
        transport.model = "DC-G9M2"
        let report = await FlowProbe(transport: transport, profile: .baseline).run(usb: USBInventory(devices: [], error: nil))
        XCTAssertEqual(report.status, "identity_unverified")
        XCTAssertEqual(transport.sent, [.identity])
        XCTAssertTrue(transport.closed)
    }

    @MainActor func testExtendedReportsVersionsContextsDigestsAndParsedPayloads() async throws {
        let transport = try FixtureTransport()
        transport.extended = true
        transport.firstStorageIsCard2 = true
        var pacingCalls = 0
        let report = await FlowProbe(transport: transport, pace: { pacingCalls += 1 })
            .run(usb: USBInventory(devices: [], error: nil))
        XCTAssertEqual(report.status, "complete")
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(report.extendedGroups.map(\.group), ["A", "A", "B", "C", "D", "E"])
        XCTAssertEqual(pacingCalls, 58)
        XCTAssertEqual(report.extendedGroups.map(\.attempted), [5, 11, 14, 8, 9, 11])
        let f1 = try XCTUnwrap(transport.sent.firstIndex(of: .monitorOff))
        let start = try XCTUnwrap(transport.sent.firstIndex(of: .frame))
        XCTAssertEqual(Array(transport.sent.dropFirst(start + 12).prefix(5)), ExtendedBatch.live.queries)
        XCTAssertEqual(transport.sent[f1 - 1], .stop)
        XCTAssertTrue(transport.sent.dropFirst(f1).contains(FlowCommand(0x9901, [1])))
        XCTAssertEqual(transport.sent.filter { $0.opcode == 0x1008 }.map(\.parameters), [[1], [2], [3]])
        XCTAssertEqual(transport.sent.filter { $0.opcode == 0x9110 }.map(\.parameters), [[1], [2], [3]])
        let summary = Dictionary(uniqueKeysWithValues: report.extendedPresence.map { ($0.opcode, $0) })
        XCTAssertEqual(summary["0x9707"]?.status, "confirmed")
        XCTAssertEqual(summary["0x9707"]?.bestReceipt?.streamInspection?.jpegWidth, 32)
        XCTAssertEqual(summary["0x9707"]?.bestReceipt?.streamInspection?.jpegHeight, 18)
        XCTAssertEqual(summary["0x9707"]?.bestReceipt?.streamInspection?.entries.count, 9)
        XCTAssertEqual(summary["0x9408"]?.status, "confirmed")
        XCTAssertEqual(summary["0x9408"]?.bestReceipt?.subRecordTags, ["0x06000013", "0x06000014"])
        XCTAssertEqual(summary["0x1008"]?.bestReceipt?.objectInfo?.filename, "P1000123.MOV")
        XCTAssertEqual(summary["0x1008"]?.bestReceipt?.objectInfo?.objectFormat, "0x300D")
        XCTAssertEqual(summary["0x1008"]?.bestReceipt?.objectInfo?.compressedSize, 1024)
        let config = try XCTUnwrap(summary["0x9421"]?.bestReceipt)
        XCTAssertEqual(config.receivedBytes, 128)
        XCTAssertEqual(config.payloadPreviewHex?.split(separator: " ").count, 64)
        XCTAssertEqual(config.payloadSHA256, SHA256.hash(data: Data(repeating: 0x5a, count: 128))
            .map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(summary["0x9913"]?.status, "implemented_needs_context")
        XCTAssertEqual(summary["0x9913"]?.responseCodes, ["0x2002", "0x2005"])
        XCTAssertEqual(summary["0x9912"]?.status, "not_supported")
        XCTAssertEqual(summary["0x9912"]?.attempts, 4)
        let markdown = report.markdown()
        XCTAssertTrue(markdown.contains("扩展只读探测存在性汇总"))
        XCTAssertTrue(markdown.contains("P1000123.MOV"))
        XCTAssertTrue(markdown.contains("JPEG 32×18"))
    }

    @MainActor func testThreeTimeoutsAbortOnlyOneGroupAndDrainBeforeContinuing() async throws {
        let transport = try FixtureTransport()
        transport.extended = true
        transport.stallGallery = true
        let report = await FlowProbe(transport: transport).run(usb: USBInventory(devices: [], error: nil))
        let gallery = try XCTUnwrap(report.extendedGroups.first { $0.group == "B" })
        XCTAssertEqual(gallery.status, "aborted_consecutive_timeouts")
        XCTAssertEqual(gallery.attempted, 3)
        XCTAssertEqual(gallery.callbackDrained, true)
        XCTAssertEqual(transport.drainCount, 1)
        XCTAssertEqual(report.steps.filter { $0.extendedGroup == "B" }.map(\.outcome),
                       ["timeout", "not_submitted_pending_callback", "not_submitted_pending_callback"])
        XCTAssertEqual(transport.sent.filter { $0.opcode == 0x9912 }.count, 1)
        XCTAssertFalse(transport.sent.contains { $0.opcode == 0x9913 })
        XCTAssertEqual(report.extendedPresence.first { $0.opcode == "0x9912" }?.status, "timeout_or_error")
        XCTAssertTrue(transport.sent.contains(FlowCommand(0x9421, [0])))
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertTrue(transport.closed)
    }


    @MainActor func testAbortedLiveBatchSkipsTheRestOfGroupAAfterStopping() async throws {
        let transport = try FixtureTransport()
        transport.extended = true
        transport.stallFlow = true
        let report = await FlowProbe(transport: transport).run(usb: USBInventory(devices: [], error: nil))

        let flow = report.extendedGroups.filter { $0.group == "A" }
        XCTAssertEqual(flow.map(\.status), ["aborted_consecutive_timeouts", "skipped_after_group_abort"])
        XCTAssertEqual(flow.map(\.attempted), [3, 0])
        XCTAssertEqual(transport.sent.filter { $0.opcode == 0x9901 }, [.flowInfo])
        XCTAssertTrue(transport.sent.contains(.stop))
        XCTAssertTrue(transport.sent.contains(FlowCommand(0x9912, [2, 0, 0])))
        XCTAssertEqual(report.cleanup.clean, true)
    }

}

@MainActor private final class FixtureTransport: FlowTransport {
    var discovered: [ICCDeviceSummary] { attemptedDevice.map { [$0] } ?? [] }
    let attemptedDevice: ICCDeviceSummary? = ICCDeviceSummary(name: "GH7 mock", vendorID: "0x04DA", productID: "0x2384",
                                                              locationID: "0x00000001", ptpCommandsAvailable: true)
    private(set) var closed = false
    private(set) var closeAcknowledged = false
    private(set) var pendingCallback = false
    private(set) var sent: [FlowCommand] = []
    var submittedPTPCommands: Int { sent.count }
    var model = "DC-GH7"
    var stallOnStart = false
    var extended = false
    var stallGallery = false
    var stallFlow = false
    var firstStorageIsCard2 = false
    private(set) var drainCount = 0
    private var frames = 0
    private let jpeg: Data

    init() throws { jpeg = try Fixtures.jpeg() }

    func open() async throws {}

    func send(_ command: FlowCommand) async throws -> FlowReply {
        try command.validate(outData: nil)
        guard !pendingCallback else { throw FlowTransportError.awaitingCallback }
        sent.append(command)
        if stallOnStart, command == .start {
            pendingCallback = true
            throw GH7CameraError.timeout
        }
        if (stallGallery && command == FlowCommand(0x9912)) || (stallFlow && command == .flowInfo) {
            pendingCallback = true
            throw GH7CameraError.timeout
        }
        if command == FlowCommand(0x9108, [0x02000010, 0, 0]) { throw GH7CameraError.timeout }
        var code: UInt16 = 0x2001
        let payload: Data
        if command == .identity { payload = Fixtures.identity(model: model) }
        else if command == .frame {
            payload = try Fixtures.live(flow: true, left: Int16(-11 + frames), jpeg: jpeg)
            frames += 1
        } else if extended, command.opcode == 0x9707 {
            payload = try Fixtures.live(flow: true, jpeg: jpeg)
        } else if extended, command == FlowCommand(0x9421, [0]) {
            payload = Data(repeating: 0x5a, count: 128)
        } else if extended, command == FlowCommand(0x9421) {
            code = 0x2005
            payload = Data()
        } else if extended, command.opcode == 0x9408 {
            payload = Fixtures.dwords([0x06000013, 2]) + Fixtures.words([7])
                + Fixtures.dwords([0x06000014, 2]) + Fixtures.words([1])
        } else if extended, command.opcode == 0x1008 {
            var bytes = Data(repeating: 0, count: 52)
            bytes.replaceSubrange(4..<6, with: Fixtures.words([0x300d]))
            bytes.replaceSubrange(8..<12, with: Fixtures.dwords([1024]))
            let filename = Array("P1000123.MOV".utf16) + [0]
            bytes.append(UInt8(filename.count))
            bytes += Fixtures.words(filename)
            payload = bytes
        } else if extended, command.opcode == 0x9912 || command.opcode == 0x9913 {
            code = !command.parameters.isEmpty && command.opcode == 0x9913 ? 0x2002 : 0x2005
            payload = Data()
        } else if command.opcode == 0x1004 || command.opcode == 0x9114 {
            payload = Fixtures.counted(firstStorageIsCard2 ? [0x00020001, 0x00010001] : [0x00010001])
        } else if command.opcode == 0x1007 {
            payload = Fixtures.counted(command.parameters.first == 0x00020001 ? Array(21...28) : Array(1...8))
        }
        else if command.opcode == 0x940a {
            code = 0x2005
            payload = Data()
        } else { payload = Data() }
        var reply = Fixtures.dwords([12])
        reply += Fixtures.words([3, code])
        reply += Fixtures.dwords([UInt32(sent.count)])
        return FlowReply(response: try PTPResponse.parse(reply), data: payload, receivedAt: 100 + Double(frames) * 0.033)
    }

    func drain(for time: Duration) async -> Bool {
        drainCount += 1
        if stallGallery || stallFlow { pendingCallback = false }
        return !pendingCallback
    }

    func close() async throws {
        guard !pendingCallback else { throw FlowTransportError.awaitingCallback }
        closeAcknowledged = true
        closed = true
    }
}

private enum Fixtures {
    static func dwords(_ values: [UInt32]) -> Data {
        var result = Data()
        for number in values { PTPCodec.append(number, to: &result) }
        return result
    }

    static func words(_ values: [UInt16]) -> Data {
        var result = Data()
        for number in values { PTPCodec.append(number, to: &result) }
        return result
    }

    static func counted(_ values: [UInt32]) -> Data { dwords([UInt32(values.count)] + values) }

    static func identity(model: String = "DC-GH7") -> Data {
        func text(_ string: String) -> Data {
            let units = Array(string.utf16) + [0]
            return Data([UInt8(units.count)]) + words(units)
        }
        func array(_ codes: [UInt16]) -> Data { dwords([UInt32(codes.count)]) + words(codes) }
        var data = words([100]) + dwords([0x4da]) + words([100]) + text("Panasonic") + words([0])
        data += array([0x1001, 0x9402, 0x9706, 0x9421, 0x9423, 0x9901, 0x9904, 0x9907, 0x9130, 0x99ff])
        data += array([0x4002, 0xc102]) + array([0x5001, 0xd000]) + array([]) + array([0x3801])
        data += text("Panasonic") + text(model) + text("1.8") + text("TEST")
        return data
    }

    static func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func live(flow: Bool, left: Int16 = -11, jpeg existing: Data? = nil) throws -> Data {
        let image = try existing ?? jpeg()
        let zero = try PTPCodec.tlv(tag: 0x17000000, value: Data())
        var tail = try PTPCodec.tlv(tag: 0x17000002, value: dwords([0, UInt32(image.count + 12)]))
        tail += try PTPCodec.tlv(tag: 0x17000003, value: Data(repeating: 7, count: 64))
        tail += try PTPCodec.tlv(tag: 0x17000004, value: words([0, 0, 0]))
        tail += try PTPCodec.tlv(tag: 0x17000005, value: words([0, 0, 3, 4]))
        if flow {
            tail += try PTPCodec.tlv(tag: 0x17000006, value: words([UInt16(bitPattern: left), 19, 0xfffe, 26]))
            tail += try PTPCodec.tlv(tag: 0x17000007, value: dwords([0x12345678]))
            tail += try PTPCodec.tlv(tag: 0x17000008, value: dwords([2]))
        }
        let offset = try PTPCodec.tlv(tag: 0x17000001, value: dwords([0, UInt32(zero.count + 16 + tail.count)]))
        return zero + offset + tail + image
    }
}
