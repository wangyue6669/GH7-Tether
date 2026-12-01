import CryptoKit
import Foundation
import GH7TetherCore

public struct MOVProbeBaseline: Codable {
    let reportSHA256: String
    public let handles: [UInt32]
}

struct MOVQualitySnapshot: Encodable {
    struct Tag: Encodable {
        let tag: String
        let bytes: Int
        let value: UInt16?
        let valuePrefixHex: String
        let valueHex: String
    }

    struct Detail: Encodable {
        let id: UInt16
        let framesPerSecond: Double
        let progressive: Bool
        let pixelsCode: UInt16
        let size: String?
        let compressionBits: String
        let chroma: String?
        let bitDepth: Int?
        let groupOfPictures: String?
        let codecProfile: String?
        let bitrateMbps: UInt16
        let vfr: UInt16
        let hlg: UInt16
        let slowAndQuick: UInt16
        let ssd: UInt16
        let sd: UInt16
        let cfexpress: UInt16
        let rawEntryHex: String

        init(_ data: Data, at start: Int, format: UInt16?) throws {
            func u16(_ offset: Int) throws -> UInt16 { try PTPCodec.uint16(data, at: start + offset) }
            id = try u16(0)
            let frames = try PTPCodec.uint32(data, at: start + 2)
            framesPerSecond = Double(frames & 0x7fff_ffff) / 100
            progressive = frames & 0x8000_0000 != 0
            pixelsCode = try u16(6)
            let sizes = ["5952×3968", "5376×3584", "5888×3312", "4096×2160", "3840×2160",
                "4992×3744", "3328×2496", "3840×2160", "1920×1080", "1280×720", "800×480", "640×480",
                "320×240", "4992×3744", "5760×4320", "5728×3024", "4352×3264", "4096×2160",
                "3680×2760", "3536×2656", "5888×3312", "4128×2176", "5760×4320", "5728×3024",
                "4352×3264", "5952×3136", "3328×2496", "4128×2176", "5776×3056", "3840×2560",
                "6000×4000", "5952×2512", "4096×1728", "8064×5376", "8128×4288", "7680×4320",
                "7200×4800", "4736×3552", "5760×3040", "3840×2880", "4800×3600", "8128×5418",
                "8128×4302", "7232×4820", "4752×3568", "5088×3392", "4800×3600", "6432×4288"]
            size = sizes.indices.contains(Int(pixelsCode)) ? sizes[Int(pixelsCode)] : nil
            let bits = try u16(8)
            compressionBits = hex(UInt32(bits), width: 4)
            if format == 6 {
                // GH7 code 6 rows correlate with Panasonic's four ProRes / ProRes RAW profiles.
                codecProfile = [0x1140: "Apple ProRes 422 HQ", 0x1150: "Apple ProRes 422",
                                0x2220: "Apple ProRes RAW HQ", 0x2230: "Apple ProRes RAW"][bits]
                let is422 = bits == 0x1140 || bits == 0x1150
                chroma = is422 ? "4:2:2" : nil
                bitDepth = is422 ? 10 : nil
                groupOfPictures = nil
            } else {
                codecProfile = nil
                chroma = bits & 0x1000 == 0 ? "4:2:0" : "4:2:2"
                bitDepth = bits & 0x0100 == 0 ? 8 : 10
                groupOfPictures = bits & 0x0010 == 0 ? "ALL-I" : "LongGOP"
            }
            bitrateMbps = try u16(10)
            vfr = try u16(12)
            hlg = try u16(14)
            slowAndQuick = try u16(16)
            ssd = try u16(18)
            sd = try u16(20)
            cfexpress = try u16(22)
            rawEntryHex = MOVQualitySnapshot.prefix(Data(data.dropFirst(start).prefix(24)), count: 24)
        }
    }

    let tags: [Tag]
    let currentQualityID: UInt16?
    let currentFormatCode: UInt16?
    let tableCurrentQualityID: UInt16?
    let selectedDetail: Detail?
    let details: [Detail]
    let rawHex: String
    let parseError: String?

    init(_ data: Data) throws {
        guard data.count <= 262_144 else { throw GH7CameraError.malformed("影片配置超过安全长度。") }
        rawHex = Self.prefix(data, count: data.count)
        var offset = 0
        var rows = [Tag]()
        var seen = Set<UInt32>()
        var quality: UInt16?
        var format: UInt16?
        var table: Data?
        var malformed: String?
        while offset < data.count {
            guard data.count - offset >= 8 else { malformed = "子标签头部截断。"; break }
            let tag = try PTPCodec.uint32(data, at: offset)
            let bytes = Int(try PTPCodec.uint32(data, at: offset + 4))
            offset += 8
            guard bytes <= data.count - offset else { malformed = "子标签载荷截断：\(hex(tag))"; break }
            guard seen.insert(tag).inserted else { malformed = "影片配置子标签重复：\(hex(tag))"; break }
            let value = bytes == 2 ? try PTPCodec.uint16(data, at: offset) : nil
            let payload = Data(data.dropFirst(offset).prefix(bytes))
            rows.append(.init(tag: hex(tag), bytes: bytes, value: value,
                valuePrefixHex: Self.prefix(payload, count: 64), valueHex: Self.prefix(payload, count: bytes)))
            if tag == 0x06000013 { quality = value }
            if tag == 0x06000014 { format = value }
            if tag == 0x0600001a { table = payload }
            offset += bytes
        }
        tags = rows
        currentQualityID = quality
        currentFormatCode = format
        let decoded = try table.flatMap { try Self.decodeTable($0, format: format) }
        tableCurrentQualityID = decoded?.0
        let entries = decoded?.1 ?? []
        details = entries
        let selected = quality ?? decoded?.0
        selectedDetail = entries.first { $0.id == selected }
        parseError = malformed ?? (table != nil && decoded == nil ? "未识别影片详情表布局。" : nil)
    }

    private static func decodeTable(_ data: Data, format: UInt16?) throws -> (UInt16, [Detail])? {
        for base in [0, 90] where data.count >= base + 6 {
            let count = Int(try PTPCodec.uint16(data, at: base))
            let stride = Int(try PTPCodec.uint16(data, at: base + 2))
            let selection = try PTPCodec.uint16(data, at: base + 4)
            guard (1...512).contains(count), (24...512).contains(stride),
                  base + 6 + count * stride == data.count else { continue }
            return (selection, try (0..<count).map { try Detail(data, at: base + 6 + $0 * stride, format: format) })
        }
        return nil
    }

    static func prefix(_ data: Data, count: Int) -> String {
        data.prefix(count).map { String(format: "%02x", $0) }.joined()
    }
}

public struct MOVHiddenDoorsReport: Encodable {
    struct Trial: Encodable {
        let request: VideoCommandResult
        var objectCount: UInt32?
        var ids: [String]?
        var addedVersus12C: [String]?
        var missingVersus12C: [String]?
        var metadata: VideoDiscoveryObject?
        var parseError: String?
        var dataPrefixHex: String?
        var payloadLeadingUInt32: UInt32?
        var MOVFilenameHints: [String]?
    }

    let startedAt = Date()
    let origin = "MAC_GH7_12D_READONLY_MOV_HIDDEN_DOORS"
    let card1Baseline: MOVProbeBaseline
    var model: String?
    var firmware: String?
    var door1: [Trial] = []
    var vendorPreparation: [Trial] = []
    var door2: [Trial] = []
    var door3: [Trial] = []
    var door4: Trial?
    var movieConfiguration: MOVQualitySnapshot?
    var confirmedMOVs: [VideoDiscoveryObject] = []
    var confirmedDirectories: [VideoDiscoveryObject] = []
    var notes: [String] = []
    var commandCount = 0
    var elapsedMilliseconds = 0.0
    var sessionOpened = false
    var cleanupStop: Trial?
    var cleanupMonitorOff: Trial?
    var physicalDrainConfirmed = false
    var requestCloseSessionConfirmed = false
    public var cleanClose = false
    public var scanComplete = false
}

@MainActor public final class MOVHiddenDoorsProbe {
    private let transport: any CardProbeTransport
    private let emit: (CardProbeEvent) -> Void
    private let baseline: Set<UInt32>
    private var report: MOVHiddenDoorsReport
    private var inspected = Set<UInt32>()
    private var foundMOVs = Set<String>()
    private var foundDirectories = Set<String>()
    private static let card1: UInt32 = 0x00010001
    private static let guesses: [UInt32] = [
        0x1A195259, 0x1A195266, 0x1A195267, 0x1A195268, 0x1A195269, 0x1A19526A, 0x1A194001, 0x1A190001,
        0x11190000, 0x11198000, 0x1119C000, 0x11000001
    ]

    public init(transport: any CardProbeTransport, baseline: MOVProbeBaseline, emit: @escaping (CardProbeEvent) -> Void) {
        self.transport = transport
        self.emit = emit
        self.baseline = Set(baseline.handles)
        self.report = MOVHiddenDoorsReport(card1Baseline: baseline)
    }

    public func run() async -> MOVHiddenDoorsReport {
        let began = ProcessInfo.processInfo.systemUptime
        var confirmedIdentity = false
        do {
            emit(.init(event: "session.open.begin"))
            try await transport.open()
            report.sessionOpened = true
            emit(.init(event: "session.open.confirmed"))
            let (_, reply) = try await send(.deviceInfo)
            guard reply.response.isSuccess else { throw GH7CameraError.responseCode(reply.response.code) }
            let info = try CameraDeviceInfo.parse(reply.data)
            report.model = info.model
            report.firmware = info.deviceVersion
            guard info.model == "DC-GH7", info.deviceVersion == "1.8" else {
                throw GH7CameraError.unverified("探针仅接受 DC-GH7 固件 1.8。")
            }
            confirmedIdentity = true
            try await scan()
            report.scanComplete = true
        } catch { note("本轮侦察未完成：\(error.localizedDescription)") }

        if confirmedIdentity {
            report.cleanupStop = await cleanup(.stop)
            report.cleanupMonitorOff = await cleanup(.monitorOff)
        }
        emit(.init(event: "cleanup.drain.beforeClose"))
        await transport.drain()
        report.physicalDrainConfirmed = true
        emit(.init(event: "cleanup.drain.confirmed"))
        do {
            try await transport.close()
            report.requestCloseSessionConfirmed = report.sessionOpened && transport.sessionClosed && transport.closeAcknowledged
        } catch { note("关闭未确认：\(error.localizedDescription)") }
        report.cleanClose = report.cleanupStop?.request.responseCode == "0x2001" &&
            report.cleanupMonitorOff?.request.responseCode == "0x2001" &&
            report.physicalDrainConfirmed && report.requestCloseSessionConfirmed
        emit(.init(event: report.requestCloseSessionConfirmed ? "session.close.confirmed" : "session.close.unconfirmed"))
        report.elapsedMilliseconds = (ProcessInfo.processInfo.systemUptime - began) * 1_000
        return report
    }

    private func scan() async throws {
        let card1 = Self.card1
        var candidates = [UInt32]()
        report.door1.append(try await trial(.standardIDs))
        let counts: [(UInt32, UInt32)] = [(card1, 0), (card1, 0x300d), (.max, 0)]
        for (storage, format) in counts {
            report.door1.append(try await trial(.videoCount(.init(storage: storage, format: format, parent: nil))))
        }
        for format: UInt32 in [0, 0x300d] {
            let result = try await trial(.videoHandles(.init(storage: card1, format: format, parent: nil)))
            report.door1.append(result)
            candidates += numbers(format == 0 ? result.addedVersus12C : result.ids)
        }

        for command: CardCommand in [.prepare, .stop, .monitorOff] {
            report.vendorPreparation.append(try await trial(command))
        }
        for format: UInt32 in [0x3800, 0x3812] {
            let filter = VideoObjectFilter(storage: card1, format: format, parent: nil)
            report.door2.append(try await trial(.videoCount(filter)))
            let result = try await trial(.videoHandles(filter))
            report.door2.append(result)
            candidates += numbers(result.addedVersus12C)
        }
        var childCandidates = [UInt32]()
        for handle in Self.guesses + candidates {
            guard inspected.insert(handle).inserted else { continue }
            if try await inspect(handle) {
                let result = try await trial(.videoHandles(.init(storage: card1, format: 0, parent: handle)))
                report.door2.append(result)
                childCandidates += numbers(result.addedVersus12C)
            }
        }
        for handle in childCandidates where inspected.insert(handle).inserted {
            _ = try await inspect(handle)
        }
        report.door2.append(try await trial(.vendorInfo(0x12345678)))

        for command: CardCommand in [.galleryCount(zeroParameters: false), .galleryCount(zeroParameters: true),
            .filesystemManifest(zeroParameter: false), .filesystemManifest(zeroParameter: true), .streamInfo] {
            report.door3.append(try await trial(command))
        }

        let (result, reply) = try await send(.movieConfiguration)
        report.door4 = MOVHiddenDoorsReport.Trial(request: result,
            dataPrefixHex: MOVQualitySnapshot.prefix(reply.data, count: 64))
        if reply.response.isSuccess {
            do { report.movieConfiguration = try MOVQualitySnapshot(reply.data) }
            catch { report.door4?.parseError = error.localizedDescription }
        }
    }

    private func numbers(_ ids: [String]?) -> [UInt32] {
        (ids ?? []).compactMap { UInt32($0.dropFirst(2), radix: 16) }
    }

    private func inspect(_ handle: UInt32) async throws -> Bool {
        let standard = try await trial(.info(handle))
        report.door2.append(standard)
        let vendor = try await trial(.vendorInfo(handle))
        report.door2.append(vendor)
        return standard.metadata?.isFolder == true || vendor.metadata?.isFolder == true
    }

    private func trial(_ command: CardCommand) async throws -> MOVHiddenDoorsReport.Trial {
        let (result, reply) = try await send(command)
        var trial = MOVHiddenDoorsReport.Trial(request: result)
        guard reply.response.isSuccess else { return trial }
        do {
            switch command {
            case .standardIDs, .videoHandles:
                let values = try CardDataset.identifiers(reply.data, maximum: 300_000)
                trial.ids = values.map { hex($0) }
                trial.objectCount = UInt32(values.count)
                if case .videoHandles = command {
                    let current = Set(values)
                    trial.addedVersus12C = values.filter { !baseline.contains($0) }.map { hex($0) }
                    trial.missingVersus12C = baseline.subtracting(current).sorted().map { hex($0) }
                }
            case .videoCount: trial.objectCount = reply.response.parameters.first
            case .info(let handle): trial.metadata = try VideoDiscoveryObject(handle, data: reply.data)
            case .vendorInfo(let handle):
                trial.dataPrefixHex = MOVQualitySnapshot.prefix(reply.data, count: 64)
                trial.metadata = try VideoDiscoveryObject(handle, data: reply.data, vendor: true)
            case .galleryCount, .filesystemManifest, .streamInfo:
                trial.dataPrefixHex = MOVQualitySnapshot.prefix(reply.data, count: 64)
                trial.payloadLeadingUInt32 = try? PTPCodec.uint32(reply.data, at: 0)
                if case .galleryCount = command {
                    trial.objectCount = reply.response.parameters.first ??
                        (reply.data.count == 4 ? trial.payloadLeadingUInt32 : nil)
                }
                trial.MOVFilenameHints = Self.filenameHints(reply.data)
            default: break
            }
        } catch { trial.parseError = error.localizedDescription }
        if let object = trial.metadata {
            if object.isFolder, foundDirectories.insert(object.handle).inserted { report.confirmedDirectories.append(object) }
            if (object.filename as NSString).pathExtension.lowercased() == "mov",
               foundMOVs.insert(object.handle).inserted { report.confirmedMOVs.append(object) }
        }
        return trial
    }

    private static func filenameHints(_ data: Data) -> [String] {
        let prefix = Data(data.prefix(1_048_576))
        let ascii = String(decoding: prefix, as: UTF8.self)
        let utf16 = String(data: prefix, encoding: .utf16LittleEndian) ?? ""
        let regex = try? NSRegularExpression(pattern: #"[A-Za-z0-9_-]{1,128}\.mov\b"#, options: .caseInsensitive)
        let matches = [ascii, utf16].flatMap { text in
            let full = NSRange(text.startIndex..., in: text)
            return (regex?.matches(in: text, range: full) ?? []).compactMap { match in
                Range(match.range, in: text).map { String(text[$0]) }
            }
        }
        return Set(matches).sorted()
    }

    private func send(_ command: CardCommand) async throws -> (VideoCommandResult, CardReply) {
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let parameters = command.wire.parameters.map { hex($0) }
        emit(.init(event: "ptp.submit", command: opcode, parameters: parameters))
        report.commandCount += 1
        do {
            let reply = try await transport.request(command)
            let result = VideoCommandResult(command, reply)
            emit(.init(event: "ptp.result", command: opcode, parameters: parameters, responseCode: result.responseCode,
                responseParameters: result.responseParameters,
                responseWireHex: MOVQualitySnapshot.prefix(reply.wireResponse, count: 32),
                inDataBytes: reply.data.count,
                inDataSHA256: SHA256.hash(data: reply.data).map { String(format: "%02x", $0) }.joined(),
                elapsedMilliseconds: reply.milliseconds))
            return (result, reply)
        } catch {
            emit(.init(event: "ptp.error", command: opcode, parameters: parameters, detail: error.localizedDescription))
            throw error
        }
    }

    private func cleanup(_ command: CardCommand) async -> MOVHiddenDoorsReport.Trial? {
        await transport.drain()
        do { return try await trial(command) }
        catch { note("清理请求失败：\(error.localizedDescription)"); return nil }
    }

    private func note(_ message: String) {
        report.notes.append(message)
        emit(.init(event: "probe.note", detail: message))
    }
}
