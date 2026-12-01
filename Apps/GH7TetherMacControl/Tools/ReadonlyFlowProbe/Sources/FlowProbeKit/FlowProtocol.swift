import Foundation
import GH7TetherCore
import ImageIO

struct FlowCommand: Codable, Equatable, Hashable {
    let opcode: UInt16
    let parameters: [UInt32]

    init(_ opcode: UInt16, _ parameters: [UInt32] = []) {
        self.opcode = opcode
        self.parameters = parameters
    }

    static let identity = Self(0x1001)
    static let vendorOpen = Self(0x9102, [0x00010001])
    static let vendorClose = Self(0x9103)
    static let start = Self(0x9412, [0x0d000010])
    static let stop = Self(0x9412, [0x0d000011])
    static let monitorOn = Self(0x9705, [0x800500f0])
    static let monitorOff = Self(0x9705, [0x800500f1])
    static let frame = Self(0x9706)
    static let flowInfo = Self(0x9901)

    static let parameterRoots: [UInt32] = [
        0x02000010, 0x020001f0, 0x02000020, 0x02000030, 0x02000040, 0x02000050,
        0x02000070, 0x02000120, 0x020001d0, 0x06000010, 0x06000030
    ]
    static let setupRoots: [UInt32] = [0x08000010, 0x08000050, 0x08000070, 0x08000090]
    static let statusRoots: [UInt32] = [0x12000010, 0x12000020, 0x120100a0, 0x16000010]

    static let compatibility: [Self] = parameterRoots.flatMap { root in
        [Self(0x9402, [root]), Self(0x9107, [root, 0, 0]), Self(0x9108, [root, 0, 0])]
    } + setupRoots.map { Self(0x940a, [$0]) }
      + statusRoots.map { Self(0x9414, [$0]) } + [Self(0x9401, [0x01000010])]

    var display: String {
        parameters.isEmpty ? hex(opcode) : "\(hex(opcode))[\(parameters.map { hex($0) }.joined(separator: ", "))]"
    }

    static let forbiddenOpcodes: Set<UInt16> = [
        0x100b, 0x100c, 0x100d, 0x100e, 0x100f, 0x1010, 0x1012, 0x1013, 0x1016, 0x1017,
        0x1019, 0x101a, 0x101c,
        0x9403, 0x9404, 0x9405, 0x9406, 0x9409, 0x940b, 0x940c, 0x940d, 0x940e, 0x940f,
        0x9410, 0x9411, 0x9415, 0x9416, 0x9418, 0x9419, 0x9422, 0x9423,
        0x9605, 0x9606, 0x9607, 0x9708, 0x9801, 0x9802, 0x9902, 0x9903, 0x9904, 0x9905,
        0x9911, 0x9916, 0x9918, 0x9922, 0x9923, 0x9924
    ]
    static let forbiddenTags: Set<UInt32> = [0x07000021, 0x07000022]

    static func isObjectHandle(_ value: UInt32) -> Bool {
        value != 0 && value != .max && !forbiddenTags.contains(value)
    }

    // The production transport invokes this at the last boundary before ICC.
    // The approved PTP operations have no initiator-to-camera data phase.
    func validate(outData: Data?) throws {
        let denied = GH7CameraError.unverified("命令或出站数据不在只读白名单：\(display)。")
        guard outData == nil, !Self.forbiddenOpcodes.contains(opcode),
              !parameters.contains(where: Self.forbiddenTags.contains) else { throw denied }
        let allowed: Bool
        switch opcode {
        case 0x1001, 0x1003, 0x1004, 0x9103, 0x9114, 0x9706:
            allowed = parameters.isEmpty
        case 0x1002, 0x1005, 0x9115:
            allowed = parameters.count == 1 && parameters[0] != 0
        case 0x1007:
            allowed = parameters.count == 3 && parameters[0] != 0 && parameters[1] == 0 && parameters[2] == 0
        case 0x1008, 0x9110:
            allowed = parameters.count == 1 && Self.isObjectHandle(parameters[0])
        case 0x9102:
            allowed = self == .vendorOpen
        case 0x9107, 0x9108, 0x9401, 0x9402, 0x940a, 0x9414:
            allowed = Self.compatibility.contains(self)
        case 0x9412: allowed = self == .start || self == .stop
        case 0x9705: allowed = self == .monitorOn || self == .monitorOff
        default: allowed = ExtendedBatch.allowedQueries.contains(self)
        }
        guard allowed else { throw denied }
    }

    func packet(transactionID: UInt32) throws -> Data {
        try validate(outData: nil)
        return try PTPCodec.command(opcode: opcode, transactionID: transactionID, parameters: parameters)
    }
}

func hex(_ code: UInt16) -> String { String(format: "0x%04X", code) }
func hex(_ code: UInt32) -> String { String(format: "0x%08X", code) }
func previewHex(_ bytes: Data, limit: Int = 32) -> String {
    bytes.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
}

struct DeviceInfo: Codable {
    struct Advertised: Codable {
        let opcode: String
        let advertised: Bool
    }

    let manufacturer: String
    let model: String
    let firmware: String
    let operationsSupported: [String]
    let eventsSupported: [String]
    let devicePropertiesSupported: [String]
    let flow: [Advertised]
    let configurationBackup: [Advertised]
    let tether: [Advertised]
    let otherVendorOpcodes: [String]

    static func parse(_ data: Data) throws -> DeviceInfo {
        let raw = try CameraDeviceInfo.parse(data)
        let actual = Set(raw.operationsSupported)
        let flow = Array(UInt16(0x9901)...0x9907)
        let backup = Array(UInt16(0x9421)...0x9423)
        let tether: [UInt16] = [0x9401, 0x9402, 0x9403, 0x940a, 0x940b, 0x940c, 0x9412,
                                0x9414, 0x9416, 0x9705, 0x9706, 0x9707, 0x9107, 0x9108]
        let grouped = Set(flow + backup + tether)
        func advertised(_ values: [UInt16]) -> [Advertised] {
            values.map { Advertised(opcode: hex($0), advertised: actual.contains($0)) }
        }
        return DeviceInfo(manufacturer: raw.manufacturer, model: raw.model, firmware: raw.deviceVersion,
                          operationsSupported: raw.operationsSupported.map(hex), eventsSupported: raw.eventsSupported.map(hex),
                          devicePropertiesSupported: raw.propertiesSupported.map(hex), flow: advertised(flow),
                          configurationBackup: advertised(backup), tether: advertised(tether),
                          otherVendorOpcodes: actual.filter { (0x9000...0x9fff).contains($0) && !grouped.contains($0) }.sorted().map(hex))
    }

    var isGH7: Bool { ["DC-GH7", "GH7"].contains(model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) }
}

extension Data {
    // Read from Data's logical start without copying large JPEG or handle arrays.
    func word(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        return withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    func dword(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        return withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    func part(_ range: Range<Int>) -> Data {
        self[(startIndex + range.lowerBound)..<(startIndex + range.upperBound)]
    }
}

struct CountedPTPList {
    let count: Int
    let prefix: [UInt32]

    static func inspect(_ bytes: Data, limit: Int) -> Self? {
        guard let raw = bytes.dword(0), Int(raw) == (bytes.count - 4) / 4,
              bytes.count == 4 + Int(raw) * 4 else { return nil }
        let count = Int(raw)
        return Self(count: count, prefix: (0..<min(count, limit)).compactMap { bytes.dword(4 + $0 * 4) })
    }
}

struct ObjectInfoSummary: Codable {
    let objectFormat: String
    let compressedSize: UInt32
    let filename: String

    static func inspect(_ data: Data) -> Self? {
        guard let format = data.word(4), let size = data.dword(8), data.count > 52 else { return nil }
        let units = Int(data[data.startIndex + 52])
        guard units > 0, 53 + units * 2 <= data.count, data.word(53 + (units - 1) * 2) == 0 else { return nil }
        let name = String(data: data.part(53..<(53 + (units - 1) * 2)), encoding: .utf16LittleEndian)
        guard let name, !name.isEmpty else { return nil }
        return Self(objectFormat: hex(format), compressedSize: size, filename: name)
    }
}

enum SubRecords {
    static func inspect(_ data: Data, command: FlowCommand) -> [String] {
        guard !data.isEmpty else { return [] }
        if command.opcode == 0x9107 { return [] } // size-only
        if command.opcode == 0x9108, let root = command.parameters.first {
            guard data.count >= 28, data.dword(0) == root,
                  data.dword(4) == 20, data.dword(8) == 20,
                  let entries = data.dword(20), entries <= (data.count - 28) / 28,
                  data.dword(24) == UInt32(data.count - 28) else { return [] }
            var position = 28
            var tags: [String] = []
            for _ in 0..<entries {
                guard data.count - position >= 28, let tag = data.dword(position),
                      data.dword(position + 4) == 20, data.dword(position + 8) == 20,
                      let size = data.dword(position + 24), size <= data.count - position - 28 else { return [] }
                tags.append(hex(tag))
                position += 28 + Int(size)
            }
            return position == data.count ? tags : []
        }
        guard [0x9401, 0x9402, 0x9408, 0x940a, 0x9414].contains(command.opcode) else { return [] }
        return (try? VendorTLV.parseAll(data).map { hex($0.tag) }) ?? []
    }
}

struct LiveInspection: Codable {
    struct Entry: Codable {
        let tag: String
        let length: Int
        let sampleHex: String
        let sampleTruncated: Bool
    }

    struct Audio: Codable {
        let left: Int16
        let right: Int16
        let leftPeak: Int16
        let rightPeak: Int16
    }

    struct RawRecord: Codable {
        let length: Int
        let rawHex: String
        let truncated: Bool
    }

    let entries: [Entry]
    let audio: Audio?
    let pts: [RawRecord]
    let recordState: [RawRecord]
    let jpegWidth: Int?
    let jpegHeight: Int?
    let headerIssue: String?

    static func scan(_ data: Data) -> LiveInspection {
        var position = 0
        var boundary = data.count
        var entries: [Entry] = []
        var pts: [RawRecord] = []
        var recordState: [RawRecord] = []
        var issue: String?
        var audio: Audio?
        var imageOffset: Int?
        var jpegLength: Int?
        while position < boundary {
            guard boundary - position >= 8, let tag = data.dword(position), tag >> 24 == 0x17 else {
                issue = imageOffset == nil && entries.isEmpty ? "未见 0x17 厂商帧头。" : "厂商帧头包含未识别的尾部。"
                break
            }
            let start = position + 8
            guard let length = data.dword(position + 4), Int(length) <= boundary - start else {
                issue = "TLV \(hex(tag)) 声明长度越界。"
                break
            }
            let end = start + Int(length)
            let bytes = data.part(start..<end)
            entries.append(Entry(tag: hex(tag), length: bytes.count,
                                 sampleHex: previewHex(bytes), sampleTruncated: bytes.count > 32))
            switch tag {
            case 0x17000001:
                if bytes.count >= 8, let offset = bytes.dword(4), Int(offset) >= end, Int(offset) <= boundary {
                    imageOffset = Int(offset)
                    boundary = Int(offset)
                } else { issue = "JPEG 声明偏移无效。"; position = boundary; continue }
            case 0x17000002:
                if bytes.count >= 8, let length = bytes.dword(4), length >= 12 {
                    jpegLength = Int(length) - 12
                }
            case 0x17000006:
                if bytes.count >= 8, let l = bytes.word(0), let r = bytes.word(2),
                   let lp = bytes.word(4), let rp = bytes.word(6) {
                    audio = Audio(left: Int16(bitPattern: l), right: Int16(bitPattern: r),
                                  leftPeak: Int16(bitPattern: lp), rightPeak: Int16(bitPattern: rp))
                }
            case 0x17000007, 0x17000008:
                let raw = RawRecord(length: bytes.count, rawHex: previewHex(bytes, limit: 256), truncated: bytes.count > 256)
                if tag == 0x17000007 { pts.append(raw) } else { recordState.append(raw) }
            default: break
            }
            position = end
        }

        // Decode only the camera-declared JPEG extent (or an explicitly bare JPEG).
        // Keep rendered pixels out of the report and limit standalone decode memory.
        let jpeg: Data?
        if let start = imageOffset, let length = jpegLength, length <= data.count - start {
            jpeg = data.part(start..<(start + length))
        } else if data.starts(with: [0xff, 0xd8, 0xff]) {
            jpeg = data
        } else { jpeg = nil }
        let dimensions = jpeg.flatMap(decodeDimensions)
        return Self(entries: entries, audio: audio, pts: pts, recordState: recordState, jpegWidth: dimensions?.0,
                    jpegHeight: dimensions?.1, headerIssue: issue)
    }

    private static func decodeDimensions(_ bytes: Data) -> (Int, Int)? {
        guard bytes.starts(with: [0xff, 0xd8, 0xff]), bytes.suffix(2) == Data([0xff, 0xd9]),
              bytes.count <= 64 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height), width * height <= 33_554_432,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return (image.width, image.height)
    }
}
