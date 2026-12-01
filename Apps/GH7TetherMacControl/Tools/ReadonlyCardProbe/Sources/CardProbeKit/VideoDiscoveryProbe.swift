import CryptoKit
import Foundation
import GH7TetherCore

public struct VideoObjectFilter: Equatable, Sendable {
    let storage: UInt32
    let format: UInt32
    let parent: UInt32?

    var parameters: [UInt32] {
        if let parent { return [storage, format, parent] }
        return [storage, format]
    }

    static func matrix(_ storage: UInt32) -> [Self] {
        let two: [UInt32] = [0, 0x300d, 0x3000, 0x3001, 0x300b, 0xb982, .max]
        let three: [(UInt32, UInt32)] = [
            (0, 0), (0, .max), (0x300d, 0), (0x300d, .max), (0x3000, 0), (0x3001, 0), (0xb982, 0)
        ]
        return two.map { .init(storage: storage, format: $0, parent: nil) } +
            three.map { .init(storage: storage, format: $0.0, parent: $0.1) }
    }
}

struct VideoStorageInfo: Encodable {
    let storageType: String
    let filesystemType: String
    let accessCapability: String
    let maximumCapacityBytes: UInt64
    let freeSpaceBytes: UInt64
    let freeSpaceImages: UInt32
    let storageDescription: String
    let volumeLabel: String

    init(_ data: Data) throws {
        func word(_ offset: Int) throws -> String { hex(UInt32(try PTPCodec.uint16(data, at: offset)), width: 4) }
        func wide(_ offset: Int) throws -> UInt64 {
            let low = try PTPCodec.uint32(data, at: offset)
            let high = try PTPCodec.uint32(data, at: offset + 4)
            return UInt64(high) << 32 | UInt64(low)
        }
        storageType = try word(0)
        filesystemType = try word(2)
        accessCapability = try word(4)
        maximumCapacityBytes = try wide(6)
        freeSpaceBytes = try wide(14)
        freeSpaceImages = try PTPCodec.uint32(data, at: 22)
        var cursor = 26
        storageDescription = try CardDataset.string(data, offset: &cursor)
        volumeLabel = try CardDataset.string(data, offset: &cursor)
    }
}

struct VideoDiscoveryObject: Encodable {
    let handle: String
    let storageID: String
    let parentObject: String
    let filename: String
    let objectFormat: String
    let compressedSize: UInt64
    let vendorParentObjectID: String?
    let width: UInt32
    let height: UInt32
    let captureDate: String
    let isFolder: Bool
    let isVideoCandidate: Bool
    let isJPGOrRW2: Bool

    init(_ handle: UInt32, data: Data, vendor: Bool = false) throws {
        self.handle = hex(handle)
        if vendor {
            // Panasonic ObjectInfoEx uses its own header, including a 64-bit object size.
            let wrapped = data.count >= 12 && (try? PTPCodec.uint16(data, at: 4)) == 2 &&
                (try? PTPCodec.uint16(data, at: 6)) == 0x9110
            let payload = wrapped ? Data(data.dropFirst(12)) : data
            guard (62...8192).contains(payload.count) else {
                throw GH7CameraError.malformed("Panasonic ObjectInfoEx 数据集大小无效。")
            }
            storageID = hex(try PTPCodec.uint32(payload, at: 0))
            vendorParentObjectID = hex(try PTPCodec.uint32(payload, at: 4))
            objectFormat = hex(UInt32(try PTPCodec.uint16(payload, at: 8)), width: 4)
            compressedSize = try (UInt64(PTPCodec.uint32(payload, at: 16)) << 32) |
                UInt64(PTPCodec.uint32(payload, at: 12))
            width = try PTPCodec.uint32(payload, at: 34)
            height = try PTPCodec.uint32(payload, at: 38)
            parentObject = hex(try PTPCodec.uint32(payload, at: 46))
            var cursor = 60
            filename = try CardDataset.string(payload, offset: &cursor)
            captureDate = try CardDataset.string(payload, offset: &cursor)
        } else {
            let object = try CardObject(handle: handle, data: data)
            storageID = object.storageID
            vendorParentObjectID = nil
            parentObject = hex(try PTPCodec.uint32(data, at: 38))
            filename = object.filename
            objectFormat = object.objectFormat
            compressedSize = UInt64(object.compressedSize)
            width = object.imagePixWidth
            height = object.imagePixHeight
            captureDate = object.captureDate
        }
        isFolder = objectFormat == "0x3001"
        let ext = (filename as NSString).pathExtension.lowercased()
        isVideoCandidate = ["mov", "mp4", "mts", "mxf", "avi", "m4v"].contains(ext) ||
            ["0x300A", "0x300B", "0x300C", "0x300D", "0xB982"].contains(objectFormat)
        isJPGOrRW2 = ["jpg", "jpeg", "rw2"].contains(ext) ||
            (ext.isEmpty && ["0x3801", "0x3800"].contains(objectFormat))
    }
}

struct VideoCommandResult: Encodable {
    let opcode: String
    let parameters: [String]
    let responseCode: String
    let responseParameters: [UInt32]
    let actualBytes: Int
    let elapsedMilliseconds: Double

    init(_ command: CardCommand, _ reply: CardReply) {
        opcode = hex(UInt32(command.wire.opcode), width: 4)
        parameters = command.wire.parameters.map { hex($0) }
        responseCode = hex(UInt32(reply.response.code), width: 4)
        responseParameters = reply.response.parameters
        actualBytes = reply.data.count
        elapsedMilliseconds = reply.milliseconds
    }
}

struct VideoHandleResult: Encodable {
    let request: VideoCommandResult
    let handles: [String]?
    let handleCount: Int?
    let parseError: String?
    var addedVersusFlat: [String]?
    var missingVersusFlat: [String]?

    init(_ request: VideoCommandResult, _ reply: CardReply) {
        self.request = request
        if reply.response.isSuccess {
            do {
                let ids = try CardDataset.identifiers(reply.data, maximum: 300_000)
                handles = ids.map { hex($0) }
                handleCount = ids.count
                parseError = nil
                return
            } catch {
                parseError = error.localizedDescription
            }
        } else { parseError = nil }
        handles = nil
        handleCount = nil
    }

    mutating func compare(to flat: [String]?) {
        guard let flat, let handles else { return }
        let baseline = Set(flat)
        let found = Set(handles)
        addedVersusFlat = handles.filter { !baseline.contains($0) }
        missingVersusFlat = flat.filter { !found.contains($0) }
    }
}

public struct VideoDiscoveryReport: Encodable {
    struct Storage: Encodable {
        let request: VideoCommandResult
        let info: VideoStorageInfo?
        let parseError: String?
        let dataPrefixHex: String?
    }

    struct Trial: Encodable {
        let countRequest: VideoCommandResult
        let objectCount: UInt32?
        var list: VideoHandleResult
    }

    struct Folder: Encodable {
        let object: VideoDiscoveryObject
        let depthFromSeed: Int
        var unfiltered: VideoHandleResult
        var videoFilter300D: VideoHandleResult
    }

    struct Inspection: Encodable {
        let request: VideoCommandResult
        let object: VideoDiscoveryObject?
        let parseError: String?
        let dataPrefixHex: String?
    }

    public let startedAt = Date()
    public let origin = "MAC_GH7_12C_READONLY_VIDEO_DISCOVERY"
    let expectedMatrixRows = 42
    var sessionOpened = false
    var model: String?
    var firmware: String?
    var storageInformation: [Storage] = []
    var matrix: [Trial] = []
    var folders: [Folder] = []
    var standardInfo: [Inspection] = []
    var vendorInfo: [Inspection] = []
    var videoCandidates: [VideoDiscoveryObject] = []
    var confirmedMOVs: [VideoDiscoveryObject] = []
    var directoryDepthLimit = 3
    var commandCount = 0
    var notes: [String] = []
    var elapsedMilliseconds: Double = 0
    public var scanComplete = false
    var cleanupStopConfirmed = false
    var cleanupMonitorOffConfirmed = false
    var physicalDrainConfirmed = false
    var requestCloseSessionConfirmed = false
    public private(set) var cleanClose = false

    mutating func confirmClose() {
        cleanClose = sessionOpened && cleanupStopConfirmed && cleanupMonitorOffConfirmed &&
            physicalDrainConfirmed && requestCloseSessionConfirmed
    }
}

@MainActor public final class VideoDiscoveryProbe {
    private let transport: any CardProbeTransport
    private let emit: (CardProbeEvent) -> Void
    private var report = VideoDiscoveryReport()
    private var byHandle: [String: VideoDiscoveryObject] = [:]
    private var inspected = Set<String>()
    private var identityConfirmed = false
    private static let storages: [UInt32] = [0x00010001, 0x00020001, .max]
    private static let folderHints: [UInt32] = [0x11000000, 0x11194000, 0x51000000]

    public init(transport: any CardProbeTransport, emit: @escaping (CardProbeEvent) -> Void) {
        self.transport = transport
        self.emit = emit
    }

    public func run() async -> VideoDiscoveryReport {
        let begin = ProcessInfo.processInfo.systemUptime
        do {
            emit(.init(event: "session.open.begin"))
            try await transport.open()
            report.sessionOpened = true
            emit(.init(event: "session.open.confirmed"))
            let device = try CameraDeviceInfo.parse(try await require(.deviceInfo).data)
            report.model = device.model
            report.firmware = device.deviceVersion
            guard device.model == "DC-GH7", device.deviceVersion == "1.8" else {
                throw GH7CameraError.unverified("探针仅接受 DC-GH7 固件 1.8。")
            }
            identityConfirmed = true
            _ = try await require(.prepare)
            _ = try await require(.stop)
            _ = try await require(.monitorOff)
            try await scan()
            report.scanComplete = true
        } catch {
            note("侦察中止：\(error.localizedDescription)")
        }

        if identityConfirmed {
            report.cleanupStopConfirmed = await cleanup(.stop)
            report.cleanupMonitorOffConfirmed = await cleanup(.monitorOff)
        }
        emit(.init(event: "cleanup.drain.beforeClose"))
        await transport.drain()
        report.physicalDrainConfirmed = true
        emit(.init(event: "cleanup.drain.confirmed"))
        do {
            try await transport.close()
            report.requestCloseSessionConfirmed = report.sessionOpened && transport.sessionClosed && transport.closeAcknowledged
        } catch { note("关闭未确认：\(error.localizedDescription)") }
        emit(.init(event: report.requestCloseSessionConfirmed ? "session.close.confirmed" : "session.close.unconfirmed"))
        report.elapsedMilliseconds = (ProcessInfo.processInfo.systemUptime - begin) * 1_000
        report.confirmClose()
        var identifiedVideos = Set<String>()
        report.videoCandidates = (report.standardInfo + report.vendorInfo).compactMap(\.object).filter {
            $0.isVideoCandidate && identifiedVideos.insert($0.handle).inserted
        }
        report.confirmedMOVs = report.videoCandidates.filter { ($0.filename as NSString).pathExtension.lowercased() == "mov" }
        return report
    }

    private func scan() async throws {
        var allHandles = [String]()
        var flatByStorage = [UInt32: [String]]()
        for storage in Self.storages {
            let info = try await send(.storageInfo(storage))
            var dataset: VideoStorageInfo?
            var parseError: String?
            if info.1.response.isSuccess {
                do { dataset = try VideoStorageInfo(info.1.data) }
                catch { parseError = error.localizedDescription }
            }
            let raw = info.1.data.isEmpty ? nil : info.1.data.prefix(1024).map { String(format: "%02x", $0) }.joined()
            report.storageInformation.append(.init(request: info.0, info: dataset, parseError: parseError, dataPrefixHex: raw))
            let first = report.matrix.count
            for filter in VideoObjectFilter.matrix(storage) {
                let count = try await send(.videoCount(filter))
                let list = try await list(filter)
                if filter.format == 0 && filter.parent == 0 { flatByStorage[storage] = list.handles }
                allHandles += list.handles ?? []
                report.matrix.append(.init(countRequest: count.0,
                    objectCount: count.1.response.isSuccess ? count.1.response.parameters.first : nil, list: list))
            }
            for i in first..<report.matrix.count {
                report.matrix[i].list.compare(to: flatByStorage[storage])
            }
        }

        allHandles += Self.folderHints.map { hex($0) }
        var work: [(VideoDiscoveryObject, Int)] = []
        for handle in allHandles {
            if let folder = try await inspect(handle), folder.isFolder { work.append((folder, 0)) }
        }

        var expanded = Set<String>()
        var index = 0
        while index < work.count {
            let (folder, depth) = work[index]
            index += 1
            guard depth < report.directoryDepthLimit, expanded.insert(folder.handle).inserted,
                  let storage = Self.number(folder.storageID), let handle = Self.number(folder.handle) else { continue }
            var all = try await list(.init(storage: storage, format: 0, parent: handle))
            var videos = try await list(.init(storage: storage, format: 0x300d, parent: handle))
            all.compare(to: flatByStorage[storage])
            videos.compare(to: flatByStorage[storage])
            report.folders.append(.init(object: folder, depthFromSeed: depth, unfiltered: all, videoFilter300D: videos))
            for child in (all.handles ?? []) + (videos.handles ?? []) {
                if let object = try await inspect(child), object.isFolder, !expanded.contains(object.handle) {
                    work.append((object, depth + 1))
                }
            }
        }
    }

    private static func number(_ value: String) -> UInt32? { UInt32(value.dropFirst(2), radix: 16) }

    private func list(_ query: VideoObjectFilter) async throws -> VideoHandleResult {
        let (result, reply) = try await send(.videoHandles(query))
        return VideoHandleResult(result, reply)
    }

    private func inspect(_ handle: String) async throws -> VideoDiscoveryObject? {
        guard inspected.insert(handle).inserted, let value = Self.number(handle) else { return byHandle[handle] }
        let (result, reply) = try await send(.info(value))
        let standard = inspection(result, reply, handle: value, keepRaw: false)
        report.standardInfo.append(standard)
        if let object = standard.object { byHandle[handle] = object }
        if standard.object.map({ !$0.isJPGOrRW2 || $0.isVideoCandidate }) ?? true {
            do {
                let (vendor, data) = try await send(.vendorInfo(value))
                report.vendorInfo.append(inspection(vendor, data, handle: value, keepRaw: true))
            } catch {
                note("只读 0x9110 \(handle) 未返回可用结果：\(error.localizedDescription)")
                await transport.drain()
            }
        }
        return standard.object
    }

    private func inspection(_ result: VideoCommandResult, _ reply: CardReply,
                            handle: UInt32, keepRaw: Bool) -> VideoDiscoveryReport.Inspection {
        var object: VideoDiscoveryObject?
        var parseError: String?
        if reply.response.isSuccess {
            do { object = try VideoDiscoveryObject(handle, data: reply.data, vendor: keepRaw) }
            catch { parseError = error.localizedDescription }
        }
        let raw = keepRaw && !reply.data.isEmpty ? reply.data.prefix(8_192).map { String(format: "%02x", $0) }.joined() : nil
        return .init(request: result, object: object, parseError: parseError, dataPrefixHex: raw)
    }

    private func cleanup(_ command: CardCommand) async -> Bool {
        await transport.drain()
        do { _ = try await require(command); return true }
        catch { note("清理未确认：\(error.localizedDescription)"); return false }
    }

    private func require(_ command: CardCommand) async throws -> CardReply {
        let (_, reply) = try await send(command)
        guard reply.response.isSuccess else { throw GH7CameraError.responseCode(reply.response.code) }
        return reply
    }

    private func send(_ command: CardCommand) async throws -> (VideoCommandResult, CardReply) {
        let opcode = hex(UInt32(command.wire.opcode), width: 4)
        let parameters = command.wire.parameters.map { hex($0) }
        let began = ProcessInfo.processInfo.systemUptime
        emit(.init(event: "ptp.submit", command: opcode, parameters: parameters))
        report.commandCount += 1
        do {
            let reply = try await transport.request(command)
            let result = VideoCommandResult(command, reply)
            emit(.init(event: "ptp.result", command: opcode, parameters: parameters, responseCode: result.responseCode,
                responseParameters: result.responseParameters,
                responseWireHex: reply.wireResponse.map { String(format: "%02x", $0) }.joined(),
                inDataBytes: result.actualBytes, inDataSHA256: SHA256.hash(data: reply.data).map {
                    String(format: "%02x", $0)
                }.joined(), elapsedMilliseconds: result.elapsedMilliseconds))
            return (result, reply)
        } catch {
            emit(.init(event: "ptp.error", command: opcode, parameters: parameters,
                       elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1_000,
                       detail: error.localizedDescription))
            throw error
        }
    }

    private func note(_ message: String) {
        report.notes.append(message)
        emit(.init(event: "probe.note", detail: message))
    }
}
