import CoreGraphics
import Foundation
import ImageIO

public enum GH7CardCommand {
    case storageIDs, count(UInt32), handles(UInt32), info(UInt32), thumb(UInt32)
    case block(UInt32, UInt64, UInt32, wide: Bool)

    public var recipe: GH7CommandRecipe {
        let operation: (UInt16, [UInt32])
        switch self {
        case .storageIDs: operation = (0x1004, [])
        case .count(let storage): operation = (0x1006, [storage, 0, 0])
        case .handles(let storage): operation = (0x1007, [storage, 0, 0])
        case .info(let handle): operation = (0x1008, [handle])
        case .thumb(let handle): operation = (0x100a, [handle])
        case let .block(handle, offset, count, wide):
            let low = UInt32(truncatingIfNeeded: offset)
            if wide || offset > UInt64(UInt32.max) {
                operation = (0x9112, [handle, low, UInt32(offset >> 32), count])
            } else {
                operation = (0x101b, [handle, low, count])
            }
        }
        return GH7CommandRecipe(opcode: operation.0, parameters: operation.1, isReadOnly: true)
    }

    public static let blockBytes: UInt32 = 2_097_152

    public static func identifiers(_ data: Data, limit: Int) throws -> [UInt32] {
        let count = Int(try PTPCodec.uint32(data, at: 0))
        guard count <= limit, data.count == 4 + 4 * count else {
            throw GH7CameraError.malformed("存储卡 PTP 标识符列表长度不符。")
        }
        return data.withUnsafeBytes { buffer in
            (0..<count).map {
                UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: 4 + 4 * $0, as: UInt32.self))
            }
        }
    }

    public static func candidates(_ ids: [UInt32]) -> [UInt32] {
        var seen = Set<UInt32>()
        return (ids.filter { $0 != .max } + ids.filter { $0 != .max }.map { $0 + 1 } +
            [0x00010001, 0x00020001, .max]).filter { seen.insert($0).inserted }
    }
}

public enum GH7CardMediaKind: String, Sendable {
    case jpeg = "JPG", raw = "RAW", movie = "MOV", other
}

public struct GH7FlowMediaPolicy: Equatable, Sendable {
    public enum Source: Hashable, Sendable { case proxy, card, flow }

    public let isFlowMode: Bool

    public init(isFlowMode: Bool) { self.isFlowMode = isFlowMode }

    public var allowsProxy: Bool { !isFlowMode }
    public var defaultSource: Source { isFlowMode ? .flow : .proxy }
    public var sources: [Source] { isFlowMode ? [.card, .flow] : [.proxy, .card, .flow] }

    public func resolve(_ source: Source) -> Source {
        source == .proxy && !allowsProxy ? defaultSource : source
    }

    public var noExposedVideoNotice: String {
        if isFlowMode {
            return "当前相机卡列表没有可直接浏览的视频。此连接录制的 MOV 可在「Flow 带声回放」中查看。"
        }
        return GH7CardMediaFilter.noExposedVideoNotice
    }

    public var noExposedVideoAction: String { isFlowMode ? "查看 Flow 带声回放" : "查看场记代理" }
}

public enum GH7CardMediaFilter: String, CaseIterable, Sendable {
    case all = "全部", video = "视频", photo = "照片"

    public static let noExposedVideoNotice = "未检测到相机暴露的视频文件。GH7 在 USB 联机模式下仅暴露 MP4，不暴露 MOV；回看 MOV 请查看「场记代理」或将相机切至 PC(Storage) 读卡器模式。"

    public func showsNoVideoNotice(in objects: [GH7CardMediaObject]) -> Bool {
        self != .photo && objects.contains { Self.photo.includes($0.kind) }
            && !objects.contains { $0.kind == .movie }
    }

    public func includes(_ kind: GH7CardMediaKind) -> Bool {
        switch self {
        case .all: return kind != .other
        case .video: return kind == .movie
        case .photo: return kind == .jpeg || kind == .raw
        }
    }
}

public struct GH7CardMediaObject: Identifiable, Sendable {
    public var id: UInt32 { handle }
    public let handle: UInt32
    public let storageID: UInt32
    public let kind: GH7CardMediaKind
    public let filename: String
    public let byteCount: UInt64?
    public let thumbnailBytes: UInt32
    public let width: UInt32
    public let height: UInt32
    public let captureDate: String
    public let thumbnail: CGImage?

    public var formatLabel: String {
        if kind == .movie {
            let ext = (filename as NSString).pathExtension
            return ext.isEmpty ? kind.rawValue : ext.uppercased()
        }
        return kind.rawValue
    }

    public var needsDownloadConfirmation: Bool {
        kind == .movie && (byteCount.map { $0 > 1_500_000_000 } ?? true)
    }

    public var mediaDetails: String {
        let dimensions = width > 0 && height > 0 ? "\(width)×\(height)" : nil
        let size = byteCount.flatMap(Int64.init(exactly:)).map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        }
        let date = captureDate.isEmpty ? nil : captureDate
        return [dimensions, size, date].compactMap { $0 }.joined(separator: " · ")
    }

    public var downloadLabel: String {
        let size = byteCount.flatMap(Int64.init(exactly:)).map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        }
        return kind == .movie ? "拉取并播放（\(size ?? "大小未知")）" : "拉取原片"
    }

    public init(handle: UInt32, storageID: UInt32, kind: GH7CardMediaKind, filename: String,
                byteCount: UInt64?, thumbnailBytes: UInt32, width: UInt32, height: UInt32,
                captureDate: String, thumbnail: CGImage? = nil) {
        self.handle = handle
        self.storageID = storageID
        self.kind = kind
        self.filename = filename
        self.byteCount = byteCount
        self.thumbnailBytes = thumbnailBytes
        self.width = width
        self.height = height
        self.captureDate = captureDate
        self.thumbnail = thumbnail
    }

    public init(handle: UInt32, info: Data) throws {
        guard (54...8192).contains(info.count) else { throw GH7CameraError.malformed("PTP 对象信息长度无效。") }
        var cursor = 52
        let filename = try Self.string(info, cursor: &cursor)
        let date = try Self.string(info, cursor: &cursor)
        let kind: GH7CardMediaKind
        let ext = (filename as NSString).pathExtension.lowercased()
        let format = try PTPCodec.uint16(info, at: 4)
        if ["mov", "mp4", "m4v", "avi", "mts", "mxf"].contains(ext) || (0x300a...0x300d).contains(format) {
            kind = .movie
        } else if format == 0x3800 || ["rw2", "dng"].contains(ext) { kind = .raw }
        else if format == 0x3801 || ["jpg", "jpeg"].contains(ext) { kind = .jpeg }
        else { kind = .other }
        let size = try PTPCodec.uint32(info, at: 8)
        self.init(handle: handle, storageID: try PTPCodec.uint32(info, at: 0), kind: kind,
                  filename: filename, byteCount: size == .max ? nil : UInt64(size),
                  thumbnailBytes: try PTPCodec.uint32(info, at: 14),
                  width: try PTPCodec.uint32(info, at: 26), height: try PTPCodec.uint32(info, at: 30), captureDate: date)
    }

    public func withThumbnail(_ image: CGImage) -> Self {
        Self(handle: handle, storageID: storageID, kind: kind, filename: filename, byteCount: byteCount,
             thumbnailBytes: thumbnailBytes, width: width, height: height, captureDate: captureDate, thumbnail: image)
    }

    private static func string(_ data: Data, cursor: inout Int) throws -> String {
        guard cursor < data.count else { throw GH7CameraError.malformed("PTP 字符串字段缺失。") }
        let units = Int(data[data.startIndex + cursor])
        cursor += 1
        if units == 0 { return "" }
        let end = cursor + 2 * units
        guard end <= data.count, try PTPCodec.uint16(data, at: end - 2) == 0,
              let decoded = String(data: data.dropFirst(cursor).prefix(2 * (units - 1)), encoding: .utf16LittleEndian) else {
            throw GH7CameraError.malformed("PTP 文件名或拍摄日期无效。")
        }
        cursor = end
        return decoded
    }
}

public enum GH7CardBrowsePhase: Equatable, Sendable {
    case idle, pausing, reading, resuming
}

public struct GH7CardDownloadProgress: Equatable, Sendable {
    public let handle: UInt32
    public let bytesWritten: UInt64
    public let totalBytes: UInt64?
    public let megabytesPerSecond: Double
    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(Double(bytesWritten) / Double(totalBytes), 1)
    }

    public init(handle: UInt32, bytesWritten: UInt64, totalBytes: UInt64?, megabytesPerSecond: Double) {
        self.handle = handle
        self.bytesWritten = bytesWritten
        self.totalBytes = totalBytes
        self.megabytesPerSecond = megabytesPerSecond
    }
}

// All potentially blocking file writes and image decodes stay off the session actor.
public actor GH7CardCache {
    private struct Staging {
        let partial: URL
        let final: URL
    }

    private var file: FileHandle?

    public init() {}

    private func begin(root: URL, session: UUID, object: GH7CardMediaObject) throws -> Staging {
        let folder = root.appendingPathComponent(session.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID()
        let ext = (object.filename as NSString).pathExtension.lowercased()
        let safeExtension = ext.count <= 6 && ext.utf8.allSatisfy {
            (48...57).contains($0) || (97...122).contains($0)
        } ? ext : ""
        let final = folder.appendingPathComponent(String(format: "%08X", object.handle))
        let partial = folder.appendingPathComponent(id.uuidString + ".partial")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do { file = try FileHandle(forWritingTo: partial) }
        catch { try? FileManager.default.removeItem(at: partial); throw error }
        return Staging(partial: partial, final: safeExtension.isEmpty ? final : final.appendingPathExtension(safeExtension))
    }

    private func write(_ data: Data) throws {
        guard let file else { throw CocoaError(.fileWriteUnknown) }
        try file.write(contentsOf: data)
    }

    private func finish(_ staging: Staging) throws -> URL {
        try file?.close()
        file = nil
        try FileManager.default.moveItem(at: staging.partial, to: staging.final)
        return staging.final
    }

    private func discard(_ staging: Staging) {
        try? file?.close()
        file = nil
        try? FileManager.default.removeItem(at: staging.partial)
    }

    /// One block is owned by the transfer at a time. Access to the camera stays with its session worker.
    public func download(
        root: URL, session: UUID, object: GH7CardMediaObject,
        read: (GH7CardCommand) async throws -> Data,
        canRetry: () async -> Bool,
        check: () async throws -> Void,
        progress: (GH7CardDownloadProgress) async -> Void
    ) async throws -> URL {
        let staging = try begin(root: root, session: session, object: object)
        do {
            var offset: UInt64 = 0
            var wide = object.byteCount.map { $0 > UInt64(UInt32.max) } ?? true
            let clock = ProcessInfo.processInfo
            let started = clock.systemUptime
            while offset != object.byteCount {
                try await check()
                let elapsed = max(0.001, clock.systemUptime - started)
                await progress(.init(handle: object.handle, bytesWritten: offset, totalBytes: object.byteCount,
                    megabytesPerSecond: Double(offset) / (elapsed * 1_000_000)))
                let limit = UInt64(GH7CardCommand.blockBytes)
                let count = UInt32(min(limit, object.byteCount.map { $0 - offset } ?? limit))
                let data: Data
                do {
                    data = try await read(.block(object.handle, offset, count, wide: wide))
                } catch GH7CameraError.responseCode(let code) where !wide {
                    guard await canRetry() else { throw GH7CameraError.responseCode(code) }
                    try await check()
                    wide = true
                    data = try await read(.block(object.handle, offset, count, wide: true))
                }
                try await check()
                guard data.count <= count else { throw GH7CameraError.malformed("相机返回的分块大于请求。") }
                if data.isEmpty {
                    guard object.byteCount == nil, offset > 0 else {
                        throw GH7CameraError.malformed("原片传输未达到声明的大小。")
                    }
                    break
                }
                try write(data)
                offset += UInt64(data.count)
                if object.byteCount == nil, data.count < count { break }
            }
            try await check()
            guard offset > 0 else { throw GH7CameraError.malformed("相机返回了空文件。") }
            return try finish(staging)
        } catch {
            discard(staging)
            throw error
        }
    }

    public func removeSession(root: URL, session: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(session.uuidString, isDirectory: true))
    }

    public func thumbnail(_ data: Data) -> CGImage? {
        guard data.starts(with: [0xff, 0xd8]),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
