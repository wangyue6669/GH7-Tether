import Foundation
import GH7TetherCore

@MainActor public final class PlaybackProbe {
    private let transport: PlaybackTransport
    private let mode: PlaybackMode
    private let output: URL
    private let sleep: (Duration) async -> Void
    private let uptime: () -> Double
    private let notify: (String) -> Void

    private var report: PlaybackReport
    private var interrupted = false
    private var started = false
    private var phase = "setup"
    private var timeoutStreak = 0
    private var fused = false
    private var passiveDeadline: Double?
    private var routeFused = false
    private var flowEndPending = false
    private var shortFlowFormat: PlaybackCommand.ShortFlowFormat?
    private var flowStateExitPending = false
    private var recordingStopPending = false
    private var recordingAttempted = false
    private var lastClip: (metadata: FlowRecordingInfo, data: Data)?
    private var lastClipReply: Data?
    private var videoCommand = PlaybackCommand.video
    private var audioCommand = PlaybackCommand.audio
    private var jpegCount = 0
    private var wavWriter: FlowWAVWriter?
    private var wavFailed = false
    private var standardStopPending = false
    private var vendorMayBeOpen = false
    private var vendorAttempted = false
    private var livePreparationPending: [PlaybackCommand] = []
    private var storedCandidates: [UInt16: Int] = [:]

    public convenience init(mode: PlaybackMode, output: URL) {
        self.init(mode: mode, output: output, transport: ICCPlaybackTransport(allowTestRecord: mode.allowsTestRecord),
                  sleep: { try? await Task.sleep(for: $0) },
                  notify: { print($0); fflush(stdout) })
    }

    init(mode: PlaybackMode, output: URL, transport: PlaybackTransport,
         sleep: @escaping (Duration) async -> Void = { _ in },
         uptime: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         notify: @escaping (String) -> Void = { _ in }) {
        self.mode = mode
        self.output = output
        self.transport = transport
        self.sleep = sleep
        self.uptime = uptime
        self.notify = notify
        report = PlaybackReport(mode: mode.name, status: "incomplete", startedAt: .now)
    }

    public func interrupt() { interrupted = true }

    private static var counters: PlaybackCounters {
        PlaybackCounters(usbEnumerations: USBInventory.scans, transportInstances: ICCPlaybackTransport.instances,
                         deviceBrowsers: ICCPlaybackTransport.browsers, hardwareRequests: ICCPlaybackTransport.requests)
    }

    public static func dryRun() throws -> PlaybackReport {
        for command in PlaybackCommand.whitelist { try command.validate() }
        let counters = Self.counters
        guard counters.usbEnumerations == 0, counters.transportInstances == 0,
              counters.deviceBrowsers == 0, counters.hardwareRequests == 0 else {
            throw GH7CameraError.unverified("离线演练发现硬件活动。")
        }
        var report = PlaybackReport(mode: "dry-run", status: "dry_run", startedAt: .now, finishedAt: .now, counters: counters)
        report.validatedWhitelist = PlaybackCommand.whitelist.map { command in
            if command.opcode == 0x9905 || command.opcode == 0x9415, let payload = command.outData {
                return "\(command.display) · DATA \(payload.count) B · \(hexPreview(payload, limit: 102))"
            }
            return command.display
        }.sorted()
        report.plannedCaptures = [
            "核验唯一的 Flow PID 0x2384 与 GH7 DeviceInfo。",
            "--stage2：标准回放选择与 28B 播放指令，十轮采集，首轮及第五轮追加对照。",
            "--after-rec：开启取景监测机身录像，停录后查询三种 0x9901 参数；默认等待二十秒。",
            "--verify-flow-playback：读取片段与 PTP 事件，执行精确 Flow 控制、JPEG 和 WAV 取样。测试录像需单独启用。",
            "被动模式：每约 100 ms 轮询媒体，每五轮读机身状态，最多二十个视频包及二十个音频包。",
            "出站载荷只允许精确的 0x940F 控制、0x9905 回放及 0x9415 FlowState 0/1。"
        ]
        return report
    }

    public func run() async -> PlaybackReport {
        guard !started, mode != .dryRun else { return report }
        let usb = interrupted ? USBInventory(devices: [], error: nil) : USBInventory.scan()
        return await run(usb: usb)
    }

    func run(usb: USBInventory) async -> PlaybackReport {
        guard !started, mode != .dryRun else { return report }
        started = true
        report.usb = usb
        var opened = false
        var verified = false
        var vendorAccepted = false

        do {
            if !interrupted {
                try await transport.open()
                opened = true
                report.target = transport.attemptedDevice
                guard transport.attemptedDevice?.productID == "0x2384" else {
                    throw GH7CameraError.unverified("未确认 LUMIX Flow PID。")
                }
                let step = await query(.identity)
                if let bytes = identityData, step?.acknowledged == true {
                    let info = try CameraDeviceInfo.parse(bytes)
                    report.model = info.model
                    report.firmware = info.deviceVersion
                    guard isGH7(info) else { throw GH7CameraError.unverified("DeviceInfo 不属于 GH7。") }
                    verified = true
                }
                if verified, let openedVendor = await query(.open) {
                    vendorAttempted = true
                    vendorMayBeOpen = openedVendor.mayHaveExecuted
                    vendorAccepted = openedVendor.acknowledged
                }
                if vendorAccepted, canProbe {
                    switch mode {
                    case .stage2:
                        await runStage2()
                    case .afterRec(let seconds):
                        await runAfterRec(seconds: seconds)
                    case .verifyFlow(_, let seconds, let clip):
                        await runFlowVerification(allowTestRecord: mode.allowsTestRecord, seconds: seconds, directClip: clip)
                    case .passive(let seconds):
                        await runPassive(seconds: seconds)
                    case .dryRun:
                        break
                    }
                }
            }
        } catch {
            report.notes.append(error.localizedDescription)
        }

        if report.target == nil { report.target = transport.attemptedDevice }
        await finish(opened: opened)
        if mode.verifiesFlow { finishFlowSamples() }
        if report.cleanup.clean != true { report.status = "cleanup_unconfirmed" }
        else if interrupted { report.status = "interrupted" }
        else if !opened { report.status = "icc_open_unavailable" }
        else if !verified { report.status = "identity_unverified" }
        else if !vendorAccepted { report.status = "vendor_open_unconfirmed" }
        else if !report.abortedPhases.isEmpty || !livePreparationPending.isEmpty { report.status = "partial" }
        else { report.status = "complete" }
        report.counters = Self.counters
        report.finishedAt = .now
        return report
    }

    private var canProbe: Bool {
        !interrupted && !fused && (passiveDeadline.map { uptime() < $0 } ?? true)
    }

    private func begin(_ name: String) {
        phase = name
        timeoutStreak = 0
        fused = false
    }

    private func stopLiveViewForPlayback() async -> Bool {
        begin("prepare")
        livePreparationPending = [.liveStop, .monitorOff]
        for command in livePreparationPending {
            if await query(command)?.acknowledged == true { livePreparationPending.removeAll { $0 == command } }
        }
        guard livePreparationPending.isEmpty else {
            if canProbe { markPartial("live_stop_unconfirmed") }
            return false
        }
        return canProbe
    }

    private func selectPlayback() async -> Bool {
        guard let selection = await query(.entry) else { return false }
        standardStopPending = selection.mayHaveExecuted
        await sleep(.milliseconds(250))
        if !selection.acknowledged && canProbe { markPartial("playback_entry_unconfirmed") }
        return selection.acknowledged && canProbe
    }

    private func runStage2() async {
        guard await stopLiveViewForPlayback() else { return }
        begin("stage2_entry")
        _ = await query(.status)
        let selected = await selectPlayback()
        _ = await query(.status)
        await samplePairs(1, interval: .zero, comparisons: [0])
        guard selected, canProbe else { return }

        begin("stage2_playback")
        guard await query(PlaybackCommand.Playback.start.command) != nil else { return }
        await sleep(.milliseconds(300))
        _ = await query(.status)
        await samplePairs(10, interval: .milliseconds(80), comparisons: [0, 4])
    }

    private func runAfterRec(seconds: Double) async {
        begin("after_rec_setup")
        guard let start = await query(.liveStart) else { return }
        if start.mayHaveExecuted { livePreparationPending = [.liveStop, .monitorOff] }
        guard start.acknowledged else {
            if canProbe { markPartial("live_start_unconfirmed") }
            return
        }
        _ = await query(.monitorOn)
        guard canProbe else { return }
        begin("after_rec_monitor")
        report.sawRecording = false
        report.detectedRecordingStop = false
        notify("请在 GH7 机身手动按 REC 录 2 秒再停录，探针将在停录瞬间抓取 0x9901。")
        let deadline = uptime() + seconds
        var round = 0
        var sawFrameRecording = false
        var sawBodyRecording = false
        while canProbe && uptime() < deadline {
            let began = uptime()
            let frame = await query(.liveFrame)
            // A fresh non-recording TLV after a previously observed recording can trigger
            // capture immediately, without a body-status request in front of 0x9901.
            if frame?.frameRecording == true { sawFrameRecording = true }
            if frame?.frameRecording == false, sawFrameRecording, canProbe {
                await captureAfterStop()
                return
            }
            let body = round.isMultiple(of: 4) && uptime() < deadline ? await query(.status) : nil
            guard canProbe else { break }
            let recording = frame?.frameRecording
            let bodyRecording = body?.cameraStatus.map { $0 == 1 || $0 == 2 || (8...11).contains($0) }
            if bodyRecording == true { sawBodyRecording = true }
            if recording == true || bodyRecording == true {
                if report.sawRecording != true {
                    report.sawRecording = true
                    notify("检测到正在录像，请随时停录…")
                }
            } else if bodyRecording == false, sawBodyRecording {
                await captureAfterStop()
                return
            }
            round += 1
            let wait = min(0.150 - (uptime() - began), deadline - uptime())
            if wait > 0 { await sleep(.seconds(wait)) }
        }
        if report.sawRecording == false && canProbe {
            begin("after_rec_timeout_comparison")
            _ = await query(.info)
        }
    }

    private func captureAfterStop() async {
        report.detectedRecordingStop = true
        begin("after_rec_info")
        for round in 0..<3 {
            var retryableRejection = false
            for command in PlaybackCommand.infoVariants {
                guard let receipt = await query(command) else { return }
                if receipt.packet != nil { return }
                if ["0x2002", "0x2019"].contains(receipt.responseCode ?? "") { retryableRejection = true }
            }
            guard round < 2, retryableRejection, canProbe else { return }
            await sleep(.milliseconds(400))
        }
    }

    private func runFlowVerification(allowTestRecord: Bool, seconds: Double, directClip: FlowClipSelection?) async {
        begin("flow_state")
        guard let enter = await query(.flowStateOn) else { return }
        // A rejected command did not enable FlowState. An ambiguous send still needs cleanup.
        flowStateExitPending = enter.mayHaveExecuted
        guard enter.acknowledged, canProbe else {
            if canProbe { markPartial("flow_state_enable_unconfirmed") }
            return
        }

        var metadata: FlowRecordingInfo?
        var diagnosticReply: Data?
        if let directClip {
            begin("flow_direct_clip_info")
            _ = await query(.flowInfo(handle: directClip.handle))
            diagnosticReply = lastClipReply
            if let name = directClip.name, let clipID = directClip.clipID {
                metadata = FlowRecordingInfo(handle: directClip.handle, videoName: name, globalClipID: clipID)
                report.notes.append("PlayStart 使用命令行指定的片段字段。")
            } else if lastClip?.metadata.handle == directClip.handle {
                metadata = lastClip?.metadata
            }
        } else {
            begin("flow_existing_clips")
            _ = await query(.flowList)
            let listed = lastClip
            let listReply = lastClipReply
            _ = await query(.flowInfo(handle: 0))
            var selected = lastClip ?? listed
            diagnosticReply = lastClipReply ?? listReply

            if allowTestRecord {
                guard seconds.isFinite, seconds > 0, uptime() + seconds > uptime() else {
                    markPartial("invalid_record_duration")
                    return
                }
                guard let handle = await captureTestClip(seconds: seconds) else { return }
                begin("flow_recorded_clip_info")
                _ = await query(.flowInfo(handle: handle))
                // Never substitute an earlier clip when validating a newly recorded one.
                selected = lastClip?.metadata.handle == handle ? lastClip : nil
                diagnosticReply = lastClipReply
            }
            metadata = selected?.metadata
            diagnosticReply = selected?.data ?? diagnosticReply
        }

        if let raw = diagnosticReply {
            do { report.flowClipSampleFile = try writeSample(raw, named: "flow_recinfo_9901.bin") }
            catch { report.notes.append("Flow 录制信息落盘失败：\(error.localizedDescription)") }
        }
        guard canProbe else { return }
        guard let metadata else { markPartial("flow_clip_metadata_unavailable"); return }
        report.flowClip = metadata

        guard await stopLiveViewForPlayback() else { return }
        await sleep(.milliseconds(200))
        begin("flow_play")
        guard let start = await query(PlaybackCommand.FlowControl.start(metadata).command) else { return }
        flowEndPending = start.mayHaveExecuted
        guard start.acknowledged else {
            if canProbe { markPartial("flow_play_start_unconfirmed") }
            return
        }

        guard await warmFlowDecoder() else { return }
        await captureInitialFlow()
        guard canProbe else { return }
        begin("flow_controls")
        guard let pause = await shortFlow(.pause) else { return }
        if !pause.acknowledged && canProbe { markPartial("flow_pause_unconfirmed") }
        await sleep(.milliseconds(200))
        if pause.acknowledged {
            begin("flow_paused")
            _ = await pullFlowVideo()
            _ = await pullFlowAudio()
        }
        guard canProbe else { return }
        begin("flow_resumed")
        guard let resume = await shortFlow(.resume) else { return }
        if !resume.acknowledged && canProbe { markPartial("flow_resume_unconfirmed") }
        await flowPairs(3)
        guard canProbe else { return }
        let drop = await query(PlaybackCommand.FlowControl.moveDrop(0).command)
        if drop?.acknowledged == true {
            begin("flow_after_drop")
            await flowPairs(2)
        } else if canProbe { markPartial("flow_move_drop_unconfirmed") }
    }

    private func captureTestClip(seconds: Double) async -> UInt32? {
        begin("flow_test_record")
        guard let live = await query(.liveStart) else { return nil }
        if live.mayHaveExecuted { livePreparationPending = [.liveStop, .monitorOff] }
        guard live.acknowledged else {
            if canProbe { markPartial("test_record_live_start_unconfirmed") }
            return nil
        }
        _ = await query(.monitorOn)
        let readyDeadline = uptime() + 4
        var readyFrames = 0
        while canProbe && uptime() < readyDeadline && readyFrames < 3 {
            let polledAt = uptime()
            let frame = await query(.liveFrame)
            if uptime() > readyDeadline { break }
            readyFrames = frame?.acknowledged == true && (frame?.receivedBytes ?? 0) > 0 ? readyFrames + 1 : 0
            let delay = min(0.100 - (uptime() - polledAt), readyDeadline - uptime())
            if readyFrames < 3 && canProbe && delay > 0 { await sleep(.seconds(delay)) }
        }
        _ = await query(.status)
        guard canProbe else { return nil }
        guard readyFrames == 3 else { markPartial("test_record_live_frames_not_ready"); return nil }

        let firstEvent = transport.events.count
        let recordingBegan = uptime()
        recordingAttempted = true
        recordingStopPending = true
        var start = await query(.recordStart)
        for _ in 0..<3 {
            guard start?.responseCode == "0x2019", canProbe else { break }
            let retryAt = uptime() + 0.500
            for delay in [Duration.milliseconds(100), .milliseconds(200)] {
                await sleep(delay)
                guard canProbe else { break }
                _ = await query(.liveFrame)
            }
            guard canProbe, !transport.pendingCallback else { break }
            let remaining = retryAt - uptime()
            if remaining > 0 { await sleep(.seconds(remaining)) }
            guard canProbe else { break }
            start = await query(.recordStart)
        }
        if start?.acknowledged == true {
            let deadline = uptime() + seconds
            while canProbe && uptime() < deadline {
                let began = uptime()
                _ = await query(.liveFrame)
                let delay = min(0.200 - (uptime() - began), deadline - uptime())
                if canProbe && delay > 0 { await sleep(.seconds(delay)) }
            }
        }
        // Stop is a cleanup command: normal phase cancellation cannot discard it.
        recordingStopPending = !(await stopTestRecording())
        guard canProbe, !recordingStopPending, start?.acknowledged == true else {
            if canProbe { markPartial("test_record_unconfirmed") }
            return nil
        }
        let deadline = uptime() + 5
        func candidate(_ code: UInt16) -> FlowPTPEvent? {
            transport.events.dropFirst(firstEvent).last {
                $0.receivedUptime >= recordingBegan && $0.eventCode == code && $0.clipHandle != nil
            }
        }
        while canProbe && uptime() < deadline {
            if let preferred = candidate(0xc217) {
                report.clipHandleEvent = preferred
                return preferred.clipHandle
            }
            let delay = min(0.050, deadline - uptime())
            if delay > 0 { await sleep(.seconds(delay)) }
        }
        guard canProbe else { return nil }
        let event = candidate(0xc217) ?? candidate(0xc109) ?? candidate(0x4002)
        report.clipHandleEvent = event
        if event == nil { markPartial("test_record_object_event_missing") }
        return event?.clipHandle
    }

    private func shortFlow(_ control: PlaybackCommand.ShortFlowControl, cleanup: Bool = false) async -> PlaybackReceipt? {
        let first = shortFlowFormat ?? .directTLV
        let formats = [first] + PlaybackCommand.ShortFlowFormat.allCases.filter { $0 != first }
        var latest: PlaybackReceipt?
        for format in formats {
            if cleanup && transport.pendingCallback, !(await transport.drain(for: .seconds(2))) { return latest }
            guard let receipt = await query(control.command(format: format), cleanup: cleanup) else { return latest }
            latest = receipt
            if receipt.acknowledged {
                shortFlowFormat = format
                return receipt
            }
            guard receipt.responseCode == "0x2006" || receipt.responseCode == "0x2002" else { return receipt }
        }
        return latest
    }

    private func pullFlowVideo() async -> PlaybackReceipt? {
        let receipt = await query(videoCommand)
        if receipt?.responseCode == "0x2006", videoCommand.parameters.isEmpty, canProbe {
            videoCommand = PlaybackCommand(0x9906, [0])
            return await query(videoCommand)
        }
        return receipt
    }

    private func pullFlowAudio() async -> PlaybackReceipt? {
        let receipt = await query(audioCommand)
        if receipt?.responseCode == "0x2006", audioCommand.parameters.isEmpty, canProbe {
            audioCommand = PlaybackCommand(0x9907, [0])
            return await query(audioCommand)
        }
        return receipt
    }

    private func warmFlowDecoder() async -> Bool {
        begin("flow_decoder_warmup")
        let deadline = uptime() + 2.5
        while canProbe && uptime() < deadline {
            let began = uptime()
            if await pullFlowVideo()?.acknowledged == true { return true }
            if uptime() < deadline, await pullFlowAudio()?.acknowledged == true { return true }
            let delay = min(0.050 - (uptime() - began), deadline - uptime())
            if canProbe && delay > 0 { await sleep(.seconds(delay)) }
        }
        if canProbe { markPartial("flow_decoder_not_ready") }
        return false
    }

    private func captureInitialFlow() async {
        begin("flow_stream")
        let started = uptime()
        // A slow link can take longer than the nominal capture. Bound the extension.
        let deadline = started + 3.6
        var videoFrames = 0
        var audioPackets = 0
        var audioSeconds = 0.0
        while canProbe && uptime() < deadline {
            let began = uptime()
            if await pullFlowVideo()?.flowVideo != nil { videoFrames += 1 }
            if let audio = await pullFlowAudio()?.flowAudio {
                audioPackets += 1
                audioSeconds += audio.durationSeconds
            }
            if videoFrames >= 30 && audioSeconds > 1.2
                && (audioPackets >= 60 || uptime() - started >= 1.8) { return }
            let delay = min(0.030 - (uptime() - began), deadline - uptime())
            if canProbe && delay > 0 { await sleep(.seconds(delay)) }
        }
        if canProbe && (videoFrames < 30 || audioSeconds <= 1.2) { markPartial("initial_flow_sample_incomplete") }
    }

    private func flowPairs(_ count: Int) async {
        for index in 0..<count {
            guard canProbe else { return }
            let began = uptime()
            _ = await pullFlowVideo()
            _ = await pullFlowAudio()
            let delay = 0.030 - (uptime() - began)
            if index + 1 < count && canProbe && delay > 0 { await sleep(.seconds(delay)) }
        }
    }

    private func markPartial(_ cause: String) {
        report.abortedPhases.append(PlaybackAbort(phase: phase, cause: cause, callbackDrained: !transport.pendingCallback))
    }

    private func runPassive(seconds: Double) async {
        begin("passive")
        notify("请在 GH7 机身手动按 ▶ 播放。被动模式只轮询回放包与机身状态。")
        passiveDeadline = uptime() + seconds
        defer { passiveDeadline = nil }
        var loop = 0
        var videos = 0
        var sounds = 0
        while canProbe && (videos < 20 || sounds < 20) {
            if loop.isMultiple(of: 5) { _ = await query(.status) }
            if videos < 20, await query(.video)?.packet != nil { videos += 1 }
            if sounds < 20, await query(.audio)?.packet != nil { sounds += 1 }
            if loop < 2 {
                _ = await query(.info)
                _ = await query(.liveFrame)
            }
            loop += 1
            if canProbe && (videos < 20 || sounds < 20) {
                await sleep(.milliseconds(100))
            }
        }
    }

    private func samplePairs(_ rounds: Int, interval: Duration, comparisons: Set<Int> = []) async {
        for index in 0..<rounds {
            guard canProbe else { return }
            _ = await query(.video, pacing: index == 0 ? .zero : interval)
            _ = await query(.audio)
            if comparisons.contains(index) {
                _ = await query(.info)
                _ = await query(.liveFrame)
            }
        }
    }

    private func finish(opened: Bool) async {
        begin("cleanup")
        if recordingStopPending {
            recordingStopPending = !(await stopTestRecording())
        }
        if recordingAttempted { report.cleanup.testRecordStopConfirmed = !recordingStopPending }
        if flowEndPending {
            flowEndPending = await shortFlow(.end, cleanup: true)?.acknowledged != true
        }
        if standardStopPending {
            standardStopPending = !(await cleanupRequest(PlaybackCommand.Playback.stop.command))
        }
        for command in livePreparationPending {
            if await cleanupRequest(command) { livePreparationPending.removeAll { $0 == command } }
        }
        report.cleanup.playbackStopsConfirmed = !standardStopPending && !flowEndPending
        if flowStateExitPending {
            flowStateExitPending = !(await cleanupRequest(.flowStateOff))
            report.cleanup.flowStateExitConfirmed = !flowStateExitPending
        }
        if vendorAttempted { report.cleanup.vendorCloseConfirmed = await cleanupRequest(.close) }
        do { try await transport.close() }
        catch { report.notes.append(error.localizedDescription) }
        report.cleanup.callbackDrained = !transport.pendingCallback
        report.cleanup.iccClosed = transport.closed
        report.cleanup.iccCloseAcknowledged = transport.closeAcknowledged
        report.events = transport.events
        report.cleanup.clean = !transport.pendingCallback && transport.closed && !recordingStopPending && !flowStateExitPending
            && (!opened || transport.closeAcknowledged)
            && report.cleanup.playbackStopsConfirmed == true
            && livePreparationPending.isEmpty
            && (!vendorMayBeOpen || report.cleanup.vendorCloseConfirmed == true)
    }

    private func stopTestRecording() async -> Bool {
        if transport.pendingCallback, !(await transport.drain(for: .seconds(2))) { return false }
        let preferred = await query(.recordStop, cleanup: true)
        if preferred?.responseCode == "0x2006" { return await cleanupRequest(.recordStopTetherFallback) }
        return preferred?.acknowledged == true
    }

    private func cleanupRequest(_ command: PlaybackCommand, pacing: Duration = .zero) async -> Bool {
        if transport.pendingCallback, !(await transport.drain(for: .seconds(2))) { return false }
        return await query(command, pacing: pacing, cleanup: true)?.acknowledged == true
    }

    private var identityData: Data?

    private func query(_ command: PlaybackCommand, pacing: Duration = .zero, cleanup: Bool = false) async -> PlaybackReceipt? {
        if !cleanup && !canProbe { return nil }
        if command.opcode == 0x9905 {
            guard mode.verifiesFlow, !routeFused || (cleanup && command.isFlowEnd) else { return nil }
        }
        if command.opcode == 0x940c && !mode.allowsTestRecord { return nil }
        if command.opcode == 0x9415 && !mode.verifiesFlow { return nil }
        if pacing > .zero { await sleep(pacing) }
        if !cleanup && !canProbe { return nil }
        let began = uptime()
        let step: PlaybackReceipt
        if mode.verifiesFlow && command.opcode == 0x9901 {
            lastClip = nil
            lastClipReply = nil
        }
        do {
            try command.validate(allowTestRecord: mode.allowsTestRecord)
            let reply = try await transport.send(command)
            if command == .identity, reply.response.isSuccess { identityData = reply.data }
            var packet: PacketInspection?
            var frameRecording: Bool?
            var flowVideo: FlowVideoFrame?
            var flowAudio: FlowAudioPacket?
            if reply.response.isSuccess, !reply.data.isEmpty, [0x9906, 0x9907, 0x9901, 0x9706].contains(command.opcode) {
                var details = PacketInspection.inspect(reply.data)
                if case .afterRec = mode {
                    if command.opcode == 0x9901 {
                        details.recordingInfo = RecordingInfo.inspect(reply.data)
                    } else if command == .liveFrame,
                              let record = details.vendorTLV.first(where: { $0.tag == "0x17000008" }),
                              record.length >= 2 {
                        frameRecording = reply.data.word(record.offset + 8 + record.length - 2).map { $0 != 0 }
                    }
                }
                if mode.verifiesFlow {
                    if command.opcode == 0x9901 {
                        if reply.data.count <= PacketInspection.fileLimit {
                            lastClipReply = reply.data
                            if let info = FlowRecordingInfo.parse(reply.data) { lastClip = (info, reply.data) }
                        }
                        details.recordingInfo = RecordingInfo.inspect(reply.data)
                    } else if command.opcode == 0x9906, let (frame, jpeg) = FlowVideoFrame.decode(reply.data, records: details.vendorTLV) {
                        var result = frame
                        jpegCount += 1
                        if jpegCount <= 5 {
                            do { result.sampleFile = try writeSample(jpeg, named: String(format: "frame_%02d.jpg", jpegCount)) }
                            catch { details.sampleError = error.localizedDescription }
                        }
                        flowVideo = result
                    } else if command.opcode == 0x9907, let (audio, pcm) = FlowAudioPacket.decode(reply.data) {
                        flowAudio = audio
                        if phase != "flow_paused" { appendAudio(pcm, audio: audio) }
                    }
                }
                if !mode.verifiesFlow || command.opcode != 0x9901 {
                    store(reply.data, opcode: command.opcode, in: &details)
                }
                packet = details
            }
            let cameraStatus: UInt8?
            if command == .status, reply.response.isSuccess {
                cameraStatus = (try? VendorTLV.parseAll(reply.data))?
                    .first(where: { $0.tag == 0x12000013 })?.value.first
            } else { cameraStatus = nil }
            step = makeReceipt(command, began: began, outcome: reply.response.isSuccess ? "confirmed" : "rejected",
                               code: hex(reply.response.code), params: reply.response.parameters.map(hex),
                               bytes: reply.data.count, cameraStatus: cameraStatus, frameRecording: frameRecording, packet: packet,
                               receivedUptime: reply.receivedAt, flowVideo: flowVideo, flowAudio: flowAudio)
        } catch {
            let outcome: String
            switch error {
            case GH7CameraError.timeout: outcome = "timeout"
            case PlaybackTransportError.awaitingCallback: outcome = "not_submitted_pending_callback"
            default: outcome = "transport_error"
            }
            step = makeReceipt(command, began: began, outcome: outcome, error: error.localizedDescription)
        }
        report.receipts.append(step)
        if command.opcode == 0x9905, step.timedOut {
            routeFused = true
            fused = true
            let drained = await transport.drain(for: .seconds(2))
            report.abortedPhases.append(PlaybackAbort(phase: phase, cause: "aborted_9905_single_timeout", callbackDrained: drained))
        } else if !cleanup {
            timeoutStreak = step.timedOut ? timeoutStreak + 1 : 0
            if timeoutStreak >= 3 {
                fused = true
                let drained = await transport.drain(for: .seconds(2))
                report.abortedPhases.append(PlaybackAbort(phase: phase, cause: "aborted_consecutive_timeouts", callbackDrained: drained))
            }
        }
        return step
    }

    private func makeReceipt(_ command: PlaybackCommand, began: Double, outcome: String, code: String? = nil,
                             params: [String] = [], bytes: Int? = nil, cameraStatus: UInt8? = nil,
                             frameRecording: Bool? = nil, packet: PacketInspection? = nil, receivedUptime: Double? = nil,
                             flowVideo: FlowVideoFrame? = nil, flowAudio: FlowAudioPacket? = nil, error: String? = nil) -> PlaybackReceipt {
        PlaybackReceipt(phase: phase, command: command.display, opcode: hex(command.opcode),
                        parameters: command.parameters.map(hex), outboundBytes: command.outData?.count ?? 0,
                        outDataHex: command.outData.map { hexPreview($0, limit: 102) }, outcome: outcome, responseCode: code,
                        responseParameters: params, receivedBytes: bytes, cameraStatus: cameraStatus, frameRecording: frameRecording,
                        elapsedMilliseconds: (uptime() - began) * 1000, packet: packet,
                        receivedUptime: receivedUptime, flowVideo: flowVideo, flowAudio: flowAudio, error: error)
    }

    private func store(_ bytes: Data, opcode: UInt16, in details: inout PacketInspection) {
        guard [0x9906, 0x9907, 0x9901].contains(opcode) else { return }
        let ordinal = storedCandidates[opcode, default: 0] + 1
        storedCandidates[opcode] = ordinal
        guard ordinal <= (opcode == 0x9901 ? 1 : 5) else { return }
        guard bytes.count <= PacketInspection.fileLimit else {
            details.sampleError = "载荷超过 4 MiB，已保留分析摘要。"
            return
        }
        let filename: String
        switch opcode {
        case 0x9906: filename = String(format: "video_9906_%02d.bin", ordinal)
        case 0x9907: filename = String(format: "audio_9907_%02d.bin", ordinal)
        default: filename = "flow_recinfo_9901.bin"
        }
        do { details.sampleFile = try writeSample(bytes, named: filename) }
        catch { details.sampleError = error.localizedDescription }
    }

    private func sampleFolder() throws -> URL {
        let chosen = try PlaybackReport.outputDirectory(path: output.path)
        let folder = chosen.appendingPathComponent("samples", isDirectory: true)
        let manager = FileManager.default
        guard (try? manager.destinationOfSymbolicLink(atPath: folder.path)) == nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func writeSample(_ bytes: Data, named name: String) throws -> String {
        let sample = try sampleFolder().appendingPathComponent(name)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: sample.path)) == nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try bytes.write(to: sample, options: .withoutOverwriting)
        return "samples/" + name
    }

    private func appendAudio(_ data: Data, audio: FlowAudioPacket) {
        guard !wavFailed else { return }
        do {
            if wavWriter == nil { wavWriter = try FlowWAVWriter(folder: sampleFolder(), audio: audio) }
            try wavWriter?.append(data, audio: audio)
        } catch {
            wavFailed = true
            wavWriter = nil
            report.notes.append("WAV 播放样本写入中止：\(error.localizedDescription)")
        }
    }

    private func finishFlowSamples() {
        let summary = FlowStreamSummary(receipts: report.receipts)
        report.flowStream = summary
        if let wavWriter {
            do { report.wav = try wavWriter.finish() }
            catch { report.notes.append("WAV 收尾失败：\(error.localizedDescription)") }
            self.wavWriter = nil
        }
        if report.flowClip != nil && (summary.decodedVideoFrames == 0 || report.wav == nil) && !interrupted {
            markPartial("flow_media_evidence_incomplete")
        }
    }
}
