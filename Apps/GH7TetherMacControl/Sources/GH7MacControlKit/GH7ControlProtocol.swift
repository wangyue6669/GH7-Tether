import Foundation
import GH7TetherCore

public enum GH7ControlParameter: UInt32, CaseIterable, Sendable {
    case iso = 0x02000021, shutterSpeed = 0x02000031, shutterAngle = 0x02000034
    case aperture = 0x02000041, whiteBalance = 0x02000051, colorTemperature = 0x02000052

    public var title: String {
        switch self {
        case .iso: return "ISO"
        case .shutterSpeed: return "快门速度"
        case .shutterAngle: return "快门角度"
        case .aperture: return "光圈"
        case .whiteBalance: return "白平衡模式"
        case .colorTemperature: return "白平衡色温(K)"
        }
    }

    var width: Int { self == .iso || self == .shutterSpeed ? 4 : 2 }
    var mainTag: UInt32 { rawValue & 0xfffffff0 }

    public func label(_ value: UInt32) -> String {
        switch self {
        case .iso: return value == UInt32.max ? "AUTO" : "ISO \(value)"
        case .shutterSpeed: return "原始值 \(value)"
        case .shutterAngle:
            let digits = value % 10 == 0 ? 1 : 2
            return String(format: "%.*f°", digits, Double(value) / 100)
        case .aperture: return String(format: "F%.1f", Double(value) / 10)
        case .colorTemperature: return "\(value)K"
        case .whiteBalance:
            return Self.whiteBalanceLabels[value] ?? String(format: "0x%04X", value)
        }
    }

    private static let whiteBalanceLabels: [UInt32: String] = [
        0x0002: "AWB", 0x8014: "AWBc", 0x8015: "AWBw", 0x0004: "日光", 0x8008: "阴天",
        0x800f: "阴影", 0x0006: "白炽灯", 0x800b: "白平衡1", 0x800c: "白平衡2", 0x800d: "白平衡3",
        0x800e: "白平衡4", 0x8010: "色温K1", 0x8011: "色温K2", 0x8012: "色温K3", 0x8013: "色温K4"
    ]
}

public struct GH7Capability: Equatable, Sendable, Codable {
    public let current: UInt32
    public let choices: [UInt32]

    public init(current: UInt32, choices: [UInt32]) {
        self.current = current
        self.choices = choices
    }
}

public enum GH7CapabilityParser {
    fileprivate static let headerSize = 28

    public static func parse(_ bytes: Data, expectedMainTag: UInt32) throws -> [GH7ControlParameter: GH7Capability] {
        guard bytes.count <= 1_048_576, GH7ControlParameter.allCases.contains(where: { $0.mainTag == expectedMainTag }) else {
            throw malformed("能力表超出边界或主标签未知")
        }
        let data = Data(bytes)
        let top = try header(data, at: 0, limit: data.count)
        guard top.tag == expectedMainTag, top.end == data.count,
              top.entries <= (data.count - headerSize) / headerSize else { throw malformed("主头长度或标签不符") }
        var offset = headerSize
        var capabilities: [GH7ControlParameter: GH7Capability] = [:]
        var subTags = Set<UInt32>()
        for _ in 0..<top.entries {
            let sub = try header(data, at: offset, limit: top.end)
            guard sub.tag & 0xfffffff0 == top.tag, subTags.insert(sub.tag).inserted,
                  sub.entries <= (sub.end - offset - headerSize) / 32 else { throw malformed("子标签、数量或长度不符") }
            offset += headerSize
            for _ in 0..<sub.entries {
                guard sub.end - offset >= 32 else { throw malformed("item 头被截断") }
                let length = Int(read(data, at: offset + 4))
                guard length >= 24, length <= sub.end - offset - 8 else { throw malformed("item 长度越界") }
                let end = offset + 8 + length
                if let parameter = GH7ControlParameter(rawValue: sub.tag) {
                    let type = read(data, at: offset + 24)
                    let form = read(data, at: offset + 28)
                    // The first value starts at +32. For u32 items it ends at byte 36.
                    let valueOffset = offset + 32
                    let width = parameter.width
                    guard type == (width == 4 ? 6 : 4), form == 2, end - valueOffset >= width + 4,
                          capabilities[parameter] == nil else { throw malformed("参数类型、枚举形式或条目数量不符") }
                    let current = read(data, at: valueOffset, width: width)
                    let count = Int(read(data, at: valueOffset + width))
                    let arrayOffset = valueOffset + width + 4
                    guard count <= (end - arrayOffset) / width, count * width == end - arrayOffset else {
                        throw malformed("枚举数量与 item 长度不符")
                    }
                    let choices = (0..<count).map { read(data, at: arrayOffset + $0 * width, width: width) }
                    guard Set(choices).count == choices.count else { throw malformed("枚举包含重复值") }
                    capabilities[parameter] = GH7Capability(current: current, choices: choices)
                }
                offset = end
            }
            guard offset == sub.end else { throw malformed("子块剩余字节与 item 数量不符") }
        }
        guard offset == top.end else { throw malformed("能力表有未声明尾部数据") }
        return capabilities
    }

    fileprivate static func header(_ data: Data, at offset: Int, limit: Int) throws -> (tag: UInt32, entries: Int, end: Int) {
        guard limit - offset >= headerSize,
              read(data, at: offset + 4) == 20,
              read(data, at: offset + 8) == 20,
              read(data, at: offset + 16) == 0 else { throw malformed("能力表块头不符") }
        let body = Int(read(data, at: offset + 24))
        guard body <= limit - offset - headerSize else { throw malformed("能力表块越界") }
        return (read(data, at: offset), Int(read(data, at: offset + 20)),
                offset + headerSize + body)
    }

    // All callers check the enclosing block before reading individual fields.
    fileprivate static func read(_ data: Data, at offset: Int, width: Int = 4) -> UInt32 {
        data.withUnsafeBytes { bytes in
            if width == 2 { return UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
            return UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    private static func malformed(_ reason: String) -> GH7CameraError { .malformed(reason + "。") }
}

private func value(_ data: Data, at offset: Int = 0, width: Int) throws -> UInt32 {
    if width == 2 { return UInt32(try PTPCodec.uint16(data, at: offset)) }
    return try PTPCodec.uint32(data, at: offset)
}

public struct GH7BodyState: Equatable, Sendable, Codable {
    public var remainingRaw: UInt32?
    public var stateRaw: UInt16?
    public var elapsedRaw: UInt32?
    public var focusBar: UInt16?
    public var batteryPercent: Int?
    public init() {}
}

public enum GH7LiveStateParser {
    public static func battery(_ data: Data) throws -> Int? {
        guard let payload = try VendorTLV.parseAll(data).first(where: { $0.tag == 0x16000011 })?.value,
              payload.count >= 8 else { return nil }
        let selector = try PTPCodec.uint16(payload, at: 2)
        let percent = try PTPCodec.uint16(payload, at: selector == 0 ? 4 : 6)
        return percent <= 100 ? Int(percent) : nil
    }

    public static func parameters(_ data: Data) throws -> [GH7ControlParameter: UInt32] {
        var result: [GH7ControlParameter: UInt32] = [:]
        for record in try VendorTLV.parseAll(data) {
            guard let parameter = GH7ControlParameter(rawValue: record.tag) else { continue }
            guard result[parameter] == nil, record.value.count == parameter.width else {
                throw GH7CameraError.malformed("参数 TLV 重复或长度异常。")
            }
            result[parameter] = try value(record.value, width: parameter.width)
        }
        return result
    }

    public static func body(_ data: Data) throws -> GH7BodyState {
        var state = GH7BodyState()
        var tags = Set<UInt32>()
        for record in try VendorTLV.parseAll(data) {
            let width: Int
            switch record.tag {
            case 0x12000012, 0x12000014: width = 4
            case 0x12000013, 0x12010041: width = 2
            default: continue
            }
            guard tags.insert(record.tag).inserted, record.value.count == width else {
                throw GH7CameraError.malformed("机身状态 TLV 重复或长度异常。")
            }
            let raw = try value(record.value, width: width)
            switch record.tag {
            case 0x12000012: state.remainingRaw = raw
            case 0x12000013: state.stateRaw = UInt16(raw)
            case 0x12000014: state.elapsedRaw = raw
            case 0x12010041: state.focusBar = UInt16(raw)
            default: break
            }
        }
        return state
    }
}

public struct GH7LiveViewQuality: Equatable, Hashable, Sendable, Identifiable {
    public let height: UInt16
    public let width: UInt16
    public let qualityParam: UInt16
    public let frequency: UInt16
    public let rawEntry: Data

    public var id: Data { rawEntry }
    public var pixelArea: UInt32 { UInt32(width) * UInt32(height) }
    public var shortLabel: String { width >= 1200 ? "高清 720p" : width >= 900 ? "均衡 544p" : "省流 360p" }
    public var detailLabel: String { "\(width)×\(height) · \(frequency)Hz" }

    fileprivate init(_ data: Data) throws {
        guard data.count == 8 else { throw GH7CameraError.malformed("取景画质条目必须为 8 字节。") }
        let entry = Data(data)
        height = try PTPCodec.uint16(entry, at: 0)
        width = try PTPCodec.uint16(entry, at: 2)
        qualityParam = try PTPCodec.uint16(entry, at: 4)
        frequency = try PTPCodec.uint16(entry, at: 6)
        rawEntry = entry
    }
}

public enum GH7LiveViewQualityParser {
    public static func list(_ data: Data) throws -> [GH7LiveViewQuality] {
        let table = try payload(data, tag: 0x0d800012)
        let count = Int(try PTPCodec.uint16(table, at: 0))
        guard try PTPCodec.uint16(table, at: 2) == 8,
              count <= LiveViewConfigurationCodec.maximumRecommendedRecords,
              table.count == 4 + count * 8 else {
            throw GH7CameraError.malformed("取景画质表的步长、数量或长度不符。")
        }
        let entries = try (0..<count).map {
            try GH7LiveViewQuality(Data(table.dropFirst(4 + $0 * 8).prefix(8)))
        }
        var seen = Set<GH7LiveViewQuality>()
        return entries.filter { seen.insert($0).inserted }.sorted { $0.pixelArea < $1.pixelArea }
    }

    public static func current(_ data: Data) throws -> GH7LiveViewQuality {
        try GH7LiveViewQuality(payload(data, tag: 0x0d800011))
    }

    private static func payload(_ data: Data, tag: UInt32) throws -> Data {
        guard data.count <= 8_192 else { throw GH7CameraError.malformed("取景画质回读超出长度边界。") }
        let records = try VendorTLV.parseAll(data)
        guard records.count == 1, let record = records.first, record.tag == tag else {
            throw GH7CameraError.malformed("取景画质 TLV 标签或记录数量不符。")
        }
        return record.value
    }
}

public enum GH7ControlCommandBuilder {
    public static let liveViewQualityList = LiveViewConfigurationCodec.readRecommended
    public static let liveViewQualityCurrent = LiveViewConfigurationCodec.readCurrent

    /// The session must verify membership in its current camera-advertised table before sending.
    public static func setLiveViewQuality(_ quality: GH7LiveViewQuality) throws -> GH7CommandRecipe {
        let tag: UInt32 = 0x0d800011
        return GH7CommandRecipe(opcode: 0x9415, parameters: [tag],
                                outData: try PTPCodec.tlv(tag: tag, value: quality.rawEntry), isReadOnly: false)
    }

    public static let recordingFormat = GH7CommandRecipe(opcode: 0x9408, parameters: [0x06000010], isReadOnly: true)
    public static let recordingFormatCapability =
        GH7CommandRecipe(opcode: 0x9108, parameters: [0x06000010, 0, 0], isReadOnly: true)
    public static let recordingFilterStatus = GH7CommandRecipe(opcode: 0x9408, parameters: [0x06000030], isReadOnly: true)
    public static let recordingFilterCapability =
        GH7CommandRecipe(opcode: 0x9108, parameters: [0x06000030, 0, 0], isReadOnly: true)

    public static func setRecordingFormatCode(_ code: UInt16) throws -> GH7CommandRecipe {
        var payload = Data()
        PTPCodec.append(code, to: &payload)
        return try recordingSetter(tag: 0x06000014, payload: payload)
    }

    public static func setRecordingQualityID(_ id: UInt16) throws -> GH7CommandRecipe {
        var payload = Data()
        PTPCodec.append(id, to: &payload)
        return try recordingSetter(tag: 0x06000013, payload: payload)
    }

    public static func setRecordingFrameRateFilter(_ raw: UInt32) throws -> GH7CommandRecipe {
        var payload = Data()
        PTPCodec.append(raw, to: &payload)
        return try recordingSetter(tag: 0x06000031, payload: payload)
    }

    private static func recordingSetter(tag: UInt32, payload: Data) throws -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x9409, parameters: [tag],
                         outData: try PTPCodec.tlv(tag: tag, value: payload), isReadOnly: false)
    }

    public static let battery = GH7CommandRecipe(opcode: 0x9414, parameters: [0x16000010], isReadOnly: true)

    public static func write(_ parameter: GH7ControlParameter, value: UInt32) throws -> GH7CommandRecipe {
        var bytes = Data()
        if parameter.width == 2 {
            guard let narrow = UInt16(exactly: value) else { throw GH7CameraError.malformed("参数值超出 u16。") }
            PTPCodec.append(narrow, to: &bytes)
        } else { PTPCodec.append(value, to: &bytes) }
        return GH7CommandRecipe(opcode: 0x9403, parameters: [parameter.rawValue],
                                outData: try PTPCodec.tlv(tag: parameter.rawValue, value: bytes), isReadOnly: false)
    }

    public static func read(_ parameter: GH7ControlParameter) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x9402, parameters: [parameter.mainTag], isReadOnly: true)
    }

    public static func capability(mainTag: UInt32, sizeOnly: Bool) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: sizeOnly ? 0x9107 : 0x9108, parameters: [mainTag, 0, 0], isReadOnly: true)
    }

    public static func menu(open: Bool) throws -> GH7CommandRecipe { try GH7CommandRecipes.menu(open: open) }
    public static func focus(_ direction: FocusDrive) throws -> GH7CommandRecipe { try GH7CommandRecipes.focus(direction) }
    public static func focusDirectPosition(_ position: UInt32) throws -> GH7CommandRecipe {
        guard (1...65_535).contains(position) else { throw GH7CameraError.malformed("焦点位置必须在 1…65535 内。") }
        var value = Data()
        PTPCodec.append(position, to: &value)
        return try autofocusRecipe(tag: 0x03010031, value: value)
    }

    public static func focusEncoderPosition(_ position: Int32, speed: UInt32 = 1) throws -> GH7CommandRecipe {
        guard GH7FocusEncoderScale.isValid(position), speed <= 300 else {
            throw GH7CameraError.malformed("镜头编码器坐标必须在 −32768…32767 内，速度必须在 0…300 内。")
        }
        var value = Data()
        PTPCodec.append(UInt32(bitPattern: position), to: &value)
        PTPCodec.append(speed, to: &value)
        return try autofocusRecipe(tag: 0x03010032, value: value)
    }
    public static let capturePhoto = GH7CommandRecipes.captureSinglePhoto
    public static let startRecording = GH7CommandRecipes.movieStart()
    public static let stopRecording = GH7CommandRecipes.movieStopFromTetherEvidence

    public static let afOneshot = GH7CommandRecipe(opcode: 0x9405, parameters: [0x03000024], isReadOnly: false)

    public static func touchAF(x: UInt16, y: UInt16) throws -> GH7CommandRecipe {
        var value = try autofocusCoordinates(x: x, y: y)
        PTPCodec.append(UInt16(0), to: &value)
        return try autofocusRecipe(tag: 0x03000026, value: value)
    }

    public static func afAreaStart(x: UInt16, y: UInt16) throws -> GH7CommandRecipe {
        try autofocusRecipe(tag: 0x030000a1, value: autofocusCoordinates(x: x, y: y))
    }

    public static func afAreaEnd() throws -> GH7CommandRecipe {
        try autofocusRecipe(tag: 0x030000a4, value: Data())
    }

    private static func autofocusCoordinates(x: UInt16, y: UInt16) throws -> Data {
        guard x <= 999, y <= 999 else {
            throw GH7CameraError.malformed("对焦坐标必须在 0…999 内。")
        }
        var value = Data()
        PTPCodec.append(x, to: &value)
        PTPCodec.append(y, to: &value)
        return value
    }

    private static func autofocusRecipe(tag: UInt32, value: Data) throws -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x9416, parameters: [tag],
                         outData: try PTPCodec.tlv(tag: tag, value: value), isReadOnly: false)
    }

    public static func touch(down: Bool, x: UInt16, y: UInt16) throws -> GH7CommandRecipe {
        let tag: UInt32 = down ? 0x09000023 : 0x09000024
        var bytes = Data()
        PTPCodec.append(x, to: &bytes)
        PTPCodec.append(y, to: &bytes)
        return GH7CommandRecipe(opcode: 0x9416, parameters: [tag],
                                outData: try PTPCodec.tlv(tag: tag, value: bytes), isReadOnly: false)
    }
}

public struct GH7RecordingFormat: Equatable, Sendable, Codable {
    public let width: Int
    public let height: Int
    public let fpsLabel: String
    public let resolutionBadge: String
    public let aspectBadge: String
    public let bitrateMbps: Int?
    public let isHLG: Bool
    public let summary: String
}

public struct GH7RecordingResolution: Hashable, Sendable, Identifiable, Codable {
    public let width: Int
    public let height: Int
    private let unknownCode: UInt16?

    fileprivate init(pixelsCode: UInt16) {
        let index = Int(pixelsCode)
        let sizes = GH7RecordingFormatParser.pixelSizes
        if sizes.indices.contains(index) {
            let (knownWidth, knownHeight) = sizes[index]
            width = knownWidth
            height = knownHeight
            unknownCode = nil
        } else {
            width = 0
            height = 0
            unknownCode = pixelsCode
        }
    }

    public var id: Self { self }
    public var area: Int { width * height }
    public var dimensionsLabel: String { unknownCode.map { "像素码 \($0)" } ?? "\(width)×\(height)" }

    public var badge: String {
        if let unknownCode { return "像素 \(unknownCode)" }
        switch (width, height) {
        case (5760, 4320): return "5.8K"
        case (5728, 3024): return "5.7K"
        case (4096, 2160): return "C4K"
        case (3840, 2160), (3840, 2880): return "4K"
        case (1920, 1080): return "1080P"
        default:
            if width >= 7_600 { return "8K" }
            if width >= 5_880 { return "6K" }
            if width >= 5_700 { return "5.7K" }
            if width >= 4_900 { return "5K" }
            if width >= 3_800 { return "4K" }
            return "\(height)P"
        }
    }

    public var aspectBadge: String {
        guard unknownCode == nil else { return "—" }
        let ratios: [(Int, Int)] = [(16, 9), (17, 9), (3, 2), (4, 3), (12, 5)]
        let ratio = Double(width) / Double(height)
        return ratios.min {
            abs(Double($0.0) / Double($0.1) - ratio) < abs(Double($1.0) / Double($1.1) - ratio)
        }.map { "\($0.0):\($0.1)" } ?? "—"
    }
}

public struct GH7RecordingFormatEntry: Equatable, Sendable, Identifiable, Codable {
    public let id: UInt16
    public let rateRaw: UInt32
    public let pixelsCode: UInt16
    public let compressionBits: UInt16
    public let bitrateMbps: Int
    public let vfr: Bool
    public let hlg: Bool
    public let slowAndQuick: Bool
    public let cfexpress: Bool
    public let sd: Bool
    public let ssd: Bool
    public let resolution: GH7RecordingResolution

    fileprivate init(_ bytes: Data, at start: Int) throws {
        func word(_ offset: Int) throws -> UInt16 {
            try PTPCodec.uint16(bytes, at: start + offset)
        }
        id = try word(0)
        rateRaw = try PTPCodec.uint32(bytes, at: start + 2)
        guard (1...120_000).contains(rateRaw & 0x7fff_ffff) else {
            throw GH7CameraError.malformed("录像帧率超出边界。")
        }
        pixelsCode = try word(6)
        compressionBits = try word(8)
        bitrateMbps = Int(try word(10))
        vfr = try word(12) == 1
        hlg = try word(14) == 1
        slowAndQuick = try word(16) == 1
        cfexpress = try word(18) == 1
        sd = try word(20) == 1
        ssd = try word(22) == 1
        resolution = GH7RecordingResolution(pixelsCode: pixelsCode)
    }

    public var progressive: Bool { rateRaw & 0x8000_0000 != 0 }
    public var fps100: UInt32 { rateRaw & 0x7fff_ffff }
    public var fpsLabel: String { Self.numericRateLabel(rateRaw) }
    public var frameRateLabel: String { Self.rateLabel(rateRaw) }
    public var codecLabel: String { Self.codecs[compressionBits]?.label ?? String(format: "编码 0x%04X", compressionBits) }
    public var bitDepth: Int? { Self.codecs[compressionBits]?.depth }
    public var chroma: String? { Self.codecs[compressionBits]?.chroma }

    public var storageLabel: String {
        var media: [String] = []
        if cfexpress { media.append("CFx") }
        if sd { media.append("SD") }
        if ssd { media.append("SSD") }
        if media.isEmpty { return "介质未标注" }
        return (sd ? "" : "仅 ") + media.joined(separator: " / ")
    }

    public var recordingFormat: GH7RecordingFormat? {
        guard resolution.width > 0 else { return nil }
        let badge = resolution.badge
        let bitrate = (1..<65_535).contains(bitrateMbps) ? bitrateMbps : nil
        var details = [badge, frameRateLabel, codecLabel]
        if let bitrate { details.append("\(bitrate) Mbps") }
        if hlg { details.append("HLG") }
        return GH7RecordingFormat(width: resolution.width, height: resolution.height, fpsLabel: fpsLabel,
            resolutionBadge: badge, aspectBadge: resolution.aspectBadge, bitrateMbps: bitrate, isHLG: hlg,
            summary: details.joined(separator: " · "))
    }

    public static func rateLabel(_ raw: UInt32) -> String {
        if raw == UInt32.max { return "不限" }
        return numericRateLabel(raw) + (raw & 0x8000_0000 != 0 ? "p" : "i")
    }

    private static func numericRateLabel(_ raw: UInt32) -> String {
        let hundredths = raw & 0x7fff_ffff
        if hundredths.isMultiple(of: 100) { return String(hundredths / 100) }
        return String(format: "%u.%02u", hundredths / 100, hundredths % 100)
    }

    private static let codecs: [UInt16: (label: String, depth: Int, chroma: String)] = [
        0x0010: ("4:2:0 8-bit LongGOP", 8, "4:2:0"),
        0x0110: ("4:2:0 10-bit LongGOP", 10, "4:2:0"),
        0x1100: ("4:2:2 10-bit ALL-I", 10, "4:2:2"),
        0x1110: ("4:2:2 10-bit LongGOP", 10, "4:2:2"),
        0x1140: ("ProRes 422 HQ", 10, "4:2:2"),
        0x1150: ("ProRes 422", 10, "4:2:2"),
        0x2220: ("ProRes RAW HQ", 12, "RAW"),
        0x2230: ("ProRes RAW", 12, "RAW")
    ]
}

public struct GH7RecordingFormatCatalog: Equatable, Sendable, Codable {
    public let currentFormatCode: UInt16?
    public let currentQualityID: UInt16
    public let availableFormatCodes: [UInt16]
    public let allowedQualityIDs: [UInt16]
    public let entries: [GH7RecordingFormatEntry]

    public var current: GH7RecordingFormatEntry? { entries.first { $0.id == currentQualityID } }

    public static func shortLabel(for code: UInt16) -> String {
        switch code {
        case 6: return "ProRes"
        case 7: return "MP4 Lite"
        default: return formatLabel(for: code)
        }
    }

    public static func formatLabel(for code: UInt16) -> String {
        switch code {
        case 2: return "MP4"
        case 3: return "MOV"
        case 6: return "Apple ProRes"
        case 7: return "MP4 (Lite)"
        default: return "格式 \(code)"
        }
    }
}

public struct GH7RecordingFilterState: Equatable, Sendable, Codable {
    public let currentFrameRateRaw: UInt32?
    public let allowedFrameRateRaws: [UInt32]

    public init(currentFrameRateRaw: UInt32?, allowedFrameRateRaws: [UInt32]) {
        self.currentFrameRateRaw = currentFrameRateRaw
        self.allowedFrameRateRaws = allowedFrameRateRaws
    }

    public var isFiltered: Bool { currentFrameRateRaw.map { $0 != UInt32.max } ?? false }
}

public enum GH7RecordingFormatParser {
    public static func parse(_ data: Data) throws -> GH7RecordingFormat? {
        try catalog(data, capability: nil)?.current?.recordingFormat
    }

    public static func catalog(_ status: Data, capability: Data?) throws -> GH7RecordingFormatCatalog? {
        let records = try relevantRecords(status, tags: [0x06000013, 0x06000014, 0x0600001a])
        guard let selection = records[0x06000013], let table = records[0x0600001a] else { return nil }
        guard selection.count == 2 else { throw malformed("录像质量 ID 长度无效") }
        let qualityID = try PTPCodec.uint16(selection, at: 0)
        let format = try records[0x06000014].map {
            guard $0.count == 2 else { throw malformed("录像格式码长度无效") }
            return try PTPCodec.uint16($0, at: 0)
        }
        // The wire table commonly starts immediately. The vendor SDK also documents a 90-byte prefix.
        guard let layout = try layoutForTable(table, base: 0) ?? layoutForTable(table, base: 90) else {
            throw malformed("录像详情表数量、步长或边界无效")
        }
        let entries = try (0..<layout.count).map {
            try GH7RecordingFormatEntry(table, at: layout.start + $0 * layout.stride)
        }
        let entryIDs = Set(entries.map(\.id))
        guard entryIDs.count == entries.count else { throw malformed("录像质量 ID 重复") }

        let lists = try capability.map {
            try enumerations($0, rootTag: 0x06000010, widths: [0x06000013: 2, 0x06000014: 2])
        } ?? [:]
        let formats = (lists[0x06000014] ?? []).compactMap { UInt16(exactly: $0) }
        let qualityIDs = (lists[0x06000013] ?? []).compactMap { UInt16(exactly: $0) }
            .filter { entryIDs.contains($0) }
        return GH7RecordingFormatCatalog(currentFormatCode: format, currentQualityID: qualityID,
            availableFormatCodes: formats, allowedQualityIDs: qualityIDs, entries: entries)
    }

    public static func filter(status: Data?, capability: Data?) throws -> GH7RecordingFilterState {
        let current = try status.flatMap {
            try relevantRecords($0, tags: [0x06000031])[0x06000031].map { bytes in
                guard bytes.count == 4 else { throw malformed("帧率筛选值长度无效") }
                return try PTPCodec.uint32(bytes, at: 0)
            }
        }
        let lists = try capability.map {
            try enumerations($0, rootTag: 0x06000030, widths: [0x06000031: 4])
        } ?? [:]
        return GH7RecordingFilterState(currentFrameRateRaw: current, allowedFrameRateRaws: lists[0x06000031] ?? [])
    }

    private static func relevantRecords(_ data: Data, tags: Set<UInt32>) throws -> [UInt32: Data] {
        guard data.count <= 65_536 else { throw malformed("录像规格响应超出边界") }
        var result: [UInt32: Data] = [:]
        for row in try VendorTLV.parseAll(data) where tags.contains(row.tag) {
            guard result[row.tag] == nil else { throw malformed("录像规格记录重复") }
            result[row.tag] = row.value
        }
        return result
    }

    private static func enumerations(_ bytes: Data, rootTag: UInt32, widths: [UInt32: Int]) throws -> [UInt32: [UInt32]] {
        guard bytes.count <= 262_144 else { throw malformed("录像规格能力表超出边界") }
        let data = Data(bytes)
        let headerSize = GH7CapabilityParser.headerSize
        let root = try GH7CapabilityParser.header(data, at: 0, limit: data.count)
        guard root.tag == rootTag, root.end == data.count,
              root.entries <= (root.end - headerSize) / headerSize else {
            throw malformed("录像规格能力表头不符")
        }

        var result: [UInt32: [UInt32]] = [:]
        var offset = headerSize
        for _ in 0..<root.entries {
            let sub = try GH7CapabilityParser.header(data, at: offset, limit: root.end)
            guard sub.entries <= (sub.end - offset - headerSize) / 32 else {
                throw malformed("录像规格能力表条目数量不符")
            }
            offset += headerSize
            for _ in 0..<sub.entries {
                guard sub.end - offset >= 32 else { throw malformed("录像规格能力表条目头截断") }
                let length = Int(GH7CapabilityParser.read(data, at: offset + 4))
                guard length >= 24, length <= sub.end - offset - 8 else {
                    throw malformed("录像规格能力表条目长度无效")
                }
                let end = offset + 8 + length
                if let width = widths[sub.tag], GH7CapabilityParser.read(data, at: offset + 28) == 2 {
                    let descriptorType = GH7CapabilityParser.read(data, at: offset + 24)
                    let valueOffset = offset + 32
                    guard descriptorType == (width == 2 ? 4 : 6), end - valueOffset >= width + 4 else {
                        throw malformed("录像规格能力表枚举类型无效")
                    }
                    let count = Int(GH7CapabilityParser.read(data, at: valueOffset + width))
                    let start = valueOffset + width + 4
                    guard count <= 512, count <= (end - start) / width, start + count * width == end else {
                        throw malformed("录像规格能力表枚举数量不符")
                    }
                    var seen = Set<UInt32>()
                    let choices = (0..<count).map {
                        GH7CapabilityParser.read(data, at: start + $0 * width, width: width)
                    }.filter { seen.insert($0).inserted }
                    if let prior = result[sub.tag] {
                        let included = Set(choices)
                        result[sub.tag] = prior.filter { included.contains($0) }
                    } else {
                        result[sub.tag] = choices
                    }
                }
                offset = end
            }
            guard offset == sub.end else { throw malformed("录像规格能力表子块尾部长度无效") }
        }
        guard offset == root.end else { throw malformed("录像规格能力表含未声明的尾部数据") }
        return result
    }

    private static func layoutForTable(_ data: Data, base: Int) throws -> (count: Int, stride: Int, start: Int)? {
        guard data.count >= base + 6 else { return nil }
        let count = Int(try PTPCodec.uint16(data, at: base))
        let stride = Int(try PTPCodec.uint16(data, at: base + 2))
        let start = base + 6
        guard (1...512).contains(count), (24...512).contains(stride),
              count <= (data.count - start) / stride, start + count * stride == data.count else { return nil }
        return (count, stride, start)
    }

    private static func malformed(_ reason: String) -> GH7CameraError { .malformed(reason + "。") }

    // Panasonic's recording table pixel codes, indexed by the raw UInt16.
    fileprivate static let pixelSizes: [(Int, Int)] = [
        (5952,3968),(5376,3584),(5888,3312),(4096,2160),(3840,2160),(4992,3744),(3328,2496),
        (3840,2160),(1920,1080),(1280,720),(800,480),(640,480),(320,240),(4992,3744),(5760,4320),
        (5728,3024),(4352,3264),(4096,2160),(3680,2760),(3536,2656),(5888,3312),(4128,2176),
        (5760,4320),(5728,3024),(4352,3264),(5952,3136),(3328,2496),(4128,2176),(5776,3056),
        (3840,2560),(6000,4000),(5952,2512),(4096,1728),(8064,5376),(8128,4288),(7680,4320),
        (7200,4800),(4736,3552),(5760,3040),(3840,2880),(4800,3600),(8128,5418),(8128,4302),
        (7232,4820),(4752,3568),(5088,3392),(4800,3600),(6432,4288)
    ]
}
