import CryptoKit
import Foundation
import GH7TetherCore
import ImageIO

struct LVQualityEntry: Hashable, Encodable, Sendable {
    let h: UInt16
    let w: UInt16
    let x: UInt16
    let freq: UInt16
    let rawHex: String
    var area: UInt64 { UInt64(h) * UInt64(w) }
    fileprivate var raw: Data {
        var data = Data()
        for word in [h, w, x, freq] { PTPCodec.append(word, to: &data) }
        return data
    }

    fileprivate init(_ data: Data) throws {
        guard data.count == 8 else { throw GH7CameraError.malformed("画质条目不是 8 字节。") }
        h = try PTPCodec.uint16(data, at: 0)
        w = try PTPCodec.uint16(data, at: 2)
        x = try PTPCodec.uint16(data, at: 4)
        freq = try PTPCodec.uint16(data, at: 6)
        rawHex = qualityHex(data)
    }
}

public struct LVQualityWrite: Equatable, Sendable {
    let tlv: Data

    fileprivate init(_ entry: LVQualityEntry) {
        var bytes = Data()
        PTPCodec.append(UInt32(0x0d800011), to: &bytes)
        PTPCodec.append(UInt32(8), to: &bytes)
        bytes.append(entry.raw)
        tlv = bytes
    }
}

struct LVQualityCapabilities {
    let entrySize: UInt16
    let entries: [LVQualityEntry]

    init(_ data: Data) throws {
        let body = try Self.body(data, tag: 0x0d800012)
        let count = Int(try PTPCodec.uint16(body, at: 0))
        entrySize = try PTPCodec.uint16(body, at: 2)
        guard (1...LiveViewConfigurationCodec.maximumRecommendedRecords).contains(count),
              entrySize == 8, body.count == 4 + 8 * count else {
            throw GH7CameraError.malformed("推荐列表计数或条目步长无效。")
        }
        entries = try (0..<count).map { index in
            try LVQualityEntry(Data(body.dropFirst(4 + 8 * index).prefix(8)))
        }
    }

    static func current(_ data: Data) throws -> LVQualityEntry {
        try LVQualityEntry(body(data, tag: 0x0d800011))
    }

    func write(_ target: LVQualityEntry, original: LVQualityEntry) throws -> CardCommand {
        guard entries.contains(original), entries.contains(target) else {
            throw GH7CameraError.unverified("原始条目或目标条目不在本会话推荐表中。")
        }
        return .qualitySet(LVQualityWrite(target))
    }

    func retestWrite(_ advertised: LVQualityEntry, x: UInt16) throws -> (LVQualityEntry, CardCommand) {
        guard entries.contains(advertised), [advertised.x, 128, 64, 32].contains(x) else {
            throw GH7CameraError.unverified("13A-R 参数超出本会话画质白名单。")
        }
        var bytes = advertised.raw
        var field = Data()
        PTPCodec.append(x, to: &field)
        bytes.replaceSubrange(4..<6, with: field)
        let entry = try LVQualityEntry(bytes)
        return (entry, .qualitySet(LVQualityWrite(entry)))
    }

    func retestRestore(_ original: LVQualityEntry) throws -> CardCommand {
        guard let base = entries.first(where: {
            $0.h == original.h && $0.w == original.w && $0.freq == original.freq &&
                [$0.x, 128, 64, 32].contains(original.x)
        }) else {
            throw GH7CameraError.unverified("原档位不能依 13A-R 白名单逐字节写回。")
        }
        let (candidate, command) = try retestWrite(base, x: original.x)
        guard candidate == original else { throw GH7CameraError.unverified("原档位字节不符。") }
        return command
    }

    private static func body(_ data: Data, tag: UInt32) throws -> Data {
        guard data.count <= 8_192 else { throw GH7CameraError.malformed("画质回读载荷超出上限。") }
        let records = try VendorTLV.parseAll(data).filter { $0.tag == tag }
        guard records.count == 1, let value = records.first?.value else {
            throw GH7CameraError.malformed("未返回唯一的画质子标签。")
        }
        return value
    }
}

public struct LVQualityReport: Encodable {
    struct Frame: Encodable {
        let width: Int
        let height: Int
        let jpegBytes: Int
        let roundTripMilliseconds: Double
        let decodedUptime: Double
    }

    struct Measurement: Encodable {
        let validFrames: Int
        let attemptedFrames: Int
        let frames: [Frame]
        let actualWidth: Int?
        let actualHeight: Int?
        let jpegMinBytes: Int?
        let jpegMeanBytes: Double?
        let jpegMaxBytes: Int?
        let jpegMinKB: Double?
        let jpegMeanKB: Double?
        let jpegMaxKB: Double?
        let meanRoundTripMilliseconds: Double?
        let actualFps: Double?
        let estimatedMJPEGMbps: Double?
        let error: String?

        init(_ frames: [Frame], attempted: Int, error: String?) {
            self.frames = frames
            attemptedFrames = attempted
            validFrames = frames.count
            self.error = error
            let dimensions = Set(frames.map { "\($0.width)x\($0.height)" })
            actualWidth = dimensions.count == 1 ? frames.first?.width : nil
            actualHeight = dimensions.count == 1 ? frames.first?.height : nil
            let bytes = frames.map(\.jpegBytes)
            jpegMinBytes = bytes.min()
            jpegMaxBytes = bytes.max()
            jpegMinKB = jpegMinBytes.map { Double($0) / 1_000 }
            jpegMaxKB = jpegMaxBytes.map { Double($0) / 1_000 }
            let mean = frames.isEmpty ? nil : Double(bytes.reduce(0, +)) / Double(frames.count)
            jpegMeanBytes = mean
            jpegMeanKB = mean.map { $0 / 1_000 }
            meanRoundTripMilliseconds = frames.isEmpty ? nil :
                frames.map(\.roundTripMilliseconds).reduce(0, +) / Double(frames.count)
            let fps: Double?
            if let first = frames.first, let last = frames.last, last.decodedUptime > first.decodedUptime {
                fps = Double(frames.count - 1) / (last.decodedUptime - first.decodedUptime)
            } else { fps = nil }
            actualFps = fps
            estimatedMJPEGMbps = fps.flatMap { rate in mean.map { $0 * 8 * rate / 1_000_000 } }
        }
    }

    struct Tier: Encodable {
        let entry: LVQualityEntry
        var stop: VideoCommandResult?
        var set: VideoCommandResult?
        var readback: VideoCommandResult?
        var appliedEntry: LVQualityEntry?
        var readbackMatches = false
        var start: VideoCommandResult?
        var measurement: Measurement?
        var error: String?
        var elapsedMilliseconds: Double?
    }

    let origin = "MAC_GH7_13A_USB_LIVE_VIEW_QUALITY"
    let startedAt = Date()
    let tierBudgetSeconds = 3.0
    let targetFrames = 20
    let fpsDefinition = "(validFrames - 1) / (lastDecodedUptime - firstDecodedUptime)"
    let bitrateDefinition = "meanJPEGBytes * actualFps * 8 / 1000000 (JPEG only)"
    var model: String?
    var firmware: String?
    var sessionOpened = false
    var capabilityRead: VideoCommandResult?
    var originalRead: VideoCommandResult?
    var capabilityEntrySize: UInt16?
    var capabilities: [LVQualityEntry] = []
    var originalEntry: LVQualityEntry?
    var originalListed: Bool?
    var noWriteBaseline: Measurement?
    var baselineStart: VideoCommandResult?
    var tiers: [Tier] = []
    var writesAttempted = 0
    var restoreWrite: VideoCommandResult?
    var finalRead: VideoCommandResult?
    var finalEntry: LVQualityEntry?
    public var restoreConfirmed = false
    var stop: VideoCommandResult?
    var monitorOff: VideoCommandResult?
    var physicalDrainConfirmed = false
    var requestCloseSessionConfirmed = false
    var highestSuccessfulXBelow128: Bool?
    var notes: [String] = []
    var commandCount = 0
    var elapsedMilliseconds = 0.0
    public var allTiersComplete = false
    public var qualityPreserved = false
    public var cleanClose = false
}

@MainActor public final class LVQualityProbe {
    private let transport: any CardProbeTransport
    private let emit: (CardProbeEvent) -> Void
    private let waitForFirstFrame: () async throws -> Void
    private var report = LVQualityReport()
    private var rollback: CardCommand?
    private var identityConfirmed = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    public convenience init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void) {
        self.init(transport: transport, emit: emit, waitForFirstFrame: { try await Task.sleep(for: .milliseconds(426)) })
    }

    init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void,
         waitForFirstFrame: @escaping () async throws -> Void) {
        self.transport = transport
        self.emit = emit
        self.waitForFirstFrame = waitForFirstFrame
    }

    public func run() async -> LVQualityReport {
        let began = now
        do {
            emit(.init(event: "session.open.begin"))
            try await transport.open()
            report.sessionOpened = true
            emit(.init(event: "session.open.confirmed"))
            let (_, info) = try await require(.deviceInfo)
            let camera = try CameraDeviceInfo.parse(info.data)
            report.model = camera.model
            report.firmware = camera.deviceVersion
            guard camera.model == "DC-GH7", camera.deviceVersion == "1.8" else {
                throw GH7CameraError.unverified("探针仅接受 DC-GH7 固件 1.8。")
            }
            identityConfirmed = true
            for command: CardCommand in [.prepare, .stop, .monitorOff] { _ = try await require(command) }
            try await measureCamera()
        } catch { note("实测未完成：\(error.localizedDescription)") }

        if identityConfirmed { await restoreAndStop() }
        emit(.init(event: "cleanup.drain.beforeClose"))
        await transport.drain()
        report.physicalDrainConfirmed = true
        emit(.init(event: "cleanup.drain.confirmed"))
        do {
            try await transport.close()
            report.requestCloseSessionConfirmed = report.sessionOpened && transport.sessionClosed && transport.closeAcknowledged
        } catch { note("关闭会话失败：\(error.localizedDescription)") }
        emit(.init(event: report.requestCloseSessionConfirmed ? "session.close.confirmed" : "session.close.unconfirmed"))
        report.cleanClose = report.stop?.responseCode == "0x2001" && report.monitorOff?.responseCode == "0x2001" &&
            report.physicalDrainConfirmed && report.requestCloseSessionConfirmed
        report.elapsedMilliseconds = (now - began) * 1_000
        report.allTiersComplete = report.tiers.count == report.capabilities.count && !report.tiers.isEmpty &&
            report.tiers.allSatisfy { ($0.measurement?.validFrames ?? 0) == report.targetFrames }
        if let highest = report.tiers.last, highest.measurement?.validFrames == report.targetFrames {
            report.highestSuccessfulXBelow128 = highest.entry.x < 0x80
        }
        return report
    }

    private func measureCamera() async throws {
        let (list, data) = try await send(.qualityList)
        report.capabilityRead = list
        let (read, current) = try await send(.qualityCurrent)
        report.originalRead = read
        guard data.response.isSuccess, current.response.isSuccess else {
            let rejection = data.response.isSuccess ? current.response.code : data.response.code
            throw GH7CameraError.responseCode(rejection)
        }
        let table = try LVQualityCapabilities(data.data)
        report.capabilities = table.entries
        report.capabilityEntrySize = table.entrySize
        let original = try LVQualityCapabilities.current(current.data)
        report.originalEntry = original
        report.originalListed = table.entries.contains(original)
        guard report.originalListed == true else {
            note("原始条目不在推荐列表。按仅允许写入原表条目的约束，保留原始档位，仅测当前基线。")
            let deadline = now + report.tierBudgetSeconds
            let (result, response) = try await send(.resume, deadline: deadline)
            report.baselineStart = result
            guard response.response.isSuccess else { throw GH7CameraError.responseCode(response.response.code) }
            try await waitForFirstFrame()
            report.noWriteBaseline = await captureFrames(deadline: deadline)
            return
        }

        rollback = try table.write(original, original: original)
        let entries = table.entries.enumerated().sorted { left, right in
            let a = left.element
            let b = right.element
            if a.area != b.area { return a.area < b.area }
            if a.x != b.x { return a.x < b.x }
            if a.freq != b.freq { return a.freq < b.freq }
            return left.offset < right.offset
        }.map(\.element)
        for entry in entries {
            let write = try table.write(entry, original: original)
            report.tiers.append(await measureTier(entry, write: write))
            await transport.drain()
        }
    }

    private func measureTier(_ entry: LVQualityEntry, write: CardCommand) async -> LVQualityReport.Tier {
        let began = now
        let deadline = began + report.tierBudgetSeconds
        var tier = LVQualityReport.Tier(entry: entry)
        defer { emit(.init(event: "quality.tier.end", uptime: now, detail: entry.rawHex)) }
        emit(.init(event: "quality.tier.begin", uptime: began, detail: entry.rawHex))
        do {
            let (stop, stopReply) = try await send(.stop, deadline: deadline)
            tier.stop = stop
            guard stopReply.response.isSuccess else { throw GH7CameraError.responseCode(stopReply.response.code) }
            report.writesAttempted += 1
            let (set, setReply) = try await send(write, deadline: deadline)
            tier.set = set
            guard setReply.response.isSuccess else { throw GH7CameraError.responseCode(setReply.response.code) }
            let (read, reply) = try await send(.qualityCurrent, deadline: deadline)
            tier.readback = read
            guard reply.response.isSuccess else { throw GH7CameraError.responseCode(reply.response.code) }
            tier.appliedEntry = try LVQualityCapabilities.current(reply.data)
            tier.readbackMatches = tier.appliedEntry == entry
            guard tier.readbackMatches else { throw GH7CameraError.unverified("画质读回与申请条目不一致。") }
            let (start, startReply) = try await send(.resume, deadline: deadline)
            tier.start = start
            guard startReply.response.isSuccess else { throw GH7CameraError.responseCode(startReply.response.code) }
            try await waitForFirstFrame()
            tier.measurement = await captureFrames(deadline: deadline)
        } catch { tier.error = error.localizedDescription }
        tier.elapsedMilliseconds = (now - began) * 1_000
        return tier
    }

    private func captureFrames(deadline: Double) async -> LVQualityReport.Measurement {
        var frames = [LVQualityReport.Frame]()
        var attempted = 0
        var failure: String?
        while frames.count < report.targetFrames, now < deadline {
            attempted += 1
            do {
                let (_, reply) = try await send(.frame, deadline: deadline)
                guard reply.response.isSuccess else {
                    emit(.init(event: "quality.frame.rejected", responseCode: hex(UInt32(reply.response.code), width: 4)))
                    if reply.response.code == 0x2019 { continue }
                    failure = GH7CameraError.responseCode(reply.response.code).localizedDescription
                    break
                }
                let result = LiveViewFrameParser.inspect(reply.data)
                guard let frame = result.frame, frame.encoding == .jpeg,
                      let source = CGImageSourceCreateWithData(frame.imageData as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0,
                        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                    emit(.init(event: "quality.frame.decode_failed", detail: result.diagnostics.failureReason?.rawValue))
                    continue
                }
                let decoded = now
                guard decoded <= deadline else { break }
                frames.append(.init(width: image.width, height: image.height, jpegBytes: frame.imageData.count,
                                    roundTripMilliseconds: reply.milliseconds, decodedUptime: decoded))
                emit(.init(event: "quality.frame.decoded", uptime: decoded, inDataBytes: frame.imageData.count,
                           elapsedMilliseconds: reply.milliseconds, detail: "\(image.width)×\(image.height)"))
            } catch {
                failure = error.localizedDescription
                break
            }
        }
        if frames.count < report.targetFrames && failure == nil { failure = "3 秒档位预算内未取得 20 帧有效 JPEG。" }
        return .init(frames, attempted: attempted, error: failure)
    }

    private func restoreAndStop() async {
        await transport.drain()
        report.stop = await cleanup(.stop)
        if report.writesAttempted > 0 {
            if report.stop?.responseCode != "0x2001" { report.stop = await cleanup(.stop) }
            if report.stop?.responseCode == "0x2001", let rollback {
                report.restoreWrite = await cleanup(rollback)
            } else { note("未确认停流，无法安全写回原始条目。") }
        }
        report.monitorOff = await cleanup(.monitorOff)
        if let original = report.originalEntry {
            await transport.drain()
            do {
                let (read, reply) = try await send(.qualityCurrent)
                report.finalRead = read
                guard reply.response.isSuccess else { throw GH7CameraError.responseCode(reply.response.code) }
                report.finalEntry = try LVQualityCapabilities.current(reply.data)
                report.qualityPreserved = report.finalEntry == original
                report.restoreConfirmed = report.writesAttempted > 0 && report.restoreWrite?.responseCode == "0x2001" &&
                    report.qualityPreserved
                if !report.qualityPreserved { note("末次读回与测试前原始 8 字节不一致。") }
            } catch { note("末次质量读回失败：\(error.localizedDescription)") }
        }
    }

    private func cleanup(_ command: CardCommand) async -> VideoCommandResult? {
        await transport.drain()
        do { return try await send(command).0 }
        catch { note("清理请求失败：\(error.localizedDescription)"); return nil }
    }

    private func require(_ command: CardCommand) async throws -> (VideoCommandResult, CardReply) {
        let pair = try await send(command)
        guard pair.1.response.isSuccess else { throw GH7CameraError.responseCode(pair.1.response.code) }
        return pair
    }

    private func send(_ command: CardCommand, deadline: Double? = nil) async throws -> (VideoCommandResult, CardReply) {
        if let deadline, now >= deadline { throw GH7CameraError.timeout }
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let parameters = command.wire.parameters.map { hex($0) }
        let out: String?
        if case .qualitySet(let write) = command { out = qualityHex(write.tlv) } else { out = nil }
        report.commandCount += 1
        emit(.init(event: "ptp.submit", command: opcode, parameters: parameters, outDataHex: out, uptime: now))
        do {
            let reply = try await transport.request(command, latestFinishUptime: deadline)
            let result = VideoCommandResult(command, reply)
            let digest = qualityHex(Data(SHA256.hash(data: reply.data)))
            emit(.init(event: "ptp.result", command: opcode, parameters: parameters, responseCode: result.responseCode,
                       responseParameters: result.responseParameters, responseWireHex: qualityHex(reply.wireResponse),
                       uptime: now, inDataBytes: result.actualBytes, inDataSHA256: digest, elapsedMilliseconds: result.elapsedMilliseconds,
                       detail: command == .qualityCurrent || command == .qualityList ? qualityHex(reply.data) : nil))
            return (result, reply)
        } catch {
            emit(.init(event: "ptp.error", command: opcode, parameters: parameters, uptime: now, detail: error.localizedDescription))
            throw error
        }
    }

    private func note(_ detail: String) {
        report.notes.append(detail)
        emit(.init(event: "probe.note", uptime: now, detail: detail))
    }
}

func qualityHex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}
