import Foundation
import GH7TetherCore

public enum PartialTier: UInt32, CaseIterable, Sendable {
    case kib256 = 262_144, kib512 = 524_288, mib1 = 1_048_576, mib2 = 2_097_152
}

/// Closed command set. Only the quality probe can construct a validated data-out request.
public enum CardCommand: Equatable, Sendable {
    case deviceInfo, prepare, stop, monitorOff, standardIDs, vendorIDs, resume, frame
    case count(UInt32), handles(UInt32), info(UInt32), thumb(UInt32)
    case partial(UInt32, PartialTier), partial64(UInt32)
    case storageInfo(UInt32), videoCount(VideoObjectFilter), videoHandles(VideoObjectFilter), vendorInfo(UInt32)
    case galleryCount(zeroParameters: Bool), filesystemManifest(zeroParameter: Bool), streamInfo, movieConfiguration
    case qualityList, qualityCurrent, qualitySet(LVQualityWrite)
    case recordingCapabilities(RecordingProbeTag), recordingSet(RecordingFormatWrite)
    case movieFilterStart, movieFilterSubmit, movieFilterEndBare, movieFilterCancel, movieFilterStatus

    var wire: (opcode: UInt16, parameters: [UInt32]) {
        switch self {
        case .deviceInfo: return (0x1001, [])
        case .prepare: return (0x9102, [0x00010001])
        case .stop: return (0x9412, [0x0d000011])
        case .monitorOff: return (0x9705, [0x800500f1])
        case .standardIDs: return (0x1004, [])
        case .vendorIDs: return (0x9114, [])
        case .recordingCapabilities(let tag): return (0x9108, [tag.rawValue, 0, 0])
        case .recordingSet(let write): return (0x9409, [write.tag.rawValue])
        case .movieFilterStart: return (0x940c, [0x07000021])
        case .movieFilterSubmit: return (0x940c, [0x07000022, 0])
        case .movieFilterEndBare: return (0x940c, [0x07000022])
        case .movieFilterCancel: return (0x940c, [0x07000022, 1])
        case .movieFilterStatus: return (0x9408, [0x06000030])
        case .qualityList: return (0x9414, [0x0d800012])
        case .qualityCurrent: return (0x9414, [0x0d800011])
        case .qualitySet: return (0x9415, [0x0d800011])
        case .galleryCount(let zeros): return (0x9912, zeros ? [0, 0, 0] : [])
        case .filesystemManifest(let zero): return (0x1023, zero ? [0] : [])
        case .streamInfo: return (0x1024, [0])
        case .movieConfiguration: return (0x9408, [0x06000010])
        case .storageInfo(let storage): return (0x1005, [storage])
        case .videoCount(let filter): return (0x1006, filter.parameters)
        case .videoHandles(let filter): return (0x1007, filter.parameters)
        case .vendorInfo(let handle): return (0x9110, [handle])
        case .count(let storage): return (0x1006, [storage, 0, 0])
        case .handles(let storage): return (0x1007, [storage, 0, 0])
        case .info(let handle): return (0x1008, [handle])
        case .thumb(let handle): return (0x100a, [handle])
        // Use the same offset for comparable single-block trials.
        case .partial(let handle, let tier): return (0x101b, [handle, 0, tier.rawValue])
        case .partial64(let handle): return (0x9112, [handle, 0, 0, 65_536])
        case .resume: return (0x9412, [0x0d000010])
        case .frame: return (0x9706, [])
        }
    }

    var timeout: Double {
        switch self {
        case .partial, .partial64: return 12
        default: return 3
        }
    }

    var byteBudget: UInt32? {
        switch self {
        case .partial(_, let tier): return tier.rawValue
        case .partial64: return 65_536
        default: return nil
        }
    }
}

public struct CardReply {
    public let data: Data
    public let response: PTPResponse
    public let wireResponse: Data
    public let milliseconds: Double

    public init(data: Data, wireResponse: Data, milliseconds: Double) throws {
        self.data = data
        self.response = try PTPResponse.parse(wireResponse)
        self.wireResponse = wireResponse
        self.milliseconds = milliseconds
    }
}

func hex(_ value: UInt32, width: Int = 8) -> String {
    String(format: "0x%0*X", width, value)
}

enum CardDataset {
    static func identifiers(_ data: Data, maximum: Int) throws -> [UInt32] {
        let count = Int(try PTPCodec.uint32(data, at: 0))
        guard count <= maximum, data.count == 4 + 4 * count else {
            throw GH7CameraError.malformed("PTP 标识符数组的长度或计数不匹配。")
        }
        // Read the validated bytes once rather than copying the entire dataset for each word.
        return data.withUnsafeBytes { buffer in
            (0..<count).map { index in
                UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: 4 + 4 * index, as: UInt32.self))
            }
        }
    }

    static func storageCandidates(vendor: [UInt32], standard: [UInt32]) -> [UInt32] {
        let ids = vendor + standard
        let candidates = ids + ids.filter { $0 != .max }.map { $0 + 1 } +
            [0x00010001, 0x00020001, 0x00030001, 0x00040001, .max]
        var seen = Set<UInt32>()
        return candidates.filter { seen.insert($0).inserted }
    }

    static func string(_ data: Data, offset: inout Int) throws -> String {
        guard offset < data.count else { throw GH7CameraError.malformed("PTP 对象字符串字段缺失。") }
        let length = Int(data[data.startIndex + offset])
        offset += 1
        guard length > 0 else { return "" }
        let end = offset + 2 * length
        guard end <= data.count, try PTPCodec.uint16(data, at: end - 2) == 0 else {
            throw GH7CameraError.malformed("PTP 对象字符串截断或缺少结束符。")
        }
        let bytes = data[(data.startIndex + offset)..<(data.startIndex + end - 2)]
        offset = end
        guard let value = String(data: bytes, encoding: .utf16LittleEndian) else {
            throw GH7CameraError.malformed("PTP 文件名/日期不是合法 UTF-16LE。")
        }
        return value
    }
}

public struct CardObject: Codable, Equatable {
    public let handle: String
    public let storageID: String
    public let objectFormat: String
    public let compressedSize: UInt32
    public let thumbFormat: String
    public let thumbCompressedSize: UInt32
    public let imagePixWidth: UInt32
    public let imagePixHeight: UInt32
    public let filename: String
    public let captureDate: String
    public let mediaKind: String

    init(handle: UInt32, data: Data) throws {
        guard data.count >= 54, data.count <= 8_192 else {
            throw GH7CameraError.malformed("GetObjectInfo 数据集大小无效。")
        }
        self.handle = hex(handle)
        storageID = hex(try PTPCodec.uint32(data, at: 0))
        let format = try PTPCodec.uint16(data, at: 4)
        objectFormat = hex(UInt32(format), width: 4)
        compressedSize = try PTPCodec.uint32(data, at: 8)
        thumbFormat = hex(UInt32(try PTPCodec.uint16(data, at: 12)), width: 4)
        thumbCompressedSize = try PTPCodec.uint32(data, at: 14)
        imagePixWidth = try PTPCodec.uint32(data, at: 26)
        imagePixHeight = try PTPCodec.uint32(data, at: 30)
        var offset = 52
        filename = try CardDataset.string(data, offset: &offset)
        captureDate = try CardDataset.string(data, offset: &offset)
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        if format == 0x3001 { mediaKind = "association" }
        else if (0x300a...0x300d).contains(format) || ["mov", "mp4", "mts", "mxf", "avi", "m4v"].contains(ext) {
            mediaKind = "video"
        } else if (0x3800...0x38ff).contains(format) || ["rw2", "jpg", "jpeg"].contains(ext) {
            mediaKind = "photo"
        } else { mediaKind = "other" }
    }
}
