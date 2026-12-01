import CryptoKit
import Foundation
import GH7TetherCore
import ImageIO

public struct LVQualityRetestReport: Encodable {
    struct WriteAttempt: Encodable {
        let reply: VideoCommandResult
        let submittedUptime: Double
    }

    struct Candidate: Encodable {
        let step: String
        let entry: LVQualityEntry
        let mode: String
        let reusedInitialFullStop: Bool
        var attempts: [WriteAttempt] = []
        var stop: VideoCommandResult?
        var monitorOff: VideoCommandResult?
        var error: String?
        var accepted: Bool { attempts.last?.reply.responseCode == "0x2001" }
    }

    struct Target: Encodable {
        let name: String
        let advertised: LVQualityEntry
        var candidates: [Candidate] = []
        var warmup: LVQualityReport.Measurement?
        var firstAcceptedStep: String?
        var readback: VideoCommandResult?
        var appliedEntry: LVQualityEntry?
        var exactReadback: Bool?
        var measurement: LVQualityReport.Measurement?
        var error: String?
    }

    let origin = "MAC_GH7_13AR_USB_LIVE_VIEW_QUALITY"
    let startedAt = Date()
    let sessionBudgetSeconds = 20.0
    let experimentBudgetSeconds = 16.5
    let tierBudgetSeconds = 4.0
    let fpsDefinition = "(validFrames - 1) / (lastDecodedUptime - firstDecodedUptime)"
    let bitrateDefinition = "meanJPEGBytes * actualFps * 8 / 1000000 (JPEG only)"
    var model: String?
    var firmware: String?
    var sessionOpened = false
    var capabilities: [LVQualityEntry] = []
    var capabilitiesTLVHex: String?
    var originalEntry: LVQualityEntry?
    var originalTLVHex: String?
    var targets: [Target] = []
    var restoration: Candidate?
    var restoreReadback: VideoCommandResult?
    var restoreEntry: LVQualityEntry?
    var restoredPreview: LVQualityReport.Measurement?
    var finalStop: VideoCommandResult?
    var finalMonitorOff: VideoCommandResult?
    var finalReadback: VideoCommandResult?
    var finalEntry: LVQualityEntry?
    var originalRestored = false
    var physicalDrainConfirmed = false
    var closeAcknowledged = false
    var cleanClose = false
    var withinSessionBudget = false
    var elapsedMilliseconds = 0.0
    var commandCount = 0
    var notes: [String] = []
    public var pass = false
}

@MainActor public final class LVQualityRetest {
    private let transport: any CardProbeTransport
    private let emit: (CardProbeEvent) -> Void
    private let now: () -> Double
    private let sleep: (Double) async throws -> Void
    private var report = LVQualityRetestReport()
    private var rollback: CardCommand?
    private var identityConfirmed = false

    public convenience init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void) {
        self.init(transport: transport, emit: emit, now: { ProcessInfo.processInfo.systemUptime },
                  sleep: { try await Task.sleep(for: .seconds($0)) })
    }

    init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void,
         now: @escaping () -> Double, sleep: @escaping (Double) async throws -> Void) {
        self.transport = transport
        self.emit = emit
        self.now = now
        self.sleep = sleep
    }

    public func run() async -> LVQualityRetestReport {
        let began = now()
        let explorationDeadline = began + report.experimentBudgetSeconds
        do {
            emit(.init(event: "session.open.begin", uptime: now()))
            try await transport.open()
            report.sessionOpened = true
            emit(.init(event: "session.open.confirmed", uptime: now()))
            let (_, info) = try await require(.deviceInfo, deadline: explorationDeadline)
            let gh7 = try CameraDeviceInfo.parse(info.data)
            report.model = gh7.model
            report.firmware = gh7.deviceVersion
            guard gh7.model == "DC-GH7", gh7.deviceVersion == "1.8" else {
                throw GH7CameraError.unverified("复测仅接受 DC-GH7 固件 1.8。")
            }
            identityConfirmed = true
            for command: CardCommand in [.prepare, .stop, .monitorOff] {
                _ = try await require(command, deadline: explorationDeadline)
            }
            let (_, list) = try await require(.qualityList, deadline: explorationDeadline)
            let (_, current) = try await require(.qualityCurrent, deadline: explorationDeadline)
            report.capabilitiesTLVHex = qualityHex(list.data)
            report.originalTLVHex = qualityHex(current.data)
            let table = try LVQualityCapabilities(list.data)
            let original = try LVQualityCapabilities.current(current.data)
            report.capabilities = table.entries
            report.originalEntry = original
            rollback = try table.retestRestore(original)
            for spec in [(name: "A", w: UInt16(1280), h: UInt16(960), alternate: UInt16(128)),
                         (name: "B", w: UInt16(960), h: UInt16(720), alternate: UInt16(64))] {
                guard let entry = table.entries.first(where: { $0.w == spec.w && $0.h == spec.h }) else {
                    note("目标 \(spec.name) 未在本次实机能力表中出现。")
                    continue
                }
                if now() >= explorationDeadline { note("已进入原档恢复保留窗口。"); break }
                report.targets.append(await probeTarget(spec.name, entry: entry, alternate: spec.alternate,
                    table: table, initialStop: spec.name == "A", deadline: explorationDeadline))
                await transport.drain()
            }
        } catch { note("探测速率阶段结束：\(error.localizedDescription)") }

        if identityConfirmed { await restoreAndCloseStream(deadline: began + report.sessionBudgetSeconds) }
        emit(.init(event: "cleanup.drain.begin", uptime: now()))
        await transport.drain()
        report.physicalDrainConfirmed = true
        emit(.init(event: "cleanup.drain.confirmed", uptime: now()))
        do {
            try await transport.close()
            report.closeAcknowledged = report.sessionOpened && transport.sessionClosed && transport.closeAcknowledged
        } catch { note("关闭会话失败：\(error.localizedDescription)") }
        emit(.init(event: report.closeAcknowledged ? "session.close.confirmed" : "session.close.unconfirmed", uptime: now()))

        report.originalRestored = report.restoration?.accepted == true && report.originalEntry != nil &&
            report.restoreEntry == report.originalEntry && report.finalEntry == report.originalEntry
        report.cleanClose = report.finalStop?.responseCode == "0x2001" && report.finalMonitorOff?.responseCode == "0x2001" &&
            report.physicalDrainConfirmed && report.closeAcknowledged
        report.elapsedMilliseconds = (now() - began) * 1_000
        report.withinSessionBudget = report.elapsedMilliseconds <= report.sessionBudgetSeconds * 1_000
        if !report.withinSessionBudget { note("会话超过 20 秒，保留完成还原与物理关闭所需时间。") }
        report.pass = report.targets.count == 2 && report.targets.allSatisfy { $0.error == nil } &&
            report.originalRestored && report.restoredPreview?.validFrames == 3 &&
            report.cleanClose && report.withinSessionBudget
        return report
    }

    private func probeTarget(_ name: String, entry: LVQualityEntry, alternate: UInt16,
                             table: LVQualityCapabilities, initialStop: Bool,
                             deadline: Double) async -> LVQualityRetestReport.Target {
        var target = LVQualityRetestReport.Target(name: name, advertised: entry)
        var used = Set<UInt16>()
        let alternatives = [entry.x, alternate, 32].filter { used.insert($0).inserted }
        do {
            for (index, x) in alternatives.enumerated() {
                let (candidate, command) = try table.retestWrite(entry, x: x)
                let step = index == 0 ? name + "1" : name + "2"
                let outcome = await applyQualityAfterFullStop(candidate, command: command, step: step,
                    reuseInitial: index == 0 && initialStop, deadline: deadline)
                target.candidates.append(outcome)
                if outcome.accepted {
                    try await readAndMeasure(&target, accepted: outcome, alreadyStreaming: false, deadline: deadline)
                    return target
                }
                if let error = outcome.error { target.error = error; return target }
            }

            target.warmup = await measureLiveViewFrames(targetCount: 1, alreadyStreaming: false,
                                                       deadline: min(deadline, now() + 2.0))
            guard target.warmup?.validFrames == 1 else {
                target.error = target.warmup?.error ?? "热切换前未取得有效 JPEG。"
                return target
            }
            try await wait(0.2, deadline: deadline)
            for x in alternatives {
                let (entry, command) = try table.retestWrite(entry, x: x)
                var outcome = LVQualityRetestReport.Candidate(step: name + "3", entry: entry, mode: "hot",
                                                               reusedInitialFullStop: false)
                await attemptWrite(&outcome, command: command, retries: 3, deadline: deadline)
                target.candidates.append(outcome)
                if outcome.accepted {
                    try await readAndMeasure(&target, accepted: outcome, alreadyStreaming: true, deadline: deadline)
                    return target
                }
                if let error = outcome.error { target.error = error; return target }
            }
        } catch { target.error = error.localizedDescription }
        return target
    }

    private func applyQualityAfterFullStop(_ entry: LVQualityEntry, command: CardCommand, step: String,
                                            reuseInitial: Bool, deadline: Double?) async -> LVQualityRetestReport.Candidate {
        var outcome = LVQualityRetestReport.Candidate(step: step, entry: entry, mode: "full_stop",
                                                       reusedInitialFullStop: reuseInitial)
        do {
            if !reuseInitial {
                let (stop, _) = try await require(.stop, deadline: deadline)
                outcome.stop = stop
                let (monitorOff, _) = try await require(.monitorOff, deadline: deadline)
                outcome.monitorOff = monitorOff
            }
            try await wait(0.25, deadline: deadline)
            await attemptWrite(&outcome, command: command, retries: 4, deadline: deadline)
        } catch { outcome.error = error.localizedDescription }
        return outcome
    }

    private func attemptWrite(_ candidate: inout LVQualityRetestReport.Candidate,
                              command: CardCommand, retries: Int, deadline: Double?) async {
        do {
            for attempt in 0...retries {
                if attempt > 0 { try await wait(0.15, deadline: deadline) }
                let sent = now()
                let (result, _) = try await send(command, deadline: deadline)
                candidate.attempts.append(.init(reply: result, submittedUptime: sent))
                guard ["0x201D", "0x2019"].contains(result.responseCode) else { break }
            }
        } catch { candidate.error = error.localizedDescription }
    }

    private func readAndMeasure(_ target: inout LVQualityRetestReport.Target,
                                accepted: LVQualityRetestReport.Candidate, alreadyStreaming: Bool,
                                deadline: Double) async throws {
        target.firstAcceptedStep = accepted.step
        let (request, reply) = try await send(.qualityCurrent, deadline: deadline)
        target.readback = request
        if reply.response.isSuccess {
            target.appliedEntry = try LVQualityCapabilities.current(reply.data)
            target.exactReadback = target.appliedEntry == accepted.entry
        }
        target.measurement = await measureLiveViewFrames(targetCount: 20, alreadyStreaming: alreadyStreaming,
            deadline: min(deadline, now() + report.tierBudgetSeconds))
        if target.measurement?.validFrames != 20 { target.error = target.measurement?.error ?? "未取得 20 帧。" }
    }

    private func measureLiveViewFrames(targetCount: Int, alreadyStreaming: Bool,
                                       deadline: Double) async -> LVQualityReport.Measurement {
        var frames: [LVQualityReport.Frame] = []
        var attempted = 0
        var error: String?
        do {
            if !alreadyStreaming {
                _ = try await require(.resume, deadline: deadline)
                try await wait(0.426, deadline: deadline)
            }
            while frames.count < targetCount && now() < deadline {
                attempted += 1
                let (_, reply) = try await send(.frame, deadline: deadline)
                guard reply.response.isSuccess else {
                    if reply.response.code == 0x2019 { continue }
                    throw GH7CameraError.responseCode(reply.response.code)
                }
                let parsed = LiveViewFrameParser.inspect(reply.data)
                guard let frame = parsed.frame, frame.encoding == .jpeg,
                      let source = CGImageSourceCreateWithData(frame.imageData as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0,
                        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                    emit(.init(event: "quality.frame.decode_failed", uptime: now(),
                               detail: parsed.diagnostics.failureReason?.rawValue))
                    continue
                }
                let decoded = now()
                guard decoded <= deadline else { break }
                frames.append(.init(width: image.width, height: image.height, jpegBytes: frame.imageData.count,
                                    roundTripMilliseconds: reply.milliseconds, decodedUptime: decoded))
                emit(.init(event: "quality.frame.decoded", uptime: decoded, inDataBytes: frame.imageData.count,
                           elapsedMilliseconds: reply.milliseconds, detail: "\(image.width)×\(image.height)"))
            }
        } catch let failure { error = failure.localizedDescription }
        if frames.count != targetCount && error == nil { error = "时间窗内未取得要求的 JPEG 帧数。" }
        return .init(frames, attempted: attempted, error: error)
    }

    private func restoreAndCloseStream(deadline: Double) async {
        // Exploration yields at 16.5 s. Physical drain and recovery must finish even when an SDK callback is late.
        await transport.drain()
        if let original = report.originalEntry, let rollback {
            report.restoration = await applyQualityAfterFullStop(original, command: rollback, step: "restore",
                                                                 reuseInitial: false, deadline: nil)
            if let pair = await cleanup(.qualityCurrent) {
                report.restoreReadback = pair.0
                if pair.1.response.isSuccess {
                    report.restoreEntry = try? LVQualityCapabilities.current(pair.1.data)
                }
            }
            if report.restoreEntry == original {
                report.restoredPreview = await measureLiveViewFrames(targetCount: 3, alreadyStreaming: false,
                                                                      deadline: min(deadline - 0.2, now() + 2))
            } else { note("还原读回没有精确匹配原档，跳过恢复取景。") }
        }
        report.finalStop = await cleanup(.stop)?.0
        report.finalMonitorOff = await cleanup(.monitorOff)?.0
        if let pair = await cleanup(.qualityCurrent) {
            report.finalReadback = pair.0
            if pair.1.response.isSuccess { report.finalEntry = try? LVQualityCapabilities.current(pair.1.data) }
        }
    }

    private func wait(_ time: Double, deadline: Double?) async throws {
        guard deadline.map({ now() + time < $0 }) ?? true else { throw GH7CameraError.timeout }
        try await sleep(time)
    }

    private func cleanup(_ command: CardCommand) async -> (VideoCommandResult, CardReply)? {
        await transport.drain()
        do { return try await send(command, deadline: nil) }
        catch { note("清理请求失败：\(error.localizedDescription)"); return nil }
    }

    private func require(_ command: CardCommand, deadline: Double?) async throws -> (VideoCommandResult, CardReply) {
        let pair = try await send(command, deadline: deadline)
        guard pair.1.response.isSuccess else { throw GH7CameraError.responseCode(pair.1.response.code) }
        return pair
    }

    private func send(_ command: CardCommand, deadline: Double?) async throws -> (VideoCommandResult, CardReply) {
        guard deadline.map({ now() < $0 }) ?? true else { throw GH7CameraError.timeout }
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let parameters = command.wire.parameters.map { hex($0) }
        let out: String?
        if case .qualitySet(let write) = command { out = qualityHex(write.tlv) } else { out = nil }
        report.commandCount += 1
        emit(.init(event: "ptp.submit", command: opcode, parameters: parameters, outDataHex: out, uptime: now()))
        do {
            let reply = try await transport.request(command, latestFinishUptime: deadline)
            let result = VideoCommandResult(command, reply)
            emit(.init(event: "ptp.result", command: opcode, parameters: parameters, responseCode: result.responseCode,
                responseParameters: result.responseParameters, responseWireHex: qualityHex(reply.wireResponse),
                uptime: now(), inDataBytes: reply.data.count, inDataSHA256: qualityHex(Data(SHA256.hash(data: reply.data))),
                elapsedMilliseconds: result.elapsedMilliseconds,
                detail: command == .qualityCurrent || command == .qualityList ? qualityHex(reply.data) : nil))
            return (result, reply)
        } catch {
            emit(.init(event: "ptp.error", command: opcode, parameters: parameters, uptime: now(), detail: error.localizedDescription))
            throw error
        }
    }

    private func note(_ message: String) {
        report.notes.append(message)
        emit(.init(event: "probe.note", uptime: now(), detail: message))
    }
}
