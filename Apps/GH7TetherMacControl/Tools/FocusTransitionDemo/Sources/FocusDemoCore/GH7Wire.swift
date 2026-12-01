import Foundation

public enum CameraError: LocalizedError, Sendable {
    case unavailable(String), malformed(String), rejected(UInt16, UInt16), timedOut, busy, disconnected

    public var isDefinitiveFocusRejection: Bool {
        guard case .rejected(0x9416, let code) = self else { return false }
        return code == 0x201D || code == 0x2005
    }

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .malformed(let message): return message
        case .rejected(let opcode, let response):
            return String(format: "相机拒绝命令 0x%04X（响应 0x%04X）", opcode, response)
        case .timedOut: return "ICC 请求超时"
        case .busy: return "上一条 ICC 请求仍在途"
        case .disconnected: return "GH7 已断开或会话未打开"
        }
    }
}

public enum GH7USBMode: UInt32, Sendable {
    case tether = 0x2382
    case flow = 0x2384

    public var label: String {
        switch self {
        case .tether: "PC(Tether) · 0x2382"
        case .flow: "LUMIX Flow · 0x2384"
        }
    }
}

/// A closed set of operations. All outbound bytes, including the only write TLV,
/// are constructed here from fixed command shapes.
public enum GH7Operation: Equatable, Sendable {
    case identify, vendorOpen, vendorClose, liveOn, liveOff, monitorOn, monitorOff, frame, focusBar
    case focus(FocusDrive)

    private static let driveTag: UInt32 = 0x03010011

    private var command: (opcode: UInt16, params: [UInt32]) {
        switch self {
        case .identify: (0x1001, [])
        case .vendorOpen: (0x9102, [0x00010001])
        case .vendorClose: (0x9103, [])
        case .liveOn: (0x9412, [0x0d000010])
        case .liveOff: (0x9412, [0x0d000011])
        case .monitorOn: (0x9705, [0x800500f0])
        case .monitorOff: (0x9705, [0x800500f1])
        case .frame: (0x9706, [])
        case .focusBar: (0x9414, [0x12010040])
        case .focus: (0x9416, [Self.driveTag])
        }
    }

    public var opcode: UInt16 { command.opcode }

    public func packet(transaction: UInt32) -> (command: Data, outbound: Data?) {
        let (opcode, params) = command
        var packet = Data()
        packet.appendLE(UInt32(12 + params.count * 4))
        packet.appendLE(UInt16(1))
        packet.appendLE(opcode)
        packet.appendLE(transaction)
        for param in params { packet.appendLE(param) }
        guard case .focus(let drive) = self else { return (packet, nil) }
        var payload = Data()
        payload.appendLE(Self.driveTag)
        payload.appendLE(UInt32(2))
        payload.appendLE(drive.rawValue)
        return (packet, payload)
    }
}

public struct FrameRetry {
    private var nextAt = 0.0
    private var softFailures = 0
    public private(set) var lastFrameAt: Double?

    public init() {}

    public func isDue(at time: Double) -> Bool { time >= nextAt }

    public mutating func receivedFrame(at time: Double) {
        lastFrameAt = time
        softFailures = 0
        nextAt = time + 0.025
    }

    public mutating func shouldRetry(response: UInt16, at time: Double) -> Bool {
        guard response == 0x2015 || response == 0x2019 else { return false }
        deferFrame(at: time)
        return true
    }

    public mutating func deferFrame(at time: Double) {
        softFailures = min(4, softFailures + 1)
        nextAt = time + min(0.160, 0.035 * Double(softFailures))
    }
}

public enum GH7Wire {
    public static func response(_ data: Data) throws -> UInt16 {
        guard (12...32).contains(data.count), data.count.isMultiple(of: 4),
              data.le32(0) == UInt32(data.count), data.le16(4) == 3 else {
            throw CameraError.malformed("PTP 回包头无效")
        }
        return data.le16(6)
    }

    public static func focusBar(_ data: Data) throws -> Int {
        var position = 0
        var focus: UInt16?
        while position + 8 <= data.count {
            let tag = data.le32(position)
            let length = Int(data.le32(position + 4))
            position += 8
            guard length <= data.count - position else { break }
            if tag == 0x12010041 {
                guard length == 2, focus == nil else {
                    throw CameraError.malformed("focusBar TLV 重复或长度异常")
                }
                focus = data.le16(position)
            }
            position += length
        }
        guard position == data.count, let focus else {
            throw CameraError.malformed("未取得完整的 focusBar TLV")
        }
        return Int(focus)
    }

    public static func isGH7(_ data: Data) throws -> Bool {
        var cursor = 8
        func readString() throws -> String {
            guard cursor < data.count else { throw CameraError.malformed("DeviceInfo 字符串截断") }
            let length = Int(data[data.startIndex + cursor])
            cursor += 1
            if length == 0 { return "" }
            guard length * 2 <= data.count - cursor, data.le16(cursor + (length - 1) * 2) == 0 else {
                throw CameraError.malformed("DeviceInfo 字符串无效")
            }
            let text = String(decoding: (0..<(length - 1)).map { data.le16(cursor + $0 * 2) }, as: UTF16.self)
            cursor += length * 2
            return text
        }
        _ = try readString() // Vendor extension description
        cursor += 2 // Functional mode
        for _ in 0..<5 {
            guard cursor + 4 <= data.count else { throw CameraError.malformed("DeviceInfo 表头截断") }
            let count = Int(data.le32(cursor))
            cursor += 4
            guard count <= (data.count - cursor) / 2 else { throw CameraError.malformed("DeviceInfo 表截断") }
            cursor += count * 2
        }
        _ = try readString() // Manufacturer
        let model = try readString().trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return model == "DC-GH7" || model == "GH7"
    }

    public static func jpeg(_ data: Data) throws -> Data? {
        if data.isEmpty { return nil }
        var cursor = 0
        var offset: Int?
        var declared: Int?
        var tags = Set<UInt32>()
        while cursor + 4 <= data.count, cursor != offset {
            let tag = data.le32(cursor)
            guard (0x17000000...0x17000005).contains(tag) else { break }
            guard cursor + 8 <= data.count, tags.insert(tag).inserted else {
                throw CameraError.malformed("LiveView 元数据头截断或重复")
            }
            let length = Int(data.le32(cursor + 4))
            guard length > 0, length <= data.count - cursor - 8 else {
                throw CameraError.malformed("LiveView 元数据长度无效")
            }
            if tag == 0x17000001 || tag == 0x17000002 {
                guard length >= 8 else { throw CameraError.malformed("LiveView 图像声明被截断") }
                let value = Int(data.le32(cursor + 12))
                if tag == 0x17000001 { offset = value } else { declared = value }
            }
            cursor += 8 + length
            if let offset, offset < cursor || offset > data.count {
                throw CameraError.malformed("LiveView 图像偏移无效")
            }
        }
        guard let offset, let declared else { return nil } // Metadata-only response
        guard declared >= 12, declared - 12 <= data.count - offset else {
            throw CameraError.malformed("LiveView 图像长度无效")
        }
        let length = declared - 12
        if length == 0 { return nil }
        guard length >= 2, data.le16(offset) == 0xd8ff else {
            throw CameraError.malformed("LiveView 图像缺少 JPEG 标识")
        }
        let start = data.startIndex + offset
        return data[start..<(start + length)]
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func le16(_ offset: Int) -> UInt16 {
        let index = startIndex + offset
        return UInt16(self[index]) | UInt16(self[index + 1]) << 8
    }

    func le32(_ offset: Int) -> UInt32 {
        UInt32(le16(offset)) | UInt32(le16(offset + 2)) << 16
    }
}
