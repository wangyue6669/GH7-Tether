import Foundation
import GH7TetherCore

public enum RecipeFailurePolicy: String, Codable, Sendable { case abort, skip, stopAndCleanup = "stop-and-cleanup" }

/// Ordered raw PTP step. `parameters` are decimal JSON numbers; opcode/response codes are hex strings.
/// Cleanup steps must form the tail of the recipe and are never charged to the ordinary budget.
public struct RecipeStep: Codable, Sendable {
    public let opcodeHex: String
    public let parameters: [UInt32]
    public let outPayloadHex: String
    public let delayBeforeMs: Int
    /// Optional delay anchor. `latest-stream-start` measures from the latest successful formal
    /// 9412(0D000010) response completion; absence means the immediately previous step completion.
    public let delayAnchor: String?
    public let expectedResponseCodeHexes: [String]
    public let failurePolicy: RecipeFailurePolicy
    public let cleanupStep: Bool

    public var opcode: UInt16? { UInt16(opcodeHex, radix: 16) }
    public var expectedResponseCodes: Set<UInt16> { Set(expectedResponseCodeHexes.compactMap { UInt16($0, radix: 16) }) }
    public func allows(_ code: UInt16) -> Bool {
        expectedResponseCodes.contains(code) || (opcode == 0x1002 && code == 0x201E)
    }
    public func outPayload() throws -> Data? {
        guard !outPayloadHex.isEmpty else { return nil }
        guard outPayloadHex.count % 2 == 0, outPayloadHex.allSatisfy(\.isHexDigit) else {
            throw LabError.rejected("配方OUT负载不是偶数hex。")
        }
        var data = Data()
        var index = outPayloadHex.startIndex
        while index < outPayloadHex.endIndex {
            let next = outPayloadHex.index(index, offsetBy: 2)
            guard let byte = UInt8(outPayloadHex[index..<next], radix: 16) else { throw LabError.rejected("配方OUT负载hex非法。") }
            data.append(byte); index = next
        }
        return data
    }
}

public struct RecipePlan: Codable, Sendable {
    public let id: UUID
    public let status: String
    public let plan: String
    public let experiment: String
    public let expectedHostID: String
    public let expectedModel: String
    public let expectedFirmware: String
    public let expectedSerial: String
    public let authorizationNote: String
    public let expiresAt: Date
    public let totalSubmissionSeconds: Double
    public let maxOrdinaryExchanges: Int
    public let timeWindowMs: Int
    public let stopOnFirstFrame: Bool
    public let steps: [RecipeStep]

    public func validateTemplateShape() throws {
        let isM3 = plan.hasPrefix("mac-m3-") && experiment.range(of: "^E[2-6]$", options: .regularExpression) != nil
        let isM4 = plan.hasPrefix("mac-m4-") && experiment.range(of: "^M4-[A-Z][0-9]+$", options: .regularExpression) != nil
        let m4Budget = isM4 && totalSubmissionSeconds <= 45 && maxOrdinaryExchanges <= 64 && timeWindowMs <= 30_000
        guard (isM3 && totalSubmissionSeconds <= 30) || m4Budget,
              maxOrdinaryExchanges > 0, timeWindowMs > 0, totalSubmissionSeconds > 0,
              !steps.isEmpty else { throw LabError.rejected("非法M3/M4配方头或预算。") }
        var cleanupStarted = false, hasStop = false, hasMonitorOff = false
        for step in steps {
            guard step.opcode != nil, step.parameters.count <= 5,
                  step.delayBeforeMs >= 0, step.delayBeforeMs <= 5000,
                  step.delayAnchor == nil || step.delayAnchor == "latest-stream-start",
                  !step.expectedResponseCodes.isEmpty, step.expectedResponseCodes.count == step.expectedResponseCodeHexes.count,
                  step.outPayloadHex.count % 2 == 0, step.outPayloadHex.allSatisfy(\.isHexDigit) else {
                throw LabError.rejected("非法配方步骤。")
            }
            if step.opcode == 0x9705, step.outPayloadHex.isEmpty == false { throw LabError.rejected("9705配方步骤不得带OUT payload。") }
            if step.cleanupStep {
                cleanupStarted = true
                guard step.outPayloadHex.isEmpty else { throw LabError.rejected("尾段清理不得携带OUT payload。") }
                if step.opcode == 0x9412, step.parameters == [0x0d000011] { hasStop = true }
                else if step.opcode == 0x9705, step.parameters == [0x800500f1] { hasMonitorOff = true }
                else { throw LabError.rejected("尾段清理只允许9412 Stop和9705 F1。") }
            } else if cleanupStarted {
                throw LabError.rejected("清理步骤必须构成配方末尾连续段。")
            }
        }
        guard hasStop, hasMonitorOff else { throw LabError.rejected("配方缺少9412 Stop与9705 F1清理尾段。") }
        if isM4, steps.filter(\.cleanupStep).map(\.opcode) != [0x9412, 0x9705] {
            throw LabError.rejected("M4尾段必须依次包含一次9412 Stop和一次9705 F1。")
        }
    }

    /// A signed short-lived file is the only hardware permission. Shipped templates intentionally fail here.
    public func validateHardwareAuthorization(hostID: String, now: Date = Date()) throws {
        try validateTemplateShape()
        guard status == "HUMAN_APPROVED", hostID == expectedHostID, !expectedHostID.isEmpty,
              expectedModel == "DC-GH7", expectedFirmware == "1.8",
              expectedSerial == "000000000000000000XFR2409230005",
              !authorizationNote.isEmpty, expiresAt > now, expiresAt.timeIntervalSince(now) <= 300 else {
            throw LabError.rejected("配方未独立批准、身份不符或过期；未访问相机。")
        }
    }

    var transportIdentityPlan: LabPlan {
        LabPlan(id: id, status: status, plan: plan, expectedHostID: expectedHostID, expectedModel: expectedModel,
            expectedFirmware: expectedFirmware, expectedSerial: expectedSerial, authorizationNote: authorizationNote,
            expiresAt: expiresAt, totalSubmissionSeconds: totalSubmissionSeconds)
    }
}

public protocol RecipeTransport {
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply
}
extension MacUSBTransport: RecipeTransport {}

/// The ICC call takes only the payload. The evidence file also carries the PTP data header.
func outboundEvidenceContainer(command: Data, payload: Data) throws -> Data {
    var wire = Data()
    PTPCodec.append(UInt32(12 + payload.count), to: &wire)
    PTPCodec.append(UInt16(2), to: &wire)
    PTPCodec.append(try PTPCodec.uint16(command, at: 6), to: &wire)
    PTPCodec.append(try PTPCodec.uint32(command, at: 8), to: &wire)
    wire.append(payload)
    return wire
}

/// Admission is a multiset of the approved steps. Response policy belongs to RecipeRunner so skip/abort
/// behavior remains testable; this gate still validates DeviceInfo identity before dependent traffic.
struct RecipeCommandGate {
    private struct Key: Hashable {
        let opcode: UInt16
        let parameters: [UInt32]
        let outPayloadSHA256: String
        let cleanup: Bool
    }
    private var remaining: [Key: Int] = [:]
    private let expectedModel: String
    private let expectedFirmware: String
    private let expectedSerial: String
    private let legacyCleanupBeforeIdentity: Bool
    private var identityMatched = false

    init(plan: RecipePlan) {
        expectedModel = plan.expectedModel; expectedFirmware = plan.expectedFirmware; expectedSerial = plan.expectedSerial
        legacyCleanupBeforeIdentity = plan.plan.hasPrefix("mac-m3-")
        for step in plan.steps {
            guard let opcode = step.opcode else { continue }
            let payload = (try? step.outPayload()) ?? nil
            let key = Key(opcode: opcode, parameters: step.parameters,
                          outPayloadSHA256: LabJSON.sha(payload ?? Data()), cleanup: step.cleanupStep)
            remaining[key, default: 0] += 1
        }
    }

    mutating func admit(command: Data, outData: Data?, cleanup: Bool = false) throws {
        guard command.count >= 12, command.count <= 32, (command.count - 12) % 4 == 0,
              try PTPCodec.uint32(command, at: 0) == command.count,
              try PTPCodec.uint16(command, at: 4) == 1 else { throw LabError.rejected("非法配方命令容器。") }
        let opcode = try PTPCodec.uint16(command, at: 6)
        var parameters: [UInt32] = []
        for offset in stride(from: 12, to: command.count, by: 4) { parameters.append(try PTPCodec.uint32(command, at: offset)) }
        if opcode == 0x9705, outData?.isEmpty == false { throw LabError.rejected("9705不得携带OUT payload。") }
        let cleanupCommand = (opcode == 0x9412 && parameters == [0x0d000011]) || (opcode == 0x9705 && parameters == [0x800500f1])
        guard !cleanup || (cleanupCommand && outData == nil) else { throw LabError.rejected("非法配方尾段清理。") }
        let key = Key(opcode: opcode, parameters: parameters, outPayloadSHA256: LabJSON.sha(outData ?? Data()), cleanup: cleanup)
        guard let count = remaining[key], count > 0 else { throw LabError.rejected("命令不在已批准配方多重集合或次数已用尽。") }
        // Retain the existing M3 cleanup path after identity failure. M4 requires identity before any vendor command.
        if ![0x1001, 0x1002].contains(opcode), !identityMatched, !(cleanup && legacyCleanupBeforeIdentity) {
            throw LabError.rejected("配方DeviceInfo身份尚未确认。")
        }
        remaining[key] = count - 1
    }

    mutating func observe(command: Data, response: Data, inData: Data, plan: LabPlan) throws {
        guard (try? PTPCodec.uint16(command, at: 6)) == 0x1001 else { return }
        let parsed = try PTPResponse.parse(response)
        guard parsed.isSuccess else { return }
        let info = try CameraDeviceInfo.parse(inData)
        guard info.model == expectedModel, info.deviceVersion == expectedFirmware, info.serialNumber == expectedSerial else {
            throw LabError.rejected("配方DeviceInfo身份不匹配。")
        }
        identityMatched = true
    }
}

public struct RecipeRunResult: Codable, Sendable {
    public var origin: String
    public var model: String
    public var firmware: String
    public var serialNumber: String
    public var coverageComplete: Bool
    public var physicalDrainConfirmed: Bool
    public var fullyClosed: Bool
    public var stopConfirmed: Bool
    public var requestAttempts: Int
    public var ordinarySubmissions: Int
    public var firstFrameDetected: Bool
    public var aborted: Bool
    public var operatorSceneConfirmed: Bool
    public var issues: [String]
}

private struct RecipeExecutionSummary {
    var requestAttempts = 0
    var ordinarySubmissions = 0
    var firstFrameDetected = false
    var firstFrameImageData: Data?
    var stopConfirmed = false
    var aborted = false
    var issues: [String] = []
}

private struct RecipeRequestRecord: Codable {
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

@MainActor public final class SimulatedRecipeTransport: RecipeTransport {
    private struct ReplayKey: Hashable {
        let opcode: UInt16
        let parameters: [UInt32]
    }
    private struct ReplayRecord {
        let opcode: UInt16
        let parameters: [UInt32]
        let responseCode: UInt16
        let responseParameters: [UInt32]
        let inDataBytes: Int?
        let durationMs: Double
    }
    private let records: [ReplayRecord]
    private var cursors: [ReplayKey: Int] = [:]
    private let imagePayload: Data
    private let deviceInfo: Data
    private var imageConsumed = false
    private var sendCount = 0
    /// Offline-test hook: physical request numbers that should fail before any simulated response.
    public var failingRequestNumbers: Set<Int> = []

    public init(round3Root: URL) throws {
        let rawImage = try Data(contentsOf: round3Root.appendingPathComponent("blob-1021-rxContainer.bin"))
        imagePayload = rawImage.dropFirst(12)
        deviceInfo = try Data(contentsOf: round3Root.appendingPathComponent("blob-28-exchange-otherData.bin"))
        var begins: [Int: (opcode: UInt16, uptime: Double, parameters: [UInt32])] = [:]
        var completes: [Int: (nano: Double, fields: [String: Any])] = [:]
        for line in try String(contentsOf: round3Root.appendingPathComponent("events.ndjson")).split(separator: "\n") {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let kind = object["kind"] as? String,
                  let fields = object["fields"] as? [String: Any],
                  let id = fields["exchangeID"] as? Int,
                  let nano = object["nanoTime"] as? Double else { continue }
            if kind == "exchange.begin", let op = fields["opcode"] as? Int { begins[id] = (UInt16(op), nano, (fields["parameters"] as? [Int] ?? []).map(UInt32.init)) }
            if kind == "exchange.complete" { completes[id] = (nano, fields) }
        }
        records = begins.keys.sorted().compactMap { id in
            guard let begin = begins[id], let complete = completes[id] else { return nil }
            let fields = complete.fields
            return ReplayRecord(opcode: begin.opcode,
                parameters: begin.parameters,
                responseCode: UInt16((fields["responseCode"] as? Int) ?? 0x2001),
                responseParameters: (fields["responseParameters"] as? [Int] ?? []).map(UInt32.init),
                inDataBytes: fields["inDataBytes"] as? Int,
                durationMs: max(0, (complete.nano - begin.uptime) / 1_000_000))
        }
    }

    public func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        try await replay(command: command, repeatImage: false)
    }

    func replay(command: Data, repeatImage: Bool) async throws -> PTPTransportReply {
        sendCount += 1
        if failingRequestNumbers.contains(sendCount) { throw LabError.rejected("injected simulated transport failure") }
        let opcode = try PTPCodec.uint16(command, at: 6)
        let tid = try PTPCodec.uint32(command, at: 8)
        var requestParameters = [UInt32]()
        if command.count > 12 { for offset in stride(from: 12, to: command.count, by: 4) { requestParameters.append(try PTPCodec.uint32(command, at: offset)) } }
        let key = ReplayKey(opcode: opcode, parameters: requestParameters)
        let start = cursors[key, default: 0]
        var selected: ReplayRecord?
        if start < records.count {
            for index in start..<records.count where records[index].opcode == opcode && records[index].parameters == requestParameters {
                selected = records[index]; cursors[key] = index + 1; break
            }
        }
        let record = selected ?? ReplayRecord(opcode: opcode, parameters: requestParameters, responseCode: 0x2001, responseParameters: [], inDataBytes: nil, durationMs: 1)
        if record.durationMs > 0 { try? await Task.sleep(for: .milliseconds(record.durationMs)) }
        var responseParameters = record.responseParameters
        if opcode == 0x9102 { responseParameters = [0x00010001] }
        var response = Data()
        PTPCodec.append(UInt32(12 + responseParameters.count * 4), to: &response)
        PTPCodec.append(UInt16(3), to: &response)
        PTPCodec.append(record.responseCode, to: &response)
        PTPCodec.append(tid, to: &response)
        for parameter in responseParameters.prefix(5) { PTPCodec.append(parameter, to: &response) }
        let inData: Data
        if opcode == 0x1001 { inData = deviceInfo }
        else if opcode == 0x9706, repeatImage || !imageConsumed, record.responseCode == 0x2001 {
            inData = imagePayload
            imageConsumed = true
        }
        else if let count = record.inDataBytes, count > 0 { inData = Data(repeating: 0, count: count) }
        else { inData = Data() }
        return PTPTransportReply(inData: inData, responseData: response, correlation: .frameworkCallback(requestTransactionID: tid))
    }
}

@MainActor public enum RecipeRunner {
    private static func executeSteps(
        plan: RecipePlan,
        journal: EvidenceJournal?,
        shouldStop: () -> Bool,
        send: (Data, Data?, Bool, Double?) async throws -> PTPTransportReply,
        beforeSend: (Int, UInt32, Data, Data?) throws -> Void = { _, _, _, _ in },
        afterSend: (Int, UInt32, Data, Data?, PTPTransportReply, Double, Double) throws -> Void = { _, _, _, _, _, _, _ in },
        completionUptime: (Int, Data, PTPTransportReply) throws -> Double? = { _, _, _ in nil },
        journalIndex: (Int) -> Int = { $0 }
    ) async throws -> RecipeExecutionSummary {
        var summary = RecipeExecutionSummary()
        var abortOrdinary = false
        var budgetLogged = false
        var lastCompletionUptime: Double?
        var latestFormalStartCompletionUptime: Double?
        let startUptime = ProcessInfo.processInfo.systemUptime
        let ordinaryDeadline = startUptime + Double(plan.timeWindowMs) / 1000
        let multiFrameDecoder = plan.stopOnFirstFrame ? nil : MacJPEGDecoder()
        func ordinaryAllowed(_ opcode: UInt16) -> Bool {
            if Task.isCancelled || shouldStop() {
                if !abortOrdinary { summary.issues.append("recipe cancelled or stopped") }
                abortOrdinary = true; summary.aborted = true
            }
            let reason: String
            if plan.stopOnFirstFrame, summary.firstFrameDetected { reason = "firstFrameStop" }
            else if abortOrdinary { reason = "failurePolicy" }
            else if summary.ordinarySubmissions >= plan.maxOrdinaryExchanges || ProcessInfo.processInfo.systemUptime >= ordinaryDeadline {
                if !budgetLogged {
                    budgetLogged = true
                    journal?.record("recipe.budgetExhausted", fields: [
                        "ordinaryExchanges": "\(summary.ordinarySubmissions)",
                        "elapsedMs": "\((ProcessInfo.processInfo.systemUptime - startUptime) * 1000)",
                        "cleanupRemainsAvailable": "true"])
                }
                reason = "ordinaryBudgetExhausted"
            } else { return true }
            journal?.record("recipe.stepSkipped", fields: ["reason": reason, "opcode": String(format: "%04X", opcode)])
            return false
        }
        for step in plan.steps {
            guard let opcode = step.opcode else { throw LabError.rejected("非法opcode。") }
            let cleanup = step.cleanupStep
            if !cleanup, !ordinaryAllowed(opcode) { continue }
            if step.delayBeforeMs > 0 {
                var required = Double(step.delayBeforeMs) / 1000
                let usesStartAnchor = step.delayAnchor == "latest-stream-start"
                let delayAnchorUptime = usesStartAnchor ? latestFormalStartCompletionUptime : lastCompletionUptime
                if usesStartAnchor, delayAnchorUptime == nil {
                    summary.issues.append("latest-stream-start delay requires a successful Start")
                    if !cleanup { abortOrdinary = true; summary.aborted = true; continue }
                    required = 0
                }
                if let delayAnchorUptime { required -= ProcessInfo.processInfo.systemUptime - delayAnchorUptime }
                if required > 0 {
                    let until = ProcessInfo.processInfo.systemUptime + required
                    do {
                        if cleanup { try await Task.sleep(for: .seconds(required)) }
                        else {
                            while !shouldStop() {
                                let wait = min(until, ordinaryDeadline) - ProcessInfo.processInfo.systemUptime
                                guard wait > 0 else { break }
                                try await Task.sleep(for: .seconds(min(wait, 0.05)))
                            }
                        }
                    }
                    catch {
                        summary.issues.append("cancelled during pre-step delay")
                        journal?.record("recipe.cancelled", fields: ["opcode": String(format: "%04X", opcode), "cleanupStep": "\(cleanup)"])
                        if !cleanup { abortOrdinary = true; summary.aborted = true; continue }
                    }
                }
            }
            if !cleanup, !ordinaryAllowed(opcode) { continue }
            summary.requestAttempts += 1
            if !cleanup { summary.ordinarySubmissions += 1 }
            let index = summary.requestAttempts
            let tid = UInt32(index)
            let command = try PTPCodec.command(opcode: opcode, transactionID: tid, parameters: step.parameters)
            let outPayload = try step.outPayload()
            do {
                try beforeSend(index, tid, command, outPayload)
                let submitted = ProcessInfo.processInfo.systemUptime
                let reply = try await send(command, outPayload, cleanup, cleanup ? nil : ordinaryDeadline)
                lastCompletionUptime = try completionUptime(index, command, reply) ?? ProcessInfo.processInfo.systemUptime
                try afterSend(index, tid, command, outPayload, reply, submitted, lastCompletionUptime ?? submitted)
                let response = try PTPResponse.parse(reply.responseData)
                if cleanup, opcode == 0x9412, step.parameters == [0x0d000011], response.isSuccess { summary.stopConfirmed = true }
                if opcode == 0x9412, step.parameters == [0x0d000010], response.isSuccess { latestFormalStartCompletionUptime = lastCompletionUptime }
                if !step.allows(response.code) {
                    let issue = "unexpected response \(String(format: "%04X", response.code)) at request \(index)"
                    summary.issues.append(issue)
                    journal?.record("recipe.unexpectedResponse", fields: ["index": "\(index)", "response": String(format: "%04X", response.code), "policy": step.failurePolicy.rawValue])
                    if !cleanup, step.failurePolicy != .skip { abortOrdinary = true; summary.aborted = summary.aborted || step.failurePolicy == .abort }
                }
                if opcode == 0x9706, response.isSuccess {
                    let parsedFrame = LiveViewFrameParser.inspect(reply.inData)
                    if let frame = parsedFrame.frame {
                        let requestIndex = journalIndex(index)
                        if let multiFrameDecoder {
                            _ = try await multiFrameDecoder.decode(frame)
                            try journal?.save(frame.imageData, "request-\(requestIndex)-declared-image.jpg")
                        }
                        if !summary.firstFrameDetected { summary.firstFrameImageData = frame.imageData }
                        summary.firstFrameDetected = true
                        journal?.record("recipe.firstFrame", fields: ["index": "\(requestIndex)", "imageBytes": "\(frame.imageData.count)"])
                    }
                }
            } catch {
                let issue = "request \(index) failed: \(error.localizedDescription)"
                summary.issues.append(issue)
                journal?.record("recipe.stepFailed", fields: ["index": "\(index)", "error": String(describing: error), "policy": step.failurePolicy.rawValue])
                if !cleanup {
                    if Task.isCancelled || shouldStop() {
                        abortOrdinary = true
                        summary.aborted = true
                    } else if step.failurePolicy != .skip {
                        abortOrdinary = true
                        summary.aborted = summary.aborted || step.failurePolicy == .abort
                    }
                }
            }
        }
        return summary
    }

    /// Executes an already approved/open hardware transport. MacUSBTransport owns the strict request journal;
    /// this method deliberately does not duplicate per-request evidence files.
    public static func runApprovedHardware(plan: RecipePlan, transport: MacUSBTransport, journal: EvidenceJournal,
                                           shouldStop: () -> Bool = { false }) async throws -> RecipeRunResult {
        try plan.validateHardwareAuthorization(hostID: LabMachine.id())
        journal.record("recipe.start", fields: ["experiment": plan.experiment, "ordinaryBudget": "\(plan.maxOrdinaryExchanges)", "timeWindowMs": "\(plan.timeWindowMs)"])
        let summary = try await executeSteps(plan: plan, journal: journal, shouldStop: shouldStop,
            send: { command, outData, cleanup, deadline in
                try await transport.sendRecipe(command: command, outData: outData, timeout: 5,
                                               cleanup: cleanup, deadline: deadline, shouldStop: shouldStop)
            },
            completionUptime: { _, _, _ in
                transport.lastRequestCompletedSDKUptime
            }, journalIndex: { _ in transport.count })
        if let image = summary.firstFrameImageData { try journal.save(image, "declared-image.jpg") }
        let result = RecipeRunResult(origin: "REAL_MAC_RECIPE", model: plan.expectedModel, firmware: plan.expectedFirmware,
            serialNumber: plan.expectedSerial, coverageComplete: summary.issues.isEmpty, physicalDrainConfirmed: true,
            fullyClosed: transport.isFullyClosed, stopConfirmed: summary.stopConfirmed, requestAttempts: summary.requestAttempts,
            ordinarySubmissions: summary.ordinarySubmissions, firstFrameDetected: summary.firstFrameDetected,
            aborted: summary.aborted, operatorSceneConfirmed: false, issues: summary.issues)
        // The hardware caller persists this result once after ICC close so fullyClosed is final evidence,
        // not an overwritten intermediate file.
        journal.record("recipe.finish", fields: ["firstFrame": "\(summary.firstFrameDetected)", "stopConfirmed": "\(summary.stopConfirmed)"])
        return result
    }

    public static func runSimulated(plan: RecipePlan, transport: SimulatedRecipeTransport, output: URL,
                                    shouldStop: () -> Bool = { false }) async throws -> RecipeRunResult {
        try plan.validateTemplateShape()
        let journal = try EvidenceJournal(folder: output, bufferManifest: true)
        defer { journal.finish() }
        try journal.save(LabJSON.encoder().encode(plan), "approval.json")
        try journal.save(["origin": "SIMULATED_SYNTHETIC_RECIPE_TRANSPORT", "cameraAccess": "NONE",
            "round3Replay": "response codes, lengths, timing, and the same retained JPEG for each simulated image"],
            "simulation-source.json")
        journal.record("session.open.confirmed", fields: ["simulated": "true", "synthetic": "true"])
        var tickets: [Int: UUID] = [:]
        let summary = try await executeSteps(plan: plan, journal: journal, shouldStop: shouldStop,
            send: { command, _, _, _ in
                try await transport.replay(command: command, repeatImage: !plan.stopOnFirstFrame)
            },
            beforeSend: { index, tid, _, _ in
                let ticket = UUID(); tickets[index] = ticket
                journal.record("ptp.intent", fields: ["index": "\(index)", "localTID": "\(tid)", "sessionEpoch": "1", "requestTicket": ticket.uuidString])
            },
            afterSend: { index, tid, command, outPayload, reply, submitted, completed in
                guard let ticket = tickets[index] else { throw LabError.rejected("仿真票据缺失。") }
                try journal.save(command, "request-\(index)-command.bin")
                let opcode = try PTPCodec.uint16(command, at: 6)
                if let outPayload {
                    try journal.save(outboundEvidenceContainer(command: command, payload: outPayload), "request-\(index)-outData.bin")
                }
                try journal.save(reply.inData, "request-\(index)-inData.bin")
                try journal.save(reply.responseData, "request-\(index)-response.bin")
                let response = try? PTPResponse.parse(reply.responseData)
                let frame = opcode == 0x9706 ? LiveViewFrameParser.inspect(reply.inData) : nil
                let record = RecipeRequestRecord(index: index, requestTicket: ticket, sessionEpoch: 1, localTID: tid,
                    rawTID: response?.transactionID, responseCode: response?.code, responseParameters: response?.parameters,
                    submittedAt: Date(), submittedUptime: submitted, sdkEntryAt: Date(), sdkEntryUptime: completed,
                    processedAt: Date(), processedUptime: ProcessInfo.processInfo.systemUptime, inDataBytes: reply.inData.count,
                    inDataSHA256: LabJSON.sha(reply.inData), responseSHA256: LabJSON.sha(reply.responseData), logicalCallbackAccepted: true,
                    sdkErrorDomain: nil, sdkErrorCode: nil, sdkError: nil,
                    metadata: frame?.diagnostics, residentMemoryBytes: LabResources.residentBytes())
                try journal.save(record, "request-\(index).json")
            })
        if let image = summary.firstFrameImageData { try journal.save(image, "declared-image.jpg") }
        let result = RecipeRunResult(origin: "SIMULATED_SYNTHETIC_RECIPE_TRANSPORT", model: plan.expectedModel,
            firmware: plan.expectedFirmware, serialNumber: plan.expectedSerial, coverageComplete: summary.issues.isEmpty,
            physicalDrainConfirmed: true, fullyClosed: true, stopConfirmed: summary.stopConfirmed,
            requestAttempts: summary.requestAttempts, ordinarySubmissions: summary.ordinarySubmissions,
            firstFrameDetected: summary.firstFrameDetected, aborted: summary.aborted, operatorSceneConfirmed: false, issues: summary.issues)
        try journal.save(result, "observation.json")
        journal.record("recipe.finish", fields: ["firstFrame": "\(summary.firstFrameDetected)", "stopConfirmed": "\(summary.stopConfirmed)"])
        journal.record("session.close.confirmed", fields: ["simulated": "true", "synthetic": "true"])
        journal.record("terminal", fields: ["physicalPending": "false", "opening": "false", "closing": "false", "frameworkClosed": "true"])
        try journal.flushManifest()
        return result
    }
}
