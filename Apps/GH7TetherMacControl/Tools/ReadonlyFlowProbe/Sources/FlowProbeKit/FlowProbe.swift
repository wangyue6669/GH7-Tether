import CryptoKit
import Foundation
import GH7TetherCore

@MainActor public final class FlowProbe {
    private let transport: FlowTransport
    private let warmup: () async -> Void
    private let pace: () async -> Void
    private let profile: FlowProbeProfile
    private var interrupted = false
    private var running = false

    public init(profile: FlowProbeProfile = .extended) {
        transport = ICCFlowTransport()
        self.profile = profile
        warmup = { try? await Task.sleep(for: .milliseconds(426)) }
        pace = { try? await Task.sleep(for: .milliseconds(120)) }
    }

    init(transport: FlowTransport, profile: FlowProbeProfile = .extended,
         warmup: @escaping () async -> Void = {}, pace: @escaping () async -> Void = {}) {
        self.transport = transport
        self.profile = profile
        self.warmup = warmup
        self.pace = pace
    }

    public func interrupt() { interrupted = true }

    public static func dryRun(profile: FlowProbeProfile = .extended) throws -> FlowReport {
        for command in plan(profile: profile) { try command.validate(outData: nil) }
        let recorded = counters
        guard recorded.usbEnumerations == 0, recorded.transportInstances == 0,
              recorded.deviceBrowsers == 0, recorded.hardwareRequests == 0 else {
            throw GH7CameraError.unverified("离线演练发现已有硬件活动。")
        }
        return FlowReport(mode: "dry-run", status: "dry_run", profile: profile, startedAt: .now, finishedAt: .now,
                          counters: recorded, allowedPlan: planDescriptions(profile: profile),
                          notes: ["演练没有构造传输、开启浏览器、枚举 USB 或提交命令。"])
    }

    private static func plan(profile: FlowProbeProfile) -> [FlowCommand] {
        var commands: [FlowCommand] = [.identity, .vendorOpen, .start, .monitorOn, .frame]
        if profile == .extended { commands += ExtendedBatch.live.queries }
        commands += [.stop, .monitorOff] + FlowCommand.compatibility
        if profile == .baseline { commands.append(.flowInfo) }
        commands += [FlowCommand(0x1004), FlowCommand(0x9114), FlowCommand(0x1005, [0x10001]),
                     FlowCommand(0x9115, [0x10001]), FlowCommand(0x1007, [0x10001, 0, 0])]
        if profile == .extended {
            commands += ExtendedBatch.allCases.dropFirst().flatMap(\.queries)
            commands += ExtendedBatch.objectQueries(for: [1, 2, 3])
        }
        return commands + [.vendorClose]
    }

    private static func planDescriptions(profile: FlowProbeProfile) -> [String] {
        var descriptions = plan(profile: profile).map(\.display)
        descriptions += ["0x9706 共 12 次，存储参数取自枚举或 GH7 双槽回退。", "标准开关会话由 ICC 管理。"]
        if profile == .extended {
            descriptions.append("0x1008/0x9110 的 1–3 仅用于离线校验参数形状。实机只读取枚举到的最多三个对象句柄。")
        }
        return descriptions
    }

    private static var counters: ProbeCounters {
        ProbeCounters(usbEnumerations: USBInventory.scans, transportInstances: ICCFlowTransport.instances,
                      deviceBrowsers: ICCFlowTransport.browsers, hardwareRequests: ICCFlowTransport.requests)
    }

    public func run() async -> FlowReport {
        let usb = USBInventory.scan()
        var report = await run(usb: usb)
        report.counters = Self.counters
        return report
    }

    func run(usb: USBInventory) async -> FlowReport {
        let began = ProcessInfo.processInfo.systemUptime
        var report = FlowReport(mode: "hardware", status: "incomplete", profile: profile, startedAt: .now, allowedPlan: Self.planDescriptions(profile: profile))
        guard !running else {
            report.notes.append("该探针实例已运行。")
            return report
        }
        running = true
        report.usb = usb
        let openAt = ProcessInfo.processInfo.systemUptime
        var liveAttempted = false
        var startMayBeActive = false
        var monitorMayBeActive = false
        var vendorAttempted = false
        var vendorMayBeActive = false

        do {
            if !interrupted {
                try await transport.open()
                report.iccOpened = true
            }
        } catch {
            report.iccOpened = false
            report.notes.append(error.localizedDescription)
        }
        report.iccOpenMilliseconds = (ProcessInfo.processInfo.systemUptime - openAt) * 1000
        report.iccDevices = transport.discovered
        report.iccTarget = transport.attemptedDevice

        if report.iccOpened == true && !interrupted {
            if let identity = await request(.identity, section: "deviceInfo", report: &report),
               identity.response.isSuccess {
                do { report.identity = try DeviceInfo.parse(identity.data) }
                catch { report.identityIssue = error.localizedDescription }
            }
            if report.identity?.isGH7 == true {
                if !interrupted {
                    vendorAttempted = true
                    let vendor = await request(.vendorOpen, section: "vendorSession", report: &report)
                    vendorMayBeActive = vendor?.response.isSuccess != false
                }
                if !interrupted {
                    liveAttempted = true
                    let start = await request(.start, section: "liveControl", report: &report)
                    startMayBeActive = start?.response.isSuccess != false
                    if !interrupted {
                        let monitor = await request(.monitorOn, section: "liveControl", report: &report)
                        monitorMayBeActive = monitor?.response.isSuccess != false
                        if start?.response.isSuccess == true || monitor?.response.isSuccess == true { await warmup() }
                        await sampleFrames(report: &report)
                        if profile == .extended {
                            let liveConfirmed = start?.response.isSuccess == true || (report.liveView?.decodedFrameCount ?? 0) > 0
                            await probeExtended(.live, contextConfirmed: liveConfirmed, report: &report)
                        }
                    }
                    await stopLiveView(report: &report)
                }
                for command in FlowCommand.compatibility {
                    if interrupted { break }
                    _ = await request(command, section: "compatibility", report: &report)
                }
                if !interrupted {
                    if profile == .baseline { _ = await request(.flowInfo, section: "flowInfo", report: &report) }
                    await probeStorage(report: &report)
                    if profile == .extended {
                        let idleConfirmed = (!startMayBeActive || report.cleanup.liveViewStopConfirmed == true)
                            && (!monitorMayBeActive || report.cleanup.monitorOffConfirmed == true)
                        for batch in ExtendedBatch.allCases.dropFirst() {
                            await probeExtended(batch, contextConfirmed: idleConfirmed, report: &report)
                        }
                    }
                }
            } else if report.identityIssue == nil {
                report.identityIssue = report.identity == nil ? "未取得可验证的 DeviceInfo。" : "设备型号不匹配，仅保留枚举与 DeviceInfo。"
            }
        }

        if liveAttempted && ((startMayBeActive && report.cleanup.liveViewStopConfirmed != true)
                             || (monitorMayBeActive && report.cleanup.monitorOffConfirmed != true)) {
            if await transport.drain(for: .seconds(2)) {
                await stopLiveView(report: &report, retry: true)
            } else {
                report.notes.append("LiveView 回调仍在途，未并发提交收尾。")
            }
        }
        if vendorAttempted {
            let reply = await request(.vendorClose, section: "cleanup", report: &report)
            report.cleanup.vendorCloseConfirmed = reply?.response.isSuccess
        }
        do { try await transport.close() }
        catch { report.cleanup.error = error.localizedDescription }
        report.cleanup.callbackDrained = !transport.pendingCallback
        report.cleanup.iccCloseAcknowledged = transport.closeAcknowledged
        report.cleanup.sessionClosed = transport.closed
        report.cleanup.clean = transport.closed && !transport.pendingCallback
            && (report.iccOpened != true || transport.closeAcknowledged)
            && (!startMayBeActive || report.cleanup.liveViewStopConfirmed == true)
            && (!monitorMayBeActive || report.cleanup.monitorOffConfirmed == true)
            && (!vendorMayBeActive || report.cleanup.vendorCloseConfirmed == true)

        if report.cleanup.clean != true { report.status = "cleanup_unconfirmed" }
        else if interrupted { report.status = "interrupted" }
        else if report.iccOpened != true { report.status = "icc_open_unavailable" }
        else if report.identity?.isGH7 != true { report.status = "identity_unverified" }
        else { report.status = "complete" }

        report.extendedPresence = ExtendedPresence.summarize(report.steps)
        report.conclusion = conclusion(for: report)
        report.finishedAt = .now
        report.durationMilliseconds = (ProcessInfo.processInfo.systemUptime - began) * 1_000
        return report
    }

    private func request(_ command: FlowCommand, section: String, batch: ExtendedBatch? = nil, report: inout FlowReport) async -> FlowReply? {
        let began = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Double { (ProcessInfo.processInfo.systemUptime - began) * 1000 }
        do {
            try command.validate(outData: nil)
            let reply = try await transport.send(command)
            let inspection = command.opcode == 0x9707 && reply.response.isSuccess && !reply.data.isEmpty
                ? LiveInspection.scan(reply.data) : nil
            let info = command.opcode == 0x1008 && reply.response.isSuccess ? ObjectInfoSummary.inspect(reply.data) : nil
            let digest = reply.data.count > 64
                ? SHA256.hash(data: reply.data).map { String(format: "%02x", $0) }.joined() : nil
            report.steps.append(ProbeStep(section: section, command: command.display, opcode: hex(command.opcode),
                parameters: command.parameters.map(hex), outcome: reply.response.isSuccess ? "confirmed" : "rejected",
                responseCode: hex(reply.response.code), responseParameters: reply.response.parameters.map(hex),
                receivedBytes: reply.data.count, subRecordTags: SubRecords.inspect(reply.data, command: command),
                payloadPreviewHex: reply.data.isEmpty ? nil : previewHex(reply.data, limit: 64),
                milliseconds: elapsed(), error: nil, extendedGroup: batch?.group, context: batch?.context,
                payloadSHA256: digest, streamInspection: inspection, objectInfo: info))
            return reply
        } catch {
            let outcome: String
            switch error {
            case GH7CameraError.timeout: outcome = "timeout"
            case FlowTransportError.awaitingCallback: outcome = "not_submitted_pending_callback"
            default: outcome = "transport_error"
            }
            report.steps.append(ProbeStep(section: section, command: command.display, opcode: hex(command.opcode),
                parameters: command.parameters.map(hex), outcome: outcome, responseCode: nil, responseParameters: nil,
                receivedBytes: nil, subRecordTags: [], payloadPreviewHex: nil, milliseconds: elapsed(),
                error: error.localizedDescription, extendedGroup: batch?.group, context: batch?.context))
            return nil
        }
    }

    private func probeExtended(_ batch: ExtendedBatch, contextConfirmed: Bool, report: inout FlowReport) async {
        var commands = batch.queries
        if batch == .standard {
            let available = report.storage.filter { ($0.handleCount ?? 0) > 0 && !$0.firstFiveHandles.isEmpty }
            let selected = available.first { $0.storageID == "0x00010001" } ?? available.first
            let handles = selected?.firstFiveHandles.prefix(3).compactMap { UInt32($0.dropFirst(2), radix: 16) } ?? []
            commands += ExtendedBatch.objectQueries(for: handles)
        }

        var result = ExtendedGroupResult(group: batch.group, context: batch.context, planned: commands.count)
        defer { report.extendedGroups.append(result) }
        guard !report.extendedGroups.contains(where: { $0.group == batch.group && $0.status == "aborted_consecutive_timeouts" }) else {
            result.status = "skipped_after_group_abort"
            return
        }
        guard !interrupted else { result.status = "interrupted"; return }
        guard contextConfirmed else { result.status = "skipped_context_unconfirmed"; return }
        if transport.pendingCallback, report.extendedGroups.contains(where: { $0.callbackDrained == false }) {
            result.status = "skipped_pending_callback"
            return
        }

        var failures = report.steps.reversed().lazy.filter { $0.extendedGroup == batch.group }
            .prefix(while: { $0.isTimeout }).count
        for command in commands {
            await pace()
            guard !interrupted else { result.status = "interrupted"; return }
            let section = batch == .idle && command == .flowInfo ? "flowInfo" : "extended"
            _ = await request(command, section: section, batch: batch, report: &report)
            result.attempted += 1
            failures = report.steps.last?.isTimeout == true ? failures + 1 : 0
            if failures >= 3 {
                result.status = "aborted_consecutive_timeouts"
                result.callbackDrained = !transport.pendingCallback
                if result.callbackDrained == false { result.callbackDrained = await transport.drain(for: .seconds(2)) }
                return
            }
        }
    }

    private func sampleFrames(report: inout FlowReport) async {
        var samples: [FrameSample] = []
        var receivedTimes: [Double] = []
        let before = transport.submittedPTPCommands
        for frame in 1...12 {
            if interrupted { break }
            let reply = await request(.frame, section: "liveFrames", report: &report)
            let step = report.steps.last
            let inspection: LiveInspection?
            if let reply, reply.response.isSuccess, !reply.data.isEmpty {
                inspection = LiveInspection.scan(reply.data)
                receivedTimes.append(reply.receivedAt)
            } else { inspection = nil }
            samples.append(FrameSample(number: frame, response: step?.responseCode,
                elapsedMilliseconds: step?.milliseconds, jpegDecoded: inspection?.jpegWidth != nil, inspection: inspection))
        }
        report.liveView = LiveSummary(frames: samples, receivedTimes: receivedTimes,
                                      submitted: transport.submittedPTPCommands - before)
    }

    private func stopLiveView(report: inout FlowReport, retry: Bool = false) async {
        if retry { report.notes.append("首次 LiveView 收尾未确认；排空回调后仅重试未确认的收尾项。") }
        if report.cleanup.liveViewStopConfirmed != true {
            let reply = await request(.stop, section: "cleanup", report: &report)
            report.cleanup.liveViewStopConfirmed = reply?.response.isSuccess
        }
        if report.cleanup.monitorOffConfirmed != true {
            let reply = await request(.monitorOff, section: "cleanup", report: &report)
            report.cleanup.monitorOffConfirmed = reply?.response.isSuccess
        }
    }

    private func probeStorage(report: inout FlowReport) async {
        var advertised: [UInt32] = []
        for code: UInt16 in [0x1004, 0x9114] {
            if interrupted { return }
            if let reply = await request(FlowCommand(code), section: "storage", report: &report),
               reply.response.isSuccess, let list = CountedPTPList.inspect(reply.data, limit: 8) {
                advertised.append(contentsOf: list.prefix)
                if list.count > list.prefix.count {
                    report.notes.append("\(hex(code)) 的存储 ID 超出 8 项诊断预算。")
                }
            }
        }
        advertised.removeAll { $0 == 0 }
        if advertised.isEmpty {
            advertised = [0x00010001, 0x00020001]
            report.notes.append("存储 ID 未返回可用列表，使用已知 GH7 双卡槽 ID 作为读取对照。")
        }
        var candidates: [UInt32] = []
        for id in advertised where id != 0 {
            if !candidates.contains(id) { candidates.append(id) }
            if id != .max, id & 0xffff == 0, !candidates.contains(id + 1) { candidates.append(id + 1) }
        }
        if candidates.count > 8 { report.notes.append("存储查询限制为前 8 个候选 ID。") }
        for id in candidates.prefix(8) {
            if interrupted { return }
            _ = await request(FlowCommand(0x1005, [id]), section: "storage", report: &report)
            if interrupted { return }
            _ = await request(FlowCommand(0x9115, [id]), section: "storage", report: &report)
            if interrupted { return }
            let reply = await request(FlowCommand(0x1007, [id, 0, 0]), section: "storage", report: &report)
            let list = reply.flatMap { $0.response.isSuccess ? CountedPTPList.inspect($0.data, limit: 5) : nil }
            report.storage.append(ProbeStorage(storageID: hex(id), handleCount: list?.count,
                firstFiveHandles: list?.prefix.map(hex) ?? [],
                handleListIssue: list == nil && reply?.response.isSuccess == true ? "句柄数组声明长度不符。" : nil))
        }
    }

    private func conclusion(for report: FlowReport) -> String {
        guard let pid = report.iccTarget?.productID, report.identity?.isGH7 == true else {
            return "此轮没有可验证的 GH7 PTP 会话，尚不能判断 Flow 是否覆盖常用 Tether 读路径。"
        }
        let mode = pid == "0x2384" ? "预期 Flow PID" : "对照 PID"
        let frame = report.liveView?.decodedFrameCount ?? 0
        let receipt = report.flowInfoReceipt?.responseCode ?? "无响应码"
        let sections = FlowCommand.parameterRoots.filter { root in
            report.steps.contains { $0.section == "compatibility" && $0.opcode == "0x9402"
                && $0.parameters == [hex(root)] && $0.acknowledged }
        }
        return "本轮使用 \(pid)（\(mode)），成功解码 \(frame)/12 帧，\(sections.count)/\(FlowCommand.parameterRoots.count) 个 0x9402 参数组响应成功，Flow 录制信息返回 \(receipt)。可用范围以逐项回执与帧头为准；控制写入、录制、播控和素材下载未测，永久替代 Tether 仍需这些能力的独立验证。"
    }
}
