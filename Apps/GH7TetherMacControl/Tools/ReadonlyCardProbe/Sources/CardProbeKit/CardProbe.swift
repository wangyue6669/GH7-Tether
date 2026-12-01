import CryptoKit
import Foundation
import GH7TetherCore
import ImageIO

@MainActor public protocol CardProbeTransport: AnyObject {
    var mediaFilesCount: Int? { get }
    var sessionClosed: Bool { get }
    var closeAcknowledged: Bool { get }
    func open() async throws
    func request(_ command: CardCommand) async throws -> CardReply
    func request(_ command: CardCommand, latestFinishUptime: Double?) async throws -> CardReply
    func drain() async
    func close() async throws
}

public extension CardProbeTransport {
    var closeAcknowledged: Bool { sessionClosed }
    func request(_ command: CardCommand, latestFinishUptime: Double?) async throws -> CardReply {
        if let latestFinishUptime, ProcessInfo.processInfo.systemUptime >= latestFinishUptime {
            throw GH7CameraError.timeout
        }
        return try await request(command)
    }
}

public struct CardProbeEvent: Encodable {
    public let timestamp = Date()
    public let event: String
    public var command: String?
    public var parameters: [String]?
    public var responseCode: String?
    public var responseParameters: [UInt32]?
    public var responseWireHex: String?
    public var outDataHex: String?
    public var uptime: Double?
    public var inDataBytes: Int?
    public var inDataSHA256: String?
    public var elapsedMilliseconds: Double?
    public var detail: String?
}

public struct CardProbeReport: Encodable {
    public struct StorageTrial: Encodable {
        public let storageId: String
        public let responseCode: String
        public let objectCount: UInt32?
        public let elapsedMilliseconds: Double
    }

    public struct ThumbTrial: Encodable {
        public let kind: String
        public let handle: String
        public let responseCode: String?
        public let advertisedBytes: UInt32
        public let actualBytes: Int?
        public let startsFFD8: Bool?
        public let jpegDecoded: Bool?
        public let elapsedMilliseconds: Double?
        public let error: String?
    }

    public struct BlockTrial: Encodable {
        public let opcode: String
        public let requestedBytes: UInt32
        public let offset: UInt64 = 0
        public let responseCode: String?
        public let actualBytes: Int?
        public let elapsedMilliseconds: Double?
        public let throughputMBps: Double?
        public let error: String?
    }

    public struct PreviewFrame: Encodable {
        public let index: Int
        public let responseCode: String
        public let decoded: Bool
        public let width: Int?
        public let height: Int?
        public let elapsedMilliseconds: Double
    }

    public let origin = "MAC_GH7_12A_READONLY_CARD_PROBE"
    public let startedAt = Date()
    public var status = "running"
    public var model: String?
    public var firmware: String?
    public var redactedSerial: String?
    public var mediaFilesCount: Int?
    public var mediaFilesAvailable = false
    public var standardStorageIDs: [String] = []
    public var vendorStorageIDs: [String] = []
    public var storageTrials: [StorageTrial] = []
    public var selectedStorageId: String?
    public var handleCount: Int?
    public var latestHandles: [String] = []
    public var latestObjects: [CardObject] = []
    public var thumbnails: [ThumbTrial] = []
    public var partialHandle: String?
    public var partialFilename: String?
    public var partialTrials: [BlockTrial] = []
    public var vendorPartialTrial: BlockTrial?
    public var partialReturnedBytes = 0
    public var previewFrames: [PreviewFrame] = []
    public var liveViewRestored = false
    public var cleanupStopConfirmed = false
    public var cleanupMonitorOffConfirmed = false
    public var physicalDrainConfirmed = false
    public var sessionOpened = false
    public var sessionClosed = false
    public var elapsedMilliseconds = 0.0
    public var notes: [String] = []
}

@MainActor public final class CardProbe {
    private let transport: any CardProbeTransport
    private let emit: (CardProbeEvent) -> Void
    private let firstFrameDelay: () async throws -> Void
    private var report = CardProbeReport()
    private var identityConfirmed = false

    public init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void) {
        self.transport = transport
        self.emit = emit
        self.firstFrameDelay = { try await Task.sleep(for: .milliseconds(426)) }
    }

    init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void,
         firstFrameDelay: @escaping () async throws -> Void) {
        self.transport = transport
        self.emit = emit
        self.firstFrameDelay = firstFrameDelay
    }

    public func run() async -> CardProbeReport {
        let began = ProcessInfo.processInfo.systemUptime
        var prepared = false
        do {
            emit(.init(event: "session.open.begin"))
            try await transport.open()
            report.sessionOpened = true
            emit(.init(event: "session.open.confirmed"))
            let identity = try CameraDeviceInfo.parse(try await success(.deviceInfo).data)
            report.model = identity.model
            report.firmware = identity.deviceVersion
            report.redactedSerial = identity.redactedSerialNumber
            guard identity.model == "DC-GH7", identity.deviceVersion == "1.8" else {
                throw GH7CameraError.unverified("探针仅接受 DC-GH7 固件 1.8。")
            }
            identityConfirmed = true
            _ = try await success(.prepare)
            _ = try await success(.stop)
            _ = try await success(.monitorOff)
            prepared = true
            report.mediaFilesCount = transport.mediaFilesCount
            report.mediaFilesAvailable = report.mediaFilesCount != nil
            try await readCard()
        } catch {
            note("读卡流程中止：\(error.localizedDescription)")
        }
        if prepared {
            await transport.drain()
            do { try await restorePreview() }
            catch { note("恢复取景失败：\(error.localizedDescription)") }
        }

        // A logical timeout never gives permission to submit over the physical SDK request.
        emit(.init(event: "cleanup.drain.beforeStop"))
        await transport.drain()
        if identityConfirmed {
            report.cleanupStopConfirmed = await confirmCleanup(.stop)
            report.cleanupMonitorOffConfirmed = await confirmCleanup(.monitorOff)
        }
        emit(.init(event: "cleanup.drain.beforeClose"))
        await transport.drain()
        report.physicalDrainConfirmed = true
        emit(.init(event: "cleanup.drain.confirmed"))
        do { try await transport.close() }
        catch { note("关闭会话失败：\(error.localizedDescription)") }
        report.sessionClosed = transport.sessionClosed
        emit(.init(event: report.sessionClosed ? "session.close.confirmed" : "session.close.unconfirmed"))
        report.elapsedMilliseconds = (ProcessInfo.processInfo.systemUptime - began) * 1_000
        if report.liveViewRestored && report.cleanupStopConfirmed &&
            report.cleanupMonitorOffConfirmed && report.sessionClosed {
            report.status = report.notes.isEmpty ? "completed" : "completed_with_limits"
        } else {
            report.status = "incomplete"
        }
        return report
    }

    private func readCard() async throws {
        let standard = try await storageIDs(.standardIDs)
        let vendor = try await storageIDs(.vendorIDs)
        report.standardStorageIDs = standard.map { hex($0) }
        report.vendorStorageIDs = vendor.map { hex($0) }
        var selected: UInt32?
        for candidate in CardDataset.storageCandidates(vendor: vendor, standard: standard) {
            let reply = try await send(.count(candidate))
            let count = reply.response.isSuccess ? reply.response.parameters.first : nil
            report.storageTrials.append(.init(storageId: hex(candidate), responseCode: responseCode(reply),
                                              objectCount: count, elapsedMilliseconds: reply.milliseconds))
            if selected == nil, let count, count > 0 { selected = candidate }
        }
        guard let selected else {
            note("没有 0x1006 确认且含对象的候选卡槽。")
            return
        }
        report.selectedStorageId = hex(selected)
        let handles = try CardDataset.identifiers(try await success(.handles(selected)).data, maximum: 300_000)
        report.handleCount = handles.count
        let latest = Array(handles.suffix(10).reversed())
        report.latestHandles = latest.map { hex($0) }
        var objects: [(handle: UInt32, info: CardObject)] = []
        for handle in latest {
            let reply = try await send(.info(handle))
            guard reply.response.isSuccess else {
                note("句柄 \(hex(handle)) 的 GetObjectInfo 返回 \(responseCode(reply))。")
                continue
            }
            do {
                let info = try CardObject(handle: handle, data: reply.data)
                objects.append((handle, info))
                report.latestObjects.append(info)
            } catch {
                note("句柄 \(hex(handle)) 元数据无法解析：\(error.localizedDescription)")
            }
        }

        let photo = objects.first { $0.info.objectFormat == "0x3801" } ?? objects.first { $0.info.mediaKind == "photo" }
        let video = objects.first { $0.info.mediaKind == "video" }
        for (kind, item) in [("photo", photo), ("video", video)] {
            if let item { report.thumbnails.append(await thumbnail(kind: kind, handle: item.handle, info: item.info)) }
            else { note("最近句柄中没有可用于 \(kind) 缩略图测试的对象。") }
        }

        let files = objects.filter { $0.info.mediaKind != "association" && $0.info.compressedSize > 0 }
        let large = files.filter { $0.info.compressedSize >= 4 * 1024 * 1024 }
        let target = large.first { $0.info.mediaKind == "video" } ??
            large.first { $0.info.mediaKind == "photo" } ??
            files.max { $0.info.compressedSize < $1.info.compressedSize }
        guard let target else {
            note("没有已解析且非空的文件可供分块试读。")
            return
        }
        report.partialHandle = target.info.handle
        report.partialFilename = target.info.filename
        for tier in PartialTier.allCases {
            let trial = await block(.partial(target.handle, tier))
            report.partialTrials.append(trial)
            if trial.error != nil || trial.responseCode != "0x2001" || (trial.actualBytes ?? 0) == 0 {
                note("0x101B 在 \(tier.rawValue) 字节档停止递增。")
                break
            }
        }
        await transport.drain()
        if report.partialReturnedBytes <= 6 * 1024 * 1024 - 65_536 {
            let trial = await block(.partial64(target.handle))
            report.vendorPartialTrial = trial
            if trial.error != nil || trial.responseCode != "0x2001" || (trial.actualBytes ?? 0) == 0 {
                note("0x9112 的 64 KiB 试读未取得有效数据。")
            }
        } else {
            note("实际返回数据达到读取预算，跳过 0x9112。")
        }
        await transport.drain()
    }

    private func storageIDs(_ command: CardCommand) async throws -> [UInt32] {
        let reply = try await send(command)
        guard reply.response.isSuccess else {
            note("\(hex(UInt32(command.wire.opcode), width: 4)) 存储枚举返回 \(responseCode(reply))，继续候选卡槽探活。")
            return []
        }
        do { return try CardDataset.identifiers(reply.data, maximum: 32) }
        catch { note(error.localizedDescription); return [] }
    }

    private func thumbnail(kind: String, handle: UInt32, info: CardObject) async -> CardProbeReport.ThumbTrial {
        let began = ProcessInfo.processInfo.systemUptime
        do {
            let reply = try await send(.thumb(handle))
            let marker = reply.data.starts(with: [0xff, 0xd8])
            let decoded = marker && decodeJPEG(reply.data) != nil
            if !reply.response.isSuccess || !decoded { note("\(kind) 缩略图未取得可解码 JPEG。") }
            return .init(kind: kind, handle: hex(handle), responseCode: responseCode(reply),
                         advertisedBytes: info.thumbCompressedSize, actualBytes: reply.data.count,
                         startsFFD8: marker, jpegDecoded: decoded, elapsedMilliseconds: reply.milliseconds, error: nil)
        } catch {
            let elapsed = (ProcessInfo.processInfo.systemUptime - began) * 1_000
            note("\(kind) 缩略图请求失败：\(error.localizedDescription)")
            await transport.drain()
            return .init(kind: kind, handle: hex(handle), responseCode: nil,
                         advertisedBytes: info.thumbCompressedSize, actualBytes: nil,
                         startsFFD8: nil, jpegDecoded: nil, elapsedMilliseconds: elapsed, error: error.localizedDescription)
        }
    }

    private func block(_ command: CardCommand) async -> CardProbeReport.BlockTrial {
        let budget = command.byteBudget ?? 0
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let began = ProcessInfo.processInfo.systemUptime
        do {
            let reply = try await send(command)
            report.partialReturnedBytes += reply.data.count
            let invalid = reply.data.count > Int(budget) ? "返回量超过请求预算。" : nil
            return .init(opcode: opcode, requestedBytes: budget, responseCode: responseCode(reply),
                         actualBytes: reply.data.count, elapsedMilliseconds: reply.milliseconds,
                         throughputMBps: reply.response.isSuccess && reply.milliseconds > 0
                             ? Double(reply.data.count) / (reply.milliseconds * 1_000) : nil,
                         error: invalid)
        } catch {
            return .init(opcode: opcode, requestedBytes: budget, responseCode: nil, actualBytes: nil,
                         elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1_000,
                         throughputMBps: nil, error: error.localizedDescription)
        }
    }

    private func restorePreview() async throws {
        _ = try await success(.resume)
        try await firstFrameDelay()
        for index in 1...3 {
            let reply = try await send(.frame)
            let image = reply.response.isSuccess
                ? LiveViewFrameParser.inspect(reply.data).frame.flatMap { decodeJPEG($0.imageData) }
                : nil
            report.previewFrames.append(.init(index: index, responseCode: responseCode(reply),
                                              decoded: image != nil, width: image?.width, height: image?.height,
                                              elapsedMilliseconds: reply.milliseconds))
        }
        report.liveViewRestored = report.previewFrames.count == 3 && report.previewFrames.allSatisfy(\.decoded)
        if !report.liveViewRestored { note("恢复后未能连续解码全部三帧。") }
    }

    private func decodeJPEG(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func confirmCleanup(_ command: CardCommand) async -> Bool {
        await transport.drain()
        do { return try await success(command).response.isSuccess }
        catch { note("清理 \(command) 未确认：\(error.localizedDescription)"); return false }
    }

    private func responseCode(_ reply: CardReply) -> String { hex(UInt32(reply.response.code), width: 4) }

    private func success(_ command: CardCommand) async throws -> CardReply {
        let reply = try await send(command)
        guard reply.response.isSuccess else { throw GH7CameraError.responseCode(reply.response.code) }
        return reply
    }

    private func note(_ detail: String) {
        report.notes.append(detail)
        emit(.init(event: "probe.note", detail: detail))
    }

    private func send(_ command: CardCommand) async throws -> CardReply {
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let parameters = command.wire.parameters.map { hex($0) }
        emit(.init(event: "ptp.submit", command: opcode, parameters: parameters))
        do {
            let reply = try await transport.request(command)
            emit(.init(event: "ptp.result", command: opcode, parameters: parameters, responseCode: responseCode(reply),
                       responseParameters: reply.response.parameters,
                       responseWireHex: reply.wireResponse.map { String(format: "%02x", $0) }.joined(),
                       inDataBytes: reply.data.count, inDataSHA256: SHA256.hash(data: reply.data).map {
                           String(format: "%02x", $0)
                       }.joined(), elapsedMilliseconds: reply.milliseconds))
            return reply
        } catch {
            emit(.init(event: "ptp.error", command: opcode, parameters: parameters, detail: error.localizedDescription))
            throw error
        }
    }
}
