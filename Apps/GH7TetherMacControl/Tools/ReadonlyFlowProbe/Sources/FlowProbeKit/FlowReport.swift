import Foundation

struct ProbeCounters: Codable {
    var usbEnumerations = 0
    var transportInstances = 0
    var deviceBrowsers = 0
    var hardwareRequests = 0
}

struct ProbeStep: Codable {
    let section: String
    let command: String
    let opcode: String
    let parameters: [String]
    let outcome: String
    let responseCode: String?
    let responseParameters: [String]?
    let receivedBytes: Int?
    let subRecordTags: [String]
    let payloadPreviewHex: String?
    let milliseconds: Double
    let error: String?
    var extendedGroup: String? = nil
    var context: String? = nil
    var payloadSHA256: String? = nil
    var streamInspection: LiveInspection? = nil
    var objectInfo: ObjectInfoSummary? = nil

    var isTimeout: Bool { outcome == "timeout" || outcome == "not_submitted_pending_callback" }

    var acknowledged: Bool { responseCode == "0x2001" }
}

struct ExtendedGroupResult: Encodable {
    let group: String
    let context: String
    let planned: Int
    var attempted = 0
    var status = "complete"
    var callbackDrained: Bool?
}

struct ExtendedPresence: Encodable {
    let opcode: String
    let status: String
    let responseCodes: [String]
    let attempts: Int
    let bestReceipt: ProbeStep?

    static func summarize(_ steps: [ProbeStep]) -> [Self] {
        let queries = Dictionary(grouping: steps.filter { $0.extendedGroup != nil }, by: \.opcode)
        return queries.keys.sorted().compactMap { opcode in
            guard let attempts = queries[opcode] else { return nil }
            let received = attempts.filter { $0.responseCode != nil }
            let confirmed = received.filter(\.acknowledged).max {
                ($0.receivedBytes ?? 0) < ($1.receivedBytes ?? 0)
            }
            let routed = received.first { $0.responseCode != "0x2005" }
            let status: String
            if confirmed != nil { status = "confirmed" }
            else if routed != nil { status = "implemented_needs_context" }
            else if received.count == attempts.count { status = "not_supported" }
            else { status = "timeout_or_error" }
            return Self(opcode: opcode, status: status, responseCodes: Set(received.compactMap(\.responseCode)).sorted(),
                        attempts: attempts.count, bestReceipt: confirmed ?? routed ?? received.first ?? attempts.first)
        }
    }
}

struct ProbeStorage: Codable {
    let storageID: String
    let handleCount: Int?
    let firstFiveHandles: [String]
    let handleListIssue: String?
}

struct FrameSample: Codable {
    let number: Int
    let response: String?
    let elapsedMilliseconds: Double?
    let jpegDecoded: Bool
    let inspection: LiveInspection?
}

struct LiveSummary: Encodable {
    struct Tag: Codable {
        let tag: String
        let length: Int
        let frames: [Int]
        let sampleHex: String
        let sampleTruncated: Bool
    }

    struct Range: Codable {
        let minimum: Int16
        let maximum: Int16
    }

    struct AudioRanges: Codable {
        let sampleCount: Int
        let left: Range
        let right: Range
        let leftPeak: Range
        let rightPeak: Range
    }

    let requestedFrameCount = 12
    let submittedFrameCount: Int
    let frames: [FrameSample]
    let decodedFrameCount: Int
    let dimensions: [String]
    let averageFrameIntervalMilliseconds: Double?
    let tags: [Tag]
    let audioRanges: AudioRanges?
    // nil denotes no successful sampling, false denotes absent in successful samples.
    let audioPresent: Bool?
    let ptsPresent: Bool?
    let recordStatePresent: Bool?
    let levelPresent: Bool?
    let histogramPresent: Bool?

    init(frames: [FrameSample], receivedTimes: [Double], submitted: Int) {
        self.frames = frames
        submittedFrameCount = submitted
        decodedFrameCount = frames.filter(\.jpegDecoded).count
        dimensions = Set(frames.compactMap { frame -> String? in
            guard let width = frame.inspection?.jpegWidth, let height = frame.inspection?.jpegHeight else { return nil }
            return "\(width)×\(height)"
        }).sorted()
        if let first = receivedTimes.first, let last = receivedTimes.last, receivedTimes.count > 1 {
            averageFrameIntervalMilliseconds = (last - first) * 1000 / Double(receivedTimes.count - 1)
        } else { averageFrameIntervalMilliseconds = nil }

        struct Key: Hashable { let tag: String; let length: Int }
        var timeline: [Key: (entry: LiveInspection.Entry, frameNumbers: Set<Int>)] = [:]
        for frame in frames {
            for entry in frame.inspection?.entries ?? [] {
                let key = Key(tag: entry.tag, length: entry.length)
                if timeline[key] == nil { timeline[key] = (entry, []) }
                timeline[key]?.frameNumbers.insert(frame.number)
            }
        }
        let capturedTags = timeline.map { key, entry in
            Tag(tag: key.tag, length: key.length, frames: entry.frameNumbers.sorted(),
                sampleHex: entry.entry.sampleHex, sampleTruncated: entry.entry.sampleTruncated)
        }.sorted { ($0.tag, $0.length) < ($1.tag, $1.length) }
        tags = capturedTags
        func present(_ tag: String) -> Bool? {
            frames.contains { $0.inspection != nil } ? capturedTags.contains { $0.tag == tag } : nil
        }
        audioPresent = present("0x17000006")
        ptsPresent = present("0x17000007")
        recordStatePresent = present("0x17000008")
        levelPresent = present("0x17000005")
        histogramPresent = present("0x17000003")

        let audio = frames.compactMap { $0.inspection?.audio }
        func range(_ path: KeyPath<LiveInspection.Audio, Int16>) -> Range {
            let values = audio.map { $0[keyPath: path] }
            return Range(minimum: values.min() ?? 0, maximum: values.max() ?? 0)
        }
        audioRanges = audio.isEmpty ? nil : AudioRanges(sampleCount: audio.count, left: range(\.left),
            right: range(\.right), leftPeak: range(\.leftPeak), rightPeak: range(\.rightPeak))
    }
}

struct ProbeCleanup: Codable {
    var liveViewStopConfirmed: Bool?
    var monitorOffConfirmed: Bool?
    var vendorCloseConfirmed: Bool?
    var callbackDrained: Bool?
    var iccCloseAcknowledged: Bool?
    var sessionClosed: Bool?
    var clean: Bool?
    var error: String?
}

public struct FlowReport: Encodable {
    let schemaVersion = 2
    let mode: String
    public internal(set) var status: String
    let profile: FlowProbeProfile
    let startedAt: Date
    var finishedAt: Date?
    var durationMilliseconds: Double?
    var counters = ProbeCounters()
    let allowedPlan: [String]
    var usb: USBInventory?
    var iccDevices: [ICCDeviceSummary] = []
    var iccTarget: ICCDeviceSummary?
    var iccOpenMilliseconds: Double?
    var iccOpened: Bool?
    var identity: DeviceInfo?
    var identityIssue: String?
    var notes: [String] = []
    var steps: [ProbeStep] = []
    var extendedGroups: [ExtendedGroupResult] = []
    var extendedPresence: [ExtendedPresence] = []
    var storage: [ProbeStorage] = []
    var liveView: LiveSummary?
    var cleanup = ProbeCleanup()
    var conclusion: String?

    var flowInfoReceipt: ProbeStep? {
        steps.first { $0.section == "flowInfo" } ?? steps.first { $0.opcode == "0x9901" }
    }

    static let outputRoot = URL(fileURLWithPath: "/private/tmp/GH7TetherMacControl/flow-probe", isDirectory: true)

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

    public func write(to directory: URL) throws {
        let manager = FileManager.default
        let trusted = try Self.outputDirectory(path: directory.path)
        try manager.createDirectory(at: trusted, withIntermediateDirectories: true)
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        json.dateEncodingStrategy = .iso8601
        // Exclusive output files protect evidence from a previous invocation.
        let jsonFile = trusted.appendingPathComponent("flow-probe.json")
        let markdownFile = trusted.appendingPathComponent("flow-probe-report.md")
        guard !manager.fileExists(atPath: jsonFile.path), !manager.fileExists(atPath: markdownFile.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try json.encode(self).write(to: jsonFile, options: .withoutOverwriting)
        try Data(markdown().utf8).write(to: markdownFile, options: .withoutOverwriting)
    }

    func markdown() -> String {
        func mark(_ value: Bool?) -> String { value.map { $0 ? "是" : "否" } ?? "未测" }
        func presence(_ value: Bool?) -> String { value.map { $0 ? "存在" : "缺失" } ?? "未测" }
        func shown(_ string: String) -> String {
            string.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "<", with: "&lt;")
        }
        let opened = mark(iccOpened)
        let flow = flowInfoReceipt
        let successes = steps.filter { $0.section == "compatibility" && $0.acknowledged }.count
        let attempted = steps.filter { $0.section == "compatibility" }.count
        let deviceText = identity.map { "\(shown($0.model)) · FW \(shown($0.firmware))" } ?? "未读取"
        let frameText = liveView.map { "\($0.decodedFrameCount)/12 帧；\($0.dimensions.joined(separator: "、"))" } ?? "未采样"
        let clean = mark(cleanup.clean)
        func reported(_ opcode: String, parameter: String, tag: String) -> String {
            guard let step = steps.first(where: { $0.opcode == opcode && $0.parameters == [parameter] && $0.acknowledged }),
                  !step.subRecordTags.isEmpty else { return "未能判定" }
            return step.subRecordTags.contains(tag) ? "存在" : "缺失"
        }
        let clock = reported("0x940A", parameter: "0x08000010", tag: "0x08000011")
        let lcd = reported("0x940A", parameter: "0x08000010", tag: "0x08000018")
        let card = reported("0x9414", parameter: "0x12000010", tag: "0x12000015")
        let free = reported("0x9414", parameter: "0x12000010", tag: "0x12000016")
        var lines = [
            "# GH7 LUMIX Flow 只读体检", "",
            "模式 **\(mode == "dry-run" ? "离线演练" : "显式 USB 探测")** · 配置 `\(profile.rawValue)` · 状态 `\(status)`", "",
            "| 核对项 | 结果 |", "|---|---|",
            "| 1. USB 与 ICC | IOKit \(usb.map { "\($0.devices.count) 台" } ?? "未扫描")；ICC 打开 \(opened) |",
            "| 2. DeviceInfo | \(deviceText) |",
            "| 3. LiveView 与帧头 | \(frameText) |",
            "| 4. Tether 只读能力与 Flow 查询 | \(successes)/\(attempted) 项响应 0x2001；0x9901 \(flow?.responseCode ?? flow?.outcome ?? "未测") |",
            "| 5. 安全退出 | 清理确认 \(clean)，ICC 会话关闭 \(mark(cleanup.sessionClosed)) |", "",
            "## Flow vs Tether 兼容性结论", "",
            conclusion ?? "离线演练只校验命令计划与报告输出，Flow 和 Tether 实机兼容性尚未测量。", "",
            "USB 枚举 \(counters.usbEnumerations)，传输实例 \(counters.transportInstances)，ICC 浏览器 \(counters.deviceBrowsers)，ICC API 请求 \(counters.hardwareRequests)。", ""
        ]
        if let usb {
            lines += ["## USB／ICC 枚举", ""]
            if let error = usb.error { lines.append(shown(error)) }
            for device in usb.devices {
                lines.append("- \(shown(device.productName)) · \(device.vendorID):\(device.productID) · PID 对照 \(device.expectedModeForPID) · \(device.speed ?? "速度未上报")")
                for interface in device.interfaces {
                    lines.append("  - 接口 \(interface.number.map(String.init) ?? "—")；类／子类／协议 \(interface.interfaceClass ?? "—")／\(interface.subclass ?? "—")／\(interface.protocolCode ?? "—")")
                }
            }
            for device in iccDevices {
                lines.append("- ICC \(shown(device.name)) · \(device.vendorID):\(device.productID) · 位置 \(device.locationID) · PTP 能力 \(mark(device.ptpCommandsAvailable))")
            }
            if let ms = iccOpenMilliseconds { lines.append("- ICC 发现与打开耗时 \(String(format: "%.1f", ms)) ms。") }
            lines += [""]
        }
        if let identity {
            lines += ["## 相机声明的能力", "",
                      "| 操作族 | 已声明 | 未声明 |", "|---|---|---|"]
            for (name, records) in [("Flow", identity.flow), ("配置备份", identity.configurationBackup), ("Tether", identity.tether)] {
                lines.append("| \(name) | \(records.filter(\.advertised).map(\.opcode).joined(separator: "、")) | \(records.filter { !$0.advertised }.map(\.opcode).joined(separator: "、")) |")
            }
            lines += ["", "其他 0x9xxx 操作码：\(identity.otherVendorOpcodes.joined(separator: "、"))。完整操作码、事件与设备属性见 JSON。", ""]
        }
        if let liveView {
            let interval = liveView.averageFrameIntervalMilliseconds.map { String(format: "%.1f ms", $0) } ?? "未测"
            lines += ["## LiveView 元数据", "",
                      "平均接收帧间隔 \(interval)。音频 \(presence(liveView.audioPresent))、PTS \(presence(liveView.ptsPresent))、录像状态 \(presence(liveView.recordStatePresent))、水平仪 \(presence(liveView.levelPresent))、直方图 \(presence(liveView.histogramPresent))。", ""]
            if let audio = liveView.audioRanges {
                func bounds(_ r: LiveSummary.Range) -> String { "\(r.minimum) … \(r.maximum)" }
                lines += ["原始 Int16 音频范围（\(audio.sampleCount) 帧）：L \(bounds(audio.left))，R \(bounds(audio.right))，L 峰值 \(bounds(audio.leftPeak))，R 峰值 \(bounds(audio.rightPeak))。", ""]
            }
            if !liveView.tags.isEmpty {
                lines += ["| TLV | 字节数 | 样本帧 | 前 32 字节（hex） |", "|---|---:|---:|---|"]
                for tag in liveView.tags {
                    lines.append("| \(tag.tag) | \(tag.length) | \(tag.frames.count) | `\(tag.sampleHex)` |")
                }
                lines += ["", "各帧 PTS 与录像状态原始样本见 JSON。", ""]
            }
        }
        if !storage.isEmpty {
            lines += ["## 存储卡枚举", "", "| 存储 ID | 句柄总数 | 最多前五个句柄 |", "|---|---:|---|"]
            for item in storage {
                lines.append("| \(item.storageID) | \(item.handleCount.map(String.init) ?? "不可用") | \(item.firstFiveHandles.joined(separator: "、")) |")
            }
            lines.append("")
        }
        if profile == .extended {
            lines += ["## 扩展只读探测存在性汇总", ""]
            if extendedPresence.isEmpty { lines += ["没有扩展探测回执。", ""] }
            else {
                lines += ["| 操作码 | 分层结论 | 返回码 | 样本字节 | SHA-256 | 解析摘要 |", "|---|---|---|---:|---|---|"]
                for item in extendedPresence {
                    let sample = item.bestReceipt
                    var details = sample?.subRecordTags ?? []
                    if let stream = sample?.streamInspection {
                        if let w = stream.jpegWidth, let h = stream.jpegHeight { details.append("JPEG \(w)×\(h)") }
                        details += stream.entries.map(\.tag)
                    }
                    if let info = sample?.objectInfo {
                        details.append("\(info.filename) · \(info.objectFormat) · \(info.compressedSize) B")
                    }
                    let codes = item.responseCodes.joined(separator: "、")
                    lines.append("| \(item.opcode) | `\(item.status)` | \(codes.isEmpty ? "—" : codes) | \(sample?.receivedBytes.map(String.init) ?? "—") | \(sample?.payloadSHA256 ?? "—") | \(shown(details.joined(separator: "、"))) |")
                }
                lines += ["", "每个参数变体的上下文、返回码和前 64 字节见 JSON。拒码只表明操作路由有响应。", ""]
            }
            if !extendedGroups.isEmpty {
                lines += ["| 组 | 上下文 | 尝试 / 计划 | 状态 | 回调排空 |", "|---|---|---:|---|---|"]
                for group in extendedGroups {
                    lines.append("| \(group.group) | \(group.context) | \(group.attempted) / \(group.planned) | `\(group.status)` | \(mark(group.callbackDrained)) |")
                }
                lines.append("")
            }
        }
        if !steps.isEmpty {
            lines += ["## 请求回执", "",
                      "机身时钟 \(clock)，LCD 可见性 \(lcd)，卡槽状态 \(card)，双卡余量 \(free)。", "", "| 组与上下文 | 命令 | 返回码或状态 | 字节 | 子标签 |", "|---|---|---|---:|---|"]
            for step in steps {
                let context = step.extendedGroup.map { "\($0) / \(step.context ?? "—")" } ?? step.section
                lines.append("| \(context) | `\(step.command)` | \(step.responseCode ?? step.outcome) | \(step.receivedBytes.map(String.init) ?? "—") | \(step.subRecordTags.joined(separator: "、")) |")
            }
            if let flow { lines += ["", "0x9901 hex 摘要：`\(flow.payloadPreviewHex ?? "未返回")`。"] }
            lines.append("")
        }
        if !notes.isEmpty || cleanup.error != nil || identityIssue != nil {
            lines += ["## 备注", ""]
            for note in notes + [identityIssue, cleanup.error].compactMap({ $0 }) { lines.append("- \(shown(note))") }
            lines.append("")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
