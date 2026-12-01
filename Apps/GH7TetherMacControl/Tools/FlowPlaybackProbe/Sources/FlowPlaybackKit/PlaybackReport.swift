import Foundation

public enum PlaybackMode: Equatable, Sendable {
    case dryRun
    case stage2
    case afterRec(seconds: Double)
    case verifyFlow(allowTestRecord: Bool, recordSeconds: Double, clip: FlowClipSelection? = nil)
    case passive(seconds: Double)

    var allowsTestRecord: Bool {
        if case .verifyFlow(let allowed, _, let clip) = self { return allowed && clip == nil }
        return false
    }

    var verifiesFlow: Bool {
        if case .verifyFlow = self { return true }
        return false
    }

    var name: String {
        switch self {
        case .dryRun: return "dry-run"
        case .stage2: return "stage2"
        case .afterRec: return "after-rec"
        case .verifyFlow: return "verify-flow-playback"
        case .passive: return "passive-play"
        }
    }
}

public struct FlowClipSelection: Equatable, Sendable {
    let handle: UInt32
    let name: String?
    let clipID: String?

    init?(handle: UInt32, name: String?, clipID: String?) {
        guard FlowRecordingInfo.validHandle(handle), (name == nil) == (clipID == nil) else { return nil }
        for value in [name, clipID].compactMap({ $0 }) {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        }
        self.handle = handle
        self.name = name
        self.clipID = clipID
    }
}

extension PlaybackMode {
    /// Parse verification options without loading the executable or constructing a transport.
    public static func parseFlowVerification(_ arguments: ArraySlice<String>) -> (mode: Self, output: String?)? {
        var args = arguments
        var allow = false
        var duration: Double?
        var path: String?
        var handle: UInt32?
        var name: String?
        var clipID: String?

        while let flag = args.popFirst() {
            if flag == "--allow-test-record", !allow {
                allow = true
                continue
            }
            guard let value = args.popFirst(), !value.isEmpty, !value.hasPrefix("--") else { return nil }
            switch flag {
            case "--record-seconds" where duration == nil:
                guard let seconds = Double(value), seconds.isFinite, seconds > 0 else { return nil }
                duration = seconds
            case "--output-dir" where path == nil: path = value
            case "--clip-handle" where handle == nil:
                let parsed = value.lowercased().hasPrefix("0x")
                    ? UInt32(value.dropFirst(2), radix: 16) : UInt32(value, radix: 10)
                guard let parsed, FlowRecordingInfo.validHandle(parsed) else { return nil }
                handle = parsed
            case "--clip-name" where name == nil: name = value
            case "--clip-id" where clipID == nil: clipID = value
            default: return nil
            }
        }

        guard allow || duration == nil else { return nil }
        let clip: FlowClipSelection?
        if let handle {
            guard !allow, let selected = FlowClipSelection(handle: handle, name: name, clipID: clipID) else { return nil }
            clip = selected
        } else {
            guard name == nil, clipID == nil else { return nil }
            clip = nil
        }
        return (.verifyFlow(allowTestRecord: allow, recordSeconds: duration ?? 2.5, clip: clip), path)
    }
}

struct PlaybackCounters: Encodable {
    var usbEnumerations = 0
    var transportInstances = 0
    var deviceBrowsers = 0
    var hardwareRequests = 0
}

struct PlaybackReceipt: Encodable {
    let phase: String
    let command: String
    let opcode: String
    let parameters: [String]
    let outboundBytes: Int
    let outDataHex: String?
    let outcome: String
    let responseCode: String?
    let responseParameters: [String]
    let receivedBytes: Int?
    let cameraStatus: UInt8?
    let frameRecording: Bool?
    let elapsedMilliseconds: Double
    let packet: PacketInspection?
    let receivedUptime: Double?
    let flowVideo: FlowVideoFrame?
    let flowAudio: FlowAudioPacket?
    let error: String?

    var acknowledged: Bool { responseCode == "0x2001" }
    var mayHaveExecuted: Bool { acknowledged || outcome == "timeout" || outcome == "transport_error" }
    var timedOut: Bool { outcome == "timeout" || outcome == "not_submitted_pending_callback" }
}

struct PlaybackAbort: Encodable {
    let phase: String
    let cause: String
    let callbackDrained: Bool
}

struct PlaybackCleanup: Encodable {
    var playbackStopsConfirmed: Bool?
    var testRecordStopConfirmed: Bool?
    var flowStateExitConfirmed: Bool?
    var vendorCloseConfirmed: Bool?
    var callbackDrained: Bool?
    var iccClosed: Bool?
    var iccCloseAcknowledged: Bool?
    var clean: Bool?
}

struct FlowStreamSummary: Encodable {
    let decodedVideoFrames: Int
    let decodedAudioPackets: Int
    let measuredVideoFPS: Double?
    let dimensions: [String]
    let videoPTSDeltas: [UInt64]
    let audioPTSDeltas: [UInt64]
    let ptsTimebaseHz = 45_000
    let videoPTSDeltasMilliseconds: [Double]
    let audioPTSDeltasMilliseconds: [Double]
    let audioContainerFormats: [String]
    let reachedInitialPTSAfterDrop: Bool?

    init(receipts: [PlaybackReceipt]) {
        let firstRun = receipts.filter { $0.phase == "flow_stream" }
        let frames = firstRun.compactMap(\.flowVideo)
        let times = firstRun.filter { $0.flowVideo != nil }.compactMap(\.receivedUptime)
        if let first = times.first, let last = times.last, last > first {
            measuredVideoFPS = Double(times.count - 1) / (last - first)
        } else { measuredVideoFPS = nil }
        decodedVideoFrames = receipts.compactMap(\.flowVideo).count
        decodedAudioPackets = receipts.compactMap(\.flowAudio).count
        dimensions = Set(receipts.compactMap(\.flowVideo).map { "\($0.width)×\($0.height)" }).sorted()
        func deltas(_ values: [UInt64]) -> [UInt64] {
            zip(values, values.dropFirst()).compactMap { $1 >= $0 ? $1 - $0 : nil }
        }
        videoPTSDeltas = deltas(frames.compactMap(\.pts))
        audioPTSDeltas = deltas(firstRun.compactMap { $0.flowAudio?.pts })
        videoPTSDeltasMilliseconds = videoPTSDeltas.map { Double($0) / 45 }
        audioPTSDeltasMilliseconds = audioPTSDeltas.map { Double($0) / 45 }
        audioContainerFormats = Set(receipts.compactMap { $0.flowAudio?.containerFormat }).sorted()
        if let initial = frames.compactMap(\.pts).first,
           let after = receipts.first(where: { $0.phase == "flow_after_drop" && $0.flowVideo?.pts != nil })?.flowVideo?.pts {
            reachedInitialPTSAfterDrop = after <= initial
        } else { reachedInitialPTSAfterDrop = nil }
    }
}

public struct PlaybackReport: Encodable {
    let schemaVersion = 3
    let mode: String
    public internal(set) var status: String
    let startedAt: Date
    var finishedAt: Date?
    var counters = PlaybackCounters()
    var validatedWhitelist: [String] = []
    var plannedCaptures: [String] = []
    var usb: USBInventory?
    var target: ICCDeviceSummary?
    var model: String?
    var firmware: String?
    var receipts: [PlaybackReceipt] = []
    var abortedPhases: [PlaybackAbort] = []
    var cleanup = PlaybackCleanup()
    var sawRecording: Bool?
    var detectedRecordingStop: Bool?
    var events: [FlowPTPEvent] = []
    var clipHandleEvent: FlowPTPEvent?
    var flowClip: FlowRecordingInfo?
    var flowClipSampleFile: String?
    var flowStream: FlowStreamSummary?
    var wav: FlowWAVSummary?
    var notes: [String] = []

    static let outputRoot = URL(fileURLWithPath: "/private/tmp/GH7TetherMacControl/flow-playback-probe", isDirectory: true)

    public static func outputDirectory(path: String? = nil) throws -> URL {
        // Darwin and Foundation use both paths for the system temporary directory.
        // Accept that alias while rejecting links inside the probe's output hierarchy.
        func normalized(_ path: String) -> String {
            let lexical = (path as NSString).standardizingPath
            return lexical == "/tmp" || lexical.hasPrefix("/tmp/") ? "/private" + lexical : lexical
        }
        let root = normalized(outputRoot.path)
        let selected: String
        if let path {
            selected = normalized(URL(fileURLWithPath: path).path)
        } else {
            let timestamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
            selected = root + "/" + timestamp + "-" + UUID().uuidString.prefix(8)
        }
        let chosen = URL(fileURLWithPath: selected, isDirectory: true)
        let ancestors = selected.dropFirst("/private/tmp".count).split(separator: "/").reduce(into: ["/private/tmp"]) {
            $0.append($0.last! + "/" + $1)
        }
        guard selected.hasPrefix(root + "/"),
              normalized(chosen.resolvingSymlinksInPath().path) == selected,
              ancestors.dropFirst().allSatisfy({ (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) == nil }) else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [
                NSLocalizedDescriptionKey: "输出目录必须位于 \(root) 下，且路径不能经过符号链接。"
            ])
        }
        return chosen
    }


    public static func prepareOutput(_ directory: URL) throws {
        let chosen = try outputDirectory(path: directory.path)
        let manager = FileManager.default
        try manager.createDirectory(at: chosen, withIntermediateDirectories: true)
        guard try manager.contentsOfDirectory(atPath: chosen.path).isEmpty else {
            throw CocoaError(.fileWriteFileExists)
        }
    }

    public func write(to directory: URL) throws {
        let output = try Self.outputDirectory(path: directory.path)
        let json = output.appendingPathComponent("playback-probe.json")
        let markdownFile = output.appendingPathComponent("playback-probe-report.md")
        let manager = FileManager.default
        for file in [json, markdownFile] {
            guard !manager.fileExists(atPath: file.path),
                  (try? manager.destinationOfSymbolicLink(atPath: file.path)) == nil else {
                throw CocoaError(.fileWriteFileExists)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: json, options: .withoutOverwriting)
        try Data(markdown().utf8).write(to: markdownFile, options: .withoutOverwriting)
    }

    func markdown() -> String {
        func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "<", with: "&lt;")
        }
        let packets = receipts.compactMap { $0.packet }
        let files = packets.compactMap(\.sampleFile)
        var lines = ["# GH7 Flow 影片回放诊断", "", "模式 `\(mode)` · 状态 `\(status)`",
                     "", "设备 \(escaped(model ?? "未读取")) · 固件 \(escaped(firmware ?? "未读取"))",
                     "", "USB 枚举 \(counters.usbEnumerations)，传输实例 \(counters.transportInstances)，ICC 浏览器 \(counters.deviceBrowsers)，硬件请求 \(counters.hardwareRequests)。",
                     "", "清理确认 \(cleanup.clean.map { $0 ? "是" : "否" } ?? "未执行")。分析载荷 \(packets.count) 个，保存样本 \(files.count) 个。", ""]
        if let sawRecording {
            lines += ["录像状态变化 · 已观察到录像 \(sawRecording ? "是" : "否") · 已观察到停录 \(detectedRecordingStop == true ? "是" : "否")", ""]
        }
        if !plannedCaptures.isEmpty {
            lines += ["## 计划", ""] + plannedCaptures.map { "- " + $0 } + [""]
        }
        if !events.isEmpty {
            lines += ["## PTP 事件", "", "| 时间 UTC | 事件码或解析状态 | 参数 | 原始事件 hex |", "|---|---|---|---|"]
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            for event in events {
                let code = event.eventCode.map(hex) ?? "解析失败"
                lines.append("| \(formatter.string(from: event.receivedAt)) | \(code) | \(event.params.map(hex).joined(separator: ", ")) | `\(event.rawHex)` |")
            }
            lines.append("")
        }
        if let clip = flowClip {
            lines += ["## Flow 片段", "",
                      "- 句柄 \(hex(clip.handle)) · 文件 \(escaped(clip.videoName)) · Clip ID \(escaped(clip.globalClipID))",
                      "- 分辨率码 \(clip.resolutionCode.map(String.init) ?? "—") · Scan/FPS 原值 \(clip.scanAndFps.map(String.init) ?? "—") · 音频 \(clip.audioSampleRate.map(String.init) ?? "—") Hz",
                      "- 前 256 字节 `\(clip.first256Hex ?? "")`", ""]
        }
        if let file = flowClipSampleFile { lines += ["- 原始录制信息 `\(file)`", ""] }
        if let stream = flowStream {
            let fps = stream.measuredVideoFPS.map { String(format: "%.2f", $0) } ?? "待测"
            let rewind = stream.reachedInitialPTSAfterDrop.map { $0 ? "是" : "否" } ?? "待测"
            func milliseconds(_ values: [Double]) -> String {
                values.map { String(format: "%.3f", $0) }.joined(separator: ", ")
            }
            lines += ["## Flow 视频与音频", "",
                      "- 解码 \(stream.decodedVideoFrames) 帧，分辨率 \(stream.dimensions.joined(separator: "、"))，首段实测 FPS \(fps)",
                      "- 音频包 \(stream.decodedAudioPackets) 个。MoveDrop 后 PTS 回到初始值 \(rewind)。",
                      "- 音频容器 \(stream.audioContainerFormats.joined(separator: "、"))",
                      "- 首段视频 PTS 差 \(stream.videoPTSDeltas.map(String.init).joined(separator: ", ")) ticks · 45 kHz 毫秒步长 \(milliseconds(stream.videoPTSDeltasMilliseconds))",
                      "- 首段音频 PTS 差 \(stream.audioPTSDeltas.map(String.init).joined(separator: ", ")) ticks · 45 kHz 毫秒步长 \(milliseconds(stream.audioPTSDeltasMilliseconds))", ""]
        }
        if let wav {
            lines += ["- WAV `\(wav.file)` · \(wav.channels) 声道 · \(wav.sampleRate) Hz · \(wav.bitDepth)-bit PCM · \(wav.packetCount) 包", ""]
        }
        if cleanup.testRecordStopConfirmed != nil {
            lines += ["- 测试录像停录确认 \(cleanup.testRecordStopConfirmed == true ? "是" : "否")。", ""]
        }
        if !receipts.isEmpty {
            lines += ["## 命令回执", "", "| 阶段 | 命令 | 返回码或状态 | 收到字节 | 机身状态 |",
                      "|---|---|---|---:|---:|"]
            for entry in receipts {
                lines.append("| \(entry.phase) | `\(entry.command)` | `\(entry.responseCode ?? entry.outcome)` | \(entry.receivedBytes.map(String.init) ?? "—") | \(entry.cameraStatus.map(String.init) ?? "—") |")
            }
            lines.append("")
        }
        let variants = receipts.filter { $0.opcode == "0x9905" }
        if !variants.isEmpty {
            lines += ["## 0x9905 参数与载荷回执", "", "| 阶段 | 参数 | 出站字节 | 出站 hex | 返回码或状态 | 响应参数 | 耗时 ms |",
                      "|---|---|---:|---|---|---|---:|"]
            for step in variants {
                let params = step.parameters.joined(separator: ", ")
                let responseParams = step.responseParameters.joined(separator: ", ")
                let elapsed = String(format: "%.3f", step.elapsedMilliseconds)
                lines.append("| \(step.phase) | `[\(params)]` | \(step.outboundBytes) | `\(step.outDataHex ?? "—")` | `\(step.responseCode ?? step.outcome)` | `[\(responseParams)]` | \(elapsed) |")
            }
            lines.append("")
        }
        if !packets.isEmpty {
            lines += ["## 字节证据", "", "魔数和 Int16LE 对齐及 RMS 是字节特征。编码、声道与采样率仍需协议证据。", ""]
            for (index, receipt) in receipts.enumerated() {
                guard let packet = receipt.packet else { continue }
                lines += ["### \(index + 1). \(receipt.phase) · `\(receipt.command)`", "",
                          "- \(packet.bytes) 字节 · SHA-256 `\(packet.sha256)`",
                          "- 前 128 字节 `\(packet.prefixHex)`"]
                if let info = packet.recordingInfo {
                    lines.append("- 录制信息前 512 字节 `\(info.first512Hex)`")
                    lines.append("- ASCII 候选 \(escaped(info.ascii.joined(separator: "、")))")
                    lines.append("- UTF-16LE 候选 \(escaped(info.utf16LE.joined(separator: "、")))")
                }
                if let file = packet.sampleFile { lines.append("- 样本 `\(file)`") }
                if let error = packet.sampleError { lines.append("- \(escaped(error))") }
                if let video = receipt.flowVideo {
                    lines.append("- Flow JPEG \(video.width)×\(video.height) · PTS \(video.pts.map(String.init) ?? "—") · PTS 原始 hex `\(video.ptsHex ?? "")`")
                    if let sample = video.sampleFile { lines.append("- JPEG 样本 `\(sample)`") }
                }
                if let audio = receipt.flowAudio {
                    lines.append("- Flow 音频头 · \(audio.channels) 声道 · \(audio.sampleRate) Hz · \(audio.bitDepth) bit · \(audio.containerFormat) · PTS \(audio.pts) · \(audio.payloadLength) B")
                }
                for record in packet.vendorTLV {
                    lines.append("- TLV `\(record.tag)`，偏移 \(record.offset)，\(record.length) 字节，前 32 字节 `\(record.prefixHex)`")
                }
                for marker in packet.markers {
                    let size = marker.width.flatMap { w in marker.height.map { " · \(w)×\($0)" } } ?? ""
                    lines.append("- \(marker.kind) @ \(marker.offset)\(size)")
                }
                lines.append("- 2/4 字节对齐 \(packet.pcm.aligned2 ? "是" : "否") / \(packet.pcm.aligned4 ? "是" : "否") · Int16LE RMS \(packet.pcm.rmsInt16LE.map { String(format: "%.6f", $0) } ?? "不可用")")
                lines.append("")
            }
        }
        if !abortedPhases.isEmpty || !notes.isEmpty {
            lines += ["## 熔断及备注", ""]
            lines += abortedPhases.map { "- \($0.phase) · \($0.cause) · 回调排空 \($0.callbackDrained ? "是" : "否")" }
            lines += notes.map { "- " + escaped($0) }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
