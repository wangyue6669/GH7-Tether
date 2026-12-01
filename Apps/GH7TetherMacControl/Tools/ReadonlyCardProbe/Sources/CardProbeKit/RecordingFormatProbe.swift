import CryptoKit
import Foundation
import GH7TetherCore
import ImageIO

public struct RecordingFormatRecoveryBaseline: Codable {
    let priorReportSHA256: String
    let originalFormatCode: UInt16
    let originalQualityID: UInt16
}

struct RecordingFilterState: Encodable {
    struct Field: Encodable {
        let tag: String
        let bytes: Int
        let scalar: UInt32?
        let valueHex: String
    }
    let fields: [Field]

    init(_ bytes: Data) throws {
        guard bytes.count <= 65_536 else { throw GH7CameraError.malformed("录像筛选器状态超出长度限制。") }
        let records = try VendorTLV.parseAll(bytes)
        fields = try records.map { record in
            let size = record.value.count
            let scalar: UInt32?
            switch size {
            case 2: scalar = UInt32(try PTPCodec.uint16(record.value, at: 0))
            case 4: scalar = try PTPCodec.uint32(record.value, at: 0)
            default: scalar = nil
            }
            return Field(tag: hex(record.tag), bytes: size, scalar: scalar, valueHex: qualityHex(record.value))
        }
    }
}

public struct RecordingFormatProbeReport: Encodable {
    struct Capability: Encodable {
        let request: VideoCommandResult
        let rawPrefixHex: String
        let fields: [RecordingCapabilitySet.Field]?
        let parseError: String?
    }

    struct Transaction: Encodable {
        let mode: String
        var start: VideoCommandResult?
        var set: VideoCommandResult?
        var submit: VideoCommandResult?
        var error: String?

        var accepted: Bool {
            self.set?.responseCode == "0x2001" &&
                (mode == "direct" || (start?.responseCode == "0x2001" && submit?.responseCode == "0x2001"))
        }
    }

    struct Frame: Encodable {
        let width: Int
        let height: Int
        let jpegBytes: Int
        let request: VideoCommandResult
    }

    struct Experiment: Encodable {
        let candidate: UInt16
        var attempts: [Transaction] = []
        var readback: MOVQualitySnapshot?
        var sampledQualityCapability: Capability?
        var confirmedSwitch = false
        var previewFrames: [Frame] = []
        var previewWithoutRestart: Bool?
        var restoreAttempts: [Transaction] = []
        var restored: MOVQualitySnapshot?
        var note: String?
    }

    struct FilterStatusTrial: Encodable {
        let request: VideoCommandResult
        let rawHex: String
        let parsed: RecordingFilterState?
        let parseError: String?
    }

    struct EndSignatureTrial: Encodable {
        let name: String
        var start: VideoCommandResult?
        var reusedOpenFilter = false
        var end: VideoCommandResult?
        var error: String?
    }

    var origin = "MAC_GH7_15A_RECORDING_FORMAT"
    let startedAt = Date()
    let requestBudgetSeconds = 20.0
    let explorationBudgetSeconds = 13.5
    let capabilitySizePolicy = "0x9108 data requests only; 0x9107 is outside the session whitelist."
    var model: String?
    var firmware: String?
    var sessionOpened = false
    var recoveryOnly = false
    var filterStatus: FilterStatusTrial?
    var filterCapability: Capability?
    var endSignatures: [EndSignatureTrial] = []
    var retestRestoration: [Transaction] = []
    var recoveryReferenceSHA256: String?
    var initialFrame: Frame?
    var originalFormatCode: UInt16?
    var originalQualityID: UInt16?
    var baseline: MOVQualitySnapshot?
    var capabilities: [Capability] = []
    var capabilityQualityCodes: [UInt16]?
    var capabilityFormatCodes: [UInt16]?
    var eligibleQualityIDs: [UInt16] = []
    var eligibleFormatCodes: [UInt16] = []
    var qualityTrial: Experiment?
    var formatTrials: [Experiment] = []
    var safetyRestore: [Transaction] = []
    var filterRecovery: [VideoCommandResult] = []
    var finalReadback: MOVQualitySnapshot?
    var originalRestored = false
    var finalPreviewFrames: [Frame] = []
    var finalPreviewRestarted = false
    var stop: VideoCommandResult?
    var monitorOff: VideoCommandResult?
    var drainConfirmed = false
    var closeConfirmed = false
    var cleanClose = false
    var withinBudget = false
    var commandCount = 0
    var elapsedMilliseconds = 0.0
    var notes: [String] = []
    public var safeCompletion = false
}

@MainActor public final class RecordingFormatProbe {
    private typealias Transaction = RecordingFormatProbeReport.Transaction
    private typealias Experiment = RecordingFormatProbeReport.Experiment

    private let transport: any CardProbeTransport
    private let emit: (CardProbeEvent) -> Void
    private let now: () -> Double
    private let sleep: (Double) async throws -> Void
    private var report = RecordingFormatProbeReport()
    private var authority: RecordingWriteAuthority?
    private var identified = false
    private var streaming = false
    private var filterMayBeOpen = false
    private var retestMode = false
    private var knownRetestEnd: CardCommand?
    private var issuedQualityWrite = false
    private var issuedFormatWrite = false
    private var mustRestoreQuality = false
    private var mustRestoreFormat = false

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

    public func run(recovery: RecordingFormatRecoveryBaseline? = nil,
                    retest: Bool = false) async -> RecordingFormatProbeReport {
        retestMode = retest
        if retest { report.origin = "MAC_GH7_15AR_RECORDING_FORMAT_RETEST" }
        report.recoveryOnly = recovery != nil
        report.recoveryReferenceSHA256 = recovery?.priorReportSHA256
        let start = now()
        let deadline = start + report.explorationBudgetSeconds
        do {
            emit(.init(event: "session.open.begin", uptime: now()))
            try await transport.open()
            report.sessionOpened = true
            emit(.init(event: "session.open.confirmed", uptime: now()))
            let (_, reply) = try await require(.deviceInfo, deadline: deadline)
            let device = try CameraDeviceInfo.parse(reply.data)
            report.model = device.model
            report.firmware = device.deviceVersion
            guard device.model == "DC-GH7", device.deviceVersion == "1.8" else {
                throw GH7CameraError.unverified("15A 仅接受 DC-GH7 固件 1.8。")
            }
            identified = true
            _ = try await require(.prepare, deadline: deadline)
            try await fullStop(deadline)
            try await startPreview(deadline)
            report.initialFrame = try await frames(count: 1, deadline: deadline).first
            let baseline = try await snapshot(deadline)
            report.baseline = baseline
            report.originalQualityID = recovery?.originalQualityID ?? baseline.currentQualityID
            report.originalFormatCode = recovery?.originalFormatCode ?? baseline.currentFormatCode
            if retest { try await readRecordingFilters(deadline) }
            let capabilities = try await readCapabilities(deadline)
            report.capabilityQualityCodes = mergedAllowed(.quality, capabilities)
            report.capabilityFormatCodes = mergedAllowed(.format, capabilities)
            let gate = RecordingWriteAuthority(snapshot: baseline, capabilities: capabilities)
            authority = gate
            report.eligibleQualityIDs = gate.qualityIDs.sorted()
            report.eligibleFormatCodes = gate.formatCodes.sorted()
            if let recovery {
                guard baseline.parseError == nil, baseline.currentFormatCode == recovery.originalFormatCode,
                      baseline.currentQualityID != nil else {
                    throw GH7CameraError.unverified("恢复会话无法确认原封装或当前质量 ID。")
                }
                if baseline.currentQualityID != recovery.originalQualityID {
                    guard gate.qualityIDs.contains(recovery.originalQualityID) else {
                        throw GH7CameraError.unverified("原质量 ID 未通过恢复会话能力表校验。")
                    }
                    mustRestoreQuality = true
                }
            } else if retest {
                try await runRetest(baseline: baseline, authority: gate, deadline: deadline)
            } else {
                try await runExperiments(baseline: baseline, authority: gate, deadline: deadline)
            }
        } catch { note("探测阶段结束：\(error.localizedDescription)") }

        if identified {
            if retest {
                await restoreRetestBaseline()
                await finishRetest(deadline: start + report.requestBudgetSeconds)
            } else {
                await finalize(deadline: start + report.requestBudgetSeconds)
            }
        }
        emit(.init(event: "cleanup.drain.begin", uptime: now()))
        await transport.drain()
        report.drainConfirmed = true
        emit(.init(event: "cleanup.drain.confirmed", uptime: now()))
        do {
            try await transport.close()
            report.closeConfirmed = report.sessionOpened && transport.sessionClosed && transport.closeAcknowledged
        } catch { note("关闭会话未确认：\(error.localizedDescription)") }
        emit(.init(event: report.closeConfirmed ? "session.close.confirmed" : "session.close.unconfirmed", uptime: now()))
        report.cleanClose = report.stop?.responseCode == "0x2001" && report.monitorOff?.responseCode == "0x2001" &&
            report.closeConfirmed && report.drainConfirmed && !filterMayBeOpen
        report.elapsedMilliseconds = (now() - start) * 1_000
        report.withinBudget = report.elapsedMilliseconds <= report.requestBudgetSeconds * 1_000
        if !report.withinBudget { note("超过 20 秒预算，保留物理排空和原值恢复所需时间。") }
        report.safeCompletion = report.originalRestored && report.finalPreviewFrames.count == 3 &&
            report.cleanClose && report.withinBudget
        return report
    }

    private func readRecordingFilters(_ deadline: Double) async throws {
        let (request, reply) = try await send(.movieFilterStatus, deadline: deadline)
        var status: RecordingFilterState?
        var error: String?
        if reply.response.isSuccess {
            do { status = try RecordingFilterState(reply.data) }
            catch let failure { error = failure.localizedDescription }
        }
        report.filterStatus = .init(request: request, rawHex: qualityHex(Data(reply.data.prefix(65_536))),
                                    parsed: status, parseError: error)
        report.filterCapability = try await readCapability(.filter, deadline: deadline).0
    }

    private func runRetest(baseline: MOVQualitySnapshot, authority: RecordingWriteAuthority,
                           deadline: Double) async throws {
        guard baseline.parseError == nil, let quality = baseline.currentQualityID, let format = baseline.currentFormatCode,
              authority.qualityIDs.contains(quality) else {
            note("缺少可回退的原档位，保留只读结果。"); return
        }

        let candidates = baseline.details.filter { $0.id != quality && authority.qualityIDs.contains($0.id) }
        let candidate = candidates.first { $0.id == 229 } ?? candidates.first {
            $0.pixelsCode == baseline.selectedDetail?.pixelsCode
        } ?? candidates.first
        if let candidate {
            await probeQualityDirect(candidate.id, deadline: deadline)
            guard let original = report.qualityTrial?.restored, matchesOriginal(original) else {
                note("实验 1 原值未回读确认，跳过封装试切。"); return
            }
        } else { note("没有可供直写对照的质量 ID。") }

        guard !filterMayBeOpen else { note("MovieFilterEnd 未确认，跳过封装试切。"); return }
        guard authority.formatCodes.contains(format) else {
            note("封装允许集未包含原值，跳过封装试切。"); return
        }
        for next in authority.formatCodes.sorted().filter({ $0 != format }).prefix(3) {
            guard now() + 0.5 < deadline else { note("进入回退保留窗口。"); break }
            await probeContainerDirect(next, deadline: deadline)
        }
    }

    private func probeQualityDirect(_ candidate: UInt16, deadline: Double) async {
        var trial = Experiment(candidate: candidate)
        defer { report.qualityTrial = trial }
        let attempt = await transaction(.quality, candidate, mode: "direct", deadline: deadline)
        trial.attempts.append(attempt)
        if attempt.accepted {
            do {
                let changed = try await snapshot(deadline)
                trial.readback = changed
                trial.confirmedSwitch = changed.parseError == nil && changed.currentQualityID == candidate &&
                    changed.currentFormatCode == report.originalFormatCode
                if trial.confirmedSwitch {
                    trial.previewFrames = try await frames(count: 2, deadline: deadline)
                    trial.previewWithoutRestart = true
                }
            } catch { trial.note = error.localizedDescription }
        }
        await transport.drain()
        if let original = try? await snapshot(nil), matchesOriginal(original), !attempt.accepted {
            mustRestoreQuality = false
        }
        if mustRestoreQuality, let original = report.originalQualityID {
            trial.restoreAttempts.append(await transaction(.quality, original, mode: "direct", deadline: nil))
            await transport.drain()
        }
        trial.restored = await restoredReadback()
        if !attempt.accepted, attempt.set != nil,
           let restored = trial.restored, matchesOriginal(restored) {
            await probeEndSignatures(deadline: deadline)
        }
    }

    private func probeEndSignatures(deadline: Double) async {
        for (name, command): (String, CardCommand) in [
            ("single_parameter", .movieFilterEndBare), ("cancel_parameter_1", .movieFilterCancel)
        ] {
            var outcome = RecordingFormatProbeReport.EndSignatureTrial(name: name)
            do {
                if filterMayBeOpen { outcome.reusedOpenFilter = true }
                else {
                    filterMayBeOpen = true
                    let (start, reply) = try await send(.movieFilterStart, deadline: deadline)
                    outcome.start = start
                    if !reply.response.isSuccess {
                        filterMayBeOpen = false
                        report.endSignatures.append(outcome)
                        continue
                    }
                }
                let (end, reply) = try await send(command, deadline: deadline)
                outcome.end = end
                if reply.response.isSuccess {
                    filterMayBeOpen = false
                    if knownRetestEnd == nil { knownRetestEnd = command }
                }
            } catch { outcome.error = error.localizedDescription }
            report.endSignatures.append(outcome)
            await transport.drain()
        }
        if filterMayBeOpen, knownRetestEnd != nil { _ = await settleFilter() }
    }

    private func probeContainerDirect(_ code: UInt16, deadline: Double) async {
        var trial = Experiment(candidate: code)
        defer { report.formatTrials.append(trial) }
        let attempt = await transaction(.format, code, mode: "direct", deadline: deadline)
        trial.attempts.append(attempt)
        guard attempt.accepted else { return }
        do {
            try await wait(0.3, deadline)
            let changed = try await snapshot(deadline)
            trial.readback = changed
            trial.confirmedSwitch = changed.parseError == nil && changed.currentFormatCode == code
            trial.sampledQualityCapability = try await readCapability(.quality, deadline: deadline).0
        } catch { trial.note = error.localizedDescription }
    }

    private func restoreRetestBaseline() async {
        await transport.drain()
        if filterMayBeOpen { _ = await settleFilter() }
        if mustRestoreFormat, let original = report.originalFormatCode {
            report.retestRestoration.append(await transaction(.format, original, mode: "direct", deadline: nil))
            await transport.drain()
            do { try await wait(0.3, nil) } catch { note(error.localizedDescription) }
            if let check = try? await snapshot(nil), check.parseError == nil, check.currentFormatCode == original {
                mustRestoreFormat = false
                mustRestoreQuality = check.currentQualityID != report.originalQualityID
            }
        }
        if mustRestoreQuality, !mustRestoreFormat, let original = report.originalQualityID {
            report.retestRestoration.append(await transaction(.quality, original, mode: "direct", deadline: nil))
            await transport.drain()
        }
        guard !filterMayBeOpen, mustRestoreFormat || mustRestoreQuality else { return }
        if let check = try? await snapshot(nil), matchesOriginal(check) { return }

        // Compensating writes are limited to the baseline even if a direct rollback fails.
        do {
            try await fullStop(nil)
            if mustRestoreFormat, let format = report.originalFormatCode {
                let direct = await transaction(.format, format, mode: "direct", deadline: nil)
                report.retestRestoration.append(direct)
                if !direct.accepted {
                    await transport.drain()
                    report.retestRestoration.append(await transaction(.format, format, mode: "restore_filter", deadline: nil))
                    _ = await settleFilter()
                }
                try await wait(0.3, nil)
                if let check = try? await snapshot(nil), check.parseError == nil, check.currentFormatCode == format {
                    mustRestoreFormat = false
                    mustRestoreQuality = check.currentQualityID != report.originalQualityID
                }
            }
            if !mustRestoreFormat, mustRestoreQuality, let quality = report.originalQualityID {
                let direct = await transaction(.quality, quality, mode: "direct", deadline: nil)
                report.retestRestoration.append(direct)
                if !direct.accepted {
                    await transport.drain()
                    report.retestRestoration.append(await transaction(.quality, quality, mode: "restore_filter", deadline: nil))
                }
            }
        } catch { note("回退停流或写入失败：\(error.localizedDescription)") }
    }

    private func finishRetest(deadline: Double) async {
        report.finalReadback = await restoredReadback()
        report.originalRestored = report.finalReadback.map(matchesOriginal) ?? false
        await verifyPreviewAndStop(deadline: deadline)
    }

    private func runExperiments(baseline: MOVQualitySnapshot, authority: RecordingWriteAuthority,
                                deadline: Double) async throws {
        guard baseline.parseError == nil, let quality = baseline.currentQualityID, let format = baseline.currentFormatCode,
              let selected = baseline.details.first(where: { $0.id == quality }),
              authority.qualityIDs.contains(quality) else {
            note("原质量 ID 或原模式缺少可核验回退条件，报告保持只读。")
            return
        }
        let candidates = baseline.details.filter { $0.id != quality && authority.qualityIDs.contains($0.id) }
        let sameResolution = candidates.filter { row in
            row.pixelsCode == selected.pixelsCode || (selected.size != nil && row.size == selected.size)
        }
        let candidate = sameResolution.first { $0.framesPerSecond == selected.framesPerSecond && $0.bitrateMbps != selected.bitrateMbps }
            ?? sameResolution.first { $0.bitrateMbps != selected.bitrateMbps || $0.framesPerSecond != selected.framesPerSecond }
            ?? sameResolution.first ?? candidates.first
        if let candidate {
            await probeQuality(candidate.id, deadline: deadline)
            guard let restored = report.qualityTrial?.restored, matchesOriginal(restored), !filterMayBeOpen else {
                note("实验 A 后原值未通过回读，跳过封装切换。")
                return
            }
        } else { note("机身质量详情表与能力表没有其他可用质量 ID。") }

        guard authority.formatCodes.count >= 2, authority.formatCodes.contains(format) else {
            note("0x06000014 未提供包含原值的至少两个合法值，跳过封装切换。")
            return
        }
        for alternate in authority.formatCodes.sorted().filter({ $0 != format }).prefix(2) {
            guard now() + 1.5 < deadline else { note("进入回退保留窗口，停止追加封装候选。"); break }
            if !streaming { try await startPreview(deadline) }
            await probeFormat(alternate, deadline: deadline)
            guard let restored = report.formatTrials.last?.restored, matchesOriginal(restored), !filterMayBeOpen else { break }
        }
    }

    private func probeQuality(_ candidate: UInt16, deadline: Double) async {
        var trial = Experiment(candidate: candidate)
        var stoppedForTrial = false
        defer { report.qualityTrial = trial }
        do {
            trial.attempts.append(await transaction(.quality, candidate, mode: "live", deadline: deadline))
            if trial.attempts.last?.accepted != true {
                guard await settleFilter() else { throw GH7CameraError.unverified("MovieFilterEnd 未确认。") }
                try await fullStop(deadline)
                stoppedForTrial = true
                trial.attempts.append(await transaction(.quality, candidate, mode: "full_stop", deadline: deadline))
            }
            if trial.attempts.last?.accepted == true {
                let changed = try await snapshot(deadline)
                trial.readback = changed
                trial.confirmedSwitch = changed.parseError == nil && changed.currentQualityID == candidate &&
                    changed.currentFormatCode == report.originalFormatCode
                if trial.confirmedSwitch {
                    if stoppedForTrial { try await startPreview(deadline) }
                    trial.previewFrames = try await frames(count: 2, deadline: deadline)
                    trial.previewWithoutRestart = !stoppedForTrial
                }
            }
        } catch { trial.note = error.localizedDescription }

        await restore(into: &trial.restoreAttempts, preferStop: stoppedForTrial)
        trial.restored = await restoredReadback()
    }

    private func probeFormat(_ candidate: UInt16, deadline: Double) async {
        var trial = Experiment(candidate: candidate)
        defer { report.formatTrials.append(trial) }
        do {
            trial.attempts.append(await transaction(.format, candidate, mode: "direct", deadline: deadline))
            if trial.attempts.last?.accepted != true, trial.attempts.last?.set != nil {
                trial.attempts.append(await transaction(.format, candidate, mode: "live", deadline: deadline))
            }
            if trial.attempts.last?.accepted == true {
                try await wait(0.25, deadline)
                let changed = try await snapshot(deadline)
                trial.readback = changed
                trial.confirmedSwitch = changed.parseError == nil && changed.currentFormatCode == candidate
            }
        } catch { trial.note = error.localizedDescription }
        await restore(into: &trial.restoreAttempts, preferStop: false)
        trial.restored = await restoredReadback()
    }

    private func restore(into attempts: inout [Transaction], preferStop: Bool) async {
        guard await settleFilter() else { return }
        if mustRestoreFormat, let original = report.originalFormatCode {
            attempts += await restoreContainer(original)
            var confirmed = await confirmOriginalContainer(original)
            if !confirmed, streaming, await settleFilter() {
                do {
                    try await fullStop(nil)
                    attempts += await restoreContainer(original)
                    confirmed = await confirmOriginalContainer(original)
                } catch { note("封装回退停流未确认：\(error.localizedDescription)") }
            }
            guard confirmed else { return }
            mustRestoreFormat = false
        }
        if mustRestoreQuality, let original = report.originalQualityID {
            if preferStop, streaming {
                do { try await fullStop(nil) } catch { note("回退停流未确认：\(error.localizedDescription)"); return }
            }
            attempts.append(await transaction(.quality, original, mode: streaming ? "restore_live" : "restore_stopped", deadline: nil))
            if attempts.last?.accepted != true, streaming, await settleFilter() {
                do {
                    try await fullStop(nil)
                    attempts.append(await transaction(.quality, original, mode: "restore_stopped", deadline: nil))
                } catch { note("回退停流未确认：\(error.localizedDescription)") }
            }
        }
    }

    private func restoreContainer(_ original: UInt16) async -> [Transaction] {
        let direct = await transaction(.format, original, mode: "direct", deadline: nil)
        if direct.accepted { return [direct] }
        await transport.drain()
        return [direct, await transaction(.format, original, mode: "restore_filter", deadline: nil)]
    }

    private func confirmOriginalContainer(_ original: UInt16) async -> Bool {
        await transport.drain()
        guard await settleFilter(), let check = try? await snapshot(nil) else { return false }
        return check.parseError == nil && check.currentFormatCode == original
    }

    private func restoredReadback() async -> MOVQualitySnapshot? {
        await transport.drain()
        _ = await settleFilter()
        await transport.drain()
        do {
            let observed = try await snapshot(nil)
            if matchesOriginal(observed) {
                mustRestoreQuality = false
                mustRestoreFormat = false
            }
            return observed
        } catch { note("回退读回失败：\(error.localizedDescription)"); return nil }
    }

    private func matchesOriginal(_ observed: MOVQualitySnapshot) -> Bool {
        guard let quality = report.originalQualityID, let format = report.originalFormatCode else { return false }
        return observed.parseError == nil && observed.currentFormatCode == format && observed.currentQualityID == quality
    }

    private func finalize(deadline: Double) async {
        await transport.drain()
        let filterClosed = await settleFilter()
        if filterClosed, let initial = try? await snapshot(nil), initial.parseError == nil {
            if issuedFormatWrite && initial.currentFormatCode != report.originalFormatCode { mustRestoreFormat = true }
            if (issuedQualityWrite || issuedFormatWrite) && initial.currentQualityID != report.originalQualityID { mustRestoreQuality = true }
        }
        var recovery = [Transaction]()
        await restore(into: &recovery, preferStop: false)
        report.safetyRestore = recovery
        report.finalReadback = await restoredReadback()
        report.originalRestored = report.finalReadback.map(matchesOriginal) ?? false
        await verifyPreviewAndStop(deadline: deadline)
    }

    private func verifyPreviewAndStop(deadline: Double) async {
        if report.originalRestored {
            do {
                let window = min(deadline - 0.2, now() + 2)
                if !streaming {
                    try await startPreview(window)
                    report.finalPreviewRestarted = true
                }
                do { report.finalPreviewFrames = try await frames(count: 3, deadline: window) }
                catch {
                    guard !report.finalPreviewRestarted, now() + 0.8 < window else { throw error }
                    await transport.drain()
                    try await fullStop(window)
                    try await startPreview(window)
                    report.finalPreviewRestarted = true
                    report.finalPreviewFrames = try await frames(count: 3, deadline: window)
                }
            } catch { note("最终取景验证未完成：\(error.localizedDescription)") }
        }
        _ = await settleFilter()
        report.stop = await safety(.stop)
        report.monitorOff = await safety(.monitorOff)
    }

    private func transaction(_ tag: RecordingProbeTag, _ value: UInt16, mode: String,
                             deadline: Double?) async -> Transaction {
        var result = Transaction(mode: mode)
        guard let authority else { result.error = "没有本会话写入白名单。"; return result }
        do {
            let command = try authority.command(tag, value)
            guard !filterMayBeOpen else { throw GH7CameraError.unverified("上一个 MovieFilter 未关闭。") }
            if mode != "direct" {
                filterMayBeOpen = true
                let (start, reply) = try await send(.movieFilterStart, deadline: deadline)
                result.start = start
                if !reply.response.isSuccess { filterMayBeOpen = false; return result }
            }
            if tag == .format {
                issuedFormatWrite = true
                mustRestoreFormat = true
                mustRestoreQuality = true
            } else {
                issuedQualityWrite = true
                mustRestoreQuality = true
            }
            result.set = try await send(command, deadline: deadline).0
        } catch { result.error = error.localizedDescription }
        if filterMayBeOpen {
            await transport.drain()
            do {
                let end = retestMode ? (knownRetestEnd ?? .movieFilterEndBare) : .movieFilterSubmit
                let (submit, reply) = try await send(end, deadline: nil)
                result.submit = submit
                if reply.response.isSuccess { filterMayBeOpen = false }
            } catch { result.error = error.localizedDescription }
        }
        return result
    }

    private func settleFilter() async -> Bool {
        if !filterMayBeOpen { return true }
        await transport.drain()
        let end = retestMode ? (knownRetestEnd ?? .movieFilterCancel) : .movieFilterSubmit
        if let result = await safety(end) {
            report.filterRecovery.append(result)
            filterMayBeOpen = result.responseCode != "0x2001"
        }
        return !filterMayBeOpen
    }

    private func readCapability(_ tag: RecordingProbeTag, deadline: Double) async throws ->
        (RecordingFormatProbeReport.Capability, RecordingCapabilitySet?) {
        let (request, reply) = try await send(.recordingCapabilities(tag), deadline: deadline)
        var table: RecordingCapabilitySet?
        var error: String?
        if reply.response.isSuccess {
            do { table = try RecordingCapabilitySet(reply.data, requested: tag) }
            catch let failure { error = failure.localizedDescription }
        }
        return (.init(request: request, rawPrefixHex: qualityHex(Data(reply.data.prefix(256))),
                      fields: table?.fields, parseError: error), table)
    }

    private func readCapabilities(_ deadline: Double) async throws -> [RecordingCapabilitySet] {
        var results = [RecordingCapabilitySet]()
        for tag: RecordingProbeTag in [.root, .quality, .format] {
            let (attempt, table) = try await readCapability(tag, deadline: deadline)
            report.capabilities.append(attempt)
            if let table { results.append(table) }
        }
        return results
    }

    private func mergedAllowed(_ tag: RecordingProbeTag, _ capabilities: [RecordingCapabilitySet]) -> [UInt16]? {
        let lists = capabilities.compactMap { $0.allowed(tag) }
        guard let first = lists.first else { return nil }
        return lists.dropFirst().reduce(Set(first)) { $0.intersection($1) }.sorted()
    }

    private func fullStop(_ deadline: Double?) async throws {
        _ = try await require(.stop, deadline: deadline)
        streaming = false
        _ = try await require(.monitorOff, deadline: deadline)
        try await wait(0.25, deadline)
    }

    private func startPreview(_ deadline: Double?) async throws {
        _ = try await require(.resume, deadline: deadline)
        streaming = true
        try await wait(0.426, deadline)
    }

    private func frames(count: Int, deadline: Double) async throws -> [RecordingFormatProbeReport.Frame] {
        var samples = [RecordingFormatProbeReport.Frame]()
        for _ in 0..<(count + 6) {
            let (request, reply) = try await send(.frame, deadline: deadline)
            if reply.response.code == 0x2019 { continue }
            guard reply.response.isSuccess else { throw GH7CameraError.responseCode(reply.response.code) }
            let parsed = LiveViewFrameParser.inspect(reply.data)
            guard let frame = parsed.frame, frame.encoding == .jpeg,
                  let source = CGImageSourceCreateWithData(frame.imageData as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { continue }
            samples.append(.init(width: image.width, height: image.height, jpegBytes: frame.imageData.count, request: request))
            if samples.count == count { return samples }
        }
        throw GH7CameraError.unverified("有效 JPEG 帧数不足。")
    }

    private func snapshot(_ deadline: Double?) async throws -> MOVQualitySnapshot {
        let (_, reply) = try await require(.movieConfiguration, deadline: deadline)
        return try MOVQualitySnapshot(reply.data)
    }

    private func safety(_ command: CardCommand) async -> VideoCommandResult? {
        await transport.drain()
        do { return try await send(command, deadline: nil).0 }
        catch { note("安全收尾请求失败：\(error.localizedDescription)"); return nil }
    }

    private func require(_ command: CardCommand, deadline: Double?) async throws -> (VideoCommandResult, CardReply) {
        let pair = try await send(command, deadline: deadline)
        guard pair.1.response.isSuccess else { throw GH7CameraError.responseCode(pair.1.response.code) }
        return pair
    }

    private func wait(_ seconds: Double, _ deadline: Double?) async throws {
        guard deadline.map({ now() + seconds < $0 }) ?? true else { throw GH7CameraError.timeout }
        try await sleep(seconds)
    }

    private func send(_ command: CardCommand, deadline: Double?) async throws -> (VideoCommandResult, CardReply) {
        guard deadline.map({ now() < $0 }) ?? true else { throw GH7CameraError.timeout }
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let parameters = command.wire.parameters.map { hex($0) }
        let out: String?
        if case .recordingSet(let write) = command { out = qualityHex(write.tlv) } else { out = nil }
        report.commandCount += 1
        emit(.init(event: "ptp.submit", command: opcode, parameters: parameters, outDataHex: out, uptime: now()))
        do {
            let reply = try await transport.request(command, latestFinishUptime: deadline)
            let result = VideoCommandResult(command, reply)
            let detail: String?
            switch command {
            case .movieConfiguration, .recordingCapabilities, .movieFilterStatus:
                detail = qualityHex(Data(reply.data.prefix(262_144)))
            default: detail = nil
            }
            emit(.init(event: "ptp.result", command: opcode, parameters: parameters, responseCode: result.responseCode,
                responseParameters: result.responseParameters, responseWireHex: qualityHex(reply.wireResponse),
                uptime: now(), inDataBytes: reply.data.count, inDataSHA256: qualityHex(Data(SHA256.hash(data: reply.data))),
                elapsedMilliseconds: result.elapsedMilliseconds, detail: detail))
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
