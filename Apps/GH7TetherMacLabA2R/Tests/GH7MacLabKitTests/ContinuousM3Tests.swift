import XCTest
import Foundation
import GH7TetherCore
@testable import GH7MacLabKit

private struct FastSimulatedDecoder: LiveViewImageDecoding {
    func decode(_ frame: LiveViewFrame) async throws -> LiveViewDecodedImage {
        LiveViewDecodedImage(encodedImageData: frame.imageData, width: 640, height: 480,
            pixelDigest: "SIMULATED_FAST_DECODER_NOT_PIXEL_EVIDENCE", decodeMilliseconds: 0.01)
    }
}

final class ContinuousM3Tests: XCTestCase {
    private func packageRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }
        return url
    }
    private func round3Root() -> URL {
        URL(fileURLWithPath: (ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
    }
    private func tmp(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gh7-m3-preview-test-\(name)-\(UUID().uuidString)")
    }
    private func previewPlan(_ name: String) throws -> (PreviewPlan, Data) {
        let url = packageRoot().appendingPathComponent("PreviewPlans/\(name)")
        let data = try Data(contentsOf: url)
        return (try LabJSON.decoder().decode(PreviewPlan.self, from: data), data)
    }
    private func response(_ code: UInt16 = 0x2001) -> Data {
        var data = Data()
        PTPCodec.append(UInt32(12), to: &data); PTPCodec.append(UInt16(3), to: &data)
        PTPCodec.append(code, to: &data); PTPCodec.append(UInt32(777), to: &data)
        return data
    }
    private func info() -> Data {
        var data = Data()
        PTPCodec.append(UInt16(100), to: &data); PTPCodec.append(UInt32(28), to: &data); PTPCodec.append(UInt16(100), to: &data)
        func text(_ string: String) {
            let words = Array(string.utf16) + [0]
            data.append(UInt8(words.count))
            for word in words { PTPCodec.append(word, to: &data) }
        }
        text(""); PTPCodec.append(UInt16(0), to: &data)
        for _ in 0..<5 { PTPCodec.append(UInt32(0), to: &data) }
        for string in ["Panasonic", "DC-GH7", "1.8", "000000000000000000XFR2409230005"] { text(string) }
        return data
    }

    func testM3PreviewTemplatesAreExpiredAndShapeValid() throws {
        let (p60, _) = try previewPlan("mac-m3-preview60-v1.json")
        let (p300, _) = try previewPlan("mac-m3-preview300-v1.json")
        XCTAssertEqual(p60.plan, "mac-m3-preview60-v1")
        XCTAssertEqual(p300.plan, "mac-m3-preview300-v1")
        XCTAssertEqual(p60.identityPlan.totalSubmissionSeconds, 90)
        XCTAssertEqual(p300.identityPlan.totalSubmissionSeconds, 330)
        XCTAssertEqual(p300.policy.maximumRequests, 3000)
        XCTAssertEqual(p60.status, "UNAPPROVED_TEMPLATE_EXPIRED_NOT_HARDWARE_PERMISSION")
        XCTAssertEqual(p300.status, "UNAPPROVED_TEMPLATE_EXPIRED_NOT_HARDWARE_PERMISSION")
        XCTAssertThrowsError(try p60.validate(hostID: "REPLACE_WITH_HOST_ID"))
        XCTAssertThrowsError(try p300.validate(hostID: "REPLACE_WITH_HOST_ID"))
        XCTAssertNoThrow(try p300.policy.validate())
        XCTAssertThrowsError(try ContinuousLiveViewPolicy(durationSeconds: 301, maximumRequests: 1800))
        let cycle = try JSONSerialization.jsonObject(with: Data(contentsOf: packageRoot().appendingPathComponent("PreviewPlans/mac-m3-preview3cycles-v1.json"))) as? [String: Any]
        XCTAssertEqual(cycle?["designOnly"] as? Bool, true)
        XCTAssertEqual(cycle?["cycles"] as? Int, 3)
    }

    func testArchivedP300ApprovalDecodesAndValidatesWithItsOriginalQuota() throws {
        let repo = packageRoot().deletingLastPathComponent().deletingLastPathComponent()
        let journal = repo.appendingPathComponent(
            "Docs/GH7_TETHER_M3_PLAN_2026-11-26/P300-run/evidence/9BAA0A8B-46BF-4FB2-881A-9EBB98D0FD88/approval.json")
        let archived = try LabJSON.decoder().decode(PreviewPlan.self, from: Data(contentsOf: journal))
        XCTAssertEqual(archived.policy.durationSeconds, 300)
        XCTAssertEqual(archived.policy.maximumRequests, 1800)
        try archived.validate(hostID: archived.expectedHostID, now: archived.expiresAt.addingTimeInterval(-100))
    }

    func testM3PreviewGateRequiresWinningPreludeAndAdmitsCleanupPair() throws {
        var gate = PreviewCommandGate(m3ColdStart: true)
        let plan = try previewPlan("mac-m3-preview60-v1.json").0.identityPlan
        let identity = try PTPCodec.command(opcode: 0x1001, transactionID: 1)
        let vendor = try PTPCodec.command(opcode: 0x9102, transactionID: 2, parameters: [0x00010001])
        let defensiveStop = try PTPCodec.command(opcode: 0x9412, transactionID: 3, parameters: [0x0d000011])
        let preMonitorOff = try PTPCodec.command(opcode: 0x9705, transactionID: 4, parameters: [0x800500f1])
        let start = try PTPCodec.command(opcode: 0x9412, transactionID: 5, parameters: [0x0d000010])
        let frame = try PTPCodec.command(opcode: 0x9706, transactionID: 6)
        let stop = try PTPCodec.command(opcode: 0x9412, transactionID: 7, parameters: [0x0d000011])
        let cleanupMonitorOff = try PTPCodec.command(opcode: 0x9705, transactionID: 8, parameters: [0x800500f1])

        try gate.admit(command: identity, outData: nil)
        try gate.observe(command: identity, response: response(), inData: info(), plan: plan)
        XCTAssertThrowsError(try gate.admit(command: start, outData: nil))
        try gate.admit(command: vendor, outData: nil)
        try gate.observe(command: vendor, response: response(), inData: Data(), plan: plan)
        var preludeFailure = gate
        try preludeFailure.admit(command: stop, outData: nil, cleanup: true)
        try preludeFailure.admit(command: cleanupMonitorOff, outData: nil, cleanup: true)
        XCTAssertThrowsError(try preludeFailure.admit(command: defensiveStop, outData: nil))
        XCTAssertThrowsError(try gate.admit(command: start, outData: nil))
        try gate.admit(command: defensiveStop, outData: nil)
        try gate.observe(command: defensiveStop, response: response(), inData: Data(), plan: plan)
        XCTAssertThrowsError(try gate.admit(command: start, outData: nil))
        try gate.admit(command: preMonitorOff, outData: nil)
        try gate.observe(command: preMonitorOff, response: response(), inData: Data(), plan: plan)
        try gate.admit(command: start, outData: nil)
        try gate.observe(command: start, response: response(), inData: Data(), plan: plan)
        try gate.admit(command: frame, outData: nil)
        try gate.observe(command: frame, response: response(), inData: Data([1]), plan: plan)
        var stopCouldNotDrain = gate
        try stopCouldNotDrain.admit(command: cleanupMonitorOff, outData: nil, cleanup: true)
        XCTAssertThrowsError(try stopCouldNotDrain.admit(command: frame, outData: nil))
        XCTAssertThrowsError(try stopCouldNotDrain.admit(command: stop, outData: nil, cleanup: true))
        XCTAssertThrowsError(try stopCouldNotDrain.admit(command: cleanupMonitorOff, outData: nil, cleanup: true))
        try gate.admit(command: stop, outData: nil, cleanup: true)
        // Cleanup F1 remains admissible even if Stop's response was not a success.
        try gate.observe(command: stop, response: response(0x2019), inData: Data(), plan: plan, cleanup: true)
        try gate.admit(command: cleanupMonitorOff, outData: nil, cleanup: true)
        XCTAssertThrowsError(try gate.admit(command: cleanupMonitorOff, outData: nil, cleanup: true))
    }

    @MainActor func testManualStopDrainsAndRunsM3CleanupPair() async throws {
        let (plan, bytes) = try previewPlan("mac-m3-preview60-v1.json")
        let out = tmp("manual-stop")
        let report = try await ContinuousPreviewSimulation.run(plan: plan, planBytes: bytes,
            round3Root: round3Root(), output: out, scenario: .manualStop, injectedDecoder: FastSimulatedDecoder())
        XCTAssertEqual(report.end, .manualStop)
        XCTAssertEqual(report.decodedFrames, 20)
        XCTAssertEqual(report.stopResponseCode, 0x2001)
        XCTAssertEqual(report.monitorOffResponseCode, 0x2001)
        for file in ["observation.json", "preview-observation.json", "distributions.json", "resource-samples.json", "presentation.json", "declared-image.jpg"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent(file).path), file)
        }
    }

    @MainActor func testPostWindowCallbackDoesNotLockOutCleanupPair() async throws {
        let (plan, bytes) = try previewPlan("mac-m3-preview60-v1.json")
        let out = tmp("post-window")
        let report = try await ContinuousPreviewSimulation.run(plan: plan, planBytes: bytes,
            round3Root: round3Root(), output: out, scenario: .postWindowCallback, injectedDecoder: FastSimulatedDecoder())
        XCTAssertEqual(report.end, .durationLimit)
        XCTAssertGreaterThan(report.postWindowCallbackSeconds, 0.5)
        XCTAssertEqual(report.stopResponseCode, 0x2001)
        XCTAssertEqual(report.monitorOffResponseCode, 0x2001)
        XCTAssertEqual(report.frames.last?.requestMilliseconds, 1500)
        let observation = try JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent("observation.json"))) as? [String: Any]
        XCTAssertEqual(observation?["stopConfirmed"] as? Bool, true)
        XCTAssertEqual(observation?["coverageComplete"] as? Bool, true)
    }

    @MainActor func testFiveMinutePreviewRunsAcrossAdmissionExpiryAndSamplesFullWindow() async throws {
        let (plan, bytes) = try previewPlan("mac-m3-preview300-v1.json")
        let out = tmp("five-minute")
        defer { try? FileManager.default.removeItem(at: out) }
        let report = try await ContinuousPreviewSimulation.run(plan: plan, planBytes: bytes,
            round3Root: round3Root(), output: out, scenario: .duration, injectedDecoder: FastSimulatedDecoder())
        let ack = try XCTUnwrap(report.startAcknowledgedUptime)
        XCTAssertEqual(report.end, .durationLimit)
        XCTAssertNil(report.failure)
        XCTAssertEqual(report.elapsedSeconds, 300, accuracy: 0.0001)
        XCTAssertGreaterThan(report.frames.last?.submittedUptime ?? 0, 240, "Virtual approval expires at t=240")
        XCTAssertTrue(report.frames.allSatisfy { $0.submittedUptime < ack + 300 })
        XCTAssertEqual(report.decodedFrames, 2996)
        XCTAssertEqual(report.frames.count, 2996)
        XCTAssertEqual(report.stopResponseCode, 0x2001)
        XCTAssertEqual(report.monitorOffResponseCode, 0x2001)
        let samples = try JSONDecoder().decode([PreviewResourceSample].self,
            from: Data(contentsOf: out.appendingPathComponent("resource-samples.json")))
        XCTAssertGreaterThan(samples.count, 100)
        XCTAssertGreaterThanOrEqual(samples.last?.uptime ?? 0, ack + 300)
        let observation = try LabJSON.decoder().decode(RecipeRunResult.self,
            from: Data(contentsOf: out.appendingPathComponent("observation.json")))
        XCTAssertEqual(observation.requestAttempts, report.frames.count + 7)
        let inData = try Data(contentsOf: out.appendingPathComponent("request-6-inData.bin"))
        let firstFrame = try XCTUnwrap(LiveViewFrameParser.inspect(inData).frame)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("declared-image.jpg")), firstFrame.imageData)
    }

    @MainActor func testWindowClosedBeforeCommitLeavesNoIntentOrOrphanCommand() async throws {
        let (plan, _) = try previewPlan("mac-m3-preview60-v1.json")
        let out = tmp("closed-window")
        defer { try? FileManager.default.removeItem(at: out) }
        let journal = try EvidenceJournal(folder: out)
        let clock = SimulatedContinuousClock()
        let transport = try SimulatedContinuousTransport(round3Root: round3Root(), journal: journal, clock: clock,
                                                          scenario: .duration, plan: plan)
        let start = try PTPCodec.command(opcode: 0x9412, transactionID: 1, parameters: [0x0d000010])
        _ = try await transport.sendObservation(command: start, timeout: 2, latestSubmissionUptime: nil, responseDeadlineUptime: nil)
        let before = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        let cutoff = clock.value + 60
        let frame = try PTPCodec.command(opcode: 0x9706, transactionID: 2)
        clock.advance(60)
        do {
            _ = try await transport.sendObservation(command: frame, timeout: 2,
                latestSubmissionUptime: cutoff, responseDeadlineUptime: cutoff + 2)
            XCTFail("Expected the final window check to reject the request")
        } catch FirstFrameObservationError.windowClosed {}
        XCTAssertEqual(transport.index, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted(), before)
        XCTAssertThrowsError(try MacSubmissionWindow.withBudget(at: 9, latestSubmission: nil, submissionDeadline: nil,
            responseDeadline: 9, transportDeadline: 10, timeout: 2) { _ in XCTFail("No commit with zero callback budget") })
    }
}
