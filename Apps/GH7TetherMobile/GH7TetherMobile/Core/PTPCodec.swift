import Foundation

/// Independent byte codec. No memory-layout assumptions or proprietary code are used.
public enum PTPCodec {
    public static func command(opcode: UInt16, transactionID: UInt32, parameters: [UInt32] = []) throws -> Data {
        guard parameters.count <= 5 else { throw GH7CameraError.malformed("PTP 最多接受 5 个参数。") }
        var data = Data()
        append(UInt32(12 + parameters.count * 4), to: &data)
        append(UInt16(1), to: &data); append(opcode, to: &data); append(transactionID, to: &data)
        for parameter in parameters { append(parameter, to: &data) }
        return data
    }

    public static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value)); data.append(UInt8(truncatingIfNeeded: value >> 8))
    }
    public static func append(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(truncatingIfNeeded: value >> shift)) }
    }
    public static func uint16(_ data: Data, at offset: Int) throws -> UInt16 {
        var cursor = BinaryCursor(data); try cursor.seek(to: offset); return try cursor.readUInt16()
    }
    public static func uint32(_ data: Data, at offset: Int) throws -> UInt32 {
        var cursor = BinaryCursor(data); try cursor.seek(to: offset); return try cursor.readUInt32()
    }
    public static func tlv(tag: UInt32, value: Data) throws -> Data {
        guard value.count <= Int(UInt32.max) else { throw GH7CameraError.malformed("TLV 太大。") }
        var data = Data(); append(tag, to: &data); append(UInt32(value.count), to: &data)
        data.append(value); return data
    }
}

struct BinaryCursor {
    let bytes: [UInt8]
    private(set) var offset = 0
    var remaining: Int { bytes.count - offset }
    init(_ data: Data) { bytes = Array(data) }
    mutating func seek(to position: Int) throws {
        guard position >= 0, position <= bytes.count else { throw GH7CameraError.malformed("数据偏移超出范围。") }
        offset = position
    }
    mutating func readUInt8() throws -> UInt8 {
        guard remaining >= 1 else { throw GH7CameraError.malformed("数据被截断。") }
        defer { offset += 1 }; return bytes[offset]
    }
    mutating func readUInt16() throws -> UInt16 {
        guard remaining >= 2 else { throw GH7CameraError.malformed("u16 数据被截断。") }
        let value = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
        offset += 2; return value
    }
    mutating func readUInt32() throws -> UInt32 {
        guard remaining >= 4 else { throw GH7CameraError.malformed("u32 数据被截断。") }
        let value = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
            UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        offset += 4; return value
    }
    mutating func readData(count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw GH7CameraError.malformed("数据长度超出剩余缓冲区。") }
        let result = Data(bytes[offset..<(offset + count)]); offset += count; return result
    }
    mutating func readPTPString() throws -> String {
        let count = Int(try readUInt8())
        if count == 0 { return "" }
        guard count * 2 <= remaining else { throw GH7CameraError.malformed("PTP 字符串被截断。") }
        var units: [UInt16] = []
        for _ in 0..<count { units.append(try readUInt16()) }
        guard units.last == 0 else { throw GH7CameraError.malformed("PTP 字符串缺少终止符。") }
        units.removeLast(); return String(decoding: units, as: UTF16.self)
    }
    mutating func readUInt16Array() throws -> [UInt16] {
        let count = Int(try readUInt32())
        guard count <= remaining / 2 else { throw GH7CameraError.malformed("PTP 数组长度超出缓冲区。") }
        var values: [UInt16] = []; values.reserveCapacity(count)
        for _ in 0..<count { values.append(try readUInt16()) }; return values
    }
}

public struct PTPResponse: Equatable, Sendable {
    public let code: UInt16
    public let transactionID: UInt32
    public let parameters: [UInt32]
    public var isSuccess: Bool { code == 0x2001 }
    public static func parse(_ data: Data, expectedTransactionID: UInt32? = nil) throws -> PTPResponse {
        let container = try parsePTPContainer(data, type: 3, maxParameters: 5)
        if let expected = expectedTransactionID, container.transactionID != expected {
            throw GH7CameraError.transactionMismatch(expected: expected, received: container.transactionID)
        }
        return PTPResponse(code: container.code, transactionID: container.transactionID, parameters: container.parameters)
    }
}

public struct PTPEvent: Equatable, Sendable {
    public let code: UInt16
    public let transactionID: UInt32
    public let parameters: [UInt32]
    public static func parse(_ data: Data) throws -> PTPEvent {
        let container = try parsePTPContainer(data, type: 4, maxParameters: 3)
        return PTPEvent(code: container.code, transactionID: container.transactionID, parameters: container.parameters)
    }
}

private func parsePTPContainer(_ data: Data, type: UInt16, maxParameters: Int) throws -> PTPResponse {
    guard data.count >= 12, data.count <= 12 + maxParameters * 4, (data.count - 12) % 4 == 0 else {
        throw GH7CameraError.malformed("PTP 容器长度或参数对齐不正确。")
    }
    var cursor = BinaryCursor(data)
    let length = try cursor.readUInt32()
    guard length == UInt32(data.count), try cursor.readUInt16() == type else {
        throw GH7CameraError.malformed("PTP 容器类型或声明长度不正确。")
    }
    let code = try cursor.readUInt16(); let tid = try cursor.readUInt32()
    var values: [UInt32] = []
    while cursor.remaining > 0 { values.append(try cursor.readUInt32()) }
    return PTPResponse(code: code, transactionID: tid, parameters: values)
}

public struct VendorTLV: Equatable, Sendable {
    public let tag: UInt32
    public let value: Data
    public let offset: Int
    public static func parseAll(_ data: Data) throws -> [VendorTLV] {
        var cursor = BinaryCursor(data); var records: [VendorTLV] = []
        while cursor.remaining > 0 {
            guard cursor.remaining >= 8 else { throw GH7CameraError.malformed("TLV 头被截断。") }
            let offset = cursor.offset; let tag = try cursor.readUInt32(); let length = Int(try cursor.readUInt32())
            records.append(VendorTLV(tag: tag, value: try cursor.readData(count: length), offset: offset))
        }
        return records
    }
}

public extension CameraDeviceInfo {
    /// Parses the standard GetDeviceInfo dataset (data bytes supplied by ImageCaptureCore, no USB container).
    static func parse(_ data: Data) throws -> CameraDeviceInfo {
        var cursor = BinaryCursor(data)
        let version = try cursor.readUInt16(); let vendor = try cursor.readUInt32()
        let vendorVersion = try cursor.readUInt16(); let description = try cursor.readPTPString()
        let mode = try cursor.readUInt16(); let operations = try cursor.readUInt16Array()
        let events = try cursor.readUInt16Array(); let properties = try cursor.readUInt16Array()
        let captures = try cursor.readUInt16Array(); let images = try cursor.readUInt16Array()
        let manufacturer = try cursor.readPTPString(); let model = try cursor.readPTPString()
        let deviceVersion = try cursor.readPTPString(); let serial = try cursor.readPTPString()
        guard cursor.remaining == 0 else { throw GH7CameraError.malformed("DeviceInfo 存在未知尾部数据，需保留原始记录核验。") }
        return CameraDeviceInfo(standardVersion: version, vendorExtensionID: vendor,
            vendorExtensionVersion: vendorVersion, vendorExtensionDescription: description,
            functionalMode: mode, operationsSupported: operations, eventsSupported: events,
            propertiesSupported: properties, captureFormats: captures, imageFormats: images,
            manufacturer: manufacturer, model: model, deviceVersion: deviceVersion, serialNumber: serial)
    }
}
