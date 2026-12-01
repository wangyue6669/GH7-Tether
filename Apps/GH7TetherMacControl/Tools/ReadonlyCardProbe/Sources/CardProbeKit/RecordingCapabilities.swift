import Foundation
import GH7TetherCore

public enum RecordingProbeTag: UInt32, CaseIterable, Sendable {
    case root = 0x06000010
    case quality = 0x06000013
    case format = 0x06000014
    case filter = 0x06000030
}

public struct RecordingFormatWrite: Equatable, Sendable {
    let tag: RecordingProbeTag
    let value: UInt16
    let tlv: Data

    fileprivate init(tag: RecordingProbeTag, value: UInt16) throws {
        self.tag = tag
        self.value = value
        var bytes = Data()
        PTPCodec.append(value, to: &bytes)
        self.tlv = try PTPCodec.tlv(tag: tag.rawValue, value: bytes)
    }
}

struct RecordingCapabilitySet: Encodable {
    struct Field: Encodable {
        let tag: String
        let type: UInt32
        let form: UInt32
        let first: UInt32?
        let allowed: [UInt32]?
    }

    let fields: [Field]

    init(_ data: Data, requested: RecordingProbeTag) throws {
        guard data.count <= 262_144 else { throw Self.malformed() }
        let root = try Self.header(data, at: 0, limit: data.count)
        guard [requested.rawValue, RecordingProbeTag.root.rawValue].contains(root.tag), root.end == data.count,
              root.count <= (root.end - 28) / 28 else { throw Self.malformed() }
        var cursor = 28
        var parsed = [Field]()
        for _ in 0..<root.count {
            let field = try Self.header(data, at: cursor, limit: root.end)
            guard field.count <= (field.end - cursor - 28) / 32 else { throw Self.malformed() }
            cursor += 28
            for _ in 0..<field.count {
                guard field.end - cursor >= 32 else { throw Self.malformed() }
                let bytes = Int(try PTPCodec.uint32(data, at: cursor + 4))
                guard bytes >= 24, bytes <= field.end - cursor - 8 else { throw Self.malformed() }
                let end = cursor + 8 + bytes
                let type = try PTPCodec.uint32(data, at: cursor + 24)
                let form = try PTPCodec.uint32(data, at: cursor + 28)
                let width = [1: 1, 2: 1, 3: 2, 4: 2, 5: 4, 6: 4][type]
                let value = cursor + 32
                let first = try width.flatMap { size in
                    end - value >= size ? try Self.scalar(data, at: value, width: size) : nil
                }
                var values: [UInt32]?
                if form == 2, let width {
                    guard end - value >= width + 4 else { throw Self.malformed() }
                    let start = value + width + 4
                    let count = Int(try PTPCodec.uint32(data, at: value + width))
                    guard count <= 512, count <= (end - start) / width,
                          start + count * width == end else { throw Self.malformed() }
                    values = try (0..<count).map { try Self.scalar(data, at: start + $0 * width, width: width) }
                }
                parsed.append(.init(tag: hex(field.tag), type: type, form: form, first: first, allowed: values))
                cursor = end
            }
            guard cursor == field.end else { throw Self.malformed() }
        }
        guard cursor == data.count else { throw Self.malformed() }
        fields = parsed
    }

    func allowed(_ tag: RecordingProbeTag) -> [UInt16]? {
        let lists = fields.filter { $0.tag == hex(tag.rawValue) }.compactMap(\.allowed)
        guard let first = lists.first else { return nil }
        // Multiple descriptors must agree before they are allowed to authorize a write.
        let intersection = lists.dropFirst().reduce(Set(first)) { $0.intersection($1) }
        return Array(Set(intersection.compactMap { UInt16(exactly: $0) })).sorted()
    }

    private static func header(_ data: Data, at offset: Int, limit: Int) throws -> (tag: UInt32, count: Int, end: Int) {
        guard limit - offset >= 28, try PTPCodec.uint32(data, at: offset + 4) == 20,
              try PTPCodec.uint32(data, at: offset + 8) == 20,
              try PTPCodec.uint32(data, at: offset + 16) == 0 else { throw malformed() }
        let bytes = Int(try PTPCodec.uint32(data, at: offset + 24))
        guard bytes <= limit - offset - 28 else { throw malformed() }
        return (try PTPCodec.uint32(data, at: offset), Int(try PTPCodec.uint32(data, at: offset + 20)),
                offset + 28 + bytes)
    }

    private static func scalar(_ data: Data, at offset: Int, width: Int) throws -> UInt32 {
        if width == 1 { return UInt32(data[data.startIndex + offset]) }
        if width == 2 { return UInt32(try PTPCodec.uint16(data, at: offset)) }
        return try PTPCodec.uint32(data, at: offset)
    }

    private static func malformed() -> GH7CameraError { .malformed("录像规格 0x9108 能力块边界或枚举结构无效。") }
}

struct RecordingWriteAuthority {
    let qualityIDs: Set<UInt16>
    let formatCodes: Set<UInt16>

    init(snapshot: MOVQualitySnapshot, capabilities: [RecordingCapabilitySet]) {
        let fromTable = Set(snapshot.details.map(\.id))
        let qualitySets = capabilities.compactMap { $0.allowed(.quality) }
        qualityIDs = qualitySets.reduce(fromTable) { $0.intersection($1) }
        let formatSets = capabilities.compactMap { $0.allowed(.format) }
        formatCodes = formatSets.dropFirst().reduce(Set(formatSets.first ?? [])) { $0.intersection($1) }
    }

    func command(_ tag: RecordingProbeTag, _ value: UInt16) throws -> CardCommand {
        let values = tag == .quality ? qualityIDs : tag == .format ? formatCodes : []
        guard values.contains(value) else { throw GH7CameraError.unverified("参数值不在本会话机身白名单。") }
        return .recordingSet(try RecordingFormatWrite(tag: tag, value: value))
    }
}
