import CoreGraphics
import Combine
import Foundation
import GH7TetherCore
import ImageIO
import XCTest
@testable import GH7MacControlKit
@testable import GH7ControlPresentation

private enum Fixtures {
    static func data(_ request: Int, run: String = "45B499CB-5141-4FE0-82D1-A1AF1C277E51") throws -> Data {
        var repo = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repo.deleteLastPathComponent() }
        return try Data(contentsOf: repo.appendingPathComponent(
            "Docs/GH7_TETHER_M4_CONTROL_2026-11-27/evidence/\(run)/request-\(request)-inData.bin"))
    }
}

final class GH7ControlProtocolTests: XCTestCase {
    func testCapabilityParserReadsEachRetainedGH7Table() throws {
        let expectations: [(Int, UInt32, [(GH7ControlParameter, UInt32, Int)])] = [
            (15, 0x02000020, [(.iso, 320, 18)]),
            (17, 0x02000030, [(.shutterSpeed, 30_000, 0), (.shutterAngle, 18_000, 14)]),
            (19, 0x02000040, [(.aperture, 28, 85)]),
            (21, 0x02000050, [(.whiteBalance, 0x8011, 15), (.colorTemperature, 5600, 76)])
        ]
        for (request, tag, parameters) in expectations {
            let values = try GH7CapabilityParser.parse(Fixtures.data(request), expectedMainTag: tag)
            XCTAssertEqual(Set(values.keys), Set(parameters.map { $0.0 }))
            for (key, current, count) in parameters {
                XCTAssertEqual(values[key]?.current, current)
                XCTAssertEqual(values[key]?.choices.count, count)
            }
        }
        let iso = try GH7CapabilityParser.parse(Fixtures.data(15), expectedMainTag: 0x02000020)[.iso]
        XCTAssertEqual(iso?.choices.first, UInt32.max)
        XCTAssertEqual(iso?.choices.last, 12_800)
        XCTAssertEqual(GH7ControlParameter.iso.label(UInt32.max), "AUTO")
        XCTAssertEqual(GH7ControlParameter.shutterAngle.label(18_000), "180.0°")
        XCTAssertEqual(GH7ControlParameter.aperture.label(28), "F2.8")
        XCTAssertEqual(GH7ControlParameter.aperture.label(220), "F22.0")
        XCTAssertEqual(GH7ControlParameter.whiteBalance.label(0x8011), "色温K2")
        XCTAssertEqual(GH7ControlParameter.whiteBalance.label(0xdead), "0xDEAD")
        XCTAssertEqual(GH7ControlParameter.colorTemperature.label(5600), "5600K")
    }

    func testCapabilityParserRejectsTruncationAndInconsistentNestedCounts() throws {
        let data = try Fixtures.data(15)
        XCTAssertThrowsError(try GH7CapabilityParser.parse(data.dropLast(), expectedMainTag: 0x02000020))
        XCTAssertThrowsError(try GH7CapabilityParser.parse(data + Data([0]), expectedMainTag: 0x02000020))
        XCTAssertThrowsError(try GH7CapabilityParser.parse(data, expectedMainTag: 0x02000030))
        for offset in [20, 24, 48, 52, 60, 80, 84, 92] {
            var bad = data
            bad[offset] = 0xff
            XCTAssertThrowsError(try GH7CapabilityParser.parse(bad, expectedMainTag: 0x02000020), "offset \(offset)")
        }
    }

    func testLiveParameterAndBodyTLVFixtures() throws {
        let iso = try GH7LiveStateParser.parameters(Fixtures.data(7))
        let shutter = try GH7LiveStateParser.parameters(Fixtures.data(8))
        let aperture = try GH7LiveStateParser.parameters(Fixtures.data(9))
        let wb = try GH7LiveStateParser.parameters(Fixtures.data(10))
        XCTAssertEqual(iso, [.iso: 320])
        XCTAssertEqual(shutter, [.shutterSpeed: 30_000, .shutterAngle: 18_000])
        XCTAssertEqual(aperture, [.aperture: 28])
        XCTAssertEqual(wb, [.whiteBalance: 0x8011, .colorTemperature: 5600])
        let status = try GH7LiveStateParser.body(Fixtures.data(11))
        XCTAssertEqual(status.remainingRaw, 6660)
        XCTAssertEqual(status.stateRaw, 0)
        XCTAssertEqual(status.elapsedRaw, 0)
        XCTAssertEqual(try GH7LiveStateParser.body(Fixtures.data(13)).focusBar, 0)
        XCTAssertThrowsError(try GH7LiveStateParser.parameters(Fixtures.data(7) + Fixtures.data(7)))
        XCTAssertThrowsError(try GH7LiveStateParser.body(Fixtures.data(13).dropLast()))
    }

    func testControlBuilderProducesRawLittleEndianTLVAndCorrectOpcodes() throws {
        let writes: [(GH7ControlParameter, UInt32, [UInt8])] = [
            (.iso, UInt32.max, [0x21,0,0,2,4,0,0,0,255,255,255,255]),
            (.shutterSpeed, 30_000, [0x31,0,0,2,4,0,0,0,0x30,0x75,0,0]),
            (.shutterAngle, 18_000, [0x34,0,0,2,2,0,0,0,0x50,0x46]),
            (.aperture, 28, [0x41,0,0,2,2,0,0,0,28,0]),
            (.whiteBalance, 0x8011, [0x51,0,0,2,2,0,0,0,0x11,0x80]),
            (.colorTemperature, 5600, [0x52,0,0,2,2,0,0,0,0xe0,0x15])
        ]
        for (parameter, value, bytes) in writes {
            let command = try GH7ControlCommandBuilder.write(parameter, value: value)
            XCTAssertEqual(command.opcode, 0x9403)
            XCTAssertEqual(command.parameters, [parameter.rawValue])
            XCTAssertEqual(command.outData, Data(bytes))
        }
        XCTAssertThrowsError(try GH7ControlCommandBuilder.write(.aperture, value: 0x10000))
        XCTAssertEqual(try GH7ControlCommandBuilder.menu(open: true).outData, Data([0x21,0,0,9,0,0,0,0]))
        XCTAssertEqual(try GH7ControlCommandBuilder.menu(open: false).outData, Data([0x22,0,0,9,0,0,0,0]))
        for (down, opcodeTag, tagByte) in [(true, UInt32(0x09000023), UInt8(0x23)), (false, 0x09000024, 0x24)] {
            let command = try GH7ControlCommandBuilder.touch(down: down, x: 480, y: 320)
            XCTAssertEqual(command.opcode, 0x9416)
            XCTAssertEqual(command.parameters, [opcodeTag])
            XCTAssertEqual(command.outData, Data([tagByte,0,0,9,4,0,0,0,0xe0,1,0x40,1]))
        }
        for direction in FocusDrive.allCases {
            let command = try GH7ControlCommandBuilder.focus(direction)
            XCTAssertEqual(command.opcode, 0x9416)
            XCTAssertEqual(command.parameters, [0x03010011])
            XCTAssertEqual(command.outData, Data([0x11,0,1,3,2,0,0,0,UInt8(direction.rawValue),0]))
        }
        XCTAssertEqual(GH7ControlCommandBuilder.capturePhoto.opcode, 0x9404)
        XCTAssertEqual(GH7ControlCommandBuilder.capturePhoto.parameters, [0x03000011])
        XCTAssertNil(GH7ControlCommandBuilder.capturePhoto.outData)
        XCTAssertEqual(GH7ControlCommandBuilder.startRecording.opcode, 0x940c)
        XCTAssertEqual(GH7ControlCommandBuilder.startRecording.parameters, [0x07000011])
        XCTAssertEqual(GH7ControlCommandBuilder.stopRecording.parameters, [0x07000012, 1])
    }

    func testBatteryBranchesSentinelBoundsAndMissingTag() throws {
        let recipe = GH7ControlCommandBuilder.battery
        XCTAssertEqual(recipe.opcode, 0x9414)
        XCTAssertEqual(recipe.parameters, [0x16000010])
        XCTAssertTrue(recipe.isReadOnly)
        func payload(_ selector: UInt8, _ a: [UInt8], _ b: [UInt8]) throws -> Data {
            try PTPCodec.tlv(tag: 0x16000011, value: Data([0, 0, selector, 0] + a + b))
        }
        XCTAssertEqual(try GH7LiveStateParser.battery(payload(0, [82, 0], [0xff, 0xff])), 82)
        XCTAssertEqual(try GH7LiveStateParser.battery(payload(1, [0xff, 0xff], [18, 0])), 18)
        XCTAssertEqual(try GH7LiveStateParser.battery(payload(0, [0, 0], [18, 0])), 0)
        XCTAssertNil(try GH7LiveStateParser.battery(payload(1, [82, 0], [0xff, 0xff])))
        XCTAssertNil(try GH7LiveStateParser.battery(payload(0, [101, 0], [18, 0])))
        XCTAssertNil(try GH7LiveStateParser.battery(Data()))
        XCTAssertNil(try GH7LiveStateParser.battery(PTPCodec.tlv(tag: 0x16000011, value: Data(repeating: 0, count: 7))))
    }

    func testDiscoveryKeepsBrowserStartedAcrossLeasesAndRestartsOnlyOncePerAttempt() {
        var discovery = GH7DiscoveryLease()
        let first = UUID(), second = UUID()
        XCTAssertFalse(discovery.startIfNeeded())
        XCTAssertTrue(discovery.acquire(first))
        XCTAssertFalse(discovery.acquire(second))
        XCTAssertTrue(discovery.startIfNeeded())
        XCTAssertFalse(discovery.needsRestart(first, elapsed: 3.499, hasReadyCamera: false))
        XCTAssertFalse(discovery.needsRestart(first, elapsed: 3.5, hasReadyCamera: true))
        XCTAssertTrue(discovery.needsRestart(first, elapsed: 3.5, hasReadyCamera: false))
        XCTAssertFalse(discovery.needsRestart(first, elapsed: 7, hasReadyCamera: false))
        discovery.release(second)
        XCTAssertEqual(discovery.owner, first)
        discovery.release(first)
        XCTAssertTrue(discovery.acquire(second))
        XCTAssertFalse(discovery.startIfNeeded(), "A successful close must not destroy the browser.")
        XCTAssertTrue(discovery.needsRestart(second, elapsed: 3.5, hasReadyCamera: false))
        discovery.release(second)
        XCTAssertTrue(discovery.started)
        XCTAssertNil(discovery.owner)
    }

    func testAutofocusCommandsUseExactVendorOpcodesAndLittleEndianTLV() throws {
        let touch = try GH7ControlCommandBuilder.touchAF(x: 480, y: 999)
        XCTAssertEqual(touch.opcode, 0x9416)
        XCTAssertEqual(touch.parameters, [0x03000026])
        XCTAssertEqual(touch.outData, Data([0x26, 0, 0, 3, 6, 0, 0, 0, 0xe0, 1, 0xe7, 3, 0, 0]))

        let start = try GH7ControlCommandBuilder.afAreaStart(x: 480, y: 999)
        XCTAssertEqual(start.opcode, 0x9416)
        XCTAssertEqual(start.parameters, [0x030000a1])
        XCTAssertEqual(start.outData, Data([0xa1, 0, 0, 3, 4, 0, 0, 0, 0xe0, 1, 0xe7, 3]))

        let end = try GH7ControlCommandBuilder.afAreaEnd()
        XCTAssertEqual(end.opcode, 0x9416)
        XCTAssertEqual(end.parameters, [0x030000a4])
        XCTAssertEqual(end.outData, Data([0xa4, 0, 0, 3, 0, 0, 0, 0]))

        let afOn = GH7ControlCommandBuilder.afOneshot
        XCTAssertEqual(afOn.opcode, 0x9405)
        XCTAssertEqual(afOn.parameters, [0x03000024])
        XCTAssertNil(afOn.outData)
        XCTAssertTrue([touch, start, end, afOn].allSatisfy { !$0.isReadOnly })
        XCTAssertThrowsError(try GH7ControlCommandBuilder.touchAF(x: 1000, y: 0))
        XCTAssertThrowsError(try GH7ControlCommandBuilder.afAreaStart(x: 0, y: 1000))
    }

    func testPreviewClickRoutesMenuAutofocusAndDialDismissal() {
        let point = GH7TouchPoint(x: 123, y: 624)
        let dial = CinemaPanel.dial(.iso)
        let menu = CinemaPreviewTap.route(streaming: true, menuIsOpen: true, panel: dial, point: point)
        if case let .touch(mapped)? = menu.controlAction { XCTAssertEqual(mapped, point) }
        else { XCTFail("菜单内点击应提交菜单触控") }
        let focus = CinemaPreviewTap.route(streaming: true, menuIsOpen: false, panel: .focus, point: point)
        if case let .touchAF(mapped)? = focus.controlAction { XCTAssertEqual(mapped, point) }
        else { XCTFail("取景点击应提交 Touch AF") }
        let dismiss = CinemaPreviewTap.route(streaming: true, menuIsOpen: false, panel: dial, point: point)
        XCTAssertEqual(dismiss, .dismissDial)
        XCTAssertNil(dismiss.controlAction)
        XCTAssertEqual(CinemaPreviewTap.route(streaming: true, menuIsOpen: false, panel: dial, point: nil),
                       .dismissDial)
        XCTAssertEqual(CinemaPreviewTap.route(streaming: true, menuIsOpen: false, panel: nil, point: nil), .none)
        XCTAssertEqual(CinemaPreviewTap.route(streaming: false, menuIsOpen: false, panel: nil, point: point), .none)
        XCTAssertEqual(CinemaShortcut(characters: "a", shift: false, usesSystemModifier: false), .afOneshot)
        XCTAssertNil(CinemaShortcut(characters: "a", shift: false, usesSystemModifier: true))
    }

    func testLetterboxMappingUsesNormalizedMenuCoordinates() {
        let view = CGSize(width: 1200, height: 600)
        let menu = CGSize(width: 960, height: 640)
        XCTAssertEqual(GH7TouchCoordinates.imageRect(in: view, image: menu), CGRect(x: 150, y: 0, width: 900, height: 600))
        XCTAssertNil(GH7TouchCoordinates.map(CGPoint(x: 149, y: 300), view: view, image: menu))
        XCTAssertNil(GH7TouchCoordinates.map(CGPoint(x: 1050, y: 300), view: view, image: menu))
        XCTAssertEqual(GH7TouchCoordinates.map(CGPoint(x: 600, y: 300), view: view, image: menu),
                       GH7TouchPoint(x: 500, y: 500))
        XCTAssertEqual(GH7TouchCoordinates.map(CGPoint(x: 1049.99, y: 599.99), view: view, image: menu),
                       GH7TouchPoint(x: 999, y: 999))
        let preview = CGSize(width: 640, height: 360)
        XCTAssertNil(GH7TouchCoordinates.map(CGPoint(x: 320, y: 20), view: CGSize(width: 640, height: 600),
                                             image: preview))
    }

    func testMenuTargetsUseCalibratedThousandUnitYRange() throws {
        let view = CGSize(width: 1328, height: 996)
        let menu = CGSize(width: 960, height: 640)
        // Coordinates relative to the screenshot's preview container. The result is
        // independent of the Retina scale; integer rounding may differ by one unit.
        for (point, wire) in [
            (CGPoint(x: 92, y: 444), GH7TouchPoint(x: 69, y: 439)),
            (CGPoint(x: 93, y: 340), GH7TouchPoint(x: 70, y: 321)),
            (CGPoint(x: 93, y: 661), GH7TouchPoint(x: 70, y: 683)),
        ] {
            let mapped = try XCTUnwrap(GH7TouchCoordinates.map(point, view: view, image: menu))
            XCTAssertLessThanOrEqual(abs(Int(mapped.x) - Int(wire.x)), 1)
            XCTAssertLessThanOrEqual(abs(Int(mapped.y) - Int(wire.y)), 1)
        }
    }
}

@MainActor final class SessionMock: GH7ControlTransport, GH7MacFlowEventSource {
    struct Call {
        let request: GH7CommandRecipe
        let at: Double
        let cleanup: Bool
    }
    var isFullyClosed = true
    var canContinueAfterRejection: Bool { !isFullyClosed && !undrained && outstanding == 0 }
    var calls: [Call] = []
    var time = 0.0
    var outstanding = 0
    var maximumOutstanding = 0
    var frames = 0
    var frameToHold: Int?
    var heldFrame: CheckedContinuation<Void, Never>?
    var previewFailure: (error: GH7CameraError, transportClosed: Bool)?
    var holdClose = false
    var heldClose: CheckedContinuation<Void, Never>?
    var closeCalls = 0
    var openCalls = 0
    var echoesISOAdjustments = false
    private var adjustedISO: UInt32?
    var movieCapturePayload: Data?
    var cinemaFocusMode: UInt16?
    var cinemaFocusResponse: UInt16 = 0x2001
    var holdCinemaFocus = false
    var heldCinemaFocus: CheckedContinuation<Void, Never>?
    var statusOverride: Data?
    var batteryPayload = Data()
    var batteryCode: UInt16 = 0x2001
    var failedFocus = false
    var stopRecordResponse: UInt16 = 0x2001
    var flowStopRecordResponse: UInt16 = 0x2001
    var flowClipInfo = Data()
    var onPTPEvent: ((Data) -> Void)?
    var autofocusResponses: [UInt32: UInt16] = [:]
    var videoMagnifyResponse: UInt16 = 0x2001
    var videoRatioResponse: UInt16 = 0x2001
    var setupPayload = Data()
    var setupWriteResponse: UInt16 = 0x201d
    var failedAutofocusTag: UInt32?
    var holdAutofocusTag: UInt32?
    var heldAutofocus: CheckedContinuation<Void, Never>?
    var focusAcknowledgementDelay = 0.0
    var failTouchDown = false
    var captureResponse: UInt16 = 0x2001
    var focusResponse: UInt16 = 0x2001
    var touchDownResponse: UInt16 = 0x2001
    var touchUpResponse: UInt16 = 0x2001
    var menuCloseResponse: UInt16 = 0x2001
    var menuOpenResponse: UInt16 = 0x2001
    var opticalEndResponses: [UInt32: UInt16] = [:]
    var holdFrameAfterMenuClose = false
    var recordingSwitchWaits: [Double] = []
    private var recordingFrameNotBefore: Double?
    private var recordingBufferRestarted = false
    var recordingBufferReady: Bool {
        guard let readyAt = recordingFrameNotBefore else { return false }
        return recordingBufferRestarted && time >= readyAt
    }
    var frameWaitResponses: [UInt16] = []
    var monitorOnResponse: UInt16 = 0x2001
    var frameReplyDelay = 0.0
    var menuFrame: Data?
    var previewFrame: Data?
    var qualityListPayload: Data?
    var recordingFormatPayload: Data?
    var recordingFormatResponse: UInt16 = 0x2005
    var recordingCapabilityPayload: Data?
    var recordingFilterPayload: Data?
    var recordingFilterCapabilityPayload: Data?
    var recordingTargetPayloads: [UInt16: (status: Data, capability: Data)] = [:]
    var recordingSetCodes: [UInt32: UInt16] = [:]
    var qualityCurrentPayload: Data?
    var qualitySetResponses: [UInt16] = []
    var holdQualitySet = false
    var heldQualitySet: CheckedContinuation<Void, Never>?
    var failOpen = false
    var busyFramesAfterCapture = 0
    var cardFixture = false
    var cardPayloads: [UInt32: Data] = [:]
    var cardRAWPhoto = false
    var refuseStandardBlocks = false
    var holdCardBlock = false
    var heldCardBlock: CheckedContinuation<Void, Never>?
    var cardSize: UInt32 = 2_097_152 + 32
    private var busyFramesRemaining = 0
    private(set) var busyFrameTimes: [Double] = []
    private(set) var firstImageAfterBusyAt: Double?
    var undrained = false
    var identity = try! Fixtures.data(1)

    func open() async throws {
        openCalls += 1
        isFullyClosed = false
        if failOpen { throw GH7CameraError.transport("synthetic open failure") }
    }
    func wait(_ seconds: Double) async {
        time += seconds
        await Task.yield()
    }
    func drain() async throws {
        if undrained || outstanding > 0 { throw GH7CameraError.drainTimeout }
    }
    func send(_ recipe: GH7CommandRecipe, transactionID: UInt32, cleanup: Bool,
              shouldStop: () -> Bool) async throws -> PTPTransportReply {
        if !cleanup && shouldStop() { throw CancellationError() }
        XCTAssertFalse(isFullyClosed)
        XCTAssertFalse(undrained)
        calls.append(Call(request: recipe, at: time, cleanup: cleanup))
        outstanding += 1
        maximumOutstanding = max(maximumOutstanding, outstanding)
        defer { outstanding -= 1 }
        await Task.yield()
        let data: Data
        var code: UInt16 = 0x2001
        var responseParameters: [UInt32] = []
        switch recipe.opcode {
        case 0x1004 where cardFixture: data = cardIDList([0x10000, 0x20000])
        case 0x1006 where cardFixture:
            let counts: [UInt32: UInt32] = [0x10001: 1, 0x20001: 1, .max: 2]
            if let count = counts[recipe.parameters[0]] { responseParameters = [count] }
            else { code = 0x2013 }
            data = Data()
        case 0x1007 where cardFixture:
            data = cardIDList(recipe.parameters[0] == .max ? [21, 20] : [recipe.parameters[0] == 0x10001 ? 20 : 21])
        case 0x1008 where cardFixture:
            let handle = recipe.parameters[0]
            data = cardObjectInfo(handle: handle, size: cardPayloads[handle].map { UInt32($0.count) } ?? cardSize,
                                  raw: cardRAWPhoto && handle == 20)
        case 0x101b where cardFixture, 0x9112 where cardFixture:
            if holdCardBlock { await withCheckedContinuation { heldCardBlock = $0 } }
            code = recipe.opcode == 0x101b && refuseStandardBlocks ? 0x2005 : 0x2001
            let count = Int(recipe.parameters.last!)
            if code == 0x2001, let bytes = cardPayloads[recipe.parameters[0]] {
                let offset = UInt64(recipe.parameters[1]) |
                    (recipe.opcode == 0x9112 ? UInt64(recipe.parameters[2]) << 32 : 0)
                data = offset < UInt64(bytes.count) ? Data(bytes.dropFirst(Int(offset)).prefix(count)) : Data()
            } else {
                data = code == 0x2001 ? Data(repeating: 0x41, count: count) : Data()
            }
        case 0x1001: data = identity
        case 0x9706:
            frames += 1
            if frames == frameToHold { await withCheckedContinuation { heldFrame = $0 } }
            if let previewFailure {
                isFullyClosed = previewFailure.transportClosed
                throw previewFailure.error
            }
            time += frameReplyDelay
            if recordingFrameNotBefore != nil, !recordingBufferReady {
                code = 0x2015
                data = Data()
            } else if !frameWaitResponses.isEmpty {
                code = frameWaitResponses.removeFirst()
                data = Data()
            } else if busyFramesRemaining > 0 {
                busyFramesRemaining -= 1
                busyFrameTimes.append(time)
                code = 0x2019
                data = Data()
            } else {
                if !busyFrameTimes.isEmpty, firstImageAfterBusyAt == nil { firstImageAfterBusyAt = time }
                data = try menuFrame ?? previewFrame ?? Fixtures.data(6)
            }
        case 0x9705 where recipe.parameters == [0x800500f1] && recordingFrameNotBefore != nil && !cleanup:
            code = 0x201d
            data = Data()
        case 0x9705 where recipe.parameters == [0x800500f0]:
            if recordingFrameNotBefore != nil {
                let tail = calls.suffix(4).map { $0.request.parameters }
                if tail == [[0x0d000011], [0x800500f1], [0x0d000010], [0x800500f0]] {
                    recordingBufferRestarted = true
                }
            }
            code = monitorOnResponse
            data = Data()
        case 0x9403 where echoesISOAdjustments && recipe.parameters == [GH7ControlParameter.iso.rawValue]:
            adjustedISO = try recipe.outData.map { try PTPCodec.uint32($0, at: 8) }
            data = Data()
        case 0x9402 where recipe == GH7ControlCommandBuilder.read(.iso) && adjustedISO != nil:
            var payload = Data()
            PTPCodec.append(adjustedISO!, to: &payload)
            data = try PTPCodec.tlv(tag: GH7ControlParameter.iso.rawValue, value: payload)
        case 0x9402 where recipe.parameters == [0x02000070] && cinemaFocusMode != nil:
            var bytes = Data()
            PTPCodec.append(cinemaFocusMode ?? 4, to: &bytes)
            data = try PTPCodec.tlv(tag: 0x02000071, value: bytes)
        case 0x9416 where recipe.parameters == [0x03010031] || recipe.parameters == [0x03010032]:
            if holdCinemaFocus {
                holdCinemaFocus = false
                await withCheckedContinuation { heldCinemaFocus = $0 }
            }
            code = cinemaFocusResponse
            data = Data()
        case 0x9402 where ![0x02000020, 0x02000030, 0x02000040, 0x02000050].contains(recipe.parameters.first ?? 0):
            code = 0x2005
            data = Data()
        case 0x9402:
            let offset = Int((recipe.parameters[0] >> 4) & 0xf) - 2
            data = try Fixtures.data(7 + offset)
        case 0x9414 where recipe == GH7ControlCommandBuilder.liveViewQualityList:
            code = qualityListPayload == nil ? 0x2005 : 0x2001
            data = qualityListPayload ?? Data()
        case 0x9414 where recipe == GH7ControlCommandBuilder.liveViewQualityCurrent:
            code = qualityCurrentPayload == nil ? 0x2005 : 0x2001
            data = qualityCurrentPayload ?? Data()
        case 0x9408 where recipe == GH7ControlCommandBuilder.recordingFormat:
            code = recordingFormatResponse
            data = recordingFormatPayload ?? Data()
        case 0x9408 where recipe == GH7ControlCommandBuilder.recordingFilterStatus:
            code = recordingFilterPayload == nil ? 0x2005 : 0x2001
            data = recordingFilterPayload ?? Data()
        case 0x9108 where recipe == GH7ControlCommandBuilder.recordingFormatCapability:
            code = recordingCapabilityPayload == nil ? 0x2005 : 0x2001
            data = recordingCapabilityPayload ?? Data()
        case 0x9108 where recipe == GH7ControlCommandBuilder.recordingFilterCapability:
            code = recordingFilterCapabilityPayload == nil ? 0x2005 : 0x2001
            data = recordingFilterCapabilityPayload ?? Data()
        case 0x9409:
            let tag = try XCTUnwrap(recipe.parameters.first)
            code = recordingSetCodes[tag] ?? 0x2001
            data = Data()
            if code == 0x2001 {
                if !recordingSwitchWaits.isEmpty {
                    recordingFrameNotBefore = time + recordingSwitchWaits.removeFirst()
                    recordingBufferRestarted = false
                }
                let value = try XCTUnwrap(VendorTLV.parseAll(XCTUnwrap(recipe.outData)).first?.value)
                switch tag {
                case 0x06000014:
                    if let target = recordingTargetPayloads[try PTPCodec.uint16(value, at: 0)] {
                        recordingFormatPayload = target.status
                        recordingCapabilityPayload = target.capability
                    }
                case 0x06000013:
                    recordingFormatPayload = try replaceRecordingValue(recordingFormatPayload, tag: tag, value: value)
                case 0x06000031:
                    recordingFilterPayload = try replaceRecordingValue(recordingFilterPayload, tag: tag, value: value)
                default: XCTFail("Unexpected recording write")
                }
            }
        case 0x940a where recipe.parameters == [0x08000010]:
            data = setupPayload
        case 0x940b where recipe.parameters == [0x08000018]:
            code = setupWriteResponse
            data = Data()
        case 0x9415 where recipe.parameters == [0x51000021]:
            data = Data()
        case 0x9415:
            if holdQualitySet { await withCheckedContinuation { heldQualitySet = $0 } }
            code = qualitySetResponses.isEmpty ? 0x2001 : qualitySetResponses.removeFirst()
            if code == 0x2001 { qualityCurrentPayload = recipe.outData }
            data = Data()
        case 0x9414 where recipe.parameters == [0x16000010]:
            code = batteryCode
            data = batteryPayload
        case 0x9414 where recipe.parameters == [0x12000010]:
            data = try statusOverride ?? Fixtures.data(11)
        case 0x9414:
            data = try Fixtures.data(13)
        case 0x9108 where ![0x02000020, 0x02000030, 0x02000040, 0x02000050].contains(recipe.parameters.first ?? 0):
            code = 0x2005
            data = Data()
        case 0x9108:
            let offset = Int((recipe.parameters[0] >> 4) & 0xf) - 2
            data = try Fixtures.data(15 + offset * 2)
        case 0x9404:
            code = captureResponse
            if code == 0x2001 {
                busyFramesRemaining = busyFramesAfterCapture
                if let payload = movieCapturePayload { statusOverride = payload }
            }
            data = Data()
        case 0x9416 where recipe.parameters == [0x09000023]:
            if failTouchDown { throw GH7CameraError.transport("synthetic touch-down error") }
            code = touchDownResponse
            data = Data()
        case 0x9416 where recipe.parameters == [0x09000024]:
            code = touchUpResponse
            data = Data()
        case 0x9416 where recipe.parameters == [0x09000021]:
            code = menuOpenResponse
            data = Data()
        case 0x9416 where [0x030000d6, 0x03000054, 0x030000d5].contains(recipe.parameters.first ?? 0):
            code = opticalEndResponses[recipe.parameters[0]] ?? 0x2001
            data = Data()
        case 0x9416 where recipe.parameters == [0x09000022]:
            code = menuCloseResponse
            if holdFrameAfterMenuClose { frameToHold = frames + 1 }
            data = Data()
        case 0x9416 where recipe.parameters == [0x030000d2]:
            code = videoRatioResponse
            data = Data()
        case 0x9416 where recipe.parameters == [0x030000d1]:
            code = videoMagnifyResponse
            data = Data()
        case 0x9416 where [0x03000026, 0x030000a1, 0x030000a4].contains(recipe.parameters.first ?? 0),
             0x9405 where recipe.parameters == [0x03000024]:
            let tag = recipe.parameters[0]
            if tag == failedAutofocusTag { throw GH7CameraError.transport("synthetic autofocus transport error") }
            if tag == holdAutofocusTag { await withCheckedContinuation { heldAutofocus = $0 } }
            code = autofocusResponses[tag] ?? 0x2001
            data = Data()
        case 0x9416 where recipe == (try? GH7ControlCommandBuilder.focus(.nearSlow)):
            if failedFocus {
                undrained = true
                throw GH7CameraError.timeout
            }
            time += focusAcknowledgementDelay
            code = focusResponse
            data = Data()
        case 0x940c where recipe == GH7ControlCommandBuilder.stopRecording:
            code = stopRecordResponse
            data = Data()
        case 0x940c where recipe == GH7FlowPlaybackCommand.recordStop:
            code = flowStopRecordResponse
            data = Data()
        case 0x9901:
            data = flowClipInfo
        case 0x9906, 0x9907:
            code = 0x2019
            data = Data()
        default: data = Data()
        }
        var response = Data()
        PTPCodec.append(UInt32(12 + 4 * responseParameters.count), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response)
        PTPCodec.append(transactionID, to: &response)
        for word in responseParameters { PTPCodec.append(word, to: &response) }
        return PTPTransportReply(inData: data, responseData: response)
    }
    func close() async throws {
        try await drain()
        closeCalls += 1
        if holdClose { await withCheckedContinuation { heldClose = $0 } }
        isFullyClosed = true
    }
    func releaseFrame() {
        heldFrame?.resume()
        heldFrame = nil
    }
    func releaseCinemaFocus() {
        heldCinemaFocus?.resume()
        heldCinemaFocus = nil
    }
    func releaseClose() {
        heldClose?.resume()
        heldClose = nil
    }
}

@MainActor final class GH7ControlSessionTests: XCTestCase {
    private func setup(_ mock: SessionMock, preferences: GH7CinemaFocusPreferences? = nil) -> (GH7MacControlSession, URL) {
        let suite = "GH7ControlSessionTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gh7-control-test-\(UUID())")
        let playback = GH7FlowPlayback(legacyLibraryDirectory: output.appendingPathComponent("clips"))
        return (GH7MacControlSession(makeTransport: { mock }, logRoot: { output },
                                     cardCacheRoot: { output.appendingPathComponent("cache") },
                                     flowPlayback: playback,
                                     cinemaFocusPreferences: preferences ?? GH7CinemaFocusPreferences(defaults: defaults),
                                     now: { mock.time }, sleep: { await mock.wait($0) }), output)
    }

    private func until(_ description: String, condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < end else { throw GH7CameraError.transport("等待测试状态超时：\(description)") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func testStartupDoesNotConstructADeviceOrCreateLogsBeforeConnect() {
        var constructions = 0
        let session = GH7MacControlSession(makeTransport: {
            constructions += 1
            return SessionMock()
        }, logRoot: { throw CocoaError(.fileWriteUnknown) })
        XCTAssertEqual(constructions, 0)
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertNil(session.logURL)
        XCTAssertTrue(session.canExit)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.transportInstances, 0)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.hardwareRequests, 0)
        XCTAssertEqual(GH7MacControlSession.offlineBrowserInstances, 0)
    }

    func testColdStartControlPriorityAndCleanDisconnectUseOneFlight() async throws {
        let mock = SessionMock()
        mock.frameToHold = 2
        mock.holdClose = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("第二帧在途") { mock.heldFrame != nil }
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(session.parameters[.whiteBalance], 0x8011)
        XCTAssertEqual(session.capabilities[.shutterAngle]?.choices.count, 14)
        XCTAssertEqual(mock.calls.prefix(28).map(\.request.opcode),
            [0x1001, 0x9102, 0x9412, 0x9705, 0x9414, 0x9414, 0x9412, 0x9705, 0x9706, 0x9402, 0x9402, 0x9402, 0x9402, 0x9414,
             0x9107, 0x9108, 0x9107, 0x9108, 0x9107, 0x9108, 0x9107, 0x9108, 0x9414, 0x9414, 0x9408, 0x9108, 0x9408, 0x9108])
        XCTAssertEqual(mock.calls[4].request, GH7ControlCommandBuilder.liveViewQualityList)
        XCTAssertEqual(mock.calls[5].request, GH7ControlCommandBuilder.liveViewQualityCurrent)
        XCTAssertEqual(mock.calls[23].request, GH7ControlCommandBuilder.battery)
        XCTAssertEqual(mock.calls[24].request, GH7ControlCommandBuilder.recordingFormat)
        XCTAssertNil(session.recordingFormat)
        XCTAssertEqual(mock.calls[4].at - mock.calls[3].at, 0.250, accuracy: 0.000001)
        XCTAssertEqual(mock.calls[6].at - mock.calls[5].at, 0.250, accuracy: 0.000001)
        XCTAssertEqual(mock.calls[7].request.parameters, [0x800500f0])
        XCTAssertEqual(mock.calls[8].at - mock.calls[7].at, 0.426, accuracy: 0.000001)

        let before = mock.calls.count
        let point = GH7TouchPoint(x: 480, y: 320)
        for action in [GH7ControlAction.write(.iso, 400), .menu(true), .touch(point), .menu(false),
                       .focus(.nearSlow), .capturePhoto, .record(true), .record(false)] {
            session.enqueue(action)
        }
        await Task.yield()
        XCTAssertEqual(mock.calls.count, before)
        mock.releaseFrame()
        try await until("控制队列完成") { mock.calls.contains { $0.request == GH7ControlCommandBuilder.stopRecording } }
        let actions = Array(mock.calls.dropFirst(before).prefix(13))
        XCTAssertEqual(actions.map(\.request.opcode), [0x9403, 0x9402, 0x9416, 0x9416, 0x9416, 0x9706, 0x9416, 0x9416, 0x9416, 0x9404, 0x9414, 0x940c, 0x940c])
        XCTAssertEqual(actions[3].request, try GH7ControlCommandBuilder.touch(down: true, x: 480, y: 320))
        XCTAssertEqual(actions[4].request, try GH7ControlCommandBuilder.touch(down: false, x: 480, y: 320))
        XCTAssertEqual(actions[4].at - actions[3].at, 0.080, accuracy: 0.000001)
        XCTAssertEqual(actions[8].request, try GH7ControlCommandBuilder.focus(.stop))
        XCTAssertEqual(actions[8].at - actions[7].at, 0.250, accuracy: 0.000001)

        session.disconnect()
        try await until("原生关闭确认待返回") { mock.heldClose != nil }
        XCTAssertFalse(session.canExit)
        let tail = Array(mock.calls.suffix(2))
        XCTAssertEqual(tail.map(\.request.opcode), [0x9412, 0x9705])
        XCTAssertTrue(tail.allSatisfy(\.cleanup))
        mock.releaseClose()
        try await until("会话关闭") { session.canExit }
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        XCTAssertEqual(mock.closeCalls, 1)

        let log = try String(contentsOf: XCTUnwrap(session.logURL), encoding: .utf8)
        let lines = try log.split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        let write = try XCTUnwrap(lines.first { $0["opcode"] as? String == "0x9403" })
        XCTAssertEqual(write["outHex"] as? String, "210000020400000090010000")
        XCTAssertEqual(write["responseCode"] as? String, "0x2001")
        XCTAssertNotNil(write["elapsedMilliseconds"])
        XCTAssertTrue(lines.contains { $0["operation"] as? String == "会话已关闭" })
        XCTAssertFalse(log.contains("inData"))
    }

    func testUnplugIsSilentAndAnUnexpectedDisconnectShowsCableGuidance() async throws {
        let cases: [(error: GH7CameraError, transportClosed: Bool, warning: String?)] = [
            (.disconnected, true, nil),
            (.transport("synthetic connection failure"), false, "相机已断开，请检查数据线后重新连接。")
        ]
        for scenario in cases {
            let mock = SessionMock()
            mock.frameToHold = 2
            let (session, output) = setup(mock)
            defer {
                mock.releaseFrame()
                try? FileManager.default.removeItem(at: output)
            }
            session.connect()
            try await until("正常取景时第二帧在途") { mock.heldFrame != nil }
            XCTAssertEqual(session.phase, .streaming)

            mock.previewFailure = (scenario.error, scenario.transportClosed)
            mock.releaseFrame()
            try await until("断开已完成") { session.canExit }

            XCTAssertEqual(session.phase, .disconnected)
            XCTAssertEqual(session.lastError, scenario.warning)
            XCTAssertEqual(mock.closeCalls, scenario.transportClosed ? 0 : 1)
        }
    }

    func testQueuedDialWritesKeepOneLatestValueWithoutCrossingARefresh() async throws {
        let mock = SessionMock()
        mock.frameToHold = 2
        let (session, output) = setup(mock)
        defer {
            mock.releaseFrame()
            session.disconnect()
            try? FileManager.default.removeItem(at: output)
        }
        session.connect()
        try await until("拨轮队列等待取景事务") { mock.heldFrame != nil }
        let values = Array(try XCTUnwrap(session.capabilities[.shutterAngle]).choices.prefix(3))
        XCTAssertEqual(values.count, 3)
        guard values.count == 3 else { return }
        session.enqueue(.write(.shutterAngle, values[0]))
        session.enqueue(.write(.shutterAngle, values[1]))
        session.enqueue(.refresh)
        session.enqueue(.write(.shutterAngle, values[0]))
        session.enqueue(.write(.shutterAngle, values[2]))
        session.enqueue(.write(.iso, 400))
        mock.releaseFrame()
        let isoWrite = try GH7ControlCommandBuilder.write(.iso, value: 400)
        try await until("拨轮写入完成") { mock.calls.contains { $0.request == isoWrite } }
        XCTAssertEqual(mock.calls.map(\.request).filter { $0.opcode == 0x9403 }, [
            try GH7ControlCommandBuilder.write(.shutterAngle, value: values[1]),
            try GH7ControlCommandBuilder.write(.shutterAngle, value: values[2]),
            isoWrite
        ])
        session.disconnect()
        try await until("拨轮回归关闭完成") { session.canExit }
    }

    func testNonGH7IdentityBlocksVendorCommandsAndCloses() async throws {
        let mock = SessionMock()
        let expected = Data([0x44,0,0x43,0,0x2d,0,0x47,0,0x48,0,0x37,0])
        let match = try XCTUnwrap(mock.identity.range(of: expected))
        mock.identity[match.lowerBound + 6] = 0x58
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("不匹配设备关闭") { session.canExit }
        XCTAssertEqual(mock.calls.map(\.request.opcode), [0x1001])
        XCTAssertEqual(mock.closeCalls, 1)
        XCTAssertTrue(session.lastError?.contains("DC-GH7") == true)
    }

    func testFocusTimeoutRetainsPhysicalLeaseUntilDrainThenStopsFocusBeforeStream() async throws {
        let mock = SessionMock()
        mock.failedFocus = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.focus(.nearSlow))
        try await until("等待真实排空") { session.phase == .waitingForDrain }
        XCTAssertFalse(session.canExit)
        XCTAssertEqual(mock.closeCalls, 0)
        XCTAssertEqual(mock.calls.last?.request, try GH7ControlCommandBuilder.focus(.nearSlow))

        mock.undrained = false
        session.disconnect()
        try await until("迟到回调后的安全关闭") { session.canExit }
        XCTAssertEqual(mock.calls.suffix(3).map(\.request.opcode), [0x9416, 0x9412, 0x9705])
        XCTAssertEqual(mock.calls.suffix(3).first?.request, try GH7ControlCommandBuilder.focus(.stop))
        XCTAssertEqual(mock.closeCalls, 1)
    }

    func testDelayedFocusAcknowledgementDoesNotAddAnotherHold() async throws {
        let mock = SessionMock()
        mock.focusAcknowledgementDelay = 0.300
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        let drive = try GH7ControlCommandBuilder.focus(.nearSlow)
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        session.enqueue(.focus(.nearSlow))
        try await until("慢确认后立即停驱动") { mock.calls.contains { $0.request == stop } }
        let driveAt = try XCTUnwrap(mock.calls.first { $0.request == drive }?.at)
        let stopAt = try XCTUnwrap(mock.calls.first { $0.request == stop }?.at)
        XCTAssertEqual(stopAt - driveAt, 0.300, accuracy: 0.000001)
        session.disconnect()
        try await until("会话关闭") { session.canExit }
    }

    func testTouchDownTransportErrorClosesWithoutReleaseForUnconfirmedPress() async throws {
        let mock = SessionMock()
        mock.failTouchDown = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.touch(GH7TouchPoint(x: 42, y: 17)))
        try await until("触控失败后关闭") { session.canExit }
        let tail = Array(mock.calls.filter(\.cleanup))
        XCTAssertEqual(tail.map(\.request.opcode), [0x9412, 0x9705])
        XCTAssertTrue(tail.allSatisfy(\.cleanup))
        XCTAssertEqual(mock.closeCalls, 1)
    }

    private func telemetry(phase: UInt16, elapsed: UInt32) throws -> Data {
        var status = Data()
        PTPCodec.append(phase, to: &status)
        var time = Data()
        PTPCodec.append(elapsed, to: &time)
        return try PTPCodec.tlv(tag: 0x12000013, value: status) + PTPCodec.tlv(tag: 0x12000014, value: time)
    }

    func testPhotoInAngleModeImmediatelySynchronizesCameraRecording() async throws {
        let mock = SessionMock()
        mock.movieCapturePayload = try telemetry(phase: 2, elapsed: 7)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        XCTAssertNil(session.recordingStartedAt, "Idle elapsed=0 must not create a false REC.")
        session.enqueue(.capturePhoto)
        try await until("拍摄后收到机身状态") { session.bodyState.elapsedRaw == 7 }
        let capture = try XCTUnwrap(mock.calls.firstIndex { $0.request.opcode == 0x9404 })
        XCTAssertEqual(mock.calls.dropFirst(capture + 1).first?.request, GH7CommandRecipes.cameraStatus)
        let start = try XCTUnwrap(session.recordingStartedAt)
        XCTAssertEqual(Date().timeIntervalSince(start), 7, accuracy: 1)
        XCTAssertFalse(session.recordingStopConfirmed)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testExternalRecordingSentinelsHonorProtectionAndStopAfterwards() async throws {
        let mock = SessionMock()
        mock.statusOverride = try telemetry(phase: 1, elapsed: 0)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        XCTAssertNotNil(session.recordingStartedAt, "Movie status must count at 00:00 too.")
        let ack = mock.time
        mock.statusOverride = try telemetry(phase: 0, elapsed: UInt32.max - 1)
        try await until("短暂停止哨兵") { session.bodyState.elapsedRaw == UInt32.max - 1 }
        XCTAssertNotNil(session.recordingStartedAt)
        try await until("解除防抖后停止") { session.recordingStartedAt == nil }
        XCTAssertGreaterThanOrEqual(mock.time - ack, 2.4)
        XCTAssertTrue(session.recordingStopConfirmed)
        session.disconnect()
        try await until("断开完成") { session.canExit }
    }

    func testRecordActionsStartAndStopEvenWithStalePositiveElapsed() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }

        session.enqueue(.record(true))
        try await until("REC 起录") { session.recordingStartedAt != nil }
        XCTAssertFalse(session.recordingStopConfirmed)
        mock.statusOverride = try telemetry(phase: 2, elapsed: 2)
        session.enqueue(.record(false))
        try await until("REC 停录") { session.recordingStopConfirmed }
        try await until("已回读停录后的滞后计时") { session.bodyState.elapsedRaw == 2 }
        XCTAssertNil(session.recordingStartedAt, "A stale sample must not re-arm REC during the stop guard.")
        XCTAssertEqual(mock.calls.filter { $0.request.opcode == 0x940c }.map(\.request),
                       [GH7ControlCommandBuilder.startRecording, GH7ControlCommandBuilder.stopRecording])
        mock.statusOverride = try telemetry(phase: 0, elapsed: UInt32.max)
        session.disconnect()
        try await until("断开完成") { session.canExit }
    }

    func testStandbyWithStaleElapsedDoesNotTriggerFalseRecordingAndStop2002ClearsStuckRec() async throws {
        let mock = SessionMock()
        mock.statusOverride = try telemetry(phase: 0, elapsed: 15)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        XCTAssertNil(session.recordingStartedAt, "Standby stateRaw=0 with stale elapsed must never arm REC.")

        // Even if recordingStartedAt was set, a 0x2002 rejection on stopRecording must clear it cleanly.
        session.enqueue(.record(true))
        try await until("REC 起录") { session.recordingStartedAt != nil }
        mock.stopRecordResponse = 0x2002
        session.enqueue(.record(false))
        try await until("0x2002 自愈清零录像态") { session.recordingStartedAt == nil && session.recordingStopConfirmed }
        session.disconnect()
        try await until("断开完成") { session.canExit }
    }

    func testBatteryIsReadAtStartupAndRefusalOnTenSecondPollKeepsLastValue() async throws {
        let mock = SessionMock()
        mock.batteryPayload = try PTPCodec.tlv(tag: 0x16000011, value: Data([0, 0, 0, 0, 82, 0, 0xff, 0xff]))
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        XCTAssertEqual(session.bodyState.batteryPercent, 82)
        mock.batteryCode = 0x2019
        try await until("低频电量轮询") { mock.calls.filter { $0.request == GH7ControlCommandBuilder.battery }.count >= 2 }
        let battery = mock.calls.filter { $0.request == GH7ControlCommandBuilder.battery }
        XCTAssertGreaterThanOrEqual(battery[1].at - battery[0].at, 10)
        let frames = mock.frames
        try await until("拒绝后继续取景") { mock.frames > frames }
        XCTAssertEqual(session.bodyState.batteryPercent, 82)
        XCTAssertNil(session.lastError)
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("断开完成") { session.canExit }
    }

    func testTwoIndependentSessionsOnReusedAdapterStayExclusive() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        for _ in 0..<2 {
            session.connect()
            try await until("取景就绪") { session.phase == .streaming }
            session.disconnect()
            try await until("断开完成") { session.canExit }
        }
        XCTAssertEqual(mock.openCalls, 2)
        XCTAssertEqual(mock.closeCalls, 2)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        XCTAssertEqual(GH7MacControlSession.offlineBrowserInstances, 0)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.transportInstances, 0)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.hardwareRequests, 0)
    }

    func testRejectedCaptureKeepsPreviewAndAcceptsSuccessfulRecording() async throws {
        let mock = SessionMock()
        mock.captureResponse = 0x200f
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.capturePhoto)
        try await until("拍照拒绝") { session.lastError == GH7UserNotice.rejected(0x200f) || session.canExit }
        XCTAssertTrue(session.lastError == GH7UserNotice.unavailable)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        guard session.phase == .streaming else { return }

        let framesAfterRejection = mock.frames
        try await until("拒绝后继续取帧") { mock.frames > framesAfterRejection || session.canExit }
        XCTAssertGreaterThan(mock.frames, framesAfterRejection)
        XCTAssertTrue(session.lastError == GH7UserNotice.rejected(0x200f))
        session.enqueue(.record(true))
        try await until("后续控制成功") { session.recordingStartedAt != nil || session.canExit }
        XCTAssertNotNil(session.recordingStartedAt)
        XCTAssertNil(session.lastError)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testManualFocusRefusalLeavesPreviewRunningAndExplainsHowToRecover() async throws {
        let mock = SessionMock()
        mock.focusResponse = 0x201d
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        let frames = mock.frames
        session.enqueue(.focus(.nearSlow))
        try await until("MF 提示与持续取景") {
            session.lastError == GH7MonitorFeedback.manualFocusRequired && mock.frames > frames
        }
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        XCTAssertFalse(mock.calls.contains { $0.request == stop })
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testRejectedFocusSendsStopAndContinuesPreview() async throws {
        let mock = SessionMock()
        mock.focusResponse = 0x2019
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        let drive = try GH7ControlCommandBuilder.focus(.nearSlow)
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        session.enqueue(.focus(.nearSlow))
        try await until("调焦拒绝") { session.lastError == GH7UserNotice.rejected(0x2019) || session.canExit }
        let index = try XCTUnwrap(mock.calls.firstIndex { $0.request == drive })
        let recovery = try XCTUnwrap(mock.calls.dropFirst(index + 1).first)
        XCTAssertEqual(recovery.request, stop)
        XCTAssertTrue(recovery.cleanup)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        guard session.phase == .streaming else { return }
        let frames = mock.frames
        try await until("调焦拒绝后继续取帧") { mock.frames > frames }
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testRejectedTouchDownNeverSendsReleaseAndKeepsPreviewAndControl() async throws {
        let mock = SessionMock()
        mock.touchDownResponse = 0x201d
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        let point = GH7TouchPoint(x: 42, y: 17)
        let down = try GH7ControlCommandBuilder.touch(down: true, x: point.x, y: point.y)
        let up = try GH7ControlCommandBuilder.touch(down: false, x: point.x, y: point.y)
        session.enqueue(.touch(point))
        try await until("触控拒绝") { session.lastError == GH7UserNotice.rejected(0x201d) || session.canExit }
        XCTAssertTrue(mock.calls.contains { $0.request == down })
        XCTAssertFalse(mock.calls.contains { $0.request == up })
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        guard session.phase == .streaming else { return }
        let frames = mock.frames
        session.enqueue(.record(true))
        try await until("后续取景与控制") { mock.frames > frames && session.recordingStartedAt != nil }
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
        XCTAssertFalse(mock.calls.contains { $0.request == up })
    }

    func testFlow2015StartupAndStreamingReactivateAndKeepTheSessionOpen() async throws {
        let mock = SessionMock()
        mock.frameWaitResponses = Array(repeating: 0x2015, count: 11)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(usbProductID: 0x2384)
        try await until("Flow 首帧及初始化完成") { session.phase == .streaming }
        XCTAssertEqual(session.usbMode, .flow)
        XCTAssertNotNil(session.frame)
        let firstWindow = mock.calls.prefix { $0.request.opcode != 0x9408 }
        XCTAssertGreaterThan(firstWindow.filter { $0.request.opcode == 0x9706 }.count, 12)
        let before = mock.calls.count
        mock.frameWaitResponses = Array(repeating: 0x2015, count: 11)
        try await until("已重激活且缓冲恢复") {
            mock.frameWaitResponses.isEmpty && mock.calls.dropFirst(before).filter { $0.request.opcode == 0x9706 }.count >= 12
        }
        let starts = mock.calls.indices.filter { mock.calls[$0].request == GH7CommandRecipes.liveView(start: true) }
        XCTAssertEqual(starts.count, 3)
        for index in starts {
            XCTAssertEqual(mock.calls[index + 1].request.opcode, 0x9705)
            XCTAssertEqual(mock.calls[index + 1].request.parameters, [0x800500f0])
        }
        XCTAssertEqual(session.recentLogs.filter { $0.operation.contains("取景缓冲重激活") }.count, 2)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        XCTAssertEqual(mock.closeCalls, 0)
        session.disconnect()
        try await until("清理完成") { session.canExit }
    }

    func testFlowStateBracketsTheSessionAndStopRetriesOnlyUnsupportedParameters() async throws {
        let enable = GH7FlowPlaybackCommand.flowState(true)
        let disable = GH7FlowPlaybackCommand.flowState(false)
        let flowStop = GH7FlowPlaybackCommand.recordStop
        let tetherStop = GH7ControlCommandBuilder.stopRecording
        for code: UInt16 in [0x2001, 0x2006, 0x2005] {
            let mock = SessionMock()
            mock.flowStopRecordResponse = code
            let (session, output) = setup(mock)
            defer { try? FileManager.default.removeItem(at: output) }
            session.connect(usbProductID: 0x2384)
            try await until("Flow 取景就绪") { session.phase == .streaming }
            XCTAssertTrue(session.flowStateActive)
            let startup = mock.calls.prefix(3).map(\.request)
            XCTAssertEqual(startup.map(\.opcode), [0x1001, 0x9102, 0x9415])
            XCTAssertEqual(startup.last, enable)

            session.enqueue(.record(true))
            try await until("录像确认") { session.recordingStartedAt != nil }
            session.enqueue(.record(false))
            if code == 0x2005 {
                try await until("停录拒绝") { session.lastError == GH7UserNotice.rejected(0x2005) }
            } else {
                try await until("停录确认") { session.recordingStopConfirmed }
            }
            let stops = mock.calls.map(\.request).filter { $0 == flowStop || $0 == tetherStop }
            XCTAssertEqual(stops, code == 0x2006 ? [flowStop, tetherStop] : [flowStop])
            XCTAssertEqual(session.phase, .streaming)

            session.disconnect()
            try await until("Flow 会话已关闭") { session.canExit }
            let tail = mock.calls.suffix(2).map(\.request)
            XCTAssertEqual(tail.first, disable)
            XCTAssertEqual(tail.last?.opcode, 0x9103)
            XCTAssertEqual(mock.maximumOutstanding, 1)
            XCTAssertEqual(mock.closeCalls, 1)
        }
    }

    func testFlowClipEventUsesSessionLibraryWithPosterAndKeepsPlaybackInTheSerialLane() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let legacyFolder = output.appendingPathComponent("clips")
        let legacyFile = legacyFolder.appendingPathComponent("flow_clips.json")
        try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: legacyFile)
        let handle: UInt32 = 0x6300801a
        let name = "A005C026_261201_I405.MOV"
        let clipID = String(repeating: "A0", count: 32)
        var body = Data()
        PTPCodec.append(handle, to: &body)
        body.append(Data(name.utf8))
        body.append(Data(repeating: 0, count: 25 - name.utf8.count))
        body.append(Data(clipID.utf8))
        body.append(0)
        PTPCodec.append(UInt16(4), to: &body)
        PTPCodec.append(UInt32(2397), to: &body)
        body.append(contentsOf: [1, 2, 3, 4])
        PTPCodec.append(UInt32(48000), to: &body)
        body.append(contentsOf: [2, 24])
        PTPCodec.append(UInt16(0), to: &body)
        PTPCodec.append(UInt32(72), to: &body)
        PTPCodec.append(UInt16(1), to: &body)
        mock.flowClipInfo = try PTPCodec.tlv(tag: 0x51000011, value: body)
        XCTAssertEqual(mock.flowClipInfo.count, 126)

        var event = Data()
        PTPCodec.append(UInt32(16), to: &event)
        PTPCodec.append(UInt16(4), to: &event)
        PTPCodec.append(UInt16(0xc217), to: &event)
        PTPCodec.append(UInt32(0), to: &event)
        PTPCodec.append(handle, to: &event)

        session.connect(usbProductID: 0x2384)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
        try await until("Flow 取景就绪") { session.phase == .streaming }
        XCTAssertTrue(session.canStartFlowPlayback)
        session.enqueue(.record(true))
        try await until("Flow 正在录像") { session.recordingStartedAt != nil }
        let firstRecordingFrame = mock.frames
        try await until("取得录像期间的取景帧") { mock.frames > firstRecordingFrame }
        session.enqueue(.record(false))
        try await until("Flow 已停录") { session.recordingStopConfirmed }
        mock.onPTPEvent?(event)
        mock.onPTPEvent?(event)
        try await until("片段已保存") { session.flowPlayback.clips.count == 1 }
        let clip = try XCTUnwrap(session.flowPlayback.clips.first)
        XCTAssertEqual(clip.handle, handle)
        XCTAssertEqual(clip.videoName, name)
        XCTAssertEqual(clip.globalClipID, clipID)
        XCTAssertEqual(clip.scanFPSx100, 2397)
        XCTAssertEqual(clip.audioSampleRate, 48000)
        XCTAssertEqual(clip.audioChannels, 2)
        XCTAssertEqual(clip.audioBitDepth, 24)
        XCTAssertEqual(clip.totalFrames, 72)
        let poster = try XCTUnwrap(session.flowPlayback.thumbnails[clip.id])
        XCTAssertLessThanOrEqual(poster.width, 480)
        XCTAssertEqual(poster.width * 9, poster.height * 16)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
        XCTAssertEqual(mock.calls.filter { $0.request == GH7FlowPlaybackCommand.clipInfo(handle) }.count, 1)

        session.beginFlowPlayback(clip)
        let play = try GH7FlowPlaybackCommand.playStart(clip)
        try await until("等待回放包") { mock.calls.contains { $0.request == GH7FlowPlaybackCommand.video } }
        let playIndex = try XCTUnwrap(mock.calls.firstIndex { $0.request == play })
        XCTAssertEqual(mock.calls.prefix(playIndex).suffix(2).map(\.request),
                       [GH7CommandRecipes.liveView(start: false), GH7FlowPlaybackCommand.monitorOff])
        let liveFrames = mock.frames
        session.enqueue(.capturePhoto)
        session.enqueueWirelessAction(.record(true))
        XCTAssertFalse(session.enterCardBrowse())
        let calls = mock.calls.count
        try await until("回放期间仍有数据轮询") { mock.calls.count > calls + 2 }
        XCTAssertEqual(mock.frames, liveFrames)
        XCTAssertFalse(mock.calls.dropFirst(playIndex).contains {
            $0.request == GH7ControlCommandBuilder.capturePhoto || $0.request == GH7ControlCommandBuilder.startRecording
        })

        session.disconnect()
        XCTAssertTrue(session.flowPlayback.clips.isEmpty)
        XCTAssertTrue(session.flowPlayback.thumbnails.isEmpty)
        XCTAssertNil(session.flowPlayback.latestRecorded)
        try await until("回放中断开已关闭") { session.canExit }
        let shutdown = mock.calls.dropFirst(playIndex).map(\.request)
        let end = try XCTUnwrap(shutdown.firstIndex(of: GH7FlowPlaybackCommand.playEnd))
        let disable = try XCTUnwrap(shutdown.firstIndex(of: GH7FlowPlaybackCommand.flowState(false)))
        XCTAssertFalse(shutdown.contains(GH7FlowPlaybackCommand.playPause))
        XCTAssertFalse(shutdown.contains(GH7FlowPlaybackCommand.playResume))
        XCTAssertLessThan(end, disable)
        XCTAssertEqual(shutdown.last?.opcode, 0x9103)
        XCTAssertFalse(session.flowPlayback.isEngaged)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        XCTAssertEqual(mock.closeCalls, 1)
    }

    func testTetherMonitorOnRefusalDoesNotPreventPreview() async throws {
        let mock = SessionMock()
        mock.monitorOnResponse = 0x2005
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(usbProductID: 0x2382)
        try await until("Tether 取景就绪") { session.phase == .streaming }
        XCTAssertEqual(session.usbMode, .tether)
        XCTAssertNotNil(session.frame)
        XCTAssertFalse(session.flowStateActive)
        XCTAssertFalse(mock.calls.contains { $0.request.parameters == [0x51000021] })
        XCTAssertTrue(session.recentLogs.contains { $0.params == [0x800500f0] && $0.responseCode == "0x2005" })
        XCTAssertEqual(mock.closeCalls, 0)
        session.disconnect()
        try await until("清理完成") { session.canExit }
    }

    func testPreviewRecoversAfterTwoAndHalfSecondsOfBusyFrames() async throws {
        let mock = SessionMock()
        mock.busyFramesAfterCapture = 50
        mock.frameReplyDelay = 0.025
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.capturePhoto)
        try await until("忙碌后恢复出图") { mock.firstImageAfterBusyAt != nil || session.canExit }
        XCTAssertEqual(mock.busyFrameTimes.count, 50)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        guard let firstBusy = mock.busyFrameTimes.first, let recovered = mock.firstImageAfterBusyAt else { return }
        XCTAssertEqual(recovered - firstBusy, 2.500, accuracy: 0.000001)
        XCTAssertNil(session.lastError)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testRejectedTouchReleaseAndRejectedCompensationKeepStreaming() async throws {
        let mock = SessionMock()
        mock.touchUpResponse = 0x201d
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        let up = try GH7ControlCommandBuilder.touch(down: false, x: 42, y: 17)
        session.enqueue(.touch(GH7TouchPoint(x: 42, y: 17)))
        try await until("补偿拒码处理完成") { session.lastError != nil || session.canExit }
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        XCTAssertEqual(mock.calls.filter { $0.request == up }.count, 2)
        guard session.phase == .streaming else { return }
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
        XCTAssertEqual(mock.calls.filter { $0.request == up }.count, 2)
    }

    func testMenuStateReturnsToClosedWithNormalFrame() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let menu = try Fixtures.data(8, run: "57895864-7807-4E1A-9071-8849E4F4635D")
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        mock.menuFrame = menu
        session.enqueue(.menu(true))
        try await until("收到菜单帧") { session.frame?.height == 640 && session.menuIsOpen }
        mock.menuFrame = nil
        try await until("收到普通取景帧") { session.frame?.height == 360 }
        XCTAssertFalse(session.menuIsOpen)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testRemoteMenuQueueGuardsTouchAndCameraCommandsAtExecutionTime() async throws {
        let mock = SessionMock()
        mock.frameToHold = 2
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景帧在途") { mock.heldFrame != nil }

        let active = GH7TouchPoint(x: 310, y: 420)
        let stale = GH7TouchPoint(x: 5, y: 6)
        session.enqueueWirelessAction(.touch(stale))
        session.enqueueWirelessAction(.menu(true))
        session.enqueueWirelessAction(.record(true))
        session.enqueueWirelessAction(.touch(active))
        session.enqueueWirelessAction(.menu(false))
        session.enqueueWirelessAction(.touch(stale))
        session.enqueueWirelessAction(.record(false))
        mock.releaseFrame()
        try await until("无线队列完成") { mock.calls.contains { $0.request == GH7ControlCommandBuilder.stopRecording } }

        let down = try GH7ControlCommandBuilder.touch(down: true, x: active.x, y: active.y)
        let up = try GH7ControlCommandBuilder.touch(down: false, x: active.x, y: active.y)
        let staleDown = try GH7ControlCommandBuilder.touch(down: true, x: stale.x, y: stale.y)
        XCTAssertEqual(mock.calls.filter { $0.request == down || $0.request == up }.map(\.request), [down, up])
        XCTAssertFalse(mock.calls.contains { $0.request == staleDown })
        XCTAssertFalse(mock.calls.contains { $0.request == GH7ControlCommandBuilder.startRecording })

        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testLCDRejectionReportsActualCodeWhileKeepingLiveView() async throws {
        let mock = SessionMock()
        mock.setupPayload = try PTPCodec.tlv(tag: 0x08000018, value: Data([1, 0]))
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("机身能力就绪") { session.phase == .streaming && session.workflowSnapshot?.lcdVisible == true }
        let before = mock.frames
        session.enqueueWirelessAction(.workflow(.setLCDVisible(false)))
        try await until("拒码反馈和下一帧") {
            session.workflowSnapshot?.feedback == GH7UserNotice.rejected(0x201d) && mock.frames > before
        }
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(session.workflowSnapshot?.lcdVisible, true)
        XCTAssertTrue(session.recentLogs.contains { $0.opcode == "0x940B" && $0.responseCode == "0x201D" })
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("干净关闭") { session.canExit }
    }

    func testMagnificationRatioRefusalKeepsTheStreamAndLastRatio() async throws {
        let mock = SessionMock()
        mock.videoRatioResponse = 0x2002
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.opticalMagnifyStart(x: 500, y: 500))
        try await until("倍率已就绪") { session.opticalFocus?.ratioHundredths == 400 }
        let before = mock.frames
        session.enqueue(.opticalMagnifyRatio(.increase))
        try await until("拒码后继续出帧") { session.lastError == GH7UserNotice.rejected(0x2002) && mock.frames > before }
        XCTAssertEqual(session.opticalFocus?.ratioHundredths, 400)
        XCTAssertEqual(session.phase, .streaming)
        let request = try GH7OpticalMagnificationCommands.setRatio(.lvMag, direction: .increase, differenceHundredths: 100)
        XCTAssertTrue(mock.calls.contains { $0.request == request })
        mock.videoRatioResponse = 0x2001
        session.enqueue(.opticalMagnifyRatio(.increase))
        try await until("倍率请求获接受") { session.opticalFocus?.ratioHundredths == 500 }
        XCTAssertEqual(session.opticalFocus?.ratioConfirmed, false)
        session.disconnect()
        try await until("干净关闭") { session.canExit }
    }

    func testMagnifyFallbackPairsMovesAndEndsAcrossMenuWorkspaceAndDisconnect() async throws {
        let mock = SessionMock()
        mock.videoMagnifyResponse = 0x201d
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueueWirelessAction(.opticalMagnifyStart(x: 500, y: 500))
        try await until("已回退照片协议") { session.opticalMagnificationMode == .mfAssist }
        let move = try GH7OpticalMagnificationCommands.move(.mfAssist, point: .init(x: 1000, y: 850))
        session.enqueueWirelessAction(.opticalMagnifyMove(x: .max, y: 850))
        try await until("移动照片放大画面") { mock.calls.contains { $0.request == move } }

        let menu = try GH7ControlCommandBuilder.menu(open: true)
        let menuFrame = try Fixtures.data(8, run: "57895864-7807-4E1A-9071-8849E4F4635D")
        session.enqueueWirelessAction(.menu(true))
        try await until("机身菜单开启") { mock.calls.contains { $0.request == menu } && session.menuIsOpen }
        // Publishing menu pixels before the remote command simulates a body-side open and deduplicates that command.
        mock.menuFrame = menuFrame
        try await until("收到菜单帧") { session.frame?.height == 640 }
        let tags = mock.calls.compactMap { $0.request.parameters.first }.filter {
            [0x030000d1, 0x03000051, 0x03000053, 0x03000054, 0x09000021].contains($0)
        }
        XCTAssertEqual(tags, [0x030000d1, 0x03000051, 0x03000053, 0x03000054, 0x09000021])
        XCTAssertFalse(session.opticalMagnifyActive)

        session.enqueueWirelessAction(.menu(false))
        try await until("机身菜单关闭") { !session.menuIsOpen }
        mock.menuFrame = nil
        mock.videoMagnifyResponse = 0x2001
        session.enqueue(.opticalMagnifyStart(x: 500, y: 500))
        try await until("视频放大开启") { session.opticalMagnificationMode == .lvMag }
        session.setOpticalMagnifyAvailable(false)
        try await until("离开工作区结束放大") { !session.opticalMagnifyActive }
        let end = try GH7OpticalMagnificationCommands.end(.lvMag)
        XCTAssertEqual(mock.calls.filter { $0.request == end }.count, 1)

        session.setOpticalMagnifyAvailable(true)
        session.enqueue(.opticalMagnifyStart(x: 500, y: 500))
        try await until("视频放大重新开启") { session.opticalMagnificationMode == .lvMag }
        session.disconnect()
        try await until("安全断开") { session.canExit }
        let tail = mock.calls.suffix(3)
        XCTAssertEqual(tail.map(\.request.opcode), [0x9416, 0x9412, 0x9705])
        XCTAssertEqual(tail.map(\.request.parameters), [[0x030000d6], [0x0d000011], [0x800500f1]])
        XCTAssertEqual(tail.map(\.cleanup), [false, true, true])
        XCTAssertEqual(mock.maximumOutstanding, 1)
    }

    func testDisconnectFromMediaRestoresOpticalMagnificationOnReconnect() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.setOpticalMagnifyAvailable(false)
        session.disconnect()
        try await until("媒体页断开") { session.canExit }
        session.connect()
        try await until("重新连接并出图") { session.phase == .streaming }
        session.enqueue(.opticalMagnifyStart(x: 500, y: 500))
        try await until("重新连接后可光学放大") { session.opticalMagnifyActive }
        session.disconnect()
        try await until("安全断开") { session.canExit }
    }

    func testFlowGuardsLocalAndWirelessMenuBeforeCameraSubmission() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(usbProductID: 0x2384)
        try await until("取景") { session.phase == .streaming }
        XCTAssertFalse(session.cameraMenuSupported)
        session.enqueue(.menu(true))
        session.enqueueWirelessAction(.menu(true))
        try await until("双入口均拦截") {
            session.recentLogs.filter { $0.operation == GH7MacControlSession.flowMenuNotice }.count == 2
        }
        XCTAssertFalse(mock.calls.contains { $0.request.parameters == [0x09000021] })
        XCTAssertFalse(session.menuIsOpen)
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testTetherMenuUsesAckAndSelfHealingRejectionsWithout960By640Frames() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(usbProductID: 0x2382)
        try await until("Tether 正常取景") { session.phase == .streaming }
        for code: UInt16 in [0x2001, 0x201d] {
            let frameBefore = mock.frames
            mock.menuOpenResponse = code
            mock.menuCloseResponse = code == 0x2001 ? 0x201d : 0x2002
            session.enqueueWirelessAction(.menu(true))
            try await until("Tether 菜单保持开启") { session.menuIsOpen && mock.frames >= frameBefore + 3 }
            XCTAssertNotEqual(session.frame?.height, 640)
            XCTAssertTrue(session.recentLogs.contains { $0.operation.contains("机身菜单首帧") })
            let point = GH7TouchPoint(x: 1000, y: 600)
            let touch = try GH7ControlCommandBuilder.touch(down: false, x: point.x, y: point.y)
            let before = mock.calls.count
            session.enqueueWirelessAction(.touch(point))
            try await until("Tether 菜单触控完成") { mock.calls.dropFirst(before).contains { $0.request == touch } }
            session.enqueueWirelessAction(.menu(false))
            try await until("Tether 菜单关闭") { !session.menuIsOpen }
        }
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testRejectedOpticalEndFallsBackAndClearsThePublishedMode() async throws {
        let mock = SessionMock()
        mock.opticalEndResponses = [0x030000d6: 0x201d, 0x03000054: 0x2002, 0x030000d5: 0x201d]
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(usbProductID: 0x2384)
        try await until("Flow 就绪") { session.phase == .streaming }
        session.enqueue(.opticalMagnifyStart(x: 500, y: 500))
        try await until("放大已开启") { session.opticalFocus != nil }
        let before = mock.calls.count
        session.enqueue(.opticalMagnifyEnd)
        try await until("放大退出") { session.opticalMagnificationMode == nil }
        let tags = mock.calls.dropFirst(before).compactMap { $0.request.parameters.first }
            .filter { [0x030000d6, 0x03000054, 0x030000d5].contains($0) }
        XCTAssertEqual(tags, [0x030000d6, 0x03000054, 0x030000d5])
        XCTAssertNil(session.opticalFocus)
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testEndMenuRejectionClearsMenuState() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let menu = try Fixtures.data(8, run: "57895864-7807-4E1A-9071-8849E4F4635D")
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        mock.menuFrame = menu
        session.enqueue(.menu(true))
        try await until("菜单打开") { session.menuIsOpen && session.frame?.height == 640 }
        mock.menuCloseResponse = 0x201d
        mock.holdFrameAfterMenuClose = true
        session.enqueue(.menu(false))
        try await until("菜单关闭拒码") { session.recentLogs.contains { $0.params == [0x09000022] && $0.responseCode == "0x201D" } && !session.menuIsOpen }
        XCTAssertFalse(session.menuIsOpen)
        XCTAssertEqual(session.phase, .streaming)
        try await until("菜单关闭后的取景帧在途") { mock.heldFrame != nil }
        session.disconnect()
        mock.releaseFrame()
        try await until("显式断开完成") { session.canExit }
    }

    func testAutofocusEndAloneIsAllowedAsCleanup() throws {
        let end = try GH7ControlCommandBuilder.afAreaEnd()
        XCTAssertTrue(try GH7ICCControlTransport.isSafeCleanup(end))
        XCTAssertFalse(try GH7ICCControlTransport.isSafeCleanup(GH7ControlCommandBuilder.afAreaStart(x: 0, y: 0)))
        XCTAssertFalse(try GH7ICCControlTransport.isSafeCleanup(GH7ControlCommandBuilder.touchAF(x: 0, y: 0)))
        XCTAssertFalse(try GH7ICCControlTransport.isSafeCleanup(GH7ControlCommandBuilder.afOneshot))
        XCTAssertFalse(try GH7ICCControlTransport.isSafeCleanup(
            GH7CommandRecipe(opcode: end.opcode, parameters: end.parameters, outData: nil, isReadOnly: false)))
    }

    func testTouchAutofocusSuccessPullsAnImmediateFrameAndPollsFocusForOneSecond() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let recipe = try GH7ControlCommandBuilder.touchAF(x: 320, y: 640)
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.touchAF(GH7TouchPoint(x: 320, y: 640)))
        try await until("对焦后的取景与状态") {
            guard let sent = mock.calls.first(where: { $0.request == recipe }) else { return false }
            return mock.time >= sent.at + 1.04
        }

        let index = try XCTUnwrap(mock.calls.firstIndex { $0.request == recipe })
        let started = mock.calls[index].at
        let calls = mock.calls.dropFirst(index + 1)
        XCTAssertEqual(calls.first?.request, GH7CommandRecipes.liveViewFrame)
        XCTAssertTrue(session.recentLogs.contains { $0.opcode == "0x9706" && $0.responseCode == "0x2001" })
        let focusPolls = calls.filter { $0.request == GH7CommandRecipes.focusBar && $0.at < started + 1 }
        XCTAssertGreaterThanOrEqual(focusPolls.count, 3)
        XCTAssertLessThanOrEqual(focusPolls.count, 5)
        for (first, second) in zip(focusPolls, focusPolls.dropFirst()) {
            XCTAssertGreaterThanOrEqual(second.at - first.at, 0.199)
        }
        XCTAssertFalse(calls.contains { [0x030000a1, 0x030000a4, 0x03000024].contains($0.request.parameters.first ?? 0) })
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testRejectedTouchAutofocusFallsBackToAreaPairAndOneShot() async throws {
        let mock = SessionMock()
        mock.autofocusResponses[0x03000026] = 0x201d
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let touch = try GH7ControlCommandBuilder.touchAF(x: 42, y: 17)
        let start = try GH7ControlCommandBuilder.afAreaStart(x: 42, y: 17)
        let end = try GH7ControlCommandBuilder.afAreaEnd()
        let oneShot = GH7ControlCommandBuilder.afOneshot

        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.touchAF(GH7TouchPoint(x: 42, y: 17)))
        try await until("回退后拉帧") {
            guard let index = mock.calls.firstIndex(where: { $0.request == oneShot }) else { return false }
            return mock.calls.count > index + 1
        }
        let index = try XCTUnwrap(mock.calls.firstIndex { $0.request == touch })
        let sequence = Array(mock.calls.dropFirst(index).prefix(5))
        XCTAssertEqual(sequence.map(\.request), [touch, start, end, oneShot, GH7CommandRecipes.liveViewFrame])
        XCTAssertEqual(sequence.map(\.cleanup), [false, false, true, false, false])
        XCTAssertEqual(mock.maximumOutstanding, 1)
        XCTAssertTrue(session.recentLogs.contains { $0.params == [0x03000026] && $0.responseCode == "0x201D" })
        XCTAssertNil(session.lastError)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.closeCalls, 0)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testAutofocusRejectionAtAnyFallbackStepPreservesPreview() async throws {
        let tags: [UInt32] = [0x03000026, 0x030000a1, 0x030000a4, 0x03000024]
        let operations = ["移动自动对焦区域", "结束自动对焦区域调整", "单次自动对焦"]
        for (index, operation) in operations.enumerated() {
            let mock = SessionMock()
            let refused = tags[index + 1]
            mock.autofocusResponses = [tags[0]: 0x201d, refused: 0x200f]
            let (session, output) = setup(mock)
            defer { try? FileManager.default.removeItem(at: output) }
            session.connect()
            try await until("取景就绪") { session.phase == .streaming }
            session.enqueue(.touchAF(GH7TouchPoint(x: 42, y: 17)))
            try await until(operation) { session.lastError == GH7UserNotice.unavailable }
            let frameCount = mock.frames
            try await until("拒码后继续取景") { mock.frames > frameCount }
            XCTAssertEqual(session.phase, .streaming)
            XCTAssertEqual(mock.closeCalls, 0)
            XCTAssertTrue(session.lastError == GH7UserNotice.rejected(0x200f))
            let attempted = mock.calls.compactMap { $0.request.parameters.first }.filter { tags.contains($0) }
            XCTAssertEqual(attempted, Array(tags.prefix(index + 2)))
            XCTAssertTrue(session.recentLogs.contains { $0.params == [refused] && $0.responseCode == "0x200F" })
            session.disconnect()
            try await until("显式断开完成") { session.canExit }
        }
    }

    func testAutofocusAreaEndSurvivesDisconnectOnceStartIsConfirmed() async throws {
        let mock = SessionMock()
        mock.autofocusResponses[0x03000026] = 0x201d
        mock.holdAutofocusTag = 0x030000a1
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }

        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.touchAF(GH7TouchPoint(x: 42, y: 17)))
        try await until("区域开始等待相机确认") { mock.heldAutofocus != nil }
        session.disconnect()
        mock.heldAutofocus?.resume()
        mock.heldAutofocus = nil
        try await until("安全断开") { session.canExit }
        let end = try XCTUnwrap(mock.calls.firstIndex { $0.request.parameters == [0x030000a4] })
        XCTAssertTrue(mock.calls[end].cleanup)
        let shutdown = Array(mock.calls.dropFirst(end + 1).prefix(2))
        XCTAssertEqual(shutdown.first?.request, GH7CommandRecipes.liveView(start: false))
        XCTAssertEqual(shutdown.last?.request.parameters, [0x800500f1])
        XCTAssertEqual(mock.calls.filter { $0.request.parameters == [0x030000a4] }.count, 1)
        XCTAssertFalse(mock.calls.contains { $0.request == GH7ControlCommandBuilder.afOneshot })
        XCTAssertTrue(mock.isFullyClosed)
    }

    func testAutofocusTransportFailureDoesNotAttemptFallback() async throws {
        let mock = SessionMock()
        mock.failedAutofocusTag = 0x03000026
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.touchAF(GH7TouchPoint(x: 42, y: 17)))
        try await until("异常后安全断开") { session.canExit }
        XCTAssertFalse(mock.calls.contains { [0x030000a1, 0x030000a4, 0x03000024].contains($0.request.parameters.first ?? 0) })
        XCTAssertEqual(mock.closeCalls, 1)
        XCTAssertEqual(session.phase, .disconnected)
    }

    func testStandaloneAutofocusOneShotReportsRefusalThenRefreshesOnSuccess() async throws {
        let mock = SessionMock()
        mock.autofocusResponses[0x03000024] = 0x200f
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let oneShot = GH7ControlCommandBuilder.afOneshot
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        session.enqueue(.afOneshot)
        try await until("AF-ON 拒码") { session.lastError == GH7UserNotice.unavailable }
        XCTAssertEqual(session.phase, .streaming)
        mock.autofocusResponses[0x03000024] = 0x2001
        session.enqueue(.afOneshot)
        try await until("AF-ON 成功且提示清除") { session.lastError == nil }
        let index = try XCTUnwrap(mock.calls.lastIndex { $0.request == oneShot })
        XCTAssertEqual(mock.calls.dropFirst(index + 1).first?.request, GH7CommandRecipes.liveViewFrame)
        XCTAssertEqual(mock.calls.filter { $0.request == oneShot }.count, 2)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testRoutineFramesAndStatusDoNotWriteLogsAndFrameIntervalIsAtMost35ms() async throws {
        let mock = SessionMock()
        mock.frameReplyDelay = 0.025
        mock.frameToHold = 2
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("首轮例行帧在途") { mock.heldFrame != nil }
        let regularStart = mock.calls.count - 1
        let initialLogIDs = session.recentLogs.map(\.id)
        let logURL = try XCTUnwrap(session.logURL)
        let initialDiskLog = try Data(contentsOf: logURL)
        mock.releaseFrame()
        try await until("超过两秒稳定取景") { mock.frames >= 76 || session.canExit }
        let regularCalls = mock.calls[regularStart...]
        let frames = regularCalls.filter { $0.request.opcode == 0x9706 }.map(\.at)
        let polls = regularCalls.filter { $0.request == GH7CommandRecipes.cameraStatus }.map(\.at)
        XCTAssertEqual(polls.count, 1)
        if let firstPoll = polls.first, let first = frames.first { XCTAssertGreaterThanOrEqual(firstPoll - first, 1.96) }
        XCTAssertGreaterThanOrEqual(frames.count, 75)
        XCTAssertTrue(zip(frames.dropFirst(), frames).allSatisfy { (0.029...0.035).contains($0 - $1) })
        XCTAssertEqual(session.recentLogs.map(\.id), initialLogIDs)
        XCTAssertEqual(try Data(contentsOf: logURL), initialDiskLog)
        session.disconnect()
        try await until("显式断开完成") { session.canExit }
    }

    func testFailedOpenReleasesSessionBeforeReconnect() async throws {
        let mock = SessionMock()
        mock.failOpen = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("初次打开失败后关闭") { session.canExit }
        XCTAssertTrue(mock.calls.isEmpty)
        XCTAssertTrue(mock.isFullyClosed)
        XCTAssertEqual(mock.closeCalls, 1)
        mock.failOpen = false
        session.connect()
        try await until("重连后取景") { session.phase == .streaming }
        XCTAssertEqual(mock.calls.first?.request.opcode, 0x1001)
        session.disconnect()
        try await until("重连会话正常关闭") { session.canExit }
        XCTAssertEqual(mock.closeCalls, 2)
    }
}

private func cardIDList(_ words: [UInt32]) -> Data {
    var d = Data()
    PTPCodec.append(UInt32(words.count), to: &d)
    for word in words { PTPCodec.append(word, to: &d) }
    return d
}

private func cardObjectInfo(handle: UInt32, size: UInt32, raw: Bool = false) -> Data {
    let photo = handle == 20
    var d = Data()
    PTPCodec.append(UInt32(photo ? 0x10001 : 0x20001), to: &d)
    PTPCodec.append(UInt16(photo ? (raw ? 0x3800 : 0x3801) : 0x300d), to: &d)
    PTPCodec.append(UInt16(0), to: &d)
    PTPCodec.append(size, to: &d)
    PTPCodec.append(UInt16(0), to: &d)
    for word: UInt32 in [0, 0, 0, 2944, 2208, 0, 0, 0, 0] { PTPCodec.append(word, to: &d) }
    PTPCodec.append(UInt16(0), to: &d)
    for text in [photo ? (raw ? "PANA4710.RW2" : "PANA4710.JPG") : "VIDEO.MP4", "20260615T195550"] {
        d.append(UInt8(text.utf16.count + 1))
        for unit in text.utf16 { PTPCodec.append(unit, to: &d) }
        PTPCodec.append(UInt16(0), to: &d)
    }
    return d
}

final class GH7CardMediaProtocolTests: XCTestCase {
    func testStorageCandidatesObjectInfoAnd64BitOffsetEncoding() throws {
        XCTAssertEqual(GH7CardCommand.candidates([0x10000, 0x20000, .max]), [0x10000, 0x20000, 0x10001, 0x20001, .max])
        XCTAssertEqual(try GH7CardCommand.identifiers(cardIDList([0x10000, 0x20000]), limit: 32), [0x10000, 0x20000])
        XCTAssertThrowsError(try GH7CardCommand.identifiers(cardIDList([3]).dropLast(), limit: 32))
        let object = try GH7CardMediaObject(handle: 21, info: cardObjectInfo(handle: 21, size: .max))
        XCTAssertEqual(object.kind, .movie)
        XCTAssertEqual(object.thumbnailBytes, 0)
        XCTAssertNil(object.thumbnail)
        XCTAssertTrue(GH7CardMediaFilter.all.includes(object.kind))
        XCTAssertTrue(GH7CardMediaFilter.video.includes(object.kind))
        XCTAssertFalse(GH7CardMediaFilter.photo.includes(object.kind))
        XCTAssertTrue(GH7CardMediaFilter.photo.includes(.jpeg))
        XCTAssertTrue(GH7CardMediaFilter.photo.includes(.raw))
        XCTAssertFalse(GH7CardMediaFilter.all.includes(.other))
        XCTAssertTrue(object.needsDownloadConfirmation)
        let photo = try GH7CardMediaObject(handle: 20, info: cardObjectInfo(handle: 20, size: 398))
        for filter in [GH7CardMediaFilter.all, .video] {
            XCTAssertTrue(filter.showsNoVideoNotice(in: [photo]))
            XCTAssertFalse(filter.showsNoVideoNotice(in: [photo, object]))
            XCTAssertFalse(filter.showsNoVideoNotice(in: []))
        }
        XCTAssertFalse(GH7CardMediaFilter.photo.showsNoVideoNotice(in: [photo]))
        XCTAssertEqual(object.formatLabel, "MP4")
        XCTAssertNil(object.byteCount)
        XCTAssertEqual(object.captureDate, "20260615T195550")
        XCTAssertEqual(object.width, 2944)
        let block = GH7CardCommand.block(21, 0, GH7CardCommand.blockBytes, wide: false).recipe
        XCTAssertTrue(block.isReadOnly)
        XCTAssertNil(block.outData)
        XCTAssertEqual(block.opcode, 0x101b)
        XCTAssertEqual(block.parameters, [21, 0, 2_097_152])
        let wide = GH7CardCommand.block(21, 0x1_00000009, 2_097_152, wide: false).recipe
        XCTAssertEqual(wide.opcode, 0x9112)
        XCTAssertEqual(wide.parameters, [21, 9, 1, 2_097_152])
    }
}

extension GH7ControlSessionTests {
    func testCardBrowsePausesTelemetrySupportsTwoCardsAndCachesFallbackDownload() async throws {
        let mock = SessionMock()
        mock.cardFixture = true
        mock.refuseStandardBlocks = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("streaming") { session.phase == .streaming }
        let before = mock.calls.count
        XCTAssertTrue(session.enterCardBrowse())
        try await until("catalog") { !session.cardLoading && session.cardObjects.count == 2 }
        XCTAssertEqual(session.cardStorages, [0x10001, 0x20001, .max])
        XCTAssertEqual(session.cardObjects.map(\.handle), [20, 21])
        XCTAssertEqual(Array(mock.calls.dropFirst(before).prefix(3)).map(\.request.opcode), [0x9412, 0x9705, 0x1004])
        XCTAssertFalse(mock.calls.dropFirst(before).contains { [0x9706, 0x9414, 0x100a].contains($0.request.opcode) })
        session.downloadCardObject(handle: 21)
        try await until("cached movie") { session.cachedCardFiles[21] != nil }
        let blocks = mock.calls.map(\.request).filter { [0x101b, 0x9112].contains($0.opcode) }
        XCTAssertEqual(blocks.map(\.opcode), [0x101b, 0x9112, 0x9112])
        XCTAssertEqual(blocks.map(\.parameters), [[21, 0, 2_097_152], [21, 0, 0, 2_097_152], [21, 2_097_152, 0, 32]])
        let saved = try XCTUnwrap(session.cachedCardFiles[21])
        XCTAssertEqual(try Data(contentsOf: saved).count, Int(mock.cardSize))
        session.downloadCardObject(handle: 21)
        session.exitCardBrowse()
        try await until("visual resume") { mock.calls.dropFirst(before).contains { $0.request.opcode == 0x9706 } }
        let window = Array(mock.calls.dropFirst(before))
        let start = try XCTUnwrap(window.firstIndex { $0.request.parameters == [0x0d000010] })
        let frame = try XCTUnwrap(window.first { $0.request.opcode == 0x9706 })
        XCTAssertGreaterThanOrEqual(frame.at - window[start].at, 0.425)
        XCTAssertEqual(mock.calls.map(\.request).filter { [0x101b, 0x9112].contains($0.opcode) }.count, 3)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("closed") { session.canExit }
    }

    func testCancelThenDisconnectWhileBlockInFlightWaitsForCallbackAndDiscardsPartial() async throws {
        let mock = SessionMock()
        mock.cardFixture = true
        mock.holdCardBlock = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("streaming") { session.phase == .streaming }
        XCTAssertTrue(session.enterCardBrowse())
        try await until("catalog") { !session.cardLoading && session.cardObjects.count == 2 }
        session.downloadCardObject(handle: 20)
        try await until("physical block") { mock.heldCardBlock != nil }
        session.cancelCardDownload()
        session.disconnect()
        XCTAssertEqual(mock.closeCalls, 0)
        XCTAssertNil(session.cardProgress)
        XCTAssertEqual(mock.outstanding, 1)
        mock.heldCardBlock?.resume()
        mock.heldCardBlock = nil
        try await until("physical close") { session.canExit }
        XCTAssertEqual(mock.calls.map(\.request.opcode).filter { $0 == 0x101b }.count, 1)
        XCTAssertEqual(Array(mock.calls.suffix(2)).map(\.request.opcode), [0x9412, 0x9705])
        XCTAssertTrue(mock.calls.suffix(2).allSatisfy(\.cleanup))
        XCTAssertTrue(session.cachedCardFiles.isEmpty)
        let folders = try FileManager.default.subpathsOfDirectory(atPath: output.appendingPathComponent("cache").path)
        XCTAssertFalse(folders.contains { $0.hasSuffix(".partial") || $0.hasSuffix(".jpg") })
        XCTAssertEqual(mock.maximumOutstanding, 1)
    }
}

extension GH7ControlSessionTests {
    func testLeavingCardTabDuringBlockResumesOnlyAfterCallback() async throws {
        let mock = SessionMock()
        mock.cardFixture = true
        mock.holdCardBlock = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("streaming") { session.phase == .streaming }
        XCTAssertTrue(session.enterCardBrowse())
        try await until("catalog") { !session.cardLoading && session.cardObjects.count == 2 }
        session.downloadCardObject(handle: 20)
        try await until("block in flight") { mock.heldCardBlock != nil }
        let boundary = mock.calls.count
        session.exitCardBrowse()
        XCTAssertEqual(mock.outstanding, 1)
        XCTAssertEqual(mock.calls.count, boundary)
        mock.heldCardBlock?.resume()
        mock.heldCardBlock = nil
        try await until("preview resumed") { mock.calls.dropFirst(boundary).contains { $0.request.opcode == 0x9706 } }
        let tail = mock.calls.dropFirst(boundary)
        XCTAssertEqual(tail.first?.request.parameters, [0x0d000010])
        XCTAssertFalse(tail.contains { $0.request.opcode == 0x101b || $0.request.opcode == 0x9112 })
        XCTAssertTrue(session.cachedCardFiles.isEmpty)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("closed") { session.canExit }
    }
}

private let qualityLow: [UInt16] = [480, 640, 32, 30]
private let qualityMedium: [UInt16] = [720, 960, 250, 30]
private let qualityHigh: [UInt16] = [960, 1280, 450, 30]

private func qualityFixture(_ tag: UInt32, _ words: [UInt16]) throws -> Data {
    var body = Data()
    for word in words { PTPCodec.append(word, to: &body) }
    return try PTPCodec.tlv(tag: tag, value: body)
}

@MainActor private func advertiseQuality(_ mock: SessionMock) throws -> [GH7LiveViewQuality] {
    let list = try qualityFixture(0x0d800012, [3, 8] + qualityHigh + qualityLow + qualityMedium)
    mock.qualityListPayload = list
    mock.qualityCurrentPayload = try qualityFixture(0x0d800011, qualityLow)
    return try GH7LiveViewQualityParser.list(list)
}

private func highPreviewFixture(width: Int, height: Int) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.18, green: 0.27, blue: 0.4, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let raster = try XCTUnwrap(context.makeImage())
    let jpeg = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, raster, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let original = try Fixtures.data(6)
    let metadata = LiveViewFrameParser.inspect(original).diagnostics
    var packet = Data(original.prefix(try XCTUnwrap(metadata.imageOffset)))
    let field = try XCTUnwrap(metadata.knownMetadata.first { $0.tag == 0x17000002 }?.scalarFieldOffset)
    var size = Data()
    PTPCodec.append(UInt32(jpeg.length + 12), to: &size)
    packet.replaceSubrange(field..<(field + 4), with: size)
    packet.append(jpeg as Data)
    return packet
}

final class GH7LiveViewQualityTests: XCTestCase {
    func testParsesDeduplicatesSortsAndWritesRawEightBytes() throws {
        let bytes = try qualityFixture(0x0d800012, [4, 8] + qualityHigh + qualityMedium + qualityHigh + qualityLow)
        let entries = try GH7LiveViewQualityParser.list(bytes)
        XCTAssertEqual(entries.map(\.width), [640, 960, 1280])
        XCTAssertEqual(entries.map(\.qualityParam), [32, 250, 450])
        XCTAssertEqual(entries.map(\.shortLabel), ["省流 360p", "均衡 544p", "高清 720p"])
        let set = try GH7ControlCommandBuilder.setLiveViewQuality(XCTUnwrap(entries.last))
        XCTAssertEqual(set.opcode, 0x9415)
        XCTAssertEqual(set.parameters, [0x0d800011])
        XCTAssertFalse(set.isReadOnly)
        XCTAssertEqual(set.outData, try qualityFixture(0x0d800011, qualityHigh))
        XCTAssertThrowsError(try GH7LiveViewQualityParser.list(qualityFixture(0x0d800012, [1, 4] + qualityLow)))
        XCTAssertThrowsError(try GH7LiveViewQualityParser.list(qualityFixture(0x0d800012, [2, 8] + qualityLow)))
        XCTAssertThrowsError(try GH7LiveViewQualityParser.list(qualityFixture(0x0d800011, [1, 8] + qualityLow)))
        XCTAssertThrowsError(try GH7LiveViewQualityParser.current(qualityFixture(0x0d800011, qualityLow + [0])))
    }
}

extension GH7ControlSessionTests {
    func testStartupAutoSelectsHighestOrExactSavedPreference() async throws {
        for preference in [nil, 1] as [Int?] {
            let mock = SessionMock()
            let entries = try advertiseQuality(mock)
            let (session, output) = setup(mock)
            defer { try? FileManager.default.removeItem(at: output) }
            let target = entries[preference ?? 2]
            session.connect(preferredLiveViewQuality: preference.map { entries[$0].rawEntry })
            try await until("自动切档完成") { session.phase == .streaming }
            XCTAssertEqual(session.liveViewQualities, entries)
            XCTAssertEqual(session.currentLiveViewQuality, target)
            let startup = Array(mock.calls.prefix(11))
            XCTAssertEqual(startup.map(\.request.opcode), [0x1001, 0x9102, 0x9412, 0x9705, 0x9414,
                0x9414, 0x9415, 0x9414, 0x9412, 0x9705, 0x9706])
            XCTAssertEqual(startup[6].request.outData, try PTPCodec.tlv(tag: 0x0d800011, value: target.rawEntry))
            XCTAssertGreaterThanOrEqual(startup[6].at - startup[3].at, 0.249)
            XCTAssertGreaterThanOrEqual(startup[8].at - startup[7].at, 0.249)
            XCTAssertEqual(startup[9].request.parameters, [0x800500f0])
            XCTAssertEqual(startup[10].at - startup[9].at, 0.426, accuracy: 0.000001)
            session.disconnect()
            try await until("关闭") { session.canExit }
            XCTAssertTrue(session.liveViewQualities.isEmpty)
            XCTAssertNil(session.currentLiveViewQuality)
            XCTAssertFalse(session.switchingQuality)
        }
    }

    func testOnlineRejectedQualityRetriesThenReturnsToStreamingAtOriginalQuality() async throws {
        let mock = SessionMock()
        let entries = try advertiseQuality(mock)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(preferredLiveViewQuality: entries[0].rawEntry)
        try await until("原档取景") { session.phase == .streaming }
        mock.qualitySetResponses = [0x201d, 0x2019, 0x201d, 0x2019]
        let boundary = mock.calls.count
        session.enqueue(.setLiveViewQuality(entries[2]))
        try await until("拒码后恢复取景") {
            !session.switchingQuality && session.lastError == GH7UserNotice.rejected(0x2019) &&
                mock.calls.dropFirst(boundary).contains { $0.request.opcode == 0x9706 &&
                    $0.at >= (mock.calls.dropFirst(boundary).first { $0.request.parameters == [0x0d000010] }?.at ?? .infinity) }
        }
        let path = Array(mock.calls.dropFirst(boundary)).drop(while: { $0.request.opcode != 0x9412 })
        let actions = Array(path.prefix(8))
        XCTAssertEqual(actions.map(\.request.opcode), [0x9412, 0x9705, 0x9415, 0x9415, 0x9415, 0x9415, 0x9414, 0x9412])
        XCTAssertEqual(actions[2].at - actions[1].at, 0.250, accuracy: 0.000001)
        XCTAssertEqual(actions[5].at - actions[4].at, 0.150, accuracy: 0.000001)
        XCTAssertEqual(session.currentLiveViewQuality, entries[0])
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testUnlistedQualityAndMenuCannotInterruptPreview() async throws {
        let mock = SessionMock()
        let entries = try advertiseQuality(mock)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(preferredLiveViewQuality: entries[0].rawEntry)
        try await until("取景就绪") { session.phase == .streaming }
        let unexpected = try GH7LiveViewQualityParser.current(qualityFixture(0x0d800011, [960, 1280, 128, 30]))
        session.enqueue(.setLiveViewQuality(unexpected))
        let menu = try Fixtures.data(8, run: "57895864-7807-4E1A-9071-8849E4F4635D")
        mock.menuFrame = menu
        try await until("相机菜单帧") { session.menuIsOpen && session.frame?.height == 640 }
        session.enqueue(.setLiveViewQuality(entries[1]))
        let priorFrames = mock.frames
        try await until("菜单仍正常取景") { mock.frames > priorFrames + 1 }
        XCTAssertFalse(mock.calls.contains { $0.request.opcode == 0x9415 })
        XCTAssertFalse(session.switchingQuality)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testHDCameraFramesExitMenuAndContinueTouchAF() async throws {
        let mock = SessionMock()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        let menu = try Fixtures.data(8, run: "57895864-7807-4E1A-9071-8849E4F4635D")
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        for (width, height) in [(960, 544), (1280, 720)] {
            mock.menuFrame = menu
            try await until("收到菜单帧") { session.menuIsOpen && session.frame?.height == 640 }
            mock.previewFrame = try highPreviewFixture(width: width, height: height)
            mock.menuFrame = nil
            try await until("高清帧关闭菜单") { session.frame?.height == height && !session.menuIsOpen }
            XCTAssertEqual(session.frame?.width, width)
        }
        let point = GH7TouchPoint(x: 500, y: 510)
        let recipe = try GH7ControlCommandBuilder.touchAF(x: point.x, y: point.y)
        session.enqueue(.touchAF(point))
        try await until("高清取景 AF") { mock.calls.contains { $0.request == recipe } }
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testDisconnectWithQualityWriteInFlightDoesNotRestartPreview() async throws {
        let mock = SessionMock()
        let entries = try advertiseQuality(mock)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(preferredLiveViewQuality: entries[0].rawEntry)
        try await until("取景就绪") { session.phase == .streaming }
        mock.holdQualitySet = true
        session.enqueue(.setLiveViewQuality(entries[2]))
        try await until("画质写入在飞") { mock.heldQualitySet != nil }
        XCTAssertTrue(session.switchingQuality)
        let boundary = mock.calls.count
        session.disconnect()
        XCTAssertEqual(mock.outstanding, 1)
        XCTAssertEqual(mock.closeCalls, 0)
        mock.heldQualitySet?.resume()
        mock.heldQualitySet = nil
        try await until("安全关闭") { session.canExit }
        let cleanup = mock.calls.dropFirst(boundary)
        XCTAssertEqual(cleanup.map(\.request.opcode), [0x9412, 0x9705])
        XCTAssertTrue(cleanup.allSatisfy(\.cleanup))
        XCTAssertEqual(mock.maximumOutstanding, 1)
    }
}

extension GH7ControlSessionTests {
    func testStartupQualitySetRefusalsKeepOriginalAndNormalPreview() async throws {
        let mock = SessionMock()
        let entries = try advertiseQuality(mock)
        mock.qualitySetResponses = Array(repeating: 0x201d, count: 5)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("拒码后仍完成连接") { session.phase == .streaming }
        let writes = mock.calls.filter { $0.request.opcode == 0x9415 }
        XCTAssertEqual(writes.count, 5)
        XCTAssertEqual(session.currentLiveViewQuality, entries[0])
        XCTAssertTrue(session.lastError == GH7UserNotice.rejected(0x201d))
        XCTAssertNotNil(session.frame)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testQualityDuringRecordingIsSkippedAndAfterStopIsApplied() async throws {
        let mock = SessionMock()
        let entries = try advertiseQuality(mock)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect(preferredLiveViewQuality: entries[0].rawEntry)
        try await until("原档取景") { session.phase == .streaming }
        let boundary = mock.calls.count
        for action in [GH7ControlAction.record(true), .setLiveViewQuality(entries[2]),
                       .record(false), .setLiveViewQuality(entries[1])] { session.enqueue(action) }
        try await until("停录后切换成功") {
            session.currentLiveViewQuality == entries[1] && !session.switchingQuality
        }
        let actions = Array(mock.calls.dropFirst(boundary))
        let writes = actions.filter { $0.request.opcode == 0x9415 }
        XCTAssertEqual(writes.map(\.request), [try GH7ControlCommandBuilder.setLiveViewQuality(entries[1])])
        let path = Array(actions.drop(while: { $0.request != GH7ControlCommandBuilder.startRecording }).prefix(7))
        XCTAssertEqual(path.map(\.request.opcode), [0x940c, 0x940c, 0x9412, 0x9705, 0x9415, 0x9414, 0x9412])
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }
}

private func recordingFormatFixture(prefixWords: Int = 0, pixels: UInt16 = 4, fps100: UInt16 = 2997) throws -> Data {
    let original = try qualityFixture(0x06000013, [228])
    let prefix = [UInt16](repeating: 0, count: prefixWords)
    let current: [UInt16] = [228, fps100, 0x8000, pixels, 0x1110, 150, 0, 1, 0, 1, 1, 1]
    let another: [UInt16] = [229, 5994, 0x8000, 3, 0x1110, 200, 0, 0, 0, 1, 1, 1]
    // Deliberately use a different table-header hint. The current TLV owns the selection.
    return original + (try qualityFixture(0x0600001a, prefix + [2, 24, 229] + another + current))
}

final class GH7RecordingFormatTests: XCTestCase {
    func testSelectedRecordingFormatDecodesGH7Quality228AndVendorPrefix() throws {
        for prefix in [0, 45] {
            let format = try XCTUnwrap(GH7RecordingFormatParser.parse(recordingFormatFixture(prefixWords: prefix)))
            XCTAssertEqual(format.width, 3840)
            XCTAssertEqual(format.height, 2160)
            XCTAssertEqual(format.fpsLabel, "29.97")
            XCTAssertEqual(format.resolutionBadge, "4K")
            XCTAssertEqual(format.aspectBadge, "16:9")
            XCTAssertEqual(format.bitrateMbps, 150)
            XCTAssertTrue(format.isHLG)
            XCTAssertTrue(format.summary.contains("4:2:2 10-bit LongGOP"))
        }
        let wide = try XCTUnwrap(GH7RecordingFormatParser.parse(recordingFormatFixture(pixels: 15)))
        XCTAssertEqual(wide.resolutionBadge, "5.7K")
        XCTAssertEqual(wide.aspectBadge, "17:9")
        let fullHD = try XCTUnwrap(GH7RecordingFormatParser.parse(recordingFormatFixture(pixels: 8)))
        XCTAssertEqual(fullHD.resolutionBadge, "1080P")
    }

    func testMissingTruncatedDuplicateAndUnknownRecordingMetadata() throws {
        let fixture = try recordingFormatFixture()
        XCTAssertNil(try GH7RecordingFormatParser.parse(Data()))
        XCTAssertThrowsError(try GH7RecordingFormatParser.parse(Data(fixture.dropLast())))
        XCTAssertThrowsError(try GH7RecordingFormatParser.parse(fixture + qualityFixture(0x06000013, [228])))
        XCTAssertThrowsError(try GH7RecordingFormatParser.parse(recordingFormatFixture(fps100: 0)))
        XCTAssertNil(try GH7RecordingFormatParser.parse(recordingFormatFixture(pixels: 65_535)))
    }

    func testControlDisplayKeepsShootingFPSIndependentOfUSBFramesAndQuality() throws {
        var control = ControlDisplay()
        control.fps = 30.01
        XCTAssertEqual(control.shootingFPSLabel, "—")
        control.recordingFormat = try GH7RecordingFormatParser.parse(recordingFormatFixture())
        control.liveViewQualities = try GH7LiveViewQualityParser.list(qualityFixture(0x0d800012, [2, 8] + qualityHigh + qualityLow))
        control.currentLiveViewQuality = control.liveViewQualities.last
        XCTAssertEqual(control.shootingFPSLabel, "29.97")
        control.fps = 18.8
        control.currentLiveViewQuality = control.liveViewQualities.first
        XCTAssertEqual(control.shootingFPSLabel, "29.97")
    }
}

extension GH7ControlSessionTests {
    func testRefreshReadsRecordingFormatAndUnsupportedReadClearsItWithoutStopping() async throws {
        let mock = SessionMock()
        mock.recordingFormatResponse = 0x2001
        mock.recordingFormatPayload = try recordingFormatFixture()
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景就绪") { session.phase == .streaming }
        XCTAssertEqual(session.recordingFormat?.fpsLabel, "29.97")
        XCTAssertTrue(mock.calls.contains { $0.request == GH7ControlCommandBuilder.recordingFormat })
        XCTAssertEqual(GH7ControlCommandBuilder.recordingFormat.parameters, [0x06000010])
        XCTAssertTrue(GH7ControlCommandBuilder.recordingFormat.isReadOnly)
        mock.recordingFormatResponse = 0x2005
        session.enqueue(.refresh)
        try await until("录像规格不支持") { session.recordingFormat == nil }
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await until("关闭") { session.canExit }
        XCTAssertNil(session.recordingFormat)
    }
}

private struct RecordingWireFixture: Decodable {
    struct Format: Decodable {
        let status: String
        let capability: String
        func payload() throws -> (status: Data, capability: Data) {
            try (RecordingWireFixture.decodeHex(status), RecordingWireFixture.decodeHex(capability))
        }
    }

    let formats: [String: Format]
    let filterStatus: String
    let filterCapability: String

    static func read() throws -> Self {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: root.appendingPathComponent(
            "App/RecordingFormatFixtures/gh7-15ar-wire.json"
        )))
    }

    static func decodeHex(_ source: String) throws -> Data {
        let characters = Array(source)
        return Data(try stride(from: 0, to: characters.count, by: 2).map { index in
            try XCTUnwrap(UInt8(String(characters[index..<index + 2]), radix: 16))
        })
    }

    func catalog(_ code: UInt16) throws -> GH7RecordingFormatCatalog {
        let data = try XCTUnwrap(formats[String(code)]).payload()
        return try XCTUnwrap(GH7RecordingFormatParser.catalog(data.status, capability: data.capability))
    }

    @MainActor func use(_ mock: SessionMock) throws {
        for (code, format) in formats {
            mock.recordingTargetPayloads[try XCTUnwrap(UInt16(code))] = try format.payload()
        }
        let current = try XCTUnwrap(mock.recordingTargetPayloads[3])
        mock.recordingFormatResponse = 0x2001
        mock.recordingFormatPayload = current.status
        mock.recordingCapabilityPayload = current.capability
        mock.recordingFilterPayload = try Self.decodeHex(filterStatus)
        mock.recordingFilterCapabilityPayload = try Self.decodeHex(filterCapability)
    }
}

private func replaceRecordingValue(_ bytes: Data?, tag: UInt32, value: Data) throws -> Data {
    let records = try VendorTLV.parseAll(XCTUnwrap(bytes))
    return try records.reduce(into: Data()) { output, record in
        output.append(try PTPCodec.tlv(tag: record.tag, value: record.tag == tag ? value : record.value))
    }
}

final class GH7RecordedCatalogFixtureTests: XCTestCase {
    func testObservedCatalogsEncodingPixelsAndMediaFlags() throws {
        let fixture = try RecordingWireFixture.read()
        let mp4 = try fixture.catalog(2)
        let mov = try fixture.catalog(3)
        let proRes = try fixture.catalog(6)
        let lite = try fixture.catalog(7)
        let catalogs = [mp4, mov, proRes, lite]
        XCTAssertEqual(catalogs.map { $0.entries.count }, [8, 14, 26, 1])
        for catalog in catalogs {
            XCTAssertEqual(Set(catalog.availableFormatCodes), Set([2, 3, 6, 7]))
            XCTAssertEqual(Set(catalog.allowedQualityIDs), Set(catalog.entries.map(\.id)))
        }

        let rows = catalogs.flatMap(\.entries)
        let labels = Dictionary(grouping: rows, by: \.compressionBits).mapValues { Set($0.map(\.codecLabel)) }
        XCTAssertEqual(labels, [
            0x0010: ["4:2:0 8-bit LongGOP"], 0x0110: ["4:2:0 10-bit LongGOP"],
            0x1100: ["4:2:2 10-bit ALL-I"], 0x1110: ["4:2:2 10-bit LongGOP"],
            0x1140: ["ProRes 422 HQ"], 0x1150: ["ProRes 422"],
            0x2220: ["ProRes RAW HQ"], 0x2230: ["ProRes RAW"]
        ])
        let formatNames = [2, 3, 6, 7, 99].map { GH7RecordingFormatCatalog.shortLabel(for: UInt16($0)) }
        XCTAssertEqual(formatNames, ["MP4", "MOV", "ProRes", "MP4 Lite", "格式 99"])
        let pixels = Dictionary(grouping: rows, by: { $0.resolution.dimensionsLabel }).mapValues {
            Set($0.map { "\($0.resolution.badge) \($0.resolution.aspectBadge)" })
        }
        XCTAssertEqual(pixels, [
            "5760×4320":["5.8K 4:3"], "5728×3024":["5.7K 17:9"], "4096×2160":["C4K 17:9"],
            "3840×2160":["4K 16:9"], "3840×2880":["4K 4:3"], "1920×1080":["1080P 16:9"]
        ])
        let raw = try XCTUnwrap(proRes.entries.first { $0.bitrateMbps == 4242 })
        XCTAssertEqual(raw.codecLabel, "ProRes RAW HQ")
        XCTAssertEqual(raw.bitDepth, 12)
        XCTAssertTrue(raw.cfexpress)
        XCTAssertTrue(raw.ssd)
        XCTAssertFalse(raw.sd)
        XCTAssertEqual(raw.storageLabel, "仅 CFx / SSD")
        XCTAssertEqual(mov.currentQualityID, 228)
        XCTAssertTrue(mov.current?.hlg == true)
        let flagged = try XCTUnwrap(mov.entries.first { $0.vfr && $0.slowAndQuick })
        XCTAssertTrue(flagged.hlg)
        XCTAssertTrue(flagged.cfexpress)
        XCTAssertTrue(flagged.sd)
        XCTAssertTrue(flagged.ssd)
    }

    func testObservedFilterAndRecordingSetterWireBytes() throws {
        let fixture = try RecordingWireFixture.read()
        let status = try RecordingWireFixture.decodeHex(fixture.filterStatus)
        let capability = try RecordingWireFixture.decodeHex(fixture.filterCapability)
        let filter = try GH7RecordingFormatParser.filter(status: status, capability: capability)
        XCTAssertEqual(filter.currentFrameRateRaw, 0x8000_0bb5)
        XCTAssertTrue(filter.isFiltered)
        XCTAssertEqual(filter.allowedFrameRateRaws.count, 8)
        XCTAssertTrue(filter.allowedFrameRateRaws.contains(UInt32.max))
        XCTAssertEqual(GH7RecordingFormatEntry.rateLabel(0x0000_176a), "59.94i")
        XCTAssertEqual(GH7RecordingFormatEntry.rateLabel(UInt32.max), "不限")
        XCTAssertThrowsError(try GH7RecordingFormatParser.filter(status: status, capability: Data(capability.dropLast())))

        let commands = [try GH7ControlCommandBuilder.setRecordingFormatCode(6),
                        try GH7ControlCommandBuilder.setRecordingQualityID(229),
                        try GH7ControlCommandBuilder.setRecordingFrameRateFilter(UInt32.max)]
        XCTAssertEqual(commands.map(\.opcode), [0x9409, 0x9409, 0x9409])
        XCTAssertEqual(commands.map(\.parameters), [[0x06000014], [0x06000013], [0x06000031]])
        XCTAssertEqual(commands.map(\.outData), [
            try RecordingWireFixture.decodeHex("14000006020000000600"),
            try RecordingWireFixture.decodeHex("1300000602000000e500"),
            try RecordingWireFixture.decodeHex("3100000604000000ffffffff")
        ])
    }

    func testCascadeOnlyFiltersWithinFrameRateAndResolution() throws {
        let fixture = try RecordingWireFixture.read()
        let mov = try fixture.catalog(3)
        let proRes = try fixture.catalog(6)
        var state = CinemaRecordingSelection()
        state.sync(with: mov)
        XCTAssertEqual(state.resolution, mov.current?.resolution)
        XCTAssertEqual(state.rateRaw, mov.current?.rateRaw)
        XCTAssertEqual(state.resolutions(in: mov).count, 5)
        state.resolution = try XCTUnwrap(proRes.entries.first { $0.bitrateMbps == 4242 }).resolution
        state.rateRaw = 0x8000_176a
        state.sync(with: proRes)
        XCTAssertEqual(state.rates(in: proRes).map(GH7RecordingFormatEntry.rateLabel), ["23.98p", "29.97p", "59.94p"])
        XCTAssertEqual(state.filtered(in: proRes).map(\.bitrateMbps).max(), 4242)
        state.sync(with: mov, reset: true)
        XCTAssertEqual(state.filtered(in: mov).map(\.id).contains(228), true)
    }

    func testRecordingHUDPanelIsMutuallyExclusiveAndDismissesOnCanvasOrEscape() {
        var interaction = CinemaInteraction(panel: .dial(.iris))
        interaction.toggle(.recordingFormat)
        XCTAssertEqual(interaction.panel, .recordingFormat)
        XCTAssertEqual(CinemaPreviewTap.route(streaming: true, menuIsOpen: false,
            panel: interaction.panel, point: nil), .dismissDial)
        XCTAssertTrue(interaction.apply(.escape))
        XCTAssertNil(interaction.panel)
        interaction.toggle(.recordingFormat)
        interaction.toggle(.dial(.iso))
        XCTAssertEqual(interaction.panel, .dial(.iso))
    }
}

extension GH7ControlSessionTests {
    func testRecordingFormatHotWritesRefreshAndKeepPreviewRunning() async throws {
        let mock = SessionMock()
        try RecordingWireFixture.read().use(mock)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("录像规格载入") { session.phase == .streaming }
        XCTAssertEqual(session.recordingCatalog?.currentQualityID, 228)
        let boundary = mock.calls.count
        session.enqueue(.setRecordingQuality(229))
        try await until("热切质量完成") {
            session.recordingCatalog?.currentQualityID == 229 && !session.switchingRecordingFormat
        }
        session.enqueue(.setRecordingFormat(6))
        try await until("热切封装完成") {
            session.recordingCatalog?.currentFormatCode == 6 && !session.switchingRecordingFormat
        }
        let frames = mock.frames
        try await until("继续取景") { mock.frames >= frames + 2 }
        let window = Array(mock.calls.dropFirst(boundary))
        let writes = window.filter { $0.request.opcode == 0x9409 }
        XCTAssertEqual(writes.map(\.request.parameters), [[0x06000013], [0x06000014]])
        XCTAssertFalse(window.contains { [0x9412, 0x9705, 0x940c].contains($0.request.opcode) })
        for (write, delay) in zip(writes, [0.150, 0.250]) {
            let read = try XCTUnwrap(window.first { $0.at > write.at && $0.request == GH7ControlCommandBuilder.recordingFormat })
            XCTAssertGreaterThanOrEqual(read.at - write.at, delay - 0.001)
        }
        XCTAssertEqual(session.recordingCatalog?.entries.count, 26)
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testRecordingChangesRecoverStaleBufferAndRearmAfterEveryDecodedFrame() async throws {
        for pid: UInt16 in [0x2384, 0x2382] {
            let mock = SessionMock()
            try RecordingWireFixture.read().use(mock)
            mock.recordingSwitchWaits = [6.25, 0.60, 0.60]
            let (session, output) = setup(mock)
            defer { try? FileManager.default.removeItem(at: output) }
            let totalChanges = mock.recordingSwitchWaits.count
            var recoveredChanges = 0
            let subscription = session.previewJPEGs.sink { _ in
                if mock.recordingBufferReady { recoveredChanges = totalChanges - mock.recordingSwitchWaits.count }
            }
            defer { subscription.cancel() }
            session.connect(usbProductID: pid)
            try await until("取景就绪") { session.phase == .streaming }
            let changes: [(GH7ControlAction, UInt32, Int)] = [
                (.setRecordingQuality(229), 0x06000013, 3),
                (.setRecordingFormat(6), 0x06000014, 1),
                (.setRecordingFrameRateFilter(.max), 0x06000031, 1)
            ]
            for (index, change) in changes.enumerated() {
                let before = mock.calls.count
                session.enqueue(change.0)
                try await until("切档后出流或断开") { recoveredChanges > index || session.canExit }
                XCTAssertEqual(session.phase, .streaming, "PID \(pid), change \(index): \(session.lastError ?? "")")
                guard session.phase == .streaming else { return }
                let window = Array(mock.calls.dropFirst(before))
                let switchCall = try XCTUnwrap(window.first { $0.request.opcode == 0x9409 })
                XCTAssertEqual(switchCall.request.parameters, [change.1])
                let recovery = window.filter { [0x9412, 0x9705].contains($0.request.opcode) }
                let sequence: [[UInt32]] = [[0x0d000011], [0x800500f1], [0x0d000010], [0x800500f0]]
                XCTAssertEqual(recovery.map(\.request.parameters), (0..<change.2).flatMap { _ in sequence })
                XCTAssertTrue(recovery.allSatisfy { !$0.cleanup })
                for round in 0..<change.2 where recovery.count == change.2 * 4 {
                    let offset = round * 4
                    XCTAssertGreaterThanOrEqual(recovery[offset + 2].at - recovery[offset + 1].at, 0.120 - 1e-9)
                    if round > 0 {
                        XCTAssertGreaterThanOrEqual(recovery[offset].at - recovery[offset - 1].at, 0.800 - 1e-9)
                    }
                }
                if index == 0 { XCTAssertGreaterThan(mock.time - switchCall.at, 6) }
                XCTAssertEqual(mock.maximumOutstanding, 1)
                XCTAssertEqual(mock.closeCalls, 0)
            }
            session.disconnect()
            try await until("安全关闭") { session.canExit }
        }
    }

    func testFilterRejectionKeepsCatalogAndProvidesLocalNotice() async throws {
        let mock = SessionMock()
        try RecordingWireFixture.read().use(mock)
        mock.recordingSetCodes[0x06000031] = 0x201d
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景") { session.phase == .streaming }
        let boundary = mock.calls.count
        session.enqueue(.setRecordingFrameRateFilter(UInt32.max))
        try await until("筛选拒绝提示") { session.recordingFormatNotice != nil && !session.switchingRecordingFormat }
        XCTAssertTrue(session.recordingFormatNotice?.contains("可在相机菜单关闭录像画质筛选") == true)
        XCTAssertEqual(session.recordingFilter?.currentFrameRateRaw, 0x8000_0bb5)
        XCTAssertEqual(session.recordingCatalog?.entries.count, 14)
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertFalse(mock.calls.dropFirst(boundary).contains { $0.request.opcode == 0x9412 })
        session.disconnect()
        try await until("关闭") { session.canExit }
    }

    func testRecordingWritesBlockedByWhitelistRecordingMenuPlaybackAndCardBrowse() async throws {
        let mock = SessionMock()
        try RecordingWireFixture.read().use(mock)
        mock.cardFixture = true
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("取景") { session.phase == .streaming }
        session.enqueue(.setRecordingQuality(99))
        session.enqueue(.setRecordingFormat(99))
        session.enqueue(.setRecordingFrameRateFilter(99))
        session.enqueue(.record(true))
        try await until("录像中") { session.recordingStartedAt != nil }
        XCTAssertFalse(session.canChangeRecordingFormat)
        session.enqueue(.setRecordingQuality(229))
        session.enqueue(.record(false))
        let framesBeforeRecording = mock.frames
        try await until("停录") { session.recordingStopConfirmed && mock.frames > framesBeforeRecording }
        session.setRecordingPlaybackActive(true)
        XCTAssertFalse(session.canChangeRecordingFormat)
        session.enqueue(.setRecordingFormat(6))
        session.setRecordingPlaybackActive(false)
        mock.menuFrame = try Fixtures.data(8, run: "57895864-7807-4E1A-9071-8849E4F4635D")
        try await until("菜单") { session.menuIsOpen }
        session.enqueue(.setRecordingQuality(229))
        XCTAssertFalse(session.canChangeRecordingFormat)
        mock.menuFrame = nil
        try await until("离开菜单") { !session.menuIsOpen }
        XCTAssertTrue(session.enterCardBrowse())
        try await until("读卡中") { session.cardBrowseActive }
        session.enqueue(.setRecordingFrameRateFilter(UInt32.max))
        session.enqueue(.setRecordingFormat(6))
        XCTAssertFalse(session.canChangeRecordingFormat)
        XCTAssertFalse(mock.calls.contains { $0.request.opcode == 0x9409 })
        session.disconnect()
        try await until("关闭") { session.canExit }
    }
}

extension GH7ControlSessionTests {
    func testExplicitFilterSuccessRefreshesWithoutRestartingPreview() async throws {
        let mock = SessionMock()
        try RecordingWireFixture.read().use(mock)
        let (session, output) = setup(mock)
        defer { try? FileManager.default.removeItem(at: output) }
        session.connect()
        try await until("已连接") { session.phase == .streaming }
        XCTAssertEqual(session.recordingFilter?.currentFrameRateRaw, 0x8000_0bb5)
        XCTAssertFalse(mock.calls.contains { $0.request.opcode == 0x9409 })
        let before = mock.calls.count
        session.enqueue(.setRecordingFrameRateFilter(UInt32.max))
        try await until("筛选解除") {
            session.recordingFilter?.currentFrameRateRaw == UInt32.max && !session.switchingRecordingFormat
        }
        let calls = Array(mock.calls.dropFirst(before))
        let index = try XCTUnwrap(calls.firstIndex { $0.request.opcode == 0x9409 })
        XCTAssertEqual(calls[index].request, try GH7ControlCommandBuilder.setRecordingFrameRateFilter(UInt32.max))
        XCTAssertEqual(calls[index + 1].request, GH7ControlCommandBuilder.recordingFormat)
        XCTAssertGreaterThanOrEqual(calls[index + 1].at - calls[index].at, 0.199)
        XCTAssertFalse(calls.contains { [0x9412, 0x9705, 0x940c].contains($0.request.opcode) })
        session.disconnect()
        try await until("关闭") { session.canExit }
    }
}

final class GH7IdleRecordingSyncTests: XCTestCase {
    func testStatusPollUsesIdleFrameBudgetAndChangedBytesBecomeFirstReceipt() {
        var sync = GH7IdleRecordingSync()
        sync.setBaseline(Data([0x11]), at: 0)
        sync.observeFrame(width: 1280, height: 720)
        XCTAssertNil(sync.nextStep(at: 2.49, idle: true, previewSlack: 0.015))
        XCTAssertNil(sync.nextStep(at: 2.5, idle: false, previewSlack: 0.015))
        XCTAssertNil(sync.nextStep(at: 2.5, idle: true, previewSlack: 0.005))
        XCTAssertEqual(sync.nextStep(at: 2.5, idle: true, previewSlack: 0.015), 0)
        sync.accept(Data([0x21]), at: 2.51)
        XCTAssertEqual(sync.receipts, [Data([0x21])])
        XCTAssertNil(sync.nextStep(at: 2.51, idle: true, previewSlack: 0.014))
        sync.observeFrame(width: 1280, height: 720)
        XCTAssertEqual(sync.nextStep(at: 2.55, idle: true, previewSlack: 0.015), 1)
    }

    func testMenuExitAndImageChangesRefreshOnlyAfterANonMenuFrame() {
        var sync = GH7IdleRecordingSync()
        let status = Data([0x11])
        sync.setBaseline(status, at: 0)
        sync.observeFrame(width: 1280, height: 720)
        sync.observeFrame(width: 960, height: 640)
        sync.observeMenuExit()
        XCTAssertNil(sync.nextStep(at: 1.2, idle: true, previewSlack: 0.012))
        sync.observeFrame(width: 1280, height: 720)
        XCTAssertEqual(sync.nextStep(at: 1.3, idle: true, previewSlack: 0.012), 0)
        sync.accept(status, at: 1.31)
        XCTAssertEqual(sync.receipts?.count, 1)
        sync.setBaseline(status, at: 1.4)
        sync.observeFrame(width: 1280, height: 960)
        XCTAssertEqual(sync.nextStep(at: 1.5, idle: true, previewSlack: 0.012), 0)
        sync.accept(nil, at: 1.51)
        sync.observeFrame(width: 1280, height: 960)
        XCTAssertNil(sync.nextStep(at: 1.55, idle: true, previewSlack: 0.012))
    }
}

extension GH7ControlSessionTests {
    private func prepareCinemaFocus(_ session: GH7MacControlSession) async throws {
        session.connect()
        try await until("机身 MF") { session.cinemaFocus.isManualFocusMode }
        session.enqueue(.focusScrubPosition(2_450))
        try await until("建立 B 点") { session.cinemaFocus.currentPosition == 2_450 }
        session.enqueue(.focusSetBookmark(.b))
        session.enqueue(.focusScrubPosition(1_420))
        try await until("建立 A 点") { session.cinemaFocus.currentPosition == 1_420 }
        session.enqueue(.focusSetBookmark(.a))
    }

    func testCinemaRackCanRecordWithAtMostTwoCommandsBetweenPreviewFrames() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        mock.statusOverride = try telemetry(phase: 2, elapsed: 2)
        session.enqueue(.record(true))
        try await until("开始录像") { session.recordingStartedAt != nil }
        let firstRackCall = mock.calls.count
        session.enqueue(.focusSetRackMode(.timed(3)))
        session.enqueue(.focusRack(.b))
        try await until("录像中的移焦抵达 B") { session.cinemaFocus.currentPosition == 2_450 }

        XCTAssertNotNil(session.recordingStartedAt)
        XCTAssertEqual(session.cinemaFocus.bookmarks, [.a: 1_420, .b: 2_450])
        XCTAssertNil(session.cinemaFocus.activeRack)
        let calls = mock.calls.dropFirst(firstRackCall)
        let rack = calls.filter { $0.request.parameters == [0x03010032] }
        XCTAssertGreaterThan(rack.count, 120)
        for (left, right) in zip(rack, rack.dropFirst()) {
            XCTAssertGreaterThanOrEqual(right.at - left.at, 0.016 - 1e-9)
        }
        var betweenPreviews = 0
        var maximum = 0
        for call in calls {
            if call.request.opcode == 0x9706 { betweenPreviews = 0 }
            if call.request.parameters == [0x03010032] {
                betweenPreviews += 1
                maximum = max(maximum, betweenPreviews)
            }
        }
        XCTAssertEqual(maximum, 2)
        XCTAssertFalse(session.recentLogs.contains { $0.params == [0x03010032] })
        let persisted = try String(contentsOf: XCTUnwrap(session.logURL), encoding: .utf8)
        let entries = try persisted.split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        XCTAssertGreaterThan(mock.frames, 8)
        XCTAssertFalse(entries.contains { ($0["params"] as? [UInt32]) == [0x03010032] })
        XCTAssertTrue(persisted.contains("电子移焦完成"))
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("跟焦会话关闭") { session.canExit }
    }

    func testCinemaRackMFRefusalCancelsMotionAndPreservesStreaming() async throws {
        for mode: GH7FocusRackMode in [.timed(3), .timed(12)] {
            let mock = SessionMock()
            mock.cinemaFocusMode = 3
            let (session, output) = setup(mock)
            defer { session.disconnect(); try? FileManager.default.removeItem(at: output) }
            try await prepareCinemaFocus(session)
            mock.cinemaFocusResponse = 0x201d
            session.enqueue(.focusSetRackMode(mode))
            session.enqueue(.focusRack(.b))
            try await until("当前拍摄模式不支持的提示") { session.lastError == GH7UserNotice.rejected(0x201d) }
            XCTAssertEqual(session.phase, .streaming)
            XCTAssertFalse(session.cinemaFocus.isRacking)
            XCTAssertNil(session.cinemaFocus.currentPosition)
            let rejectedCount = mock.calls.filter { $0.request.parameters == [0x03010032] }.count
            let frames = mock.frames
            try await until("拒绝后仍出图") { mock.frames > frames + 5 }
            XCTAssertEqual(mock.calls.filter { $0.request.parameters == [0x03010032] }.count, rejectedCount)
            session.disconnect()
            try await until("拒绝后的会话关闭") { session.canExit }
        }
    }

    func testMotorStopAndDisconnectCancelTimedRackBeforePendingFrameReturns() async throws {
        for disconnect in [false, true] {
            let mock = SessionMock()
            mock.cinemaFocusMode = 3
            let (session, output) = setup(mock)
            defer { mock.releaseFrame(); session.disconnect(); try? FileManager.default.removeItem(at: output) }
            try await prepareCinemaFocus(session)
            session.enqueue(.focusSetRackMode(.timed(8)))
            mock.frameToHold = mock.frames + 2
            session.enqueue(.focusRack(.b))
            try await until("定时移焦与在途取景") { session.cinemaFocus.activeRack != nil && mock.heldFrame != nil }
            let after = mock.calls.count
            if disconnect { session.disconnect() }
            else { session.enqueue(.focusCancelRack) }
            XCTAssertFalse(session.cinemaFocus.isRacking)
            XCTAssertNil(session.cinemaFocus.currentPosition)
            XCTAssertEqual(mock.calls.count, after)
            mock.releaseFrame()
            let stop = try GH7ControlCommandBuilder.focus(.stop)
            try await until("串行马达急停") { mock.calls.dropFirst(after).contains { $0.request == stop } }
            XCTAssertEqual(mock.calls[after].request, stop)
            XCTAssertEqual(mock.calls[after].cleanup, disconnect)
            if !disconnect { session.disconnect() }
            try await until("会话关闭") { session.canExit }
            XCTAssertFalse(mock.calls.dropFirst(after).contains { $0.request.parameters == [0x03010032] })
        }
    }

    func testDragDuringInFlightRackIgnoresAcknowledgementAndBrakesBeforeNewScrub() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { mock.releaseCinemaFocus(); session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        mock.holdCinemaFocus = true
        session.enqueue(.focusRack(.b))
        try await until("在途移焦命令") { mock.heldCinemaFocus != nil }
        let after = mock.calls.count
        session.enqueue(.focusScrubPosition(1_650))
        XCTAssertFalse(session.cinemaFocus.isRacking)
        XCTAssertNil(session.cinemaFocus.currentPosition)

        mock.releaseCinemaFocus()
        try await until("新拨轮位置生效") { session.cinemaFocus.currentPosition == 1_650 }
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        let scrub = try GH7ControlCommandBuilder.focusEncoderPosition(1_650, speed: 2)
        XCTAssertEqual(mock.calls[after].request, stop)
        XCTAssertEqual(mock.calls.dropFirst(after).filter {
            [0x03010011, 0x03010031, 0x03010032].contains($0.request.parameters.first ?? 0)
        }.map(\.request), [stop, scrub])
        XCTAssertEqual(mock.maximumOutstanding, 1)
        session.disconnect()
        try await until("会话关闭") { session.canExit }
    }

    func testUnknownPositionSyncUsesOneAbsoluteCommandAndNoDistanceLock() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        session.enqueue(.focusRack(.b))
        session.enqueue(.focusCancelRack)
        XCTAssertNil(session.cinemaFocus.currentPosition)
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        try await until("马达停止") { mock.calls.contains { $0.request == stop } }
        let before = mock.calls.count
        session.enqueue(.focusRack(.b))
        try await until("未知起点同步完成") { session.cinemaFocus.currentPosition == 2_450 }
        let calls = mock.calls.dropFirst(before)
        let focus = calls.filter { [0x03010031, 0x03010032].contains($0.request.parameters.first ?? 0) }
        XCTAssertEqual(focus.map(\.request), [try GH7ControlCommandBuilder.focusEncoderPosition(2_450, speed: 1)])
        XCTAssertTrue(calls.contains { $0.request.opcode == 0x9706 })
        XCTAssertNil(session.cinemaFocus.positionSync)
        XCTAssertEqual(session.cinemaFocus.rackMode, .timed(3))
        session.disconnect()
        try await until("会话关闭") { session.canExit }
    }

    func testTimedRackStopInvalidatesPositionAndPrecedesMenuOpen() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { mock.releaseFrame(); session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        mock.frameToHold = mock.frames + 2
        session.enqueue(.focusRack(.b))
        try await until("定时移焦与在途取景") { session.cinemaFocus.activeRack != nil && mock.heldFrame != nil }
        let after = mock.calls.count
        session.enqueue(.menu(true))
        XCTAssertNil(session.cinemaFocus.currentPosition)
        XCTAssertFalse(session.cinemaFocus.isRacking)
        mock.releaseFrame()
        try await until("打开菜单") { session.menuIsOpen }
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        let menu = try GH7ControlCommandBuilder.menu(open: true)
        let writes = mock.calls.dropFirst(after).filter { $0.request == stop || $0.request == menu }
        XCTAssertEqual(writes.map(\.request), [stop, menu])
        XCTAssertFalse(mock.calls.dropFirst(after).contains { $0.request.parameters == [0x03010031] })
        session.disconnect()
        try await until("会话关闭") { session.canExit }
    }

    func testLeavingManualFocusBrakesRackBeforeAnyFurtherTargets() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { mock.releaseCinemaFocus(); session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        session.enqueue(.focusSetRackMode(.timed(12)))
        mock.holdCinemaFocus = true
        session.enqueue(.focusRack(.b))
        try await until("定时移焦命令在途") { mock.heldCinemaFocus != nil }
        let since = mock.calls.count
        mock.cinemaFocusMode = 4
        session.enqueue(.refresh)
        mock.releaseCinemaFocus()

        let stop = try GH7ControlCommandBuilder.focus(.stop)
        try await until("退出 MF 并制动") {
            !session.cinemaFocus.isManualFocusMode && mock.calls.dropFirst(since).contains { $0.request == stop }
        }
        XCTAssertFalse(session.cinemaFocus.isRacking)
        XCTAssertNil(session.cinemaFocus.currentPosition)
        let tail = Array(mock.calls.dropFirst(since))
        let modeRead = try XCTUnwrap(tail.lastIndex { $0.request.opcode == 0x9402 && $0.request.parameters == [0x02000070] })
        let brake = try XCTUnwrap(tail.firstIndex { $0.request == stop })
        XCTAssertGreaterThan(brake, modeRead)
        XCTAssertFalse(tail.dropFirst(modeRead + 1).contains { $0.request.parameters == [0x03010032] })
        session.disconnect()
        try await until("会话关闭") { session.canExit }
    }

    func testRemovingCurrentExtendedTargetBrakesAfterTheInFlightCommand() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { mock.releaseCinemaFocus(); session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        XCTAssertEqual(session.cinemaFocus.visibleBookmarkSlots, [.a, .b])
        session.enqueue(.focusAddBookmarkSlot)
        session.enqueue(.focusSetBookmark(.c))
        XCTAssertEqual(session.cinemaFocus.bookmarks[.c], 1_420)
        session.enqueue(.focusScrubPosition(2_450))
        try await until("建立移焦起点") { session.cinemaFocus.currentPosition == 2_450 }
        mock.holdCinemaFocus = true
        session.enqueue(.focusRack(.c))
        try await until("向 C 移焦命令在途") { mock.heldCinemaFocus != nil }
        let after = mock.calls.count
        session.enqueue(.focusRemoveLastBookmarkSlot)
        XCTAssertEqual(session.cinemaFocus.visibleBookmarkSlots, [.a, .b])
        XCTAssertNil(session.cinemaFocus.bookmarks[.c])
        XCTAssertNil(session.cinemaFocus.currentPosition)
        XCTAssertFalse(session.cinemaFocus.isRacking)
        XCTAssertEqual(mock.calls.count, after)

        mock.releaseCinemaFocus()
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        try await until("物理回调后急停") { mock.calls.dropFirst(after).contains { $0.request == stop } }
        let frames = mock.frames
        try await until("急停后继续取景") { mock.frames > frames + 2 }
        XCTAssertEqual(mock.calls[after].request, stop)
        XCTAssertFalse(mock.calls.dropFirst(after).contains { $0.request.parameters == [0x03010032] })
        XCTAssertEqual(mock.maximumOutstanding, 1)
        XCTAssertNil(session.cinemaFocus.currentPosition)
        session.disconnect()
        try await until("会话安全关闭") { session.canExit }
    }

    func testClearingInFlightFocusTargetStopsMotorAndRetainsEmptySlot() async throws {
        let mock = SessionMock()
        mock.cinemaFocusMode = 3
        let (session, output) = setup(mock)
        defer { mock.releaseCinemaFocus(); session.disconnect(); try? FileManager.default.removeItem(at: output) }
        try await prepareCinemaFocus(session)
        session.enqueue(.focusSetBookmark(.b))
        XCTAssertEqual(session.cinemaFocus.bookmarks[.b], 1420)
        session.enqueue(.focusScrubPosition(2450))
        try await until("建立移焦起点") { session.cinemaFocus.currentPosition == 2450 }
        mock.holdCinemaFocus = true
        session.enqueue(.focusRack(.b))
        try await until("向 B 移焦命令在途") { mock.heldCinemaFocus != nil }
        let start = mock.calls.count

        session.enqueue(.focusClearBookmark(.b))
        XCTAssertNil(session.cinemaFocus.bookmarks[.b])
        XCTAssertEqual(session.cinemaFocus.visibleBookmarkSlots, [.a, .b])
        XCTAssertFalse(session.cinemaFocus.isRacking)
        XCTAssertEqual(mock.calls.count, start)
        mock.releaseCinemaFocus()
        let stop = try GH7ControlCommandBuilder.focus(.stop)
        try await until("物理回调后急停") { mock.calls.dropFirst(start).contains { $0.request == stop } }
        XCTAssertEqual(mock.calls[start].request, stop)
        XCTAssertEqual(mock.maximumOutstanding, 1)

        session.enqueue(.focusScrubPosition(1720))
        try await until("重新定位") { session.cinemaFocus.currentPosition == 1720 }
        session.enqueue(.focusSetBookmark(.b))
        XCTAssertEqual(session.cinemaFocus.bookmarks[.b], 1720)
        session.disconnect()
        try await until("会话安全关闭") { session.canExit }
    }

    func testFocusPreferencesLoadAndSaveWithoutOpeningTransportAndSurviveReset() async throws {
        let suite = "GH7CinemaFocusSessionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = GH7CinemaFocusPreferences(defaults: defaults)
        preferences.rackMode = .timed(8)
        preferences.rackDrawerExpanded = false
        let mock = SessionMock()
        let (session, output) = setup(mock, preferences: preferences)
        defer { session.disconnect(); try? FileManager.default.removeItem(at: output) }
        XCTAssertEqual(session.cinemaFocus.rackMode, .timed(8))
        XCTAssertFalse(session.cinemaFocus.rackDrawerExpanded)
        session.enqueue(.focusSetRackMode(.timed(12)))
        session.enqueue(.focusSetRackDrawerExpanded(true))
        XCTAssertEqual(preferences.rackMode, .timed(12))
        XCTAssertTrue(preferences.rackDrawerExpanded)
        XCTAssertEqual(mock.openCalls, 0)
        XCTAssertTrue(mock.calls.isEmpty)
        session.connect()
        try await until("建立模拟取景") { session.phase == .streaming }
        session.disconnect()
        try await until("会话释放") { session.canExit }
        XCTAssertEqual(session.cinemaFocus.rackMode, .timed(12))
        XCTAssertTrue(session.cinemaFocus.rackDrawerExpanded)
    }
}
