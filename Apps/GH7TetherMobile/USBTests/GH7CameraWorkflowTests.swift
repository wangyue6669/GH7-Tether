import CoreGraphics
import Foundation
import GH7TetherCore
import XCTest
@testable import GH7MobileWireless

final class GH7CameraWorkflowTests: XCTestCase {
    private func tlv(_ tag: UInt32, _ bytes: Data) throws -> Data {
        try PTPCodec.tlv(tag: tag, value: bytes)
    }

    private func dwords(_ values: [UInt32]) -> Data {
        var bytes = Data()
        for value in values { PTPCodec.append(value, to: &bytes) }
        return bytes
    }

    private func words(_ values: [UInt16]) -> Data { GH7WorkflowCodec.words(values) }

    private func capability(_ p: GH7WorkflowParameter, current: UInt32, values: [UInt32], width: Int = 2) -> Data {
        let encoded = width == 2 ? words(values.map { UInt16($0) }) : dwords(values)
        let first = width == 2 ? words([UInt16(current)]) : dwords([current])
        let item = dwords([0, UInt32(24 + width + 4 + encoded.count), 0, 0, 0, 0, width == 2 ? 4 : 6, 2])
            + first + dwords([UInt32(values.count)]) + encoded
        let sub = dwords([p.rawValue, 20, 20, 0, 0, 1, UInt32(item.count)]) + item
        return dwords([p.group, 20, 20, 0, 0, 1, UInt32(sub.count)]) + sub
    }

    func testLevelAndHistogramUseTheBoundedHeaderAndSignedOffsets() throws {
        let level = try tlv(0x17000005, words([123, 456, UInt16(bitPattern: -118), 52]))
        let histogram = try tlv(0x17000003, dwords([0, 0, 0, 64]) + Data(0..<64))
        let headerSize = 16 + level.count + histogram.count
        let offset = try tlv(0x17000001, dwords([0, UInt32(headerSize)]))
        let inspected = GH7LiveViewTelemetry.inspect(offset + level + histogram + Data([0xff, 0xd8, 0xff]))
        XCTAssertEqual(inspected.level?.rollTenths, -118)
        XCTAssertEqual(inspected.level?.pitchTenths, 52)
        XCTAssertEqual(inspected.histogram, Array(0..<64))
        XCTAssertNil(GH7LiveViewTelemetry.inspect(histogram).level)
        XCTAssertNil(GH7LiveViewTelemetry.inspect(try tlv(0x17000005, words([0, 0, 1801, 0]))).level)
        XCTAssertNil(GH7LiveViewTelemetry.inspect(Data(level.prefix(14))).level)
        XCTAssertNil(GH7LiveViewTelemetry.inspect(offset + level + histogram, before: 16).histogram)
    }

    func testPhotoStyleTableWidthAndPhotoStyle2ReadOnlyPolicy() throws {
        XCTAssertEqual(GH7WorkflowParameter.photoStyles.count, 54)
        XCTAssertEqual(GH7WorkflowParameter.photoStyle.label(14), "Like709")
        XCTAssertEqual(GH7WorkflowParameter.photoStyle.label(40), "V-Log")
        XCTAssertEqual(GH7WorkflowParameter.photoStyle.label(51), "ARRI LogC3")
        XCTAssertEqual(GH7WorkflowParameter.photoStyle.label(52), "Cinelike A2")
        let cap = GH7WorkflowCodec.capabilities(capability(.photoStyle, current: 40, values: [40, 49, 51], width: 4),
                                                root: GH7WorkflowParameter.photoStyle.group)
        let choices = try XCTUnwrap(cap[GH7WorkflowParameter.photoStyle.rawValue])
        let write = try XCTUnwrap(GH7WorkflowCodec.setter(.photoStyle, value: 51, choice: choices))
        XCTAssertEqual(write.opcode, 0x9403)
        XCTAssertEqual(write.parameters, [0x02000011])
        XCTAssertEqual(write.outData, try tlv(0x02000011, dwords([51])))
        XCTAssertNil(try GH7WorkflowCodec.setter(.photoStyle, value: 52, choice: choices))
        let readOnly = GH7WorkflowCodec.capabilities(capability(.dualISO, current: 1, values: [1]),
                                                     root: GH7WorkflowParameter.dualISO.group)
        XCTAssertEqual(readOnly[0x020001f1]?.current, 1)
        XCTAssertFalse(try XCTUnwrap(readOnly[0x020001f1]).permits(1))
        let writable = GH7WorkflowChoice(width: 2, current: 1, choices: [0, 1, 2])
        XCTAssertTrue(writable.permits(2))
        XCTAssertNotNil(try GH7WorkflowCodec.setter(.dualISO, value: 2, choice: writable))
    }

    func testAFEncodingAndNativeBoxPlacement() throws {
        let mode = GH7WorkflowChoice(width: 2, current: 4, choices: [3, 4, 5])
        let af = try XCTUnwrap(GH7WorkflowCodec.setter(.focusMode, value: 5, choice: mode))
        XCTAssertEqual(af.parameters, [0x02000071])
        XCTAssertEqual(af.outData, try tlv(0x02000071, words([5])))
        let subjects = GH7WorkflowChoice(width: 2, current: 4, choices: [0, 4, 5])
        XCTAssertEqual(try GH7WorkflowCodec.setter(.subject, value: 5, choice: subjects)?.outData,
                       try tlv(0x02000076, words([5])))
        let track = dwords([320, 180]) + words([128, 72, 640, 360])
        let info = try tlv(0x01000014, track)
        let onePoint = try tlv(0x020001d1, words([200, 300, 100, 200, 0, 0]))
        let active = try XCTUnwrap(GH7WorkflowCodec.boxes(info: info, point: onePoint, focus: 1, display: nil).first)
        XCTAssertEqual(active.tint, .green)
        let rect = CGRect(x: 10, y: 50, width: 640, height: 360)
        XCTAssertEqual(active.rect(in: rect).midX, 330, accuracy: 0.01)
        XCTAssertEqual(active.rect(in: rect).midY, 230, accuracy: 0.01)
        let point = try XCTUnwrap(GH7WorkflowCodec.boxes(info: Data(), point: onePoint, focus: nil, display: 2).first)
        XCTAssertEqual(point.tint, .red)
        XCTAssertEqual(point.rect(in: rect).midX, 138, accuracy: 0.01)
        XCTAssertEqual(point.rect(in: rect).midY, 158, accuracy: 0.01)
        XCTAssertTrue(GH7WorkflowCodec.boxes(info: Data(), point: Data(), focus: nil, display: nil).isEmpty)
    }

    func testWBOffsetsAndExactCalibrationPackets() throws {
        for stop in -10...10 {
            XCTAssertEqual(GH7WorkflowCodec.wbRaw(stop).flatMap(GH7WorkflowCodec.wbOffset), stop)
        }
        XCTAssertNil(GH7WorkflowCodec.wbRaw(-11))
        XCTAssertNil(GH7WorkflowCodec.wbOffset(0x8000))
        XCTAssertEqual(GH7WorkflowCodec.wbRaw(-8), 0x8008)
        let wb = try GH7WorkflowCodec.wbSequence(x: 500, y: 1300)
        XCTAssertEqual(wb.map(\.opcode), [0x9416, 0x9416, 0x9416])
        XCTAssertEqual(wb.map(\.parameters), [[0x03000091], [0x03000092], [0x03000093]])
        XCTAssertEqual(wb[0].outData, try tlv(0x03000091, Data()))
        XCTAssertEqual(wb[1].outData, try tlv(0x03000092, dwords([500, 1000])))
        XCTAssertEqual(wb[2].outData, try tlv(0x03000093, Data()))
        XCTAssertTrue(wb.allSatisfy(GH7WorkflowCodec.isPermitted))
    }

    func testStatusMergesAbsentRecordsAndClearsPulledCards() throws {
        var state = GH7WorkflowSnapshot()
        let cards = try tlv(0x12000015, words([2, 1, 2]))
        let remaining = words([2]) + dwords([0, 0, 200, 100] + Array(repeating: 0, count: 4) + [2450, 1150])
        let focus = try tlv(0x12000017, words([1, 3, 8]))
        GH7WorkflowCodec.status(cards + (try tlv(0x12000016, remaining)) + focus, into: &state)
        XCTAssertEqual(state.slots?.map(\.remainingShots), [200, 100])
        XCTAssertEqual(state.slots?.map(\.remainingSeconds), [2450, 1150])
        XCTAssertEqual(state.slots?.last?.isWriteProtected, true)
        XCTAssertEqual(state.afaeState, 3)
        XCTAssertEqual(state.afDisplayExtra, 8)
        GH7WorkflowCodec.status(focus, into: &state)
        XCTAssertEqual(state.slots?.last?.remainingSeconds, 1150)
        let withdrawn = words([2]) + dwords([0, 0, 200, .max] + Array(repeating: 0, count: 4) + [2450, .max - 1])
        GH7WorkflowCodec.status(try tlv(0x12000016, withdrawn), into: &state)
        XCTAssertNil(state.slots?.last?.remainingSeconds)
        XCTAssertNil(state.slots?.last?.remainingShots)
        GH7WorkflowCodec.status(try tlv(0x12000015, words([2, 0, 1])), into: &state)
        XCTAssertNil(state.slots?.first?.remainingSeconds)
        XCTAssertEqual(state.slots?.first?.isPresent, false)
    }

    @MainActor func testFocalLengthExposureAndExtendedTeleRespectActualCapabilities() async throws {
        let engine = GH7CameraWorkflow()
        try await engine.poll(GH7WorkflowCodec.lens, video: true) { _ in
            try self.tlv(0x120100a1, self.dwords([35]))
        }
        try await engine.poll(GH7WorkflowCodec.exposure, video: true) { _ in
            try self.tlv(0x12000024, self.words([UInt16(bitPattern: -2)]))
        }
        XCTAssertEqual(engine.state.focalLengthMm, 35)
        XCTAssertEqual(engine.state.expDiffThirds, -2)
        XCTAssertEqual(engine.state.exposureSummary, "-0.7 EV")
        try await engine.perform(.set(.movieTele, 4097), video: true) { _ in
            XCTFail("No capability permits a write")
            return Data()
        }
        let cap = capability(.movieTele, current: 4096, values: [4096, 4097])
        try await engine.poll(GH7WorkflowCodec.capability(0x06000010, sizeOnly: false), video: true) { _ in cap }
        var commands: [GH7CommandRecipe] = []
        try await engine.perform(.set(.movieTele, 4097), video: true) { recipe in
            commands.append(recipe)
            return recipe.opcode == 0x9408 ? try self.tlv(0x06000015, self.words([4097])) : Data()
        }
        XCTAssertEqual(commands.map(\.opcode), [0x9403, 0x9408])
        XCTAssertEqual(engine.state.exTeleEnabled, true)
    }

    @MainActor func testLCDAndClockPreflightAndRefusalDoNotInventAChangedState() async throws {
        let engine = GH7CameraWorkflow()
        let clock = GH7CameraClock([2026, 11, 30, 16, 42])
        let old = GH7CameraClock([2026, 11, 30, 16, 20])
        let baseline = try tlv(0x08000018, words([1])) + tlv(0x08000011, words(old.words))
        for code: UInt16 in [0x201d, 0x2002] {
            let engine = GH7CameraWorkflow()
            var requests: [GH7CommandRecipe] = []
            try await engine.perform(.setLCDVisible(false), video: true) { recipe in
                requests.append(recipe)
                if recipe.opcode == 0x940b { throw GH7CameraError.responseCode(code) }
                return baseline
            }
            XCTAssertEqual(requests.map(\.opcode), [0x940a, 0x940b])
            XCTAssertEqual(requests.last?.outData, try tlv(0x08000018, words([0])))
            XCTAssertEqual(engine.state.lcdVisible, true)
            XCTAssertTrue(engine.state.feedback?.contains(String(format: "0x%04X", code)) == true)
        }
        var clockReads = 0
        try await engine.perform(.syncClock(clock), video: true) { recipe in
            if recipe.opcode == 0x940b {
                XCTAssertEqual(recipe.parameters, [0x08000011])
                XCTAssertEqual(recipe.outData, try self.tlv(0x08000011, self.words(clock.words)))
                return Data()
            }
            clockReads += 1
            return try self.tlv(0x08000011, self.words((clockReads == 1 ? old : clock).words))
        }
        XCTAssertEqual(clockReads, 2)
        XCTAssertEqual(engine.state.cameraClock, clock)
        try await engine.perform(.syncClock(clock), video: true) { recipe in
            XCTAssertEqual(recipe.opcode, 0x940a)
            return try self.tlv(0x08000011, self.words([1, 2, 3]))
        }
        XCTAssertNil(engine.state.cameraClock)
        XCTAssertNil(GH7WorkflowCodec.readClock(words([2026, 2, 29, 7, 1])))
    }

    @MainActor func testWBPairSendsEndAfterSampleRefusalAndDoesNotDisconnect() async throws {
        let engine = GH7CameraWorkflow()
        try await engine.poll(GH7WorkflowCodec.read(root: 0x02000050), video: false) { _ in
            try self.tlv(0x02000051, self.words([0x800b]))
        }
        var selectors: [[UInt32]] = []
        try await engine.perform(.calibrateWB(x: 500, y: 500), video: false) { recipe in
            selectors.append(recipe.parameters)
            if recipe.parameters == [0x03000092] { throw GH7CameraError.responseCode(0x201d) }
            return Data()
        }
        XCTAssertEqual(selectors, [[0x03000091], [0x03000092], [0x03000093]])
        XCTAssertFalse(engine.whiteBalanceInFlight)
        XCTAssertTrue(engine.state.feedback?.contains("0x201D") == true)
    }

    func testOldSnapshotsAndWorkflowCommandCodable() throws {
        struct Envelope: Codable {
            var workflow: GH7WorkflowSnapshot?
        }
        let prior = try JSONDecoder().decode(Envelope.self, from: Data("{}".utf8))
        XCTAssertNil(prior.workflow)
        let empty = try JSONDecoder().decode(GH7WorkflowSnapshot.self, from: Data("{}".utf8))
        XCTAssertNil(empty.level)
        XCTAssertTrue(empty.valid)
        let action = GH7WorkflowAction.set(.wbGM, 0x8003)
        XCTAssertEqual(try JSONDecoder().decode(GH7WorkflowAction.self, from: JSONEncoder().encode(action)), action)
        XCTAssertFalse(GH7WorkflowAction.set(.wbGM, 65535).valid)
        XCTAssertTrue(GH7WorkflowCodec.isPermitted(
            GH7CommandRecipe(opcode: 0x940a, parameters: [0x08000010], isReadOnly: false)))
    }
    func testCompactPhotoStyleNamesPreserveTheDistinctSlots() {
        XCTAssertEqual(GH7WorkflowParameter.photoStyle.label(43), "HLG")
        XCTAssertEqual((19...22).map { GH7WorkflowParameter.photoStyle.label(UInt32($0)) },
                       ["自定义 1", "自定义 2", "自定义 3", "自定义 4"])
    }

    @MainActor func testEmptyWBChoicesUseOnlyTheStandardRangeAndKeepTheLastReadbackOnRejection() async throws {
        let engine = GH7CameraWorkflow()
        let root: UInt32 = 0x02000050
        let caps = capability(.wbGM, current: 0, values: [])
        try await engine.poll(GH7WorkflowCodec.capability(root, sizeOnly: false), video: true) { _ in caps }
        let existing = try tlv(0x02000054, words([0]))
        try await engine.poll(GH7WorkflowCodec.read(root: root), video: true) { _ in existing }

        var packets: [GH7CommandRecipe] = []
        try await engine.perform(.set(.wbGM, 0x8009), video: true) { recipe in
            packets.append(recipe)
            if recipe.opcode == 0x9403 { throw GH7CameraError.responseCode(0x201d) }
            return Data()
        }
        XCTAssertEqual(packets.map(\.opcode), [0x9403])
        XCTAssertEqual(packets.first?.outData, try tlv(0x02000054, words([0x8009])))
        XCTAssertEqual(engine.state.value(.wbGM), 0)
        XCTAssertTrue(engine.state.feedback?.contains("当前 WB 模式不支持色偏（0x201D）") == true)
        try await engine.perform(.set(.wbGM, 0x800a), video: true) { _ in XCTFail("±10 is outside the fallback"); return Data() }
    }

    @MainActor func testWBCalibrationSwitchesToCustomSlotAndWaitsForReadbackBeforeSampling() async throws {
        let engine = GH7CameraWorkflow()
        let root: UInt32 = 0x02000050
        let caps = capability(.wbMode, current: 0x8010, values: [0x8010, 0x800b])
        try await engine.poll(GH7WorkflowCodec.capability(root, sizeOnly: false), video: true) { _ in caps }
        let initial = try tlv(0x02000051, words([0x8010]))
        let confirmed = try tlv(0x02000051, words([0x800b]))
        try await engine.poll(GH7WorkflowCodec.read(root: root), video: true) { _ in initial }
        var requests: [GH7CommandRecipe] = []
        try await engine.perform(.calibrateWB(x: 500, y: 500), video: true) { recipe in
            requests.append(recipe)
            return recipe.opcode == 0x9402 ? initial : Data()
        }
        XCTAssertEqual(requests.map(\.opcode), [0x9403, 0x9402])
        XCTAssertEqual(engine.state.value(.wbMode), 0x8010)
        requests.removeAll()
        try await engine.perform(.calibrateWB(x: 500, y: 500), video: true) { recipe in
            requests.append(recipe)
            return recipe.opcode == 0x9402 ? confirmed : Data()
        }
        XCTAssertEqual(requests.map(\.opcode), [0x9403, 0x9402, 0x9416, 0x9416, 0x9416, 0x9402])
        XCTAssertEqual(requests.first?.outData, try tlv(0x02000051, words([0x800b])))
        XCTAssertEqual(requests.dropFirst(2).prefix(3).map(\.parameters), [[0x03000091], [0x03000092], [0x03000093]])
    }

    @MainActor func testMissingLCDRecordCanBeProbedAndRefusalSurvivesRoutineRefresh() async throws {
        let engine = GH7CameraWorkflow()
        let clockOnly = try tlv(0x08000011, words([2026, 11, 30, 18, 0]))
        var commands: [GH7CommandRecipe] = []
        try await engine.perform(.setLCDVisible(false), video: true) { recipe in
            commands.append(recipe)
            if recipe.opcode == 0x940b { throw GH7CameraError.responseCode(0x2002) }
            return clockOnly
        }
        XCTAssertEqual(commands.map(\.opcode), [0x940a, 0x940b])
        XCTAssertEqual(commands.last?.outData, try tlv(0x08000018, words([0])))
        XCTAssertEqual(engine.state.setupResponse, 0x2002)
        XCTAssertNil(engine.state.lcdVisible)
        try await engine.poll(GH7WorkflowCodec.setup, video: true) { _ in clockOnly }
        XCTAssertEqual(engine.state.setupResponse, 0x2002)
        try await engine.perform(.setLCDVisible(false), video: true) { _ in XCTFail("拒码后不能再次发包"); return Data() }
    }

    @MainActor func testLCDWriteAcknowledgementKeepsTheToggleUsableWithoutAReadbackTag() async throws {
        let engine = GH7CameraWorkflow()
        var payloads: [Data] = []
        for visible in [false, true] {
            try await engine.perform(.setLCDVisible(visible), video: true) { recipe in
                if let bytes = recipe.outData { payloads.append(bytes) }
                return Data()
            }
            XCTAssertEqual(engine.state.lcdVisible, visible)
        }
        XCTAssertEqual(payloads, try [tlv(0x08000018, words([0])), tlv(0x08000018, words([1]))])
    }

    func testStorageSelectionChangesOnlyWhichCardIsShown() {
        let cards = [
            GH7CameraCardSlot(slot: 1, rawStatus: 1, remainingShots: 319, remainingSeconds: 1200),
            GH7CameraCardSlot(slot: 2, rawStatus: 1, remainingShots: 706, remainingSeconds: 2400)
        ]
        let first = GH7WorkflowStorageSelection(cards: cards, index: 1)
        let second = GH7WorkflowStorageSelection(cards: cards, index: 2)
        XCTAssertTrue(first.canSwitch)
        XCTAssertEqual(first.title, "查看槽1 · CFexpress")
        XCTAssertEqual(second.title, "查看槽2 · SD")
        XCTAssertEqual(second.seconds(fallback: nil), 2400)
        XCTAssertEqual(second.slot?.remainingShots, 706)
        XCTAssertNotEqual(first.icon, second.icon)
        let removed = GH7WorkflowStorageSelection(cards: [cards[0], GH7CameraCardSlot(slot: 2, rawStatus: 0)], index: 2)
        XCTAssertFalse(removed.canSwitch)
        XCTAssertEqual(removed.slot?.slot, 1)
        XCTAssertEqual(removed.note, "槽2 空")
    }

}
