import Foundation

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
}

public struct GH7BodyState: Equatable, Sendable, Codable {
    public var remainingRaw: UInt32?
    public var stateRaw: UInt16?
    public var elapsedRaw: UInt32?
    public var focusBar: UInt16?
    public var batteryPercent: Int?
    public init() {}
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

    public var isRAW: Bool {
        summary.localizedCaseInsensitiveContains("ProRes RAW")
    }
}

public struct GH7RecordingResolution: Hashable, Sendable, Identifiable, Codable {
    public let width: Int
    public let height: Int
    private let unknownCode: UInt16?

    init(width: Int, height: Int, unknownCode: UInt16? = nil) {
        self.width = width
        self.height = height
        self.unknownCode = unknownCode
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

    public var isFiltered: Bool { currentFrameRateRaw.map { $0 != UInt32.max } ?? false }
}

struct GH7MobileWirelessSnapshot: Codable, Sendable, Equatable {
    var model: String? = nil
    var firmware: String? = nil
    var fps: Double = 0
    var recordingFormat: GH7RecordingFormat? = nil
    var recordingCatalog: GH7RecordingFormatCatalog? = nil
    var recordingFilter: GH7RecordingFilterState? = nil
    var switchingRecordingFormat = false
    var recordingFormatNotice: String? = nil
    var canChangeRecordingFormat = false
    var jpegBytes: Int? = nil
    var audioLevel: GH7AudioLevel? = nil
    var usbMode: GH7USBMode? = nil
    var cameraMenuSupported: Bool? = nil
    var parameters: [UInt32: UInt32] = [:]
    var capabilities: [UInt32: GH7Capability] = [:]
    var body = GH7BodyState()
    var menu = false
    var workflow: GH7WorkflowSnapshot? = nil
    var opticalFocus: GH7OpticalFocusState? = nil
    var opticalMagnifyActive: Bool? = nil
    var switchingQuality: Bool? = nil
    var recordingStart: Date? = nil
    var videoShutterMode = false
    var error: String? = nil

    static func decode(_ data: Data) -> Self? {
        guard data.count <= GH7WirelessPacket.Kind.snapshot.maximumPayload,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              (0...120).contains(value.fps), value.workflow?.valid != false, value.opticalFocus?.valid != false,
              value.audioLevel?.valid != false,
              value.capabilities.values.allSatisfy({ $0.choices.count <= 1024 }),
              value.body.batteryPercent.map({ (0...100).contains($0) }) ?? true,
              (value.recordingCatalog?.entries.count ?? 0) <= 512,
              value.recordingCatalog?.entries.allSatisfy({
                  (0...8192).contains($0.resolution.width) && (0...8192).contains($0.resolution.height) &&
                      (1...120_000).contains($0.rateRaw & 0x7fff_ffff)
              }) != false else { return nil }
        return value
    }
}
