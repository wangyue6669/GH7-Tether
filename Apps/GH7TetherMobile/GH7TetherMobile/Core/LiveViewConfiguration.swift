import Foundation

/// Field positions are static facts; quality/dimensions/enable meanings remain UNKNOWN.
public struct LiveViewConfigurationRecord: Equatable, Codable, Sendable {
    public let raw32: UInt32
    public let raw16A: UInt16
    public let raw16B: UInt16
}
public struct LiveViewRecommendedConfiguration: Equatable, Codable, Sendable {
    public let unknownHeaderWord: UInt16
    public let records: [LiveViewConfigurationRecord]
}
public enum LiveViewConfigurationCodec {
    /// Defensive allocation limit, not a claimed GH7 capability or wire-format maximum.
    public static let maximumRecommendedRecords = 64
    public static let readCurrent = GH7CommandRecipe(opcode: 0x9414, parameters: [0x0d800011], isReadOnly: true)
    public static let readRecommended = GH7CommandRecipe(opcode: 0x9414, parameters: [0x0d800012], isReadOnly: true)

    public static func current(_ data: Data) throws -> LiveViewConfigurationRecord {
        let records = try VendorTLV.parseAll(data).filter { $0.tag == 0x0d800011 }
        guard records.count == 1, let body = records.first?.value, body.count == 8 else {
            throw GH7CameraError.malformed("当前取景配置不是唯一 8 字节结构。")
        }
        return try record(body, at: 0)
    }
    public static func recommended(_ data: Data) throws -> LiveViewRecommendedConfiguration {
        let records = try VendorTLV.parseAll(data).filter { $0.tag == 0x0d800012 }
        guard records.count == 1, let body = records.first?.value, body.count >= 4 else {
            throw GH7CameraError.malformed("推荐配置列表头缺失。")
        }
        let count = Int(try PTPCodec.uint16(body, at: 0))
        guard count <= maximumRecommendedRecords, count <= (body.count - 4) / 8, body.count == 4 + count * 8 else {
            throw GH7CameraError.malformed("推荐配置数量或长度不符；没有猜测字段或隐式 SET。")
        }
        let unknown = try PTPCodec.uint16(body, at: 2)
        return LiveViewRecommendedConfiguration(unknownHeaderWord: unknown,
            records: try (0..<count).map { try record(body, at: 4 + $0 * 8) })
    }
    private static func record(_ data: Data, at offset: Int) throws -> LiveViewConfigurationRecord {
        LiveViewConfigurationRecord(raw32: try PTPCodec.uint32(data, at: offset),
            raw16A: try PTPCodec.uint16(data, at: offset + 4), raw16B: try PTPCodec.uint16(data, at: offset + 6))
    }
}
