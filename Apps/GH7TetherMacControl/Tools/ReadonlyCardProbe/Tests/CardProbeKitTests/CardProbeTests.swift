import Foundation
import GH7TetherCore
import XCTest
@testable import CardProbeKit

private func fixture(_ name: String) throws -> Data {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<7 { root.deleteLastPathComponent() }
    return try Data(contentsOf: root.appendingPathComponent(
        "Docs/GH7_TETHER_M4_CONTROL_2026-11-27/evidence/45B499CB-5141-4FE0-82D1-A1AF1C277E51/" + name
    ))
}

private func array(_ values: [UInt32]) -> Data {
    var data = Data()
    PTPCodec.append(UInt32(values.count), to: &data)
    for value in values { PTPCodec.append(value, to: &data) }
    return data
}

private func objectData(filename: String, format: UInt16, size: UInt32, thumbSize: UInt32 = 0) -> Data {
    var data = Data()
    PTPCodec.append(UInt32(0x00020001), to: &data)
    PTPCodec.append(format, to: &data)
    PTPCodec.append(UInt16(0), to: &data)
    PTPCodec.append(size, to: &data)
    PTPCodec.append(UInt16(0x3808), to: &data)
    PTPCodec.append(thumbSize, to: &data)
    for word: UInt32 in [160, 120, 3840, 2160, 0, 0, 0, 0] { PTPCodec.append(word, to: &data) }
    PTPCodec.append(UInt16(0), to: &data)
    for field in [filename, "20261127T152144"] {
        data.append(UInt8(field.utf16.count + 1))
        for unit in field.utf16 { PTPCodec.append(unit, to: &data) }
        PTPCodec.append(UInt16(0), to: &data)
    }
    return data
}

final class CardProtocolTests: XCTestCase {
    func testCommandListUsesOnlyExpectedOpcodesAndParameters() {
        let commands: [CardCommand] = [.deviceInfo, .prepare, .stop, .monitorOff, .standardIDs, .vendorIDs,
            .count(2), .handles(2), .info(3), .thumb(3), .partial(3, .mib2), .partial64(3), .resume, .frame]
        XCTAssertEqual(commands.map { $0.wire.opcode },
                       [0x1001, 0x9102, 0x9412, 0x9705, 0x1004, 0x9114, 0x1006, 0x1007,
                        0x1008, 0x100a, 0x101b, 0x9112, 0x9412, 0x9706])
        XCTAssertEqual(CardCommand.count(2).wire.parameters, [2, 0, 0])
        XCTAssertEqual(CardCommand.partial64(3).wire.parameters, [3, 0, 0, 65_536])
        XCTAssertEqual(CardCommand.partial(3, .mib2).wire.parameters, [3, 0, 2_097_152])
        XCTAssertEqual(CardCommand.partial(3, .mib2).timeout, 12)
        XCTAssertLessThan(PartialTier.allCases.reduce(65_536) { $0 + $1.rawValue }, 6 * 1024 * 1024)
    }

    func testCandidateOrderAndStrictArrayLength() throws {
        let ids = CardDataset.storageCandidates(vendor: [0x00020000, .max],
                                                standard: [0x00010000, 0x00020000])
        XCTAssertEqual(ids, [0x00020000, .max, 0x00010000, 0x00020001, 0x00010001, 0x00030001, 0x00040001])
        XCTAssertEqual(try CardDataset.identifiers(array(ids), maximum: 32), ids)
        XCTAssertThrowsError(try CardDataset.identifiers(array(ids).dropLast(), maximum: 32))
    }

    func testObjectMetadataUsesExpectedOffsetsAndPTPStrings() throws {
        let data = objectData(filename: "DC字001.MOV", format: 0x300d, size: 8_000_000)
        let object = try CardObject(handle: 3, data: data)
        XCTAssertEqual(object.handle, "0x00000003")
        XCTAssertEqual(object.filename, "DC字001.MOV")
        XCTAssertEqual(object.captureDate, "20261127T152144")
        XCTAssertEqual(object.imagePixWidth, 3840)
        XCTAssertEqual(object.imagePixHeight, 2160)
        XCTAssertEqual(object.compressedSize, 8_000_000)
        XCTAssertEqual(object.thumbCompressedSize, 0)
        XCTAssertEqual(object.mediaKind, "video")
        XCTAssertThrowsError(try CardObject(handle: 3, data: data.dropLast()))
    }

    @MainActor func testNoICCObjectsAreConstructedByOfflineSuite() {
        XCTAssertEqual(ICCReadOnlyTransport.transportInstances, 0)
        XCTAssertEqual(ICCReadOnlyTransport.browserInstances, 0)
        XCTAssertEqual(ICCReadOnlyTransport.hardwareRequests, 0)
    }
}

@MainActor private final class MockCardTransport: CardProbeTransport {
    var mediaFilesCount: Int? = 2
    var sessionClosed = true
    var commands: [CardCommand] = []
    var drainCount = 0
    var pending = false
    var rejectInitialStop = false
    var wrongIdentity = false
    var timeoutTier: PartialTier?
    var timeoutThumb: UInt32?

    func open() async throws { sessionClosed = false }
    func drain() async { drainCount += 1; pending = false }
    func close() async throws { XCTAssertFalse(pending); sessionClosed = true }

    func request(_ command: CardCommand) async throws -> CardReply {
        XCTAssertFalse(pending, "No request may overtake an outstanding callback.")
        commands.append(command)
        var data = Data()
        var code: UInt16 = 0x2001
        var params: [UInt32] = []
        switch command {
        case .deviceInfo: data = wrongIdentity ? Data() : try fixture("request-1-inData.bin")
        case .stop where rejectInitialStop:
            code = commands.filter { $0 == .stop }.count == 1 ? 0x2019 : 0x2001
        case .standardIDs: data = array([0x00020000])
        case .vendorIDs: code = 0x2005
        case .count(let id):
            if id == 0x00020001 { params = [2] }
            else { code = 0x201d }
        case .handles: data = array([0x42, 0x43])
        case .info(let handle):
            data = handle == 0x42 ? objectData(filename: "PHOTO.JPG", format: 0x3801, size: 2_000, thumbSize: 1_000)
                : objectData(filename: "VIDEO.MOV", format: 0x300d, size: 8_000_000)
        case .thumb(let handle):
            if timeoutThumb == handle { pending = true; throw GH7CameraError.timeout }
            if handle == 0x42 { data = try fixture("declared-image.jpg") }
            else { code = 0x200a }
        case .partial(_, let tier):
            if timeoutTier == tier { pending = true; throw GH7CameraError.timeout }
            data = Data(repeating: 0xab, count: Int(tier.rawValue))
        case .partial64: data = Data(repeating: 0xaf, count: 65_536)
        case .frame: data = try fixture("request-6-inData.bin")
        default: break
        }
        var packet = Data()
        PTPCodec.append(UInt32(12 + 4 * params.count), to: &packet)
        PTPCodec.append(UInt16(3), to: &packet)
        PTPCodec.append(code, to: &packet)
        PTPCodec.append(UInt32(commands.count), to: &packet)
        for param in params { PTPCodec.append(param, to: &packet) }
        return try CardReply(data: data, wireResponse: packet, milliseconds: 25)
    }
}

@MainActor final class CardRunTests: XCTestCase {
    func testCompleteReadOnlyRunAndSameSessionRestore() async throws {
        let transport = MockCardTransport()
        var delays = 0
        let probe = CardProbe(transport: transport, emit: { _ in }, firstFrameDelay: { delays += 1 })
        let report = await probe.run()
        XCTAssertEqual(Array(transport.commands.prefix(4)), [.deviceInfo, .prepare, .stop, .monitorOff])
        XCTAssertEqual(report.selectedStorageId, "0x00020001")
        XCTAssertEqual(report.latestHandles, ["0x00000043", "0x00000042"])
        XCTAssertEqual(report.latestObjects.map(\.filename), ["VIDEO.MOV", "PHOTO.JPG"])
        XCTAssertEqual(report.thumbnails.first?.jpegDecoded, true)
        XCTAssertEqual(report.thumbnails.last?.responseCode, "0x200A")
        XCTAssertEqual(report.partialTrials.compactMap(\.actualBytes), PartialTier.allCases.map { Int($0.rawValue) })
        XCTAssertEqual(report.vendorPartialTrial?.actualBytes, 65_536)
        XCTAssertEqual(report.partialHandle, "0x00000043")
        XCTAssertTrue(report.liveViewRestored)
        XCTAssertEqual(report.previewFrames.count, 3)
        XCTAssertEqual(delays, 1)
        XCTAssertEqual(Array(transport.commands.suffix(6)), [.resume, .frame, .frame, .frame, .stop, .monitorOff])
        XCTAssertTrue(report.sessionOpened && report.sessionClosed && report.physicalDrainConfirmed)
        XCTAssertTrue(report.cleanupStopConfirmed && report.cleanupMonitorOffConfirmed)
    }

    func testLogicalBlockTimeoutDrainsBeforeAnyOtherCommandAndStopsLargerTiers() async {
        let transport = MockCardTransport()
        transport.timeoutTier = .kib512
        let report = await CardProbe(transport: transport, emit: { _ in }, firstFrameDelay: {}).run()
        XCTAssertEqual(report.partialTrials.map(\.requestedBytes), [262_144, 524_288])
        XCTAssertNotNil(report.partialTrials.last?.error)
        XCTAssertFalse(transport.commands.contains(.partial(0x43, .mib1)))
        XCTAssertTrue(transport.commands.contains(.partial64(0x43)))
        XCTAssertGreaterThan(transport.drainCount, 1)
        XCTAssertTrue(report.sessionClosed)
    }

    func testEarlyRejectionStillCleansConfirmedCameraWithoutCardTraffic() async {
        let transport = MockCardTransport()
        transport.rejectInitialStop = true
        let report = await CardProbe(transport: transport, emit: { _ in }, firstFrameDelay: {}).run()
        XCTAssertEqual(transport.commands, [.deviceInfo, .prepare, .stop, .stop, .monitorOff])
        XCTAssertTrue(report.sessionClosed && report.cleanupStopConfirmed && report.cleanupMonitorOffConfirmed)
        XCTAssertFalse(report.liveViewRestored)
    }

    func testPhotoThumbnailTimeoutStillAttemptsVideoAndRestoresPreview() async {
        let transport = MockCardTransport()
        transport.timeoutThumb = 0x42
        let report = await CardProbe(transport: transport, emit: { _ in }, firstFrameDelay: {}).run()
        XCTAssertEqual(report.thumbnails.map(\.kind), ["photo", "video"])
        XCTAssertNotNil(report.thumbnails.first?.error)
        XCTAssertEqual(report.thumbnails.last?.responseCode, "0x200A")
        XCTAssertTrue(report.liveViewRestored && report.sessionClosed)
    }

    func testUnconfirmedIdentityClosesWithoutVendorCommands() async {
        let transport = MockCardTransport()
        transport.wrongIdentity = true
        let report = await CardProbe(transport: transport, emit: { _ in }, firstFrameDelay: {}).run()
        XCTAssertEqual(transport.commands, [.deviceInfo])
        XCTAssertTrue(report.sessionClosed)
        XCTAssertFalse(report.cleanupStopConfirmed)
    }
}

private func appendProbeString(_ value: String, to data: inout Data) {
    data.append(UInt8(value.utf16.count + 1))
    for unit in value.utf16 { PTPCodec.append(unit, to: &data) }
    PTPCodec.append(UInt16(0), to: &data)
}

private func videoStorageFixture() -> Data {
    var data = Data()
    for code: UInt16 in [4, 3, 0] { PTPCodec.append(code, to: &data) }
    for value: UInt32 in [0x1000, 28, 0x2000, 13, 57] { PTPCodec.append(value, to: &data) }
    appendProbeString("SDXC", to: &data)
    appendProbeString("LUMIX", to: &data)
    return data
}

private func vendorVideoFixture() -> Data {
    var data = Data(repeating: 0, count: 60)
    func field<T: FixedWidthInteger>(_ value: T, at offset: Int) {
        var littleEndian = value.littleEndian
        let bytes = withUnsafeBytes(of: &littleEndian) { Data($0) }
        data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    }
    field(UInt32(0x00020001), at: 0)
    field(UInt16(0x300d), at: 8)
    field(UInt32(0x8000), at: 12)
    field(UInt32(1), at: 16)
    field(UInt32(5760), at: 34)
    field(UInt32(3240), at: 38)
    field(UInt32(0x51000000), at: 46)
    appendProbeString("PROBE.MOV", to: &data)
    appendProbeString("20261128T060000", to: &data)
    return data
}

@MainActor private final class DiscoveryMock: CardProbeTransport {
    var sessionClosed = true
    var mediaFilesCount: Int? { nil }
    var commands = [CardCommand]()
    var rejectPrep = false

    func open() async throws { sessionClosed = false }
    func drain() async {}
    func close() async throws { sessionClosed = true }

    func request(_ command: CardCommand) async throws -> CardReply {
        XCTAssertFalse(sessionClosed)
        commands.append(command)
        var data = Data()
        var code: UInt16 = 0x2001
        var parameters = [UInt32]()
        switch command {
        case .deviceInfo: data = try fixture("request-1-inData.bin")
        case .prepare where rejectPrep: code = 0x2019
        case .storageInfo: data = videoStorageFixture()
        case let .videoCount(query): parameters = [query.format == 0 ? 1 : 0]
        case let .videoHandles(query):
            let list: [UInt32]
            switch (query.storage, query.format, query.parent) {
            case (0x00020001, 0, 0), (UInt32.max, 0, 0): list = [0x51000000]
            case (0x00020001, 0, 0x51000000): list = [0x51000001]
            case (0x00020001, 0, 0x51000001): list = [0x51000002]
            case (0x00020001, 0, 0x51000002): list = [0x51000003]
            case (0x00020001, 0x300d, 0x51000000): list = [0x51000101]
            default: list = []
            }
            data = array(list)
        case let .info(handle) where (0x51000000...0x51000003).contains(handle):
            data = objectData(filename: "DIR\(handle & 0xff)", format: 0x3001, size: 0)
        case .info(0x51000101): data = objectData(filename: "PROBE.MOV", format: 0x300d, size: .max)
        case .vendorInfo(0x51000101): data = vendorVideoFixture()
        case .info, .vendorInfo: code = 0x2009
        default: break
        }
        var response = Data()
        PTPCodec.append(UInt32(12 + 4 * parameters.count), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response)
        PTPCodec.append(UInt32(commands.count), to: &response)
        for parameter in parameters { PTPCodec.append(parameter, to: &response) }
        return try CardReply(data: data, wireResponse: response, milliseconds: 0.3)
    }
}

@MainActor final class VideoDiscoveryTests: XCTestCase {
    func testMatrixTraversalDifferenceAndCleanClose() async {
        let mock = DiscoveryMock()
        let report = await VideoDiscoveryProbe(transport: mock, emit: { _ in }).run()
        XCTAssertTrue(report.scanComplete && report.cleanClose)
        XCTAssertEqual(report.matrix.count, 42)
        XCTAssertEqual(mock.commands.filter { $0.wire.opcode == 0x1006 }.count, 42)
        XCTAssertEqual(report.matrix.filter { $0.countRequest.parameters.count == 2 }.count, 21)
        XCTAssertEqual(report.matrix.filter { $0.countRequest.parameters.count == 3 }.count, 21)
        XCTAssertEqual(report.folders.map(\.depthFromSeed), [0, 1, 2])
        XCTAssertEqual(report.folders.first?.videoFilter300D.addedVersusFlat, ["0x51000101"])
        XCTAssertEqual(report.confirmedMOVs.map(\.filename), ["PROBE.MOV"])
        XCTAssertEqual(report.vendorInfo.compactMap(\.object).last?.parentObject, "0x51000000")
        XCTAssertEqual(report.vendorInfo.compactMap(\.object).last?.compressedSize, 0x1_00008000)
        XCTAssertEqual(report.storageInformation.first?.info?.maximumCapacityBytes, 0x1c_00001000)
        XCTAssertEqual(report.storageInformation.first?.info?.volumeLabel, "LUMIX")
        XCTAssertEqual(Array(mock.commands.prefix(4)), [.deviceInfo, .prepare, .stop, .monitorOff])
        XCTAssertEqual(Array(mock.commands.suffix(2)), [.stop, .monitorOff])
        XCTAssertTrue(mock.commands.allSatisfy {
            [0x1001, 0x9102, 0x9412, 0x9705, 0x1005, 0x1006, 0x1007, 0x1008, 0x9110].contains($0.wire.opcode)
        })
    }

    func testPrepareRejectionStillStopsAndCloses() async {
        let mock = DiscoveryMock()
        mock.rejectPrep = true
        let report = await VideoDiscoveryProbe(transport: mock, emit: { _ in }).run()
        XCTAssertFalse(report.scanComplete)
        XCTAssertTrue(report.cleanClose)
        XCTAssertEqual(mock.commands, [.deviceInfo, .prepare, .stop, .monitorOff])
    }
}

private func movieConfigFixture() throws -> Data {
    var repo = URL(fileURLWithPath: #filePath)
    for _ in 0..<7 { repo.deleteLastPathComponent() }
    let path = "Docs/GH7_TETHER_ANDROID_SOURCE_AUDIT_2026-10-17/source/core/protocol/src/test/resources/wire/data_06000010_movie_qualities.bin"
    return try Data(contentsOf: repo.appendingPathComponent(path))
}

@MainActor private final class HiddenDoorsMock: CardProbeTransport {
    var sessionClosed = true
    var mediaFilesCount: Int? { nil }
    var commands = [CardCommand]()

    func open() async throws { sessionClosed = false }
    func drain() async {}
    func close() async throws { sessionClosed = true }

    func request(_ command: CardCommand) async throws -> CardReply {
        XCTAssertFalse(sessionClosed)
        commands.append(command)
        var data = Data()
        var code: UInt16 = 0x2001
        switch command {
        case .deviceInfo: data = try fixture("request-1-inData.bin")
        case .standardIDs: data = array([0x10000, 0x20000])
        case .videoHandles(let f) where f.format == 0 && f.parent == nil:
            data = array([0x11000000, 0x1a195268])
        case .videoHandles(let f) where f.parent == 0x11190000: data = array([0x1a195268])
        case .prepare: code = 0x2005
        case .videoCount, .videoHandles, .filesystemManifest, .streamInfo: code = 0x2005
        case .info(0x11190000): data = objectData(filename: "100_PANA", format: 0x3001, size: 0)
        case .info(0x1a195268): data = objectData(filename: "TEST.MOV", format: 0x300d, size: 4_000)
        case .info, .vendorInfo: code = 0x2009
        case .galleryCount(zeroParameters: false): code = 0x201d
        case .galleryCount(zeroParameters: true): PTPCodec.append(UInt32(2), to: &data)
        case .movieConfiguration: data = try movieConfigFixture()
        default: break
        }
        var response = Data()
        PTPCodec.append(UInt32(12), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response)
        PTPCodec.append(UInt32(commands.count), to: &response)
        return try CardReply(data: data, wireResponse: response, milliseconds: 0.2)
    }
}

@MainActor final class HiddenDoorsProbeTests: XCTestCase {
    func testPreVendorOrderFormatDifferenceAndContinuationAfterRefusals() async throws {
        let mock = HiddenDoorsMock()
        let baseline = MOVProbeBaseline(reportSHA256: "fixture", handles: [0x11000000, 0x11194000])
        let report = await MOVHiddenDoorsProbe(transport: mock, baseline: baseline, emit: { _ in }).run()
        XCTAssertTrue(report.scanComplete && report.cleanClose)
        XCTAssertEqual(mock.commands.prefix(10).map(\.wire.opcode), [
            0x1001, 0x1004, 0x1006, 0x1006, 0x1006, 0x1007, 0x1007, 0x9102, 0x9412, 0x9705
        ])
        XCTAssertEqual(report.door1[4].addedVersus12C, ["0x1A195268"])
        XCTAssertEqual(report.door1[4].missingVersus12C, ["0x11194000"])
        XCTAssertEqual(report.vendorPreparation.first?.request.responseCode, "0x2005")
        XCTAssertEqual(report.confirmedMOVs.map(\.filename), ["TEST.MOV"])
        XCTAssertEqual(report.confirmedDirectories.map(\.filename), ["100_PANA"])
        XCTAssertTrue(report.door2.contains { $0.request.parameters == ["0x00010001", "0x00000000", "0x11190000"] })
        XCTAssertFalse(mock.commands.contains(.info(0x12345678)))
        XCTAssertTrue(mock.commands.contains(.vendorInfo(0x12345678)))
        XCTAssertEqual(report.door3.map(\.request.opcode), ["0x9912", "0x9912", "0x1023", "0x1023", "0x1024"])
        XCTAssertEqual(report.door3[1].objectCount, 2)
        XCTAssertEqual(report.door3[1].dataPrefixHex, "02000000")
        XCTAssertEqual(report.movieConfiguration?.currentQualityID, 491)
        XCTAssertEqual(Array(mock.commands.suffix(2)), [.stop, .monitorOff])
        XCTAssertTrue(mock.commands.allSatisfy {
            $0.timeout <= 3 && [0x1001, 0x1004, 0x1006, 0x1007, 0x1008, 0x1023, 0x1024,
                0x9102, 0x9110, 0x9408, 0x9412, 0x9705, 0x9912].contains($0.wire.opcode)
        })
    }

    func testMovieQualityFixtureAndMalformedTail() throws {
        let data = try movieConfigFixture()
        let snapshot = try MOVQualitySnapshot(data)
        XCTAssertEqual(snapshot.currentQualityID, 491)
        XCTAssertEqual(snapshot.tableCurrentQualityID, 491)
        XCTAssertEqual(snapshot.selectedDetail?.id, 491)
        XCTAssertNil(snapshot.parseError)
        let truncated = try MOVQualitySnapshot(Data(data.dropLast()))
        XCTAssertEqual(truncated.currentQualityID, 491)
        XCTAssertNotNil(truncated.parseError)
    }
}

private func qualityTLV(_ tag: UInt32, _ words: [UInt16]) -> Data {
    var data = Data()
    PTPCodec.append(tag, to: &data)
    PTPCodec.append(UInt32(words.count * 2), to: &data)
    for word in words { PTPCodec.append(word, to: &data) }
    return data
}

@MainActor private final class QualityMock: CardProbeTransport {
    var sessionClosed = true
    var mediaFilesCount: Int? { nil }
    var commands = [CardCommand]()
    var current: [UInt16] = [480, 640, 32, 30]
    var rejectFine = false
    var pending = false
    var drainCount = 0

    func open() async throws { sessionClosed = false }
    func drain() async { drainCount += 1; pending = false }
    func close() async throws { XCTAssertFalse(pending); sessionClosed = true }

    func request(_ command: CardCommand) async throws -> CardReply {
        XCTAssertFalse(sessionClosed)
        XCTAssertFalse(pending)
        commands.append(command)
        var data = Data()
        var code: UInt16 = 0x2001
        switch command {
        case .deviceInfo: data = try fixture("request-1-inData.bin")
        case .qualityList: data = qualityTLV(0x0d800012, [2, 8, 960, 1280, 450, 30, 480, 640, 32, 30])
        case .qualityCurrent: data = qualityTLV(0x0d800011, current)
        case .qualitySet(let write):
            XCTAssertEqual(write.tlv.count, 16)
            XCTAssertEqual(try PTPCodec.uint32(write.tlv, at: 0), 0x0d800011)
            XCTAssertEqual(try PTPCodec.uint32(write.tlv, at: 4), 8)
            let words = try [8, 10, 12, 14].map { try PTPCodec.uint16(write.tlv, at: $0) }
            if rejectFine, words[2] == 450 { code = 0x2019 } else { current = words }
        case .frame: data = try fixture("request-6-inData.bin")
        case .prepare, .stop, .monitorOff, .resume: break
        default: XCTFail("测试只允许图传白名单命令。")
        }
        var response = Data()
        PTPCodec.append(UInt32(12), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response)
        PTPCodec.append(UInt32(commands.count), to: &response)
        return try CardReply(data: data, wireResponse: response, milliseconds: 30)
    }
}

@MainActor final class LVQualityProbeTests: XCTestCase {
    func testListedEntriesOnlySortedThenExactRestore() async throws {
        let mock = QualityMock()
        let report = await LVQualityProbe(transport: mock, emit: { _ in }, waitForFirstFrame: {}).run()
        XCTAssertTrue(report.allTiersComplete && report.restoreConfirmed && report.cleanClose)
        XCTAssertEqual(report.tiers.map(\.entry.x), [32, 450])
        XCTAssertEqual(report.tiers.compactMap { $0.measurement?.validFrames }, [20, 20])
        XCTAssertEqual(report.tiers.first?.measurement?.meanRoundTripMilliseconds, 30)
        XCTAssertEqual(report.finalEntry, report.originalEntry)
        let setPayloads = mock.commands.compactMap { command -> Data? in
            if case .qualitySet(let write) = command { return write.tlv }
            return nil
        }
        XCTAssertEqual(setPayloads, [
            qualityTLV(0x0d800011, [480, 640, 32, 30]),
            qualityTLV(0x0d800011, [960, 1280, 450, 30]),
            qualityTLV(0x0d800011, [480, 640, 32, 30])
        ])
        XCTAssertEqual(Array(mock.commands.suffix(2)), [.monitorOff, .qualityCurrent])
    }

    func testOriginalOutsideListRunsOnlyBaselineAndNeverWrites() async {
        let mock = QualityMock()
        mock.current = [240, 320, 0, 30]
        let report = await LVQualityProbe(transport: mock, emit: { _ in }, waitForFirstFrame: {}).run()
        XCTAssertEqual(report.originalListed, false)
        XCTAssertEqual(report.noWriteBaseline?.validFrames, 20)
        XCTAssertFalse(report.allTiersComplete)
        XCTAssertEqual(report.writesAttempted, 0)
        XCTAssertEqual(report.finalEntry, report.originalEntry)
        XCTAssertTrue(report.qualityPreserved && report.cleanClose)
        XCTAssertFalse(mock.commands.contains { $0.wire.opcode == 0x9415 })
    }

    func testRejectedTierStillRestoresAndCloses() async {
        let mock = QualityMock()
        mock.rejectFine = true
        let report = await LVQualityProbe(transport: mock, emit: { _ in }, waitForFirstFrame: {}).run()
        XCTAssertEqual(report.tiers.last?.set?.responseCode, "0x2019")
        XCTAssertNil(report.tiers.last?.start)
        XCTAssertFalse(report.allTiersComplete)
        XCTAssertTrue(report.restoreConfirmed && report.cleanClose)
    }

    func testRejectsInvalidStrideAndUnlistedRollback() throws {
        XCTAssertThrowsError(try LVQualityCapabilities(qualityTLV(0x0d800012, [1, 4, 480, 640, 32, 30])))
        let table = try LVQualityCapabilities(qualityTLV(0x0d800012, [1, 8, 480, 640, 32, 30]))
        let other = try LVQualityCapabilities.current(qualityTLV(0x0d800011, [240, 320, 0, 30]))
        XCTAssertThrowsError(try table.write(table.entries[0], original: other))
    }
}

@MainActor private final class RetestMock: CardProbeTransport {
    struct Exchange {
        let command: CardCommand
        let at: Double
        let streaming: Bool
        let x: UInt16?
        let w: UInt16?
    }

    private(set) var sessionClosed = true
    var mediaFilesCount: Int? { nil }
    var clock = ProcessInfo.processInfo.systemUptime
    var current: [UInt16] = [480, 640, 32, 30]
    var calls: [Exchange] = []
    var sleeps: [Double] = []
    var allowHighCold = false
    var streaming = false
    var openCount = 0

    func open() async throws { openCount += 1; sessionClosed = false }
    func drain() async {}
    func close() async throws { XCTAssertFalse(streaming); sessionClosed = true }
    func wait(_ delay: Double) async { sleeps.append(delay); clock += delay }

    func request(_ command: CardCommand) async throws -> CardReply {
        XCTAssertFalse(sessionClosed)
        var data = Data()
        var code: UInt16 = 0x2001
        var tuple: [UInt16]?
        switch command {
        case .deviceInfo: data = try fixture("request-1-inData.bin")
        case .qualityList: data = qualityTLV(0x0d800012,
            [3, 8, 480, 640, 32, 30, 720, 960, 250, 30, 960, 1280, 450, 30])
        case .qualityCurrent: data = qualityTLV(0x0d800011, current)
        case .qualitySet(let write):
            let words = try [8, 10, 12, 14].map { try PTPCodec.uint16(write.tlv, at: $0) }
            tuple = words
            let accepted = words[1] == 640 || (words[1] == 960 && words[2] == 64) ||
                (words[1] == 1280 && (allowHighCold || (streaming && words[2] == 128)))
            if accepted { current = words }
            else { code = words[2] == 450 ? 0x201d : 0x2019 }
        case .stop, .monitorOff: streaming = false
        case .resume: streaming = true
        case .frame:
            XCTAssertTrue(streaming)
            data = try fixture("request-6-inData.bin")
        case .prepare: break
        default: XCTFail("Any non-LiveView request is forbidden.")
        }
        calls.append(.init(command: command, at: clock, streaming: streaming, x: tuple?[2], w: tuple?[1]))
        clock += command == .frame ? 0.03 : 0.005
        var response = Data()
        PTPCodec.append(UInt32(12), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response)
        PTPCodec.append(UInt32(calls.count), to: &response)
        return try CardReply(data: data, wireResponse: response, milliseconds: 5)
    }
}

@MainActor final class LVQualityRetestTests: XCTestCase {
    func testColdRetryAlternativesHotFallbackAndVerifiedRestoration() async throws {
        let mock = RetestMock()
        let report = await LVQualityRetest(transport: mock, emit: { _ in }, now: { mock.clock },
                                           sleep: { await mock.wait($0) }).run()
        XCTAssertTrue(report.pass)
        XCTAssertEqual(mock.openCount, 1)
        XCTAssertEqual(report.targets.map(\.name), ["A", "B"])
        XCTAssertEqual(report.targets[0].candidates.map(\.entry.x), [450, 128, 32, 450, 128])
        XCTAssertEqual(report.targets[0].candidates.map { $0.attempts.count }, [5, 5, 5, 4, 1])
        XCTAssertEqual(report.targets[0].firstAcceptedStep, "A3")
        XCTAssertEqual(report.targets[0].warmup?.validFrames, 1)
        XCTAssertEqual(report.targets[0].measurement?.validFrames, 20)
        XCTAssertEqual(report.targets[1].candidates.map(\.entry.x), [250, 64])
        XCTAssertEqual(report.targets[1].firstAcceptedStep, "B2")
        XCTAssertEqual(report.targets[1].measurement?.validFrames, 20)
        XCTAssertEqual(mock.sleeps.filter { $0 == 0.25 }.count, 6)
        XCTAssertTrue(mock.sleeps.contains(0.2))
        let firstWrite = try XCTUnwrap(mock.calls.firstIndex { $0.command.wire.opcode == 0x9415 })
        let previousOff = try XCTUnwrap(mock.calls[..<firstWrite].last { $0.command == .monitorOff })
        XCTAssertGreaterThanOrEqual(mock.calls[firstWrite].at - previousOff.at, 0.25)
        XCTAssertEqual(mock.calls[firstWrite + 1].at - mock.calls[firstWrite].at, 0.155, accuracy: 0.001)
        XCTAssertTrue(mock.calls.filter { $0.w == 1280 && $0.streaming }.contains { $0.x == 128 })
        XCTAssertEqual(report.restoredPreview?.validFrames, 3)
        XCTAssertEqual(report.finalEntry, report.originalEntry)
        XCTAssertTrue(report.originalRestored && report.cleanClose && report.withinSessionBudget)
    }

    func testColdAcceptanceSkipsAllHighAlternativesAndHotWarmup() async {
        let mock = RetestMock()
        mock.allowHighCold = true
        let report = await LVQualityRetest(transport: mock, emit: { _ in }, now: { mock.clock },
                                           sleep: { await mock.wait($0) }).run()
        XCTAssertEqual(report.targets.first?.candidates.map(\.entry.x), [450])
        XCTAssertEqual(report.targets.first?.firstAcceptedStep, "A1")
        XCTAssertNil(report.targets.first?.warmup)
        XCTAssertTrue(report.originalRestored)
    }

    func testRetestUsesAdvertisedDimensionsAndOnlyAuthorizedX() throws {
        let table = try LVQualityCapabilities(qualityTLV(0x0d800012, [1, 8, 960, 1280, 450, 30]))
        let (variant, command) = try table.retestWrite(table.entries[0], x: 128)
        XCTAssertEqual(variant.rawHex, "c003000580001e00")
        if case .qualitySet(let write) = command {
            XCTAssertEqual(write.tlv, qualityTLV(0x0d800011, [960, 1280, 128, 30]))
        } else { XCTFail("Expected only the authorized setter.") }
        XCTAssertThrowsError(try table.retestWrite(table.entries[0], x: 129))
        let incompatible = try LVQualityCapabilities.current(qualityTLV(0x0d800011, [480, 640, 32, 30]))
        XCTAssertThrowsError(try table.retestRestore(incompatible))
    }
}

private func recordingWords(_ words: [UInt16]) -> Data {
    var data = Data()
    for word in words { PTPCodec.append(word, to: &data) }
    return data
}

private func recordTable(format: UInt16, quality: UInt16) throws -> Data {
    var data = try PTPCodec.tlv(tag: 0x06000013, value: recordingWords([quality]))
    data.append(try PTPCodec.tlv(tag: 0x06000014, value: recordingWords([format])))
    let entries: [UInt16] = format == 3 ? [228, 229, 230] : [310, 311]
    let rows = entries.flatMap { id -> [UInt16] in
        [id, 2997, 0x8000, 4, 0x1110, id == 228 ? 150 : 200, 0, 1, 0, 1, 1, 1]
    }
    data.append(try PTPCodec.tlv(tag: 0x0600001a,
        value: recordingWords([UInt16(entries.count), 24, quality] + rows)))
    return data
}

private func capabilityFixture(root: RecordingProbeTag, tag: RecordingProbeTag,
                               first: UInt16, allowed: [UInt16], subtag: UInt32? = nil) -> Data {
    func header(_ tag: UInt32, entries: UInt32, payload: Data) -> Data {
        var bytes = Data()
        for word: UInt32 in [tag, 20, 20, 0x00010001, 0, entries, UInt32(payload.count)] {
            PTPCodec.append(word, to: &bytes)
        }
        bytes.append(payload)
        return bytes
    }
    var body = recordingWords([first])
    PTPCodec.append(UInt32(allowed.count), to: &body)
    body.append(recordingWords(allowed))
    var descriptor = Data()
    for word: UInt32 in [1, 24 + UInt32(body.count), 0, 0x00010001, 0, 1, 4, 2] {
        PTPCodec.append(word, to: &descriptor)
    }
    descriptor.append(body)
    return header(root.rawValue, entries: 1, payload: header(subtag ?? tag.rawValue, entries: 1, payload: descriptor))
}

@MainActor private final class RecordingProbeMock: CardProbeTransport {
    var sessionClosed = true
    var mediaFilesCount: Int? { nil }
    var clock = ProcessInfo.processInfo.systemUptime
    var streaming = false
    var filter = false
    var format: UInt16 = 3
    var quality: UInt16 = 228
    var rejectLiveQuality = false
    var retest = false
    var rejectDirectQuality = false
    var rejectBareEnd = false
    var rejectedContainers = Set<UInt16>()
    var abortAfterQualityWrite = false
    var formats: [UInt16] = [3, 6, 7]
    var commands = [CardCommand]()

    func open() async throws { sessionClosed = false }
    func drain() async {}
    func close() async throws { XCTAssertFalse(streaming); XCTAssertFalse(filter); sessionClosed = true }
    func wait(_ seconds: Double) async { clock += seconds }

    func request(_ command: CardCommand) async throws -> CardReply {
        XCTAssertFalse(sessionClosed)
        commands.append(command)
        clock += 0.01
        var data = Data()
        var code: UInt16 = 0x2001
        switch command {
        case .deviceInfo: data = try fixture("request-1-inData.bin")
        case .frame:
            if abortAfterQualityWrite, quality != 228 { throw GH7CameraError.transport("synthetic frame callback failure") }
            XCTAssertTrue(streaming)
            data = try fixture("request-6-inData.bin")
        case .prepare: break
        case .stop, .monitorOff: streaming = false
        case .resume: streaming = true
        case .movieConfiguration: data = try recordTable(format: format, quality: quality)
        case .recordingCapabilities(let tag):
            switch tag {
            case .root, .quality: data = capabilityFixture(root: tag, tag: .quality, first: 228, allowed: [228, 229])
            case .format: data = capabilityFixture(root: tag, tag: .format, first: 3, allowed: formats)
            case .filter: data = capabilityFixture(root: tag, tag: .filter, first: 2997,
                allowed: [2398, 2997, 5994], subtag: 0x06000031)
            }
        case .movieFilterStatus:
            var rate = Data()
            PTPCodec.append(UInt32(2997), to: &rate)
            data = try PTPCodec.tlv(tag: 0x06000031, value: rate)
            data.append(try PTPCodec.tlv(tag: 0x06000032, value: recordingWords([4])))
        case .movieFilterStart: XCTAssertFalse(filter); filter = true
        case .movieFilterSubmit, .movieFilterCancel: XCTAssertTrue(filter); filter = false
        case .movieFilterEndBare:
            XCTAssertTrue(filter)
            if rejectBareEnd { code = 0x2002 } else { filter = false }
        case .recordingSet(let write):
            XCTAssertEqual(write.tlv.count, 10)
            XCTAssertEqual(try PTPCodec.uint32(write.tlv, at: 0), write.tag.rawValue)
            XCTAssertEqual(try PTPCodec.uint32(write.tlv, at: 4), 2)
            switch write.tag {
            case .quality:
                if !retest { XCTAssertTrue(filter) }
                if (rejectLiveQuality && streaming && write.value == 229) ||
                    (rejectDirectQuality && !filter && write.value != 228) { code = 0x201d }
                else { quality = write.value }
            case .format:
                if (!retest && !filter && write.value != 3) || rejectedContainers.contains(write.value) { code = 0x201d }
                else {
                    format = write.value
                    quality = format == 3 ? 230 : 310
                }
            case .root, .filter: XCTFail("Root and filters may never be written.")
            }
        default: XCTFail("Recording-format probe emitted non-whitelisted traffic.")
        }
        var response = Data()
        PTPCodec.append(UInt32(12), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response)
        PTPCodec.append(UInt32(commands.count), to: &response)
        return try CardReply(data: data, wireResponse: response, milliseconds: 10)
    }
}

final class RecordingCapabilityTests: XCTestCase {
    func testCompleteMovieTableAndRealCapabilityFixture() throws {
        let snapshot = try MOVQualitySnapshot(movieConfigFixture())
        XCTAssertEqual(snapshot.details.count, 56)
        XCTAssertEqual(snapshot.currentQualityID, 491)
        XCTAssertNotNil(snapshot.currentFormatCode)
        XCTAssertTrue(snapshot.details.allSatisfy { $0.rawEntryHex.count == 48 })
        XCTAssertEqual(snapshot.tags.first { $0.tag == "0x0600001A" }?.valueHex.count, 2700)

        var repo = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { repo.deleteLastPathComponent() }
        let path = "Docs/GH7_TETHER_ANDROID_SOURCE_AUDIT_2026-10-17/source/core/protocol/src/test/resources/wire/cap_06000013_movieformat.hex"
        let hex = try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8).filter { $0.isHexDigit }
        let pairs = Array(hex)
        let data = Data(try stride(from: 0, to: pairs.count, by: 2).map {
            try XCTUnwrap(UInt8(String(pairs[$0..<($0 + 2)]), radix: 16))
        })
        let capability = try RecordingCapabilitySet(data, requested: .quality)
        XCTAssertEqual(capability.fields.first?.allowed?.count, 54)
        XCTAssertEqual(capability.allowed(.quality)?.count, 51)
        XCTAssertEqual(capability.fields.first?.first, 491)
        XCTAssertNil(capability.allowed(.format))
        XCTAssertThrowsError(try RecordingCapabilitySet(Data(data.dropLast()), requested: .quality))
    }
}

@MainActor final class RecordingFormatProbeTests: XCTestCase {
    func testMovieFilterQualityHotAndFormatFallbackRestoreBothOriginals() async {
        let mock = RecordingProbeMock()
        let result = await RecordingFormatProbe(transport: mock, emit: { _ in }, now: { mock.clock },
                                                sleep: { await mock.wait($0) }).run()
        XCTAssertTrue(result.safeCompletion)
        XCTAssertEqual(result.capabilityQualityCodes, [228, 229])
        XCTAssertEqual(result.capabilityFormatCodes, [3, 6, 7])
        XCTAssertEqual(result.eligibleQualityIDs, [228, 229])
        let quality = result.qualityTrial
        XCTAssertEqual(quality?.candidate, 229)
        XCTAssertTrue(quality?.confirmedSwitch == true)
        XCTAssertEqual(quality?.previewFrames.count, 2)
        XCTAssertTrue(quality?.previewWithoutRestart == true)
        let a = mock.commands.firstIndex(of: .movieFilterStart)
        XCTAssertNotNil(a)
        if let a {
            XCTAssertEqual(mock.commands[a..<(a + 3)].map(\.wire.opcode), [0x940c, 0x9409, 0x940c])
            XCTAssertEqual(mock.commands[a].wire.parameters, [0x07000021])
            XCTAssertEqual(mock.commands[a + 2].wire.parameters, [0x07000022, 0])
        }
        XCTAssertEqual(result.formatTrials.map(\.candidate), [6, 7])
        XCTAssertTrue(result.formatTrials.allSatisfy {
            $0.attempts.map { $0.set?.responseCode } == ["0x201D", "0x2001"] &&
            $0.confirmedSwitch && $0.readback?.details.count == 2 &&
            $0.restored?.currentFormatCode == 3 && $0.restored?.currentQualityID == 228
        })
        XCTAssertEqual(result.finalPreviewFrames.count, 3)
        XCTAssertEqual(Array(mock.commands.suffix(2)), [.stop, .monitorOff])
        XCTAssertFalse(mock.commands.contains { $0.wire.opcode == 0x9107 || $0.wire.parameters.contains(0x07000011) })
    }

    func testRejectedHotQualityRetriesStoppedAndFrameFailureStillRestores() async {
        let mock = RecordingProbeMock()
        mock.rejectLiveQuality = true
        mock.abortAfterQualityWrite = true
        mock.formats = [3]
        let result = await RecordingFormatProbe(transport: mock, emit: { _ in }, now: { mock.clock },
                                                sleep: { await mock.wait($0) }).run()
        XCTAssertTrue(result.safeCompletion)
        XCTAssertEqual(result.qualityTrial?.attempts.map(\.mode), ["live", "full_stop"])
        XCTAssertEqual(result.qualityTrial?.attempts.first?.set?.responseCode, "0x201D")
        XCTAssertTrue(result.qualityTrial?.confirmedSwitch == true)
        XCTAssertEqual(result.qualityTrial?.previewFrames.count, 0)
        XCTAssertEqual(result.qualityTrial?.restored?.currentQualityID, 228)
        XCTAssertTrue(result.formatTrials.isEmpty)
        XCTAssertEqual(result.finalPreviewFrames.count, 3)
        XCTAssertTrue(mock.sessionClosed)
    }
}

extension RecordingFormatProbeTests {
    func testRecoveryUsesOnlyOriginalQualityBeforeFinalThreeFrames() async {
        let mock = RecordingProbeMock()
        mock.quality = 229
        let baseline = RecordingFormatRecoveryBaseline(priorReportSHA256: "fixture",
                                                        originalFormatCode: 3, originalQualityID: 228)
        let result = await RecordingFormatProbe(transport: mock, emit: { _ in }, now: { mock.clock },
                                                sleep: { await mock.wait($0) }).run(recovery: baseline)
        XCTAssertTrue(result.safeCompletion)
        XCTAssertTrue(result.recoveryOnly)
        XCTAssertNil(result.qualityTrial)
        XCTAssertEqual(result.finalReadback?.currentQualityID, 228)
        XCTAssertEqual(result.finalPreviewFrames.count, 3)
        XCTAssertTrue(result.formatTrials.isEmpty)
        let sets = mock.commands.compactMap { (command: CardCommand) -> UInt16? in
            if case .recordingSet(let write) = command { return write.value }
            return nil
        }
        XCTAssertEqual(sets, [228])
    }
}

extension RecordingFormatProbeTests {
    func testRetestDirectWritesThreeContainersAndRestoresDespiteRejection() async {
        let mock = RecordingProbeMock()
        mock.retest = true
        mock.formats = [7, 2, 3, 6]
        mock.rejectedContainers = [6]
        let report = await RecordingFormatProbe(transport: mock, emit: { _ in }, now: { mock.clock },
                                                 sleep: { await mock.wait($0) }).run(retest: true)
        XCTAssertTrue(report.safeCompletion)
        XCTAssertEqual(report.filterStatus?.parsed?.fields.map(\.scalar), [2997, 4])
        XCTAssertEqual(report.filterStatus?.parsed?.fields.map(\.bytes), [4, 2])
        XCTAssertEqual(report.filterCapability?.fields?.first?.tag, "0x06000031")
        XCTAssertEqual(report.filterCapability?.fields?.first?.allowed, [2398, 2997, 5994])
        XCTAssertTrue(report.qualityTrial?.confirmedSwitch == true)
        XCTAssertEqual(report.qualityTrial?.previewFrames.count, 2)
        XCTAssertTrue(report.endSignatures.isEmpty)
        XCTAssertEqual(report.formatTrials.map(\.candidate), [2, 6, 7])
        XCTAssertEqual(report.formatTrials.compactMap { $0.attempts.first?.set?.responseCode }, ["0x2001", "0x201D", "0x2001"])
        XCTAssertEqual(report.formatTrials.filter(\.confirmedSwitch).count, 2)
        XCTAssertTrue(report.formatTrials.filter(\.confirmedSwitch).allSatisfy { $0.sampledQualityCapability != nil })
        let formats = mock.commands.compactMap { (command: CardCommand) -> UInt16? in
            if case .recordingSet(let write) = command, write.tag == .format { return write.value }
            return nil
        }
        XCTAssertEqual(formats, [2, 6, 7, 3])
        XCTAssertFalse(mock.commands.contains(.movieFilterStart))
        XCTAssertEqual(report.finalReadback?.currentFormatCode, 3)
        XCTAssertEqual(report.finalReadback?.currentQualityID, 228)
        XCTAssertEqual(report.finalPreviewFrames.count, 3)
    }

    func testRetestRejectedDirectWriteTestsBothEndSignaturesThenContinues() async {
        let mock = RecordingProbeMock()
        mock.retest = true
        mock.rejectDirectQuality = true
        mock.rejectBareEnd = true
        let report = await RecordingFormatProbe(transport: mock, emit: { _ in }, now: { mock.clock },
                                                 sleep: { await mock.wait($0) }).run(retest: true)
        XCTAssertTrue(report.safeCompletion)
        XCTAssertEqual(report.qualityTrial?.attempts.first?.set?.responseCode, "0x201D")
        XCTAssertEqual(report.qualityTrial?.previewFrames.count, 0)
        XCTAssertEqual(report.endSignatures.map { $0.end?.responseCode }, ["0x2002", "0x2001"])
        XCTAssertTrue(report.endSignatures.last?.reusedOpenFilter == true)
        XCTAssertFalse(mock.commands.contains(.movieFilterSubmit))
        XCTAssertEqual(report.formatTrials.map(\.candidate), [6, 7])
        XCTAssertTrue(report.originalRestored)
    }
}

extension RecordingCapabilityTests {
    func testProResRowUsesItsCodecProfileWithoutAVCGOPFlags() throws {
        let row: [UInt16] = [827, 5994, 0x8000, 3, 0x2220, 4242, 0, 0, 0, 1, 0, 1]
        let bytes = try PTPCodec.tlv(tag: 0x06000013, value: recordingWords([827]))
            + PTPCodec.tlv(tag: 0x06000014, value: recordingWords([6]))
            + PTPCodec.tlv(tag: 0x0600001a, value: recordingWords([1, 24, 827] + row))
        let format = try MOVQualitySnapshot(bytes)
        XCTAssertEqual(format.details.first?.codecProfile, "Apple ProRes RAW HQ")
        XCTAssertNil(format.details.first?.chroma)
        XCTAssertNil(format.details.first?.bitDepth)
        XCTAssertNil(format.details.first?.groupOfPictures)
        XCTAssertEqual(format.details.first?.bitrateMbps, 4242)
    }
}
