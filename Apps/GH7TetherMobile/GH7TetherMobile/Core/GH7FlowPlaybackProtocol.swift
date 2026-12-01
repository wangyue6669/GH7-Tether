import Foundation

public struct GH7FlowTimeCode: Codable, Equatable, Sendable {
    public let hour: UInt8
    public let minute: UInt8
    public let second: UInt8
    public let frame: UInt8

    public init(hour: UInt8, minute: UInt8, second: UInt8, frame: UInt8) {
        self.hour = hour
        self.minute = minute
        self.second = second
        self.frame = frame
    }

    public var label: String {
        String(format: "%02d:%02d:%02d:%02d", hour, minute, second, frame)
    }
}

public struct GH7FlowClipRecord: Codable, Identifiable, Equatable, Sendable {
    public let handle: UInt32
    public let videoName: String
    public let globalClipID: String
    public let resolutionCode: UInt16
    public let scanFPSx100: UInt32
    public let timeCode: GH7FlowTimeCode
    public let audioSampleRate: UInt32
    public let audioChannels: UInt8
    public let audioBitDepth: UInt8
    public let reserved: UInt16
    public let totalFrames: UInt32
    public let audioType: UInt16
    public let capturedAt: Date
    public let cameraModel: String

    public var id: String { globalClipID }
    public var framesPerSecond: Double { Double(scanFPSx100) / 100 }
    public var durationSeconds: Double {
        framesPerSecond > 0 ? Double(totalFrames) / framesPerSecond : 0
    }
    public var resolutionLabel: String {
        resolutionCode == 4 ? "4K" : String(format: "规格 0x%04X", resolutionCode)
    }
    public var frameRateLabel: String {
        framesPerSecond > 0 ? String(format: "%.2fp", framesPerSecond) : "—"
    }
    public var audioLabel: String {
        "\(Double(audioSampleRate) / 1000) kHz · \(audioBitDepth)-bit · \(audioChannels)ch"
    }

    public init(handle: UInt32, videoName: String, globalClipID: String, resolutionCode: UInt16,
                scanFPSx100: UInt32, timeCode: GH7FlowTimeCode, audioSampleRate: UInt32,
                audioChannels: UInt8, audioBitDepth: UInt8, reserved: UInt16 = 0,
                totalFrames: UInt32, audioType: UInt16, capturedAt: Date = .now, cameraModel: String = "DC-GH7") {
        self.handle = handle
        self.videoName = videoName
        self.globalClipID = globalClipID
        self.resolutionCode = resolutionCode
        self.scanFPSx100 = scanFPSx100
        self.timeCode = timeCode
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.audioBitDepth = audioBitDepth
        self.reserved = reserved
        self.totalFrames = totalFrames
        self.audioType = audioType
        self.capturedAt = capturedAt
        self.cameraModel = cameraModel
    }

    public static func parse(_ data: Data, cameraModel: String = "DC-GH7", capturedAt: Date = .now) throws -> Self {
        let malformed = GH7CameraError.malformed("Flow 片段元数据长度或字段不符。")
        guard data.count >= 126, data.flowU32(0) == 0x51000011,
              let length = data.flowU32(4), length >= 118, Int(length) <= data.count - 8,
              let handle = data.flowU32(8), GH7FlowPlaybackCommand.validHandle(handle),
              let name = FlowWireText.decode(data.flowSlice(12..<37), allowShiftJIS: true),
              let clipID = FlowWireText.clipID(data.flowSlice(37..<102)),
              let resolution = data.flowU16(102), let fps = data.flowU32(104),
              let rate = data.flowU32(112), let reserved = data.flowU16(118),
              let frames = data.flowU32(120), let audioType = data.flowU16(124) else { throw malformed }
        let start = data.startIndex
        return Self(handle: handle, videoName: name, globalClipID: clipID, resolutionCode: resolution,
                    scanFPSx100: fps, timeCode: GH7FlowTimeCode(hour: data[start + 108], minute: data[start + 109],
                                                               second: data[start + 110], frame: data[start + 111]),
                    audioSampleRate: rate, audioChannels: data[start + 116], audioBitDepth: data[start + 117],
                    reserved: reserved, totalFrames: frames, audioType: audioType,
                    capturedAt: capturedAt, cameraModel: cameraModel)
    }
}

public enum GH7FlowPlaybackCommand {
    public static func flowState(_ enabled: Bool) -> GH7CommandRecipe {
        let tag: UInt32 = 0x51000021
        var bytes = words([tag, 2])
        PTPCodec.append(UInt16(enabled ? 1 : 0), to: &bytes)
        return recipe(0x9415, [tag], data: bytes)
    }

    public static func clipInfo(_ handle: UInt32) -> GH7CommandRecipe {
        recipe(0x9901, [0x51000011, handle], readOnly: true)
    }

    public static let recordStop = recipe(0x940c, [0x07000012])

    public static func playStart(_ clip: GH7FlowClipRecord) throws -> GH7CommandRecipe {
        guard validHandle(clip.handle),
              let name = FlowWireText.encode(clip.videoName, size: 25, allowShiftJIS: true),
              let clipID = FlowWireText.encode(clip.globalClipID, size: 65, allowShiftJIS: false),
              FlowWireText.clipID(clipID) != nil else {
            throw GH7CameraError.malformed("Flow 片段句柄或片段名称无效。")
        }
        return recipe(0x9905, [0x52000011],
                      data: words([0x52000011, 94, clip.handle]) + name + clipID)
    }

    public static let playPause = control(0x52000013)
    public static let playResume = control(0x52000014)
    public static let playEnd = control(0x52000012)

    public static func moveDrag(_ percent: UInt8) throws -> GH7CommandRecipe {
        guard percent <= 100 else { throw GH7CameraError.malformed("拖动比例必须在 0–100%。") }
        return recipe(0x9905, [0x52000015], data: words([0x52000015, 1]) + Data([percent]))
    }

    public static func moveDrop(_ position: UInt32) -> GH7CommandRecipe {
        recipe(0x9905, [0x52000016], data: words([0x52000016, 4, position]))
    }

    public static let monitorOn = recipe(0x9705, [0x800500f0])
    public static let monitorOff = recipe(0x9705, [0x800500f1])
    public static let video = recipe(0x9906, [], readOnly: true)
    public static let videoIndexed = recipe(0x9906, [0], readOnly: true)
    public static let audio = recipe(0x9907, [], readOnly: true)
    public static let audioIndexed = recipe(0x9907, [0], readOnly: true)

    public static func clipHandle(eventData: Data) throws -> UInt32? {
        let event = try PTPEvent.parse(eventData)
        return clipHandle(eventCode: event.code, parameters: event.parameters)
    }

    public static func clipHandle(eventCode: UInt16, parameters: [UInt32]) -> UInt32? {
        guard eventCode == 0xc217, let handle = parameters.first, validHandle(handle) else { return nil }
        return handle
    }

    public static func validate(_ command: GH7CommandRecipe) -> Bool {
        switch command.opcode {
        case 0x9415:
            return command == flowState(true) || command == flowState(false)
        case 0x940c:
            return command == recordStop
        case 0x9901:
            guard command.parameters.count == 2, validHandle(command.parameters[1]) else { return false }
            return command == clipInfo(command.parameters[1])
        case 0x9705:
            return command == monitorOn || command == monitorOff
        case 0x9906:
            return command == video || command == videoIndexed
        case 0x9907:
            return command == audio || command == audioIndexed
        case 0x9905:
            guard !command.isReadOnly, command.parameters.count == 1, let bytes = command.outData,
                  let tag = bytes.flowU32(0), command.parameters[0] == tag else { return false }
            switch tag {
            case 0x52000011:
                guard bytes.count == 102, bytes.flowU32(4) == 94, let handle = bytes.flowU32(8),
                      validHandle(handle) else { return false }
                return FlowWireText.decode(bytes.flowSlice(12..<37), allowShiftJIS: true) != nil
                    && FlowWireText.clipID(bytes.flowSlice(37..<102)) != nil
            case 0x52000012, 0x52000013, 0x52000014:
                return bytes.count == 8 && bytes.flowU32(4) == 0
            case 0x52000015:
                return bytes.count == 9 && bytes.flowU32(4) == 1 && bytes[bytes.startIndex + 8] <= 100
            case 0x52000016:
                return bytes.count == 12 && bytes.flowU32(4) == 4
            default:
                return false
            }
        default:
            return false
        }
    }

    static func validHandle(_ handle: UInt32) -> Bool {
        handle != 0 && handle != .max && handle != 0x07000021 && handle != 0x07000022
    }

    private static func control(_ tag: UInt32) -> GH7CommandRecipe {
        recipe(0x9905, [tag], data: words([tag, 0]))
    }

    private static func words(_ values: [UInt32]) -> Data {
        values.reduce(into: Data()) { PTPCodec.append($1, to: &$0) }
    }

    private static func recipe(_ opcode: UInt16, _ parameters: [UInt32],
                               data: Data? = nil, readOnly: Bool = false) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: opcode, parameters: parameters, outData: data, isReadOnly: readOnly)
    }
}

enum FlowWireText {
    static func clipID(_ field: Data) -> String? {
        guard field.count == 65, field.last == 0,
              field.dropLast().allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return String(data: field.dropLast(), encoding: .ascii)
    }

    static func decode(_ data: Data, allowShiftJIS: Bool) -> String? {
        let bytes = data.prefix { $0 != 0 }
        guard !bytes.isEmpty, bytes.count < data.count,
              data.dropFirst(bytes.count).allSatisfy({ $0 == 0 }) else { return nil }
        let value: String?
        if bytes.allSatisfy({ $0 < 0x80 }) {
            value = String(data: bytes, encoding: .ascii)
        } else if allowShiftJIS {
            value = String(data: bytes, encoding: .shiftJIS)
        } else {
            return nil
        }
        guard let value, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return value
    }

    static func encode(_ value: String, size: Int, allowShiftJIS: Bool) -> Data? {
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let encoded = value.data(using: .ascii) ?? (allowShiftJIS ? value.data(using: .shiftJIS) : nil)
        guard let bytes = encoded, bytes.count < size else { return nil }
        return bytes + Data(repeating: 0, count: size - bytes.count)
    }
}

extension Data {
    func flowU16(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        return withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    func flowU32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        return withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    func flowU64(_ offset: Int) -> UInt64? {
        guard offset >= 0, offset <= count - 8 else { return nil }
        return withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }

    func flowSlice(_ range: Range<Int>) -> Data {
        self[(startIndex + range.lowerBound)..<(startIndex + range.upperBound)]
    }
}
