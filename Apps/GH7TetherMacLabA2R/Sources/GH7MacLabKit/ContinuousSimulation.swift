import Foundation
import CoreGraphics
import GH7TetherCore

enum SimulatedContinuousScenario: String {
    case duration
    case manualStop = "manual-stop"
    case postWindowCallback = "post-window"
}

@MainActor final class SimulatedContinuousClock: FirstFrameObservationClock {
    private(set) var value = 0.0
    func now() async -> Double { value }
    func advance(_ seconds: Double) { value += max(0, seconds) }
    func sleep(seconds: Double) async throws {
        try Task.checkCancellation()
        advance(seconds)
        // Accelerated virtual time: yield briefly so stop/resource tasks can interleave,
        // but do not make offline validation take a real minute.
        try await Task.sleep(for: .milliseconds(1))
        try Task.checkCancellation()
    }
}

private struct SimulatedContinuousRequestRecord: Codable {
    let index: Int
    let requestTicket: UUID
    let sessionEpoch: UInt64
    let localTID: UInt32
    let rawTID: UInt32?
    let responseCode: UInt16?
    let responseParameters: [UInt32]?
    let submittedAt: Date
    let submittedUptime: Double
    let sdkEntryAt: Date
    let sdkEntryUptime: Double
    let processedAt: Date
    let processedUptime: Double
    let inDataBytes: Int
    let inDataSHA256: String
    let responseSHA256: String
    let logicalCallbackAccepted: Bool
    let sdkErrorDomain: String?
    let sdkErrorCode: Int?
    let sdkError: String?
    let metadata: LiveViewParseDiagnostics?
    let residentMemoryBytes: UInt64?
}

@MainActor final class SimulatedContinuousTransport: ContinuousLiveViewTransport {
    nonisolated let kind = CameraTransportKind.usb
    private let journal: EvidenceJournal
    private let clock: SimulatedContinuousClock
    private let scenario: SimulatedContinuousScenario
    private let imagePayload: Data
    private let deviceInfo: Data
    private let durationSeconds: Double
    private let transportDeadline: Double
    private(set) var index = 0
    private(set) var ordinarySubmissions = 0
    private var closed = false
    private var startAckUptime: Double?

    init(round3Root: URL, journal: EvidenceJournal, clock: SimulatedContinuousClock,
         scenario: SimulatedContinuousScenario, plan: PreviewPlan) throws {
        let rawImage = try Data(contentsOf: round3Root.appendingPathComponent("blob-1021-rxContainer.bin"))
        imagePayload = rawImage.dropFirst(12)
        deviceInfo = try Data(contentsOf: round3Root.appendingPathComponent("blob-28-exchange-otherData.bin"))
        self.journal = journal; self.clock = clock; self.scenario = scenario
        durationSeconds = plan.policy.durationSeconds
        transportDeadline = clock.value + plan.identityPlan.totalSubmissionSeconds
    }

    func discover() async throws -> [CameraDeviceDescriptor] {
        [CameraDeviceDescriptor(id: "SIMULATED-GH7", name: "SIMULATED GH7 — NOT CAMERA", transport: .usb,
            serialNumber: "000000000000000000XFR2409230005", canAcceptPTPCommands: true)]
    }
    func openSession(device: CameraDeviceDescriptor) async throws {
        guard device.id == "SIMULATED-GH7", !closed else { throw GH7CameraError.disconnected }
    }
    func closeSession() async { closed = true }
    func observationSessionBinding() async -> String { closed ? "UNKNOWN" : "SIMULATED-SESSION-1" }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        try await sendObservation(command: command, timeout: timeout, latestSubmissionUptime: nil, responseDeadlineUptime: nil)
    }

    func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                         responseDeadlineUptime: Double?) async throws -> PTPTransportReply {
        try await sendContinuousObservation(command: command, timeout: timeout, latestSubmissionUptime: latestSubmissionUptime,
                                            responseDeadlineUptime: responseDeadlineUptime, cleanup: false)
    }

    func sendContinuousObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                                   responseDeadlineUptime: Double?, cleanup: Bool) async throws -> PTPTransportReply {
        let opcode = try PTPCodec.uint16(command, at: 6)
        let tid = try PTPCodec.uint32(command, at: 8)
        let parameter = command.count >= 16 ? try PTPCodec.uint32(command, at: 12) : 0
        let submitted = clock.value
        let previewEnd = startAckUptime.map { $0 + durationSeconds }
        let deadline = cleanup ? nil : min(transportDeadline, previewEnd ?? transportDeadline)
        try MacSubmissionWindow.withBudget(at: submitted, latestSubmission: latestSubmissionUptime,
            submissionDeadline: deadline, responseDeadline: responseDeadlineUptime,
            transportDeadline: cleanup ? nil : transportDeadline, timeout: timeout) { _ in
            index += 1
            if !cleanup { ordinarySubmissions += 1 }
        }
        if cleanup, let startAckUptime, let previewEnd, submitted >= previewEnd {
            journal.record("simulated.cleanupAdmittedAfterTimeWindow", fields: ["opcode": String(format: "%04X", opcode), "submittedOffsetSeconds": "\(submitted - startAckUptime)"])
        }

        let currentIndex = index
        let ticket = UUID()
        journal.record("ptp.intent", fields: ["index": "\(currentIndex)", "localTID": "\(tid)", "sessionEpoch": "1", "requestTicket": ticket.uuidString])
        try journal.save(command, "request-\(currentIndex)-command.bin")

        // A callback faster than the frame interval exercises the full 10 Hz budget.
        var responseMilliseconds = 20.0
        if scenario == .postWindowCallback, opcode == 0x9706,
           let startAckUptime, submitted >= startAckUptime + durationSeconds - 0.2 { responseMilliseconds = 1500 }
        clock.advance(responseMilliseconds / 1000)
        let completed = clock.value
        if opcode == 0x9412, parameter == 0x0d000010 { startAckUptime = completed }
        if opcode == 0x9706, let startAckUptime, completed > startAckUptime + durationSeconds {
            journal.record("simulated.frameCompletedAfterTimeWindow", fields: ["submittedOffsetSeconds": "\(submitted - startAckUptime)", "completedOffsetSeconds": "\(completed - startAckUptime)"])
        }

        var responseParameters: [UInt32] = []
        if opcode == 0x9102 { responseParameters = [0x00010001] }
        var response = Data()
        PTPCodec.append(UInt32(12 + responseParameters.count * 4), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(UInt16(0x2001), to: &response)
        PTPCodec.append(tid, to: &response)
        for parameter in responseParameters { PTPCodec.append(parameter, to: &response) }

        let inData: Data
        if opcode == 0x1001 { inData = deviceInfo }
        else if opcode == 0x9706 { inData = imagePayload }
        else { inData = Data() }
        try journal.save(inData, "request-\(currentIndex)-inData.bin")
        try journal.save(response, "request-\(currentIndex)-response.bin")
        let parsedResponse = try? PTPResponse.parse(response)
        let diagnostics = opcode == 0x9706 ? LiveViewFrameParser.inspect(inData).diagnostics : nil
        let now = Date()
        let record = SimulatedContinuousRequestRecord(index: currentIndex, requestTicket: ticket, sessionEpoch: 1,
            localTID: tid, rawTID: parsedResponse?.transactionID,
            responseCode: parsedResponse?.code, responseParameters: parsedResponse?.parameters,
            submittedAt: now, submittedUptime: submitted, sdkEntryAt: now, sdkEntryUptime: completed,
            processedAt: now, processedUptime: completed, inDataBytes: inData.count,
            inDataSHA256: LabJSON.sha(inData), responseSHA256: LabJSON.sha(response), logicalCallbackAccepted: true,
            sdkErrorDomain: nil, sdkErrorCode: nil, sdkError: nil, metadata: diagnostics,
            residentMemoryBytes: LabResources.residentBytes())
        try journal.save(record, "request-\(currentIndex).json")
        journal.record("ptp.sdk.submit", fields: ["index": "\(currentIndex)", "localTID": "\(tid)",
            "requestTicket": ticket.uuidString, "sdkSubmitUptime": "\(submitted)", "simulated": "true"])
        return PTPTransportReply(inData: inData, responseData: response, correlation: .frameworkCallback(requestTransactionID: tid))
    }
}


@MainActor enum ContinuousPreviewSimulation {
    static func run(plan: PreviewPlan, planBytes: Data, round3Root: URL, output: URL,
                    scenario: SimulatedContinuousScenario,
                    injectedDecoder: (any LiveViewImageDecoding)? = nil) async throws -> ContinuousLiveViewReport {
        guard ["mac-m3-preview60-v1", "mac-m3-preview300-v1"].contains(plan.plan) else {
            throw LabError.rejected("仿真只接受M3连续监看模板。")
        }
        let journal = try EvidenceJournal(folder: output, bufferManifest: true)
        defer { journal.finish() }
        try journal.save(planBytes, "approval.json")
        try journal.save(["origin": "SIMULATED_SYNTHETIC_CONTINUOUS_TRANSPORT",
            "cameraAccess": "NONE", "clock": "ACCELERATED_VIRTUAL_TIME",
            "scenario": scenario.rawValue, "round3Replay": "same retained JPEG payload for every frame"],
            "simulation-source.json")
        journal.record("session.open.confirmed", fields: ["simulated": "true", "synthetic": "true"])

        let clock = SimulatedContinuousClock()
        let transport = try SimulatedContinuousTransport(round3Root: round3Root, journal: journal, clock: clock, scenario: scenario, plan: plan)
        _ = try await transport.discover()
        try await transport.openSession(device: CameraDeviceDescriptor(id: "SIMULATED-GH7", name: "SIMULATED GH7 — NOT CAMERA", transport: .usb))
        let platformDecoder = injectedDecoder == nil ? MacJPEGDecoder() : nil
        let decoder: any LiveViewImageDecoding = injectedDecoder ?? platformDecoder!
        let wallStart = Date()
        let controller = ContinuousLiveView(transport: transport, decoder: decoder, origin: .synthetic,
            clock: clock, startupSequence: .gh7ColdStartM3, wallNow: { wallStart.addingTimeInterval(await clock.value) })
        let identity = try FirstFrameObservationAuthorization(id: plan.id, expectedModel: plan.expectedModel,
            expectedFirmware: plan.expectedFirmware, expectedSerialNumber: plan.expectedSerial,
            humanAuthorizationNote: "SIMULATED_OFFLINE_NOT_HARDWARE_PERMISSION", expiresAt: wallStart.addingTimeInterval(240),
            policy: FirstFrameObservationPolicy())
        let authorization = try ContinuousLiveViewAuthorization(identity: identity, policy: plan.policy)
        let mailbox = PreviewMailbox(); mailbox.begin(maximumSequences: plan.policy.maximumRequests)

        let resources = PreviewResourceSampler(policy: plan.policy)
        resources.sample(at: clock.value)
        let report = await controller.run(authorization: authorization,
            onFrame: { sequence, image in
                try? await journal.saveFirstDeclaredImage(image.encodedImageData)
                if let platformDecoder, let raster = await platformDecoder.image() { await mailbox.offer(sequence: sequence, image: raster) }
                if scenario == .manualStop, sequence == 20 { await controller.requestStop() }
            },
            onRecord: { record in
                await resources.sample(at: record.completedUptime ?? record.submittedUptime)
                try await ContinuousEvidence.saveFrame(record, journal: journal)
            })
        await transport.closeSession()
        journal.record("session.close.confirmed", fields: ["simulated": "true", "synthetic": "true"])
        journal.record("terminal", fields: ["physicalPending": "false", "opening": "false", "closing": "false", "frameworkClosed": "true"])
        resources.sample(at: clock.value, force: true)
        await mailbox.finish()

        try ContinuousEvidence.save(report, journal: journal, origin: "SIMULATED_SYNTHETIC_CONTINUOUS_TRANSPORT",
            fullyClosed: true, requestAttempts: transport.index, ordinarySubmissions: transport.ordinarySubmissions,
            sceneAcceptance: "NOT_REAL_NO_OPERATOR_CLAIM")
        try journal.save(resources.samples, "resource-samples.json")
        try journal.save(mailbox.metrics(observationSeconds: report.elapsedSeconds), "presentation.json")
        try await PreviewStatistics.save(report: report, journal: journal)
        journal.record("preview.finished", fields: ["simulated": "true", "automaticRerun": "false"])
        try journal.flushManifest()
        return report
    }
}
