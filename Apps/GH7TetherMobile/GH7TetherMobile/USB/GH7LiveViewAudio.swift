import Foundation
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

public struct GH7AudioLevel: Equatable, Codable, Sendable {
    public static let maxLevel = 24

    public let leftLevel: Int
    public let rightLevel: Int
    public let leftPeak: Int
    public let rightPeak: Int
    public let leftDB: Int?
    public let rightDB: Int?
    public let scale: Int

    public init(leftLevel: Int, rightLevel: Int, leftPeak: Int, rightPeak: Int,
                leftDB: Int? = nil, rightDB: Int? = nil, scale: Int = GH7AudioLevel.maxLevel) {
        self.scale = max(1, min(Int(UInt16.max), scale))
        func clamped(_ value: Int) -> Int { min(max(1, min(Int(UInt16.max), scale)), max(0, value)) }
        self.leftLevel = clamped(leftLevel)
        self.rightLevel = clamped(rightLevel)
        self.leftPeak = clamped(leftPeak)
        self.rightPeak = clamped(rightPeak)
        self.leftDB = leftDB
        self.rightDB = rightDB
    }

    private enum CodingKeys: String, CodingKey {
        case leftLevel, rightLevel, leftPeak, rightPeak, leftDB, rightDB, scale
        case rawLeftLevel, rawRightLevel, rawLeftPeak, rawRightPeak
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let displayed = try [fields.decode(Int.self, forKey: .leftLevel), fields.decode(Int.self, forKey: .rightLevel),
                             fields.decode(Int.self, forKey: .leftPeak), fields.decode(Int.self, forKey: .rightPeak)]
        let raw = try [fields.decodeIfPresent(Int.self, forKey: .rawLeftLevel),
                       fields.decodeIfPresent(Int.self, forKey: .rawRightLevel),
                       fields.decodeIfPresent(Int.self, forKey: .rawLeftPeak),
                       fields.decodeIfPresent(Int.self, forKey: .rawRightPeak)]
        let scale = try fields.decodeIfPresent(Int.self, forKey: .scale) ?? Self.maxLevel
        let leftDB = try fields.decodeIfPresent(Int.self, forKey: .leftDB)
        let rightDB = try fields.decodeIfPresent(Int.self, forKey: .rightDB)
        let levels = raw.enumerated().map { index, level in level ?? displayed[index] }
        guard (1...Int(UInt16.max)).contains(scale),
              [leftDB, rightDB].compactMap({ $0 }).allSatisfy({ Int16(exactly: $0) != nil }),
              (!raw.contains(where: { $0 != nil }) || levels.allSatisfy({ (0...scale).contains($0) })) else {
            throw DecodingError.dataCorruptedError(forKey: .scale, in: fields, debugDescription: "非法音频满刻度或电平")
        }
        guard levels.allSatisfy({ (0...scale).contains($0) }) else {
            throw DecodingError.dataCorruptedError(forKey: .leftLevel, in: fields, debugDescription: "非法音频电平")
        }
        self.init(leftLevel: levels[0], rightLevel: levels[1], leftPeak: levels[2], rightPeak: levels[3],
                  leftDB: leftDB, rightDB: rightDB, scale: scale)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        // Older wireless viewers accept only the original 0...24 representation.
        func legacy(_ value: Int) -> Int { (value * Self.maxLevel + scale / 2) / scale }
        try fields.encode(legacy(leftLevel), forKey: .leftLevel)
        try fields.encode(legacy(rightLevel), forKey: .rightLevel)
        try fields.encode(legacy(leftPeak), forKey: .leftPeak)
        try fields.encode(legacy(rightPeak), forKey: .rightPeak)
        if scale != Self.maxLevel {
            try fields.encode(scale, forKey: .scale)
            try fields.encode(leftLevel, forKey: .rawLeftLevel)
            try fields.encode(rightLevel, forKey: .rawRightLevel)
            try fields.encode(leftPeak, forKey: .rawLeftPeak)
            try fields.encode(rightPeak, forKey: .rawRightPeak)
        }
        try fields.encodeIfPresent(leftDB, forKey: .leftDB)
        try fields.encodeIfPresent(rightDB, forKey: .rightDB)
    }

    public var valid: Bool {
        (1...Int(UInt16.max)).contains(scale) && [leftLevel, rightLevel, leftPeak, rightPeak].allSatisfy { (0...scale).contains($0) }
    }

    public var leftMeterLevel: Double {
        GH7AudioMeterBallistics.normalized(level: leftLevel, peak: leftPeak, db: leftDB, scale: scale)
    }

    public var rightMeterLevel: Double {
        GH7AudioMeterBallistics.normalized(level: rightLevel, peak: rightPeak, db: rightDB, scale: scale)
    }

    public var decibels: String {
        let left = GH7AudioMeterBallistics.validDecibels(level: leftLevel, peak: leftPeak, db: leftDB)
        let right = GH7AudioMeterBallistics.validDecibels(level: rightLevel, peak: rightPeak, db: rightDB)
        if let actual = [left, right].compactMap({ $0 }).max() { return "\(actual) dB" }
        let peak = max(leftLevel, rightLevel)
        guard peak > 0 else { return "−∞ dB" }
        return "\(Int((20 * log10(Double(peak) / Double(scale))).rounded())) dB"
    }

    public var approximateDecibels: String { decibels }

    public func litSegments(_ value: Int, segments: Int = 12) -> Int {
        (max(0, min(scale, value)) * segments + scale - 1) / scale
    }

    public func peakIndex(_ value: Int, segments: Int = 12) -> Int? {
        value > 0 ? litSegments(value, segments: segments) - 1 : nil
    }

    public static func illuminated(level: Int, segment: Int) -> Bool { 2 * segment < level }
    public static func isPeak(_ peak: Int, segment: Int) -> Bool { peak > 0 && (peak - 1) / 2 == segment }
}

public enum GH7USBMode: String, Codable, Sendable {
    case tether, flow

    public init?(productID: UInt16?) {
        switch productID {
        case 0x2382: self = .tether
        case 0x2384: self = .flow
        default: return nil
        }
    }

    public var label: String { self == .flow ? "LUMIX Flow 模式" : "PC(Tether) 模式" }
}

public struct GH7LiveViewMetadata: Sendable {
    public var audio: GH7AudioLevel?
    public var tags: [UInt32] = []
    public var pts: Data?
    public var recordState: Data?
    public var hasFlowTelemetry: Bool {
        pts != nil || recordState != nil || audio?.leftDB != nil
    }
}

public enum GH7LiveViewAudioParser {
    public static func inspect(rawPayload: Data, before imageOffset: Int? = nil) -> GH7LiveViewMetadata {
        rawPayload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var report = GH7LiveViewMetadata()
            var offset = 0
            var boundary = min(bytes.count, max(0, imageOffset ?? bytes.count))

            func dword(_ index: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            }

            func word(_ index: Int) -> UInt16 {
                UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt16.self))
            }

            func signed(_ index: Int) -> Int { Int(Int16(bitPattern: word(index))) }

            while boundary - offset >= 8 {
                let tag = dword(offset)
                guard tag >> 24 == 0x17 else { break }
                let length = Int(dword(offset + 4))
                let start = offset + 8
                guard length <= boundary - start else { break }
                let end = start + length

                switch tag {
                case 0x17000001:
                    guard length >= 8 else { return report }
                    let jpeg = Int(dword(start + 4))
                    guard (end...boundary).contains(jpeg) else { return report }
                    boundary = jpeg
                case 0x17000006 where report.audio == nil && length >= 8:
                    if length >= 16, dword(start) == 0x00010001 {
                        let reportedScale = length >= 30 ? Int(word(start + 28)) : 0
                        report.audio = GH7AudioLevel(leftLevel: signed(start + 4), rightLevel: signed(start + 6),
                            leftPeak: signed(start + 8), rightPeak: signed(start + 10),
                            leftDB: signed(start + 12), rightDB: signed(start + 14),
                            scale: reportedScale > 0 ? reportedScale : 25)
                    } else if length < 16 {
                        func legacy(_ i: Int) -> Int { max(0, Int(word(start + i)) - 1) }
                        report.audio = GH7AudioLevel(leftLevel: legacy(0), rightLevel: legacy(2),
                                                     leftPeak: legacy(4), rightPeak: legacy(6))
                    }
                case 0x17000007 where length > 0:
                    report.pts = Data(bytes[start..<min(end, start + 32)])
                case 0x17000008 where length > 0:
                    report.recordState = Data(bytes[start..<min(end, start + 32)])
                default: break
                }
                report.tags.append(tag)
                offset = end
            }
            return report
        }
    }
}

struct GH7LiveViewMetadataLog {
    private var pts: Data?
    private var recordState: Data?
    private var lastPTSAt = -Double.infinity

    mutating func changes(_ metadata: GH7LiveViewMetadata, at uptime: Double) -> [String] {
        func describe(_ bytes: Data?) -> String {
            bytes?.map { String(format: "%02X", $0) }.joined(separator: " ") ?? "未上报"
        }
        var messages: [String] = []
        // PTS usually changes every frame. Keep diagnostics off the hot per-frame logging path.
        if metadata.pts != pts, metadata.pts == nil || uptime - lastPTSAt >= 1 {
            pts = metadata.pts
            lastPTSAt = uptime
            messages.append("LiveView PTS 0x17000007 · \(describe(pts))")
        }
        if metadata.recordState != recordState {
            recordState = metadata.recordState
            messages.append("LiveView RecordStateInfo 0x17000008 · \(describe(recordState))")
        }
        return messages
    }
}

struct GH7FlowFrameRecovery {
    enum Action: Equatable {
        case softEnable, fullRestart

        var label: String {
            switch self {
            case .softEnable: return "快速重开"
            case .fullRestart: return "停流后重开"
            }
        }
    }

    static let restartSettleTime = 0.120
    private static let cooldown = 0.800
    private static let maxRounds = 3

    private(set) var rounds = 0
    private var firstEmptyAt: Double?
    private var lastRoundAt: Double?
    private var firstSoftFailureAt: Double?
    private var softFailures = 0
    private var awaitingFrameAfterRecordingChange = false

    static func isSoftResponse(_ code: UInt16) -> Bool { code == 0x2015 || code == 0x2019 }

    mutating func recordingDidChange() {
        self = Self()
        awaitingFrameAfterRecordingChange = true
    }

    mutating func frameDidArrive() { self = Self() }

    mutating func observeFailure(response: UInt16?, at uptime: Double) -> Action? {
        firstSoftFailureAt = firstSoftFailureAt ?? uptime
        softFailures += 1

        guard response == 0x2015 else {
            firstEmptyAt = nil
            return nil
        }
        if firstEmptyAt == nil { firstEmptyAt = uptime }
        guard rounds < Self.maxRounds, !hasTimedOut(at: uptime),
              lastRoundAt.map({ uptime >= $0 + Self.cooldown }) ?? true else { return nil }

        let firstAfterChange = rounds == 0 && awaitingFrameAfterRecordingChange
        guard firstAfterChange || uptime >= (firstEmptyAt ?? uptime) + 0.250 else { return nil }

        let action: Action = rounds == 0 && !firstAfterChange ? .softEnable : .fullRestart
        rounds += 1
        lastRoundAt = uptime
        firstEmptyAt = nil
        return action
    }

    mutating func roundDidFinish(at uptime: Double) {
        // A slow command pair must not consume the delay between attempts.
        lastRoundAt = uptime
    }

    func hasTimedOut(at uptime: Double) -> Bool {
        let timeout = awaitingFrameAfterRecordingChange ? 9.0 : 5.0
        guard softFailures >= 10, let firstSoftFailureAt else { return false }
        return uptime >= firstSoftFailureAt + timeout
    }
}

struct GH7StartupFramePacing {
    private var queries = 0
    mutating func needsFrame(now: Double, nextFrame: Double) -> Bool {
        queries += 1
        if queries < 2 && now < nextFrame { return false }
        queries = 0
        return true
    }
}
