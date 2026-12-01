import XCTest
import Foundation
@testable import GH7TetherCore

private actor PreviewClockFixture: FirstFrameObservationClock {
    var time: Double = 0
    var onSettle: (@Sendable () async throws -> Void)?
    func now() -> Double { time }
    func sleep(seconds: Double) async throws {
        try Task.checkCancellation()
        time += seconds
        if seconds == 0.5, let onSettle {
            self.onSettle = nil
            try await onSettle()
        }
    }
    func duringSettle(_ action: @escaping @Sendable () async throws -> Void) { onSettle = action }
    func advance(_ seconds: Double) { time += seconds }
}
private enum PreviewReplyFixture { case image, busy, noImage, invalid, emptyOK, unexpected, logicalTimeout }
private enum CleanupStopFault: CaseIterable { case drainTimeout, timeout, rejected }

private struct PreviewCommand: Equatable {
    let opcode: UInt16
    let selector: UInt32?
    let cleanup: Bool

    init(_ opcode: UInt16, _ selector: UInt32? = nil, cleanup: Bool = false) {
        self.opcode = opcode; self.selector = selector; self.cleanup = cleanup
    }
}
private struct PreviewSubmission {
    let command: PreviewCommand
    let uptime: Double
    let taskCancelled: Bool
}

/// Pure SYNTHETIC transport: the pending physical flag deliberately survives a logical timeout.
private actor PreviewTransportFixture: ContinuousLiveViewTransport {
    nonisolated let kind = CameraTransportKind.usb
    let clock: PreviewClockFixture
    let replies: [PreviewReplyFixture]
    let latency: Double
    private(set) var trace: [PreviewSubmission] = []
    var submissions: [Double] = []
    var frames = 0, outstanding = 0, maximumOutstanding = 0
    var blockNext = false, callback: CheckedContinuation<Void,Never>?
    var physicalPending = false, stopWaiting = false, drain: CheckedContinuation<Void,Never>?
    var changeBinding = false, binding = "SYNTHETIC/SESSION"
    var rejectStart = false
    var rejectVendorInit = false
    private var preludeHook: (opcode: UInt16, action: @Sendable () async throws -> Void)?
    private var cleanupStopFault: CleanupStopFault?
    private var cleanupStopSubmitted = false, monitorCleanupStopSubmitted = false
    private var desynchronized = false
    var startAckDelay: Double = 0
    var closeSubmissionWindowAfterFirst = false
    init(clock: PreviewClockFixture, replies: [PreviewReplyFixture], latency: Double = 0.01) {
        self.clock = clock; self.replies = replies; self.latency = latency
    }
    func discover() -> [CameraDeviceDescriptor] { [] }
    func openSession(device: CameraDeviceDescriptor) {}
    func closeSession() {}
    func observationSessionBinding() -> String { binding }
    func blockFrame() { blockNext = true }
    func setChangeBinding() { changeBinding = true }
    func setRejectedStart() { rejectStart = true }
    func rejectM3VendorInit() { rejectVendorInit = true }
    func duringPrelude(opcode: UInt16, action: @escaping @Sendable () async throws -> Void) {
        preludeHook = (opcode, action)
    }
    func failM3CleanupStop(with fault: CleanupStopFault) { cleanupStopFault = fault }
    func delayStartAck(by seconds: Double) { startAckDelay = seconds }
    func setSubmissionRace() { closeSubmissionWindowAfterFirst = true }
    func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                         responseDeadlineUptime: Double?) async throws -> PTPTransportReply {
        try await submit(command, cleanup: false, latestSubmission: latestSubmissionUptime,
                         responseDeadline: responseDeadlineUptime)
    }
    func sendContinuousObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                                   responseDeadlineUptime: Double?, cleanup: Bool) async throws -> PTPTransportReply {
        try await submit(command, cleanup: cleanup, latestSubmission: latestSubmissionUptime,
                         responseDeadline: responseDeadlineUptime)
    }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        try await submit(command, cleanup: false, latestSubmission: nil, responseDeadline: nil)
    }
    func waitForFrame() async { while callback == nil { await Task.yield() } }
    func releaseFrame() { callback?.resume(); callback = nil }
    func waitForDrain() async { while !stopWaiting { await Task.yield() } }
    func physicalCallbackArrived() { physicalPending = false; outstanding -= 1; drain?.resume(); drain = nil }
    func snapshot() -> ([UInt16],[Double],Int) { (trace.map(\.command.opcode), submissions, maximumOutstanding) }

    private func submit(_ command: Data, cleanup: Bool, latestSubmission: Double?,
                        responseDeadline: Double?) async throws -> PTPTransportReply {
        let op = try PTPCodec.uint16(command, at: 6), tid = try PTPCodec.uint32(command, at: 8)
        let selector = command.count == 16 ? try PTPCodec.uint32(command, at: 12) : nil
        let isStart = op == 0x9412 && selector == 0x0d000010
        let cleanupStop = cleanup && op == 0x9412 && selector == 0x0d000011
        let cleanupOff = cleanup && op == 0x9705 && selector == 0x800500f1
        if !cleanup {
            try Task.checkCancellation()
            guard !desynchronized else { throw GH7CameraError.transport("Synthetic transport desynchronized") }
        }
        if cleanupStop, cleanupStopFault == .drainTimeout { throw GH7CameraError.drainTimeout }
        if cleanup, physicalPending {
            stopWaiting = true
            await withCheckedContinuation { drain = $0 }
        }
        if (cleanupStop && cleanupStopSubmitted) || (cleanupOff && monitorCleanupStopSubmitted) {
            throw GH7CameraError.busy
        }
        if op == 0x9706, frames > 0, closeSubmissionWindowAfterFirst {
            await clock.advance(60 - (await clock.now()))
        }
        let submitted = await clock.now()
        guard submitted <= (latestSubmission ?? .infinity), submitted < (responseDeadline ?? .infinity) else {
            throw FirstFrameObservationError.windowClosed
        }
        XCTAssertEqual(outstanding, 0, "No speculative command while a physical callback is outstanding")
        if isStart { cleanupStopSubmitted = false; monitorCleanupStopSubmitted = false }
        if cleanupStop { cleanupStopSubmitted = true }
        if cleanupOff { monitorCleanupStopSubmitted = true }
        trace.append(PreviewSubmission(command: PreviewCommand(op, selector, cleanup: cleanup),
                                       uptime: submitted, taskCancelled: Task.isCancelled))
        outstanding += 1; maximumOutstanding = max(maximumOutstanding, outstanding)
        defer { if !physicalPending { outstanding -= 1 } }
        if !cleanup, let preludeHook, preludeHook.opcode == op {
            self.preludeHook = nil
            do { try await preludeHook.action() }
            catch { desynchronized = true; throw error }
        }
        var data = Data(), code: UInt16 = 0x2001
        if op == 0x1001 { data = makeDeviceInfo() }
        if op == 0x9102, rejectVendorInit { code = 0x2019 }
        if isStart {
            if rejectStart { code = 0x2019 }
            await clock.advance(startAckDelay)
        }
        if cleanupStop {
            if cleanupStopFault == .rejected { code = 0x2019 }
            if cleanupStopFault == .timeout {
                desynchronized = true
                throw GH7CameraError.timeout
            }
        }
        if op == 0x9706 {
            submissions.append(submitted)
            if blockNext { blockNext = false; await withCheckedContinuation { callback = $0 } }
            let reply = replies[min(frames,replies.count-1)]; frames += 1
            await clock.advance(latency)
            switch reply {
            case .image: data = makeLiveView(image:Data([0xff,0xd8,0xff,0x42,0xff,0xd9]))
            case .busy: code = 0x2019
            case .noImage: data = makeLiveView(image:Data())
            case .invalid: data = Data([1,2,3])
            case .emptyOK: break
            case .unexpected: code = 0x2005
            case .logicalTimeout: physicalPending = true; throw GH7CameraError.timeout
            }
            if changeBinding { binding = "SYNTHETIC/REPLACED" }
        }
        var response = Data(); PTPCodec.append(UInt32(12),to:&response); PTPCodec.append(UInt16(3),to:&response)
        PTPCodec.append(code,to:&response); PTPCodec.append(tid+UInt32(trace.count%3+1),to:&response)
        return PTPTransportReply(inData:data,responseData:response,correlation:.frameworkCallback(requestTransactionID:tid))
    }
}
private struct PreviewDecoderFixture: LiveViewImageDecoding {
    let clock: PreviewClockFixture
    var fails = false
    func decode(_ frame: LiveViewFrame) async throws -> LiveViewDecodedImage {
        if fails { throw GH7CameraError.malformed("SYNTHETIC decoder failure") }
        await clock.advance(0.001)
        return LiveViewDecodedImage(encodedImageData:frame.imageData,width:2,height:2,pixelDigest:"SYNTHETIC_PIXEL_DIGEST",decodeMilliseconds:1)
    }
}
final class ContinuousLiveViewTests: XCTestCase {
    private let m3Prelude = [
        PreviewCommand(0x1001), PreviewCommand(0x9102, 0x00010001),
        PreviewCommand(0x9412, 0x0d000011), PreviewCommand(0x9705, 0x800500f1)
    ]
    private let m3Cleanup = [
        PreviewCommand(0x9412, 0x0d000011, cleanup: true),
        PreviewCommand(0x9705, 0x800500f1, cleanup: true)
    ]
    private let start = PreviewCommand(0x9412, 0x0d000010)

    private func authorization(duration: Double = 60, maximumRequests: Int = 600) throws -> ContinuousLiveViewAuthorization {
        try ContinuousLiveViewAuthorization(identity:FirstFrameObservationAuthorization(expectedFirmware:"1.0",
            expectedSerialNumber:"TEST",humanAuthorizationNote:"SYNTHETIC TEST ONLY, NEVER HARDWARE AUTHORIZATION",
            expiresAt:Date().addingTimeInterval(250),policy:FirstFrameObservationPolicy()),
            policy:ContinuousLiveViewPolicy(durationSeconds: duration, maximumRequests: maximumRequests))
    }

    func testM3ColdStartUsesOrdinaryDefensiveCommandsAndIndependentTailAtExactDelays() async throws {
        let clock = PreviewClockFixture()
        let transport = PreviewTransportFixture(clock: clock, replies: [.image])
        let controller = ContinuousLiveView(transport: transport, decoder: PreviewDecoderFixture(clock: clock),
                                            clock: clock, startupSequence: .gh7ColdStartM3)
        let report = await controller.run(authorization: try authorization(), onFrame: { _, _ in await controller.requestStop() })
        let trace = await transport.trace
        XCTAssertEqual(trace.map(\.command), m3Prelude + [start, PreviewCommand(0x9706)] + m3Cleanup)
        XCTAssertEqual(trace.count, 8)
        guard trace.count == 8 else { return }
        XCTAssertEqual(trace[4].uptime - trace[3].uptime, 0.500, accuracy: 0.000001)
        XCTAssertEqual(trace[5].uptime - (try XCTUnwrap(report.startAcknowledgedUptime)), 0.426, accuracy: 0.000001)
        XCTAssertEqual(report.decodedFrames, 1)
        XCTAssertEqual(report.end, .manualStop)
        assertConfirmedM3Cleanup(report)
    }

    func testM3ExplicitRejectionOfVendorInitOrFormalStartDoesNotSubmitCleanup() async throws {
        for rejectVendor in [true, false] {
            let clock = PreviewClockFixture()
            let transport = PreviewTransportFixture(clock: clock, replies: [.image])
            if rejectVendor { await transport.rejectM3VendorInit() }
            else { await transport.setRejectedStart() }
            let controller = ContinuousLiveView(transport: transport, decoder: PreviewDecoderFixture(clock: clock),
                                                clock: clock, startupSequence: .gh7ColdStartM3)
            let report = await controller.run(authorization: try authorization())
            let trace = await transport.trace
            XCTAssertEqual(trace.map(\.command), rejectVendor ? Array(m3Prelude.prefix(2)) : m3Prelude + [start])
            XCTAssertEqual(report.end, .failure)
            XCTAssertNil(report.startAcknowledgedUptime)
            XCTAssertNil(report.stopResponseCode)
            XCTAssertNil(report.monitorOffResponseCode)
            XCTAssertNotNil(report.cleanupCompletedUptime)
        }
    }

    func testM3CleanupMonitorOffSurvivesStopDrainTimeoutLogicalTimeoutAndRejection() async throws {
        for fault in CleanupStopFault.allCases {
            let clock = PreviewClockFixture()
            let transport = PreviewTransportFixture(clock: clock, replies: [.image])
            await transport.failM3CleanupStop(with: fault)
            let controller = ContinuousLiveView(transport: transport, decoder: PreviewDecoderFixture(clock: clock),
                                                clock: clock, startupSequence: .gh7ColdStartM3)
            let report = await controller.run(authorization: try authorization(), onFrame: { _, _ in await controller.requestStop() })
            XCTAssertEqual(report.end, .manualStop)
            XCTAssertNotNil(report.stopFailure)
            XCTAssertEqual(report.stopResponseCode, fault == .rejected ? 0x2019 : nil)
            XCTAssertEqual(report.monitorOffResponseCode, 0x2001)
            XCTAssertNotNil(report.cleanupCompletedUptime)
            let trace = await transport.trace
            let tail = fault == .drainTimeout ? Array(m3Cleanup.suffix(1)) : m3Cleanup
            XCTAssertEqual(trace.map(\.command), m3Prelude + [start, PreviewCommand(0x9706)] + tail)
        }
    }

    func testM3PreludeInterruptionMatrixStillSubmitsBothCleanupCommands() async throws {
        let interruptions: [ContinuousLiveViewEnd] = [.failure, .cancelled, .manualStop]
        let checkpoints: [(opcode: UInt16?, commands: Int)] = [(0x9412, 3), (0x9705, 4), (nil, 4)]
        for checkpoint in checkpoints {
            for end in interruptions {
                let clock = PreviewClockFixture()
                let transport = PreviewTransportFixture(clock: clock, replies: [.image])
                let controller = ContinuousLiveView(transport: transport, decoder: PreviewDecoderFixture(clock: clock),
                                                    clock: clock, startupSequence: .gh7ColdStartM3)
                let interrupt: @Sendable () async throws -> Void = {
                    switch end {
                    case .failure: throw GH7CameraError.timeout
                    case .cancelled:
                        withUnsafeCurrentTask { $0?.cancel() }
                        try Task.checkCancellation()
                    default: await controller.requestStop()
                    }
                }
                if let opcode = checkpoint.opcode { await transport.duringPrelude(opcode: opcode, action: interrupt) }
                else { await clock.duringSettle(interrupt) }
                let auth = try authorization()
                let report = await Task { await controller.run(authorization: auth) }.value
                let context = "checkpoint \(String(describing: checkpoint.opcode)), interruption \(end)"
                XCTAssertEqual(report.end, end, context)
                XCTAssertNil(report.startAcknowledgedUptime, context)
                assertConfirmedM3Cleanup(report)
                let trace = await transport.trace
                XCTAssertEqual(trace.map(\.command), Array(m3Prelude.prefix(checkpoint.commands)) + m3Cleanup, context)
                XCTAssertTrue(trace.suffix(2).allSatisfy { !$0.taskCancelled }, context)
            }
        }
    }

    func testFiveMinuteM3MonitoringCrossesAdmissionTTLAndHonorsBothMonotonicLimits() async throws {
        for (maximumRequests, end) in [(3000, ContinuousLiveViewEnd.durationLimit), (1800, .requestLimit)] {
            let clock = PreviewClockFixture()
            let auth = try authorization(duration: 300, maximumRequests: maximumRequests)
            let transport = PreviewTransportFixture(clock: clock, replies: [.image], latency: 0.01)
            let wallStart = auth.identity.expiresAt.addingTimeInterval(-120)
            let controller = ContinuousLiveView(transport: transport, decoder: PreviewDecoderFixture(clock: clock),
                clock: clock, startupSequence: .gh7ColdStartM3, wallNow: { wallStart.addingTimeInterval(await clock.now()) })
            let report = await controller.run(authorization: auth)
            let ack = try XCTUnwrap(report.startAcknowledgedUptime)
            let last = try XCTUnwrap(report.frames.last)
            XCTAssertEqual(report.end, end)
            XCTAssertNil(report.failure)
            XCTAssertGreaterThan(last.submittedUptime, 120)
            XCTAssertTrue(report.frames.allSatisfy { $0.submittedUptime < ack + 300 })
            XCTAssertEqual(report.decodedFrames, report.frames.count)
            if end == .durationLimit {
                XCTAssertEqual(report.elapsedSeconds, 300, accuracy: 0.000001)
                XCTAssertEqual(report.frames.count, 2996)
                XCTAssertGreaterThan(last.submittedUptime - ack, 299.9)
                let submissions = report.frames.map(\.submittedUptime)
                XCTAssertTrue(zip(submissions.dropFirst(), submissions).allSatisfy { abs($0 - $1 - 0.1) < 0.000001 })
            } else {
                XCTAssertEqual(report.frames.count, 1800)
                XCTAssertLessThan(report.submissionWindowSeconds, 300)
            }
            assertConfirmedM3Cleanup(report)
        }
    }

    private func assertConfirmedM3Cleanup(_ report: ContinuousLiveViewReport, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(report.stopResponseCode, 0x2001, file: file, line: line)
        XCTAssertEqual(report.monitorOffResponseCode, 0x2001, file: file, line: line)
        XCTAssertNil(report.stopFailure, file: file, line: line)
        XCTAssertNil(report.monitorOffFailure, file: file, line: line)
        XCTAssertNotNil(report.cleanupCompletedUptime, file: file, line: line)
    }

    func testM3StartAcknowledgedAfterAdmissionTTLDoesNotOpenPreview() async throws {
        let clock = PreviewClockFixture(), auth = try authorization()
        let transport = PreviewTransportFixture(clock: clock, replies: [.image])
        await transport.delayStartAck(by: 101)
        let wallStart = auth.identity.expiresAt.addingTimeInterval(-100)
        let controller = ContinuousLiveView(transport: transport, decoder: PreviewDecoderFixture(clock: clock),
            clock: clock, startupSequence: .gh7ColdStartM3, wallNow: { wallStart.addingTimeInterval(await clock.now()) })
        let report = await controller.run(authorization: auth)
        XCTAssertEqual(report.end, .failure)
        XCTAssertNil(report.startAcknowledgedUptime)
        XCTAssertTrue(report.frames.isEmpty)
        XCTAssertEqual(report.stopResponseCode, 0x2001)
        XCTAssertEqual(report.monitorOffResponseCode, 0x2001)
    }
    func testSixtySecondObservationIsSerialRateBoundedAndNeverReplaysStart() async throws {
        let clock = PreviewClockFixture(), auth = try authorization()
        let t = PreviewTransportFixture(clock:clock,replies:[.image])
        let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let r = await c.run(authorization:auth)
        let (ops,times,maximum) = await t.snapshot()
        XCTAssertEqual(maximum,1); XCTAssertEqual(ops.filter{$0==0x1001}.count,1)
        XCTAssertEqual(ops.filter{$0==0x9412}.count,2); XCTAssertEqual(ops.last,0x9412)
        XCTAssertGreaterThan(r.decodedFrames,500); XCTAssertLessThanOrEqual(r.frames.count,600)
        XCTAssertLessThanOrEqual(r.elapsedSeconds,60.000001); XCTAssertEqual(r.end,.durationLimit)
        XCTAssertTrue(zip(times.dropFirst(),times).allSatisfy{$0-$1 >= 0.1-0.000001})
        XCTAssertEqual(r.distinctPixelDigests,1); XCTAssertEqual(r.repeatedConsecutivePixels,r.decodedFrames-1)
        XCTAssertEqual(r.stopResponseCode,0x2001)
        XCTAssertTrue(ops.allSatisfy{[UInt16(0x1001),0x9412,0x9706].contains($0)})
        let count = ops.count; let rejected = await c.run(authorization:auth)
        XCTAssertNotNil(rejected.failure); let after = await t.snapshot(); XCTAssertEqual(after.0.count,count)
    }
    func testBusyAndMetadataOnlyRecoverThenManualStopDoesNotChangeRecipe() async throws {
        let clock = PreviewClockFixture(); let t = PreviewTransportFixture(clock:clock,replies:[.busy,.noImage,.image])
        let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let r = await c.run(authorization:try authorization(),onFrame:{ _,_ in await c.requestStop() })
        XCTAssertEqual(r.frames.map(\.outcome),[.busy,.noImagePayload,.decodedImage])
        XCTAssertEqual(r.busyCount,1); XCTAssertEqual(r.noImageCount,1); XCTAssertEqual(r.decodedFrames,1)
        XCTAssertEqual(r.end,.manualStop); XCTAssertNotNil(r.firstFrameMilliseconds)
        let (ops,times,_) = await t.snapshot(); XCTAssertEqual(ops,[0x1001,0x9412,0x9706,0x9706,0x9706,0x9412])
        XCTAssertTrue(zip(times.dropFirst(),r.frames).allSatisfy{$0-$1.completedUptime! >= 0.1-0.000001})
    }
    func testNoFirstFrameStopsAtEightAndPersistentFailuresAfterSuccessStopAtTen() async throws {
        for replies in [[PreviewReplyFixture.busy],[.image]+Array(repeating:.noImage,count:10)] {
            let clock = PreviewClockFixture(); let t = PreviewTransportFixture(clock:clock,replies:replies)
            let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
            let r = await c.run(authorization:try authorization())
            XCTAssertEqual(r.frames.count,replies.count==1 ? 8 : 11)
            XCTAssertEqual(r.end,replies.count==1 ? .firstFrameLimit : .softFailureLimit)
            XCTAssertEqual(r.stopResponseCode,0x2001)
        }
    }
    func testUnknownInvalidEmptyAndDecodeFailureEachStopWithoutRetry() async throws {
        for type in [PreviewReplyFixture.unexpected,.invalid,.emptyOK,.image] {
            let clock = PreviewClockFixture(); let t = PreviewTransportFixture(clock:clock,replies:[type])
            let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock,fails:true),clock:clock)
            let r = await c.run(authorization:try authorization())
            XCTAssertEqual(r.frames.count,1); XCTAssertEqual(r.end,.failure); XCTAssertNotNil(r.failure)
            let ops = await t.snapshot(); XCTAssertEqual(ops.0,[0x1001,0x9412,0x9706,0x9412])
        }
    }
    func testStopDuringPhysicalRequestDoesNotSubmitUntilCallbackCompletes() async throws {
        let clock = PreviewClockFixture(); let t = PreviewTransportFixture(clock:clock,replies:[.image])
        await t.blockFrame()
        let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let auth = try authorization(); let task = Task { await c.run(authorization:auth) }
        await t.waitForFrame(); await c.requestStop()
        let before = await t.snapshot(); XCTAssertEqual(before.0,[0x1001,0x9412,0x9706])
        await t.releaseFrame(); let r = await task.value
        XCTAssertEqual(r.end,.manualStop); let after = await t.snapshot(); XCTAssertEqual(after.0.last,0x9412)
        XCTAssertEqual(after.0.filter{$0==0x9706}.count,1); XCTAssertEqual(after.2,1)
    }
    func testLogicalTimeoutKeepsPhysicalLeaseUntilLateCallbackBeforeStop() async throws {
        let clock = PreviewClockFixture(); let t = PreviewTransportFixture(clock:clock,replies:[.logicalTimeout])
        let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let auth = try authorization(); let task = Task { await c.run(authorization:auth) }
        await t.waitForDrain()
        let before = await t.snapshot(); XCTAssertEqual(before.0,[0x1001,0x9412,0x9706])
        await t.physicalCallbackArrived(); let r = await task.value
        XCTAssertEqual(r.end,.failure); XCTAssertEqual(r.frames.count,1)
        let after = await t.snapshot(); XCTAssertEqual(after.2,1); XCTAssertEqual(after.0.last,0x9412)
    }
    func testSessionReplacementDoesNotControlNewSessionAndStopBeforeRunSendsNothing() async throws {
        let clock = PreviewClockFixture(); let t = PreviewTransportFixture(clock:clock,replies:[.image])
        await t.setChangeBinding()
        let c = ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let r = await c.run(authorization:try authorization())
        XCTAssertNotNil(r.failure); XCTAssertNotNil(r.stopFailure)
        let calls = await t.snapshot(); XCTAssertEqual(calls.0,[0x1001,0x9412,0x9706])
        let t2 = PreviewTransportFixture(clock:clock,replies:[.image])
        let c2 = ContinuousLiveView(transport:t2,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        await c2.requestStop(); let stopped = await c2.run(authorization:try authorization())
        XCTAssertEqual(stopped.end,.manualStop); let zero = await t2.snapshot(); XCTAssertTrue(zero.0.isEmpty)
    }
    func testRejectedStartDoesNotAuthorizeGetOrStopAndLateFirstReplyIsNotDecoded() async throws {
        let clock=PreviewClockFixture(),t=PreviewTransportFixture(clock:PreviewClockFixture(),replies:[.image])
        await t.setRejectedStart()
        let c=ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let rejected=await c.run(authorization:try authorization())
        XCTAssertEqual(rejected.end,.failure);let calls=await t.snapshot();XCTAssertEqual(calls.0,[0x1001,0x9412])
        let late=PreviewTransportFixture(clock:clock,replies:[.image],latency:3.1)
        let c2=ContinuousLiveView(transport:late,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let r=await c2.run(authorization:try authorization())
        XCTAssertEqual(r.end,.failure);XCTAssertEqual(r.decodedFrames,0);XCTAssertEqual(r.frames.count,1)
        let after=await late.snapshot();XCTAssertEqual(after.0,[0x1001,0x9412,0x9706,0x9412])
    }
    func testLastPhysicalCallbackMayDrainAfterWindowButNoNewSubmissionAtSixtySeconds() async throws {
        let clock=PreviewClockFixture(),auth=try authorization()
        let t=PreviewTransportFixture(clock:clock,replies:[.image],latency:0.8)
        let c=ContinuousLiveView(transport:t,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let r=await c.run(authorization:auth)
        let calls=await t.snapshot()
        XCTAssertTrue(calls.1.allSatisfy{$0 < 60})
        XCTAssertGreaterThanOrEqual(r.elapsedSeconds,60);XCTAssertLessThanOrEqual(r.elapsedSeconds,62)
        XCTAssertEqual(r.end,.durationLimit);XCTAssertEqual(r.stopResponseCode,0x2001)
        XCTAssertLessThanOrEqual(r.frames.count,600);XCTAssertEqual(calls.2,1)
    }
    func testPlatformSubmissionDeadlineRaceFinishesWithoutSendingOutsideWindow() async throws {
        let clock=PreviewClockFixture()
        // Same clock for adapter/core makes the simulated scheduling delay observable at exactly60s.
        let actual=PreviewTransportFixture(clock:clock,replies:[.image]);await actual.setSubmissionRace()
        let c=ContinuousLiveView(transport:actual,decoder:PreviewDecoderFixture(clock:clock),clock:clock)
        let r=await c.run(authorization:try authorization())
        XCTAssertEqual(r.end,.durationLimit);XCTAssertNil(r.failure)
        let calls=await actual.snapshot();XCTAssertEqual(calls.0,[0x1001,0x9412,0x9706,0x9412])
        XCTAssertEqual(r.frames.last?.outcome,.lateReply)
    }
    func testSessionBindingChangeClassifiesAsCancelled() async throws {
        let clock = PreviewClockFixture()
        let t = PreviewTransportFixture(clock: clock, replies: [.image, .image])
        await t.setChangeBinding()
        let c = ContinuousLiveView(transport: t, decoder: PreviewDecoderFixture(clock: clock), clock: clock)
        let r = await c.run(authorization: try authorization())
        XCTAssertEqual(r.end, .cancelled)
        XCTAssertNotNil(r.failure)
    }
    func testSlowSoftFailureStopsImmediatelyAtTwoSecondBudgetWithoutExtraSleep() async throws {
        let clock = PreviewClockFixture()
        // First frame decodes in 0.01s; second frame returns slow .busy taking 2.05s (>= 2.0s soft failure budget).
        let t = PreviewTransportFixture(clock: clock, replies: [.image, .busy], latency: 2.05)
        let c = ContinuousLiveView(transport: t, decoder: PreviewDecoderFixture(clock: clock), clock: clock)
        let r = await c.run(authorization: try authorization())
        XCTAssertEqual(r.end, .softFailureLimit)
        XCTAssertEqual(r.frames.count, 2)
        XCTAssertEqual(r.frames.map(\.outcome), [.decodedImage, .busy])
        // Immediately exited after 2nd reply without sleeping an extra 100ms.
        let closedUptime = try XCTUnwrap(r.observationClosedUptime)
        let lastCompleted = try XCTUnwrap(r.frames.last?.completedUptime)
        XCTAssertEqual(closedUptime, lastCompleted, accuracy: 0.0001)
    }
}
