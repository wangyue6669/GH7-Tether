import Foundation
import XCTest
@testable import GH7TetherCore

private actor ObservationClockFixture: FirstFrameObservationClock {
    var time: Double = 0
    var waits: [Double] = []
    func now() -> Double { time }
    func sleep(seconds: Double) throws { try Task.checkCancellation(); waits.append(seconds); time += seconds }
    func advance(_ seconds: Double) { time += seconds }
    func sleeps() -> [Double] { waits }
}
private enum ObservationReplyFixture: Sendable { case busy, noImage, image, truncated, emptyOK, unexpected, timeout }
/// All bytes/tickets/pixels are SYNTHETIC. No device or ImageCaptureCore calls.
private actor ObservationTransportFixture: FirstFrameObservationTransport {
    nonisolated let kind = CameraTransportKind.usb
    let clock: ObservationClockFixture
    let replies: [ObservationReplyFixture]
    let latency: Double
    var sent: [UInt16] = []
    var count = 0
    var blockFrame = false
    var changeBindingAfterFirst = false
    var binding = "SYNTHETIC/SESSION/1"
    var pending: CheckedContinuation<Void, Never>?
    var timedOutPhysicalFlight = false
    var stopWaiting = false
    var drain: CheckedContinuation<Void, Never>?
    init(clock: ObservationClockFixture, replies: [ObservationReplyFixture], latency: Double = 0.01) {
        self.clock = clock; self.replies = replies; self.latency = latency
    }
    func discover() -> [CameraDeviceDescriptor] { [] }
    func openSession(device: CameraDeviceDescriptor) {}
    func closeSession() {}
    func observationSessionBinding() -> String { binding }
    func setChangeBindingAfterFirst() { changeBindingAfterFirst = true }
    func commands() -> [UInt16] { sent }
    func blockingNextFrame() { blockFrame = true }
    func waitUntilBlocked() async { while pending == nil { await Task.yield() } }
    func releaseFrame() { pending?.resume(); pending = nil }
    func waitUntilCleanupWaiting() async { while !stopWaiting { await Task.yield() } }
    func completeActualCallback() { timedOutPhysicalFlight = false; drain?.resume(); drain = nil }
    func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?, responseDeadlineUptime: Double?) async throws -> PTPTransportReply {
        if let last = latestSubmissionUptime, await clock.now() > last { throw FirstFrameObservationError.windowClosed }
        return try await send(command: command, outData: nil, timeout: timeout)
    }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        let opcode = try PTPCodec.uint16(command, at: 6); let tid = try PTPCodec.uint32(command, at: 8)
        if opcode == 0x9412, try PTPCodec.uint32(command, at: 12) == 0x0d000011, timedOutPhysicalFlight {
            stopWaiting = true; await withCheckedContinuation { drain = $0 }
        }
        sent.append(opcode); var code: UInt16 = 0x2001; var data = Data()
        if opcode == 0x1001 { data = makeDeviceInfo() }
        if opcode == 0x9706 {
            if blockFrame { blockFrame = false; await withCheckedContinuation { pending = $0 } }
            let type = replies[min(count, replies.count - 1)]; count += 1
            await clock.advance(latency)
            switch type {
            case .busy: code = 0x2019
            case .noImage: data = makeLiveView(image: Data())
            case .image: data = makeLiveView(image: Data([0xff,0xd8,0xff,0x42,0xff,0xd9]))
            case .truncated: data = Data(makeLiveView(image: Data([0xff,0xd8,0xff,0xd9])).dropLast())
            case .emptyOK: break
            case .unexpected: code = 0x2005
            case .timeout: timedOutPhysicalFlight = true; throw GH7CameraError.timeout
            }
            if changeBindingAfterFirst { binding = "SYNTHETIC/SESSION/2" }
        }
        var response = Data(); PTPCodec.append(UInt32(12), to: &response); PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(code, to: &response); PTPCodec.append(tid + UInt32(sent.count % 3 + 1), to: &response)
        return PTPTransportReply(inData: data, responseData: response, correlation: .frameworkCallback(requestTransactionID: tid))
    }
}
private struct ObservationDecoderFixture: LiveViewImageDecoding {
    let clock: ObservationClockFixture
    let delay: Double
    let fails: Bool
    func decode(_ frame: LiveViewFrame) async throws -> LiveViewDecodedImage {
        await clock.advance(delay)
        if fails { throw GH7CameraError.malformed("SYNTHETIC bad JPEG") }
        return LiveViewDecodedImage(encodedImageData: frame.imageData, width: 2, height: 2,
            pixelDigest: "SYNTHETIC_ONLY", decodeMilliseconds: delay * 1000)
    }
}
private actor ObservationDeliveryFixture {
    var count = 0
    func record() { count += 1 }
    func value() -> Int { count }
}
final class BoundedFirstFrameObservationTests: XCTestCase {
    func testIdentityPreflightContinuesSameLaneWithoutAnotherDeviceInfo() async throws {
        let clock = ObservationClockFixture()
        let t = ObservationTransportFixture(clock: clock, replies: [.noImage])
        let lane = FirstFrameObservationLane(transport: t, clock: clock)
        let auth = try permit()
        _ = try await lane.exchange(.identity, authorization: auth, timeout: 10)
        let before = await t.commands(); XCTAssertEqual(before, [0x1001])
        let o = BoundedFirstFrameObservation(lane: lane,
            decoder: ObservationDecoderFixture(clock: clock, delay: 0, fails: false), clock: clock)
        let report = await o.run(authorization: auth, reuseConfirmedIdentity: true)
        let commands = await t.commands()
        XCTAssertEqual(commands.filter { $0 == 0x1001 }.count, 1)
        XCTAssertEqual(commands.filter { $0 == 0x9412 }.count, 2)
        XCTAssertEqual(report.attempts.count, 8)
        XCTAssertNotNil(report.identityExchange)
    }
    func testNoPreparedIdentityOrWrongPermitCannotStart() async throws {
        let clock = ObservationClockFixture()
        let t = ObservationTransportFixture(clock: clock, replies: [.noImage])
        let lane = FirstFrameObservationLane(transport: t, clock: clock)
        let o = BoundedFirstFrameObservation(lane: lane,
            decoder: ObservationDecoderFixture(clock: clock, delay: 0, fails: false), clock: clock)
        let rejected = await o.run(authorization: try permit(), reuseConfirmedIdentity: true)
        XCTAssertNotNil(rejected.failure)
        let empty = await t.commands(); XCTAssertTrue(empty.isEmpty)
        _ = try await lane.exchange(.identity, authorization: try permit(), timeout: 10)
        let wrong = await o.run(authorization: try permit(), reuseConfirmedIdentity: true)
        XCTAssertNotNil(wrong.failure)
        let commands = await t.commands(); XCTAssertEqual(commands, [0x1001])
    }
    private func permit() throws -> FirstFrameObservationAuthorization {
        try FirstFrameObservationAuthorization(expectedFirmware: "1.0", expectedSerialNumber: "TEST",
            humanAuthorizationNote: "SYNTHETIC TEST ONLY; not actual hardware approval",
            expiresAt: Date().addingTimeInterval(250), policy: FirstFrameObservationPolicy())
    }
    private func observer(_ t: ObservationTransportFixture, _ clock: ObservationClockFixture,
                          decodeDelay: Double = 0, decodeFails: Bool = false) -> BoundedFirstFrameObservation {
        BoundedFirstFrameObservation(lane: FirstFrameObservationLane(transport: t, clock: clock),
            decoder: ObservationDecoderFixture(clock: clock, delay: decodeDelay, fails: decodeFails), clock: clock)
    }
    func testBusyAndMetadataOnlyAreDistinctThenFirstImageStops() async throws {
        let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [.busy,.noImage,.image,.image])
        let o = observer(t, clock); let delivery = ObservationDeliveryFixture(); let auth = try permit()
        let report = await o.run(authorization: auth) { _ in await delivery.record() }
        XCTAssertEqual(report.attempts.map(\.outcome), [.busy,.noImagePayload,.decodedImage])
        XCTAssertEqual(report.end, .imageCaptured); XCTAssertFalse(report.decodedRealImage)
        let calls = await t.commands(); XCTAssertEqual(calls, [0x1001,0x9412,0x9706,0x9706,0x9706,0x9412])
        let sleeps = await clock.sleeps(); XCTAssertEqual(sleeps, [0.2,0.1,0.1])
        let deliveries = await delivery.value(); XCTAssertEqual(deliveries, 1)
        let second = await o.run(authorization: auth); XCTAssertEqual(second.attempts.count, 0)
    }
    func testFastNoImageRepliesReachEightButNeverNinth() async throws {
        let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [.noImage])
        let report = await observer(t, clock).run(authorization: try permit())
        XCTAssertEqual(report.attempts.count, 8); XCTAssertEqual(report.end, .requestLimit)
        let calls = await t.commands(); XCTAssertEqual(calls.filter { $0 == 0x9706 }.count, 8)
        XCTAssertEqual(calls.last, 0x9412); XCTAssertNil(report.decodedImage)
    }
    func testMeasuredBusyLatencyRespectsThreeSecondsAndSubmissionHeadroom() async throws {
        let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [.busy], latency: 0.353)
        let report = await observer(t, clock).run(authorization: try permit())
        XCTAssertLessThanOrEqual(report.attempts.count, 8); XCTAssertEqual(report.end, .deadlineHeadroom)
        XCTAssertLessThanOrEqual(report.observationClosedUptime! - report.startAcknowledgedUptime!, 3)
        XCTAssertTrue(report.attempts.allSatisfy { $0.submittedUptime <= report.startAcknowledgedUptime! + 2.6 })
        XCTAssertTrue(report.attempts.allSatisfy { $0.outcome == .busy })
    }
    func testUnknownResponseEmptyOKTruncationAndDecodeFailureNeverRetry() async throws {
        for type in [ObservationReplyFixture.unexpected,.emptyOK,.truncated,.image] {
            let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [type])
            let report = await observer(t, clock, decodeFails: true).run(authorization: try permit())
            XCTAssertEqual(report.attempts.count, 1); XCTAssertEqual(report.end, .failure)
            let calls = await t.commands(); XCTAssertEqual(calls.filter { $0 == 0x9706 }.count, 1)
            XCTAssertEqual(calls.last, 0x9412)
        }
    }
    func testLogicalTimeoutDoesNotCauseNextFrameOrParallelStop() async throws {
        let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [.timeout])
        let o = observer(t, clock); let auth = try permit(); let run = Task { await o.run(authorization: auth) }
        await t.waitUntilCleanupWaiting()
        let pendingCalls = await t.commands(); XCTAssertEqual(pendingCalls, [0x1001,0x9412,0x9706])
        await t.completeActualCallback(); let report = await run.value
        XCTAssertEqual(report.attempts.count, 1); XCTAssertEqual(report.attempts.first?.outcome, .systemError)
        let calls = await t.commands(); XCTAssertEqual(calls, [0x1001,0x9412,0x9706,0x9412])
    }
    func testSerialLaneRejectsReentryBeforeConsumingAnotherFrame() async throws {
        let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [.busy])
        let lane = FirstFrameObservationLane(transport: t, clock: clock); let auth = try permit()
        _ = try await lane.exchange(.identity, authorization: auth, timeout: 10)
        _ = try await lane.exchange(.start, authorization: auth, timeout: 10)
        await t.blockingNextFrame(); let first = Task { try await lane.exchange(.frame, authorization: auth, timeout: 3) }
        await t.waitUntilBlocked()
        do { _ = try await lane.exchange(.frame, authorization: auth, timeout: 3); XCTFail("Reentered serial lease") } catch {}
        await t.releaseFrame(); _ = try await first.value
        let calls = await t.commands(); XCTAssertEqual(calls.filter { $0 == 0x9706 }.count, 1)
    }
    func testDecodeCompletingOutsideWindowCannotClaimFirstFrameAcceptance() async throws {
        let clock = ObservationClockFixture(); let t = ObservationTransportFixture(clock: clock, replies: [.image])
        let delivery = ObservationDeliveryFixture()
        let report = await observer(t, clock, decodeDelay: 3).run(authorization: try permit()) { _ in await delivery.record() }
        XCTAssertEqual(report.end, .deadline); XCTAssertEqual(report.decodedAfterWindow, true)
        let count = await delivery.value(); XCTAssertEqual(count, 0)
        XCTAssertFalse(report.decodedRealImage)
    }
    func testUnapprovedFileAndExcessivePolicyCannotArmDeviceAccess() throws {
        XCTAssertThrowsError(try FirstFrameObservationPolicy(maximumRequests: 9))
        XCTAssertThrowsError(try FirstFrameObservationPolicy(observationSeconds: 4))
        XCTAssertThrowsError(try FirstFrameObservationPolicy(retryWaitSeconds: 0.04))
        let json = """
        {"id":"11111111-1111-1111-1111-111111111111","status":"UNAPPROVED","expectedPhoneProductType":"iPhone19,2","expectedOSVersion":"27.0.1","expectedModel":"DC-GH7","expectedFirmware":"1.8","expectedSerialNumber":"TEST","humanAuthorizationNote":"UNAPPROVED EXAMPLE","expiresAt":"2099-01-01T00:00:00Z","policy":{"maximumRequests":8,"observationSeconds":3,"initialWaitSeconds":0.2,"retryWaitSeconds":0.1,"minimumSubmissionBudgetSeconds":0.4}}
        """
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(FirstFrameObservationApprovalFile.self, from: Data(json.utf8))
        XCTAssertThrowsError(try file.authorization())
    }
    func testSessionBindingChangeClassifiesAsCancelled() async throws {
        let clock = ObservationClockFixture()
        let t = ObservationTransportFixture(clock: clock, replies: [.noImage, .noImage])
        await t.setChangeBindingAfterFirst()
        let report = await observer(t, clock).run(authorization: try permit())
        XCTAssertEqual(report.end, .cancelled)
        XCTAssertNotNil(report.failure)
    }
    func testCameraDeviceInfoRedactedSerialNumberMasksFullSerial() {
        func makeInfo(serial: String) -> CameraDeviceInfo {
            CameraDeviceInfo(
                standardVersion: 100, vendorExtensionID: 0, vendorExtensionVersion: 100,
                vendorExtensionDescription: "", functionalMode: 0, operationsSupported: [],
                eventsSupported: [], propertiesSupported: [], captureFormats: [], imageFormats: [],
                manufacturer: "Panasonic", model: "DC-GH7", deviceVersion: "1.8", serialNumber: serial
            )
        }
        XCTAssertEqual(makeInfo(serial: "000000000000000000XFR2409230005").redactedSerialNumber, "***0005")
        XCTAssertEqual(makeInfo(serial: "1234").redactedSerialNumber, "***")
        XCTAssertEqual(makeInfo(serial: "   ").redactedSerialNumber, "UNKNOWN")
    }
}
