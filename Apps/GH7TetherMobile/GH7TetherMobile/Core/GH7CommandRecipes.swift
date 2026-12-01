import Foundation

public struct GH7CommandRecipe: Equatable, Sendable {
    public let opcode: UInt16
    public let parameters: [UInt32]
    public let outData: Data?
    public let isReadOnly: Bool
    public init(opcode: UInt16, parameters: [UInt32] = [], outData: Data? = nil, isReadOnly: Bool) {
        self.opcode = opcode; self.parameters = parameters; self.outData = outData; self.isReadOnly = isReadOnly
    }
}

/// Encoders backed by saved static evidence. Constructing bytes does not authorize dispatch.
public enum GH7CommandRecipes {
    public static let deviceInfo = GH7CommandRecipe(opcode: 0x1001, isReadOnly: true)
    public static let liveViewFrame = GH7CommandRecipe(opcode: 0x9706, isReadOnly: true)
    public static let focusBar = GH7CommandRecipe(opcode: 0x9414, parameters: [0x12010040], isReadOnly: true)
    public static let cameraStatus = GH7CommandRecipe(opcode: 0x9414, parameters: [0x12000010], isReadOnly: true)
    public static let recordingElapsed = GH7CommandRecipe(opcode: 0x9414, parameters: [0x12000014], isReadOnly: true)
    public static let captureSinglePhoto = GH7CommandRecipe(opcode: 0x9404, parameters: [0x03000011], isReadOnly: false)
    public static func readParameter(_ parameter: CameraParameter) throws -> GH7CommandRecipe {
        let tag: UInt32
        switch parameter {
        case .iso: tag = 0x02000020
        case .shutter: tag = 0x02000030
        case .aperture: tag = 0x02000040
        case .whiteBalance: tag = 0x02000050
        }
        return GH7CommandRecipe(opcode: 0x9402, parameters: [tag], isReadOnly: true)
    }
    public static func writeParameter(_ parameter: CameraParameter, rawValue: UInt32) throws -> GH7CommandRecipe {
        let tag: UInt32; var value = Data()
        switch parameter {
        case .iso: tag = 0x02000021; PTPCodec.append(rawValue, to: &value)
        case .shutter: tag = 0x02000031; PTPCodec.append(rawValue, to: &value)
        case .aperture:
            guard rawValue <= UInt16.max else { throw GH7CameraError.malformed("光圈 raw value 超出 u16。") }
            tag = 0x02000041; PTPCodec.append(UInt16(rawValue), to: &value)
        case .whiteBalance:
            guard rawValue <= UInt16.max else { throw GH7CameraError.malformed("白平衡 raw value 超出 u16。") }
            tag = 0x02000051; PTPCodec.append(UInt16(rawValue), to: &value)
        }
        return GH7CommandRecipe(opcode: 0x9403, parameters: [tag],
                                outData: try PTPCodec.tlv(tag: tag, value: value), isReadOnly: false)
    }
    public static func movieStart() -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x940c, parameters: [0x07000011], isReadOnly: false)
    }
    /// Actual Tether caller passes 1; business meaning and GH7 acceptance remain unverified.
    /// Policy must still supply a model/firmware-specific experimentally accepted value.
    public static func movieStop(verifiedSelector: UInt8) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x940c, parameters: [0x07000012, UInt32(verifiedSelector)], isReadOnly: false)
    }
    public static var movieStopFromTetherEvidence: GH7CommandRecipe { movieStop(verifiedSelector: 1) }
    public static func liveView(start: Bool) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x9412, parameters: [start ? 0x0d000010 : 0x0d000011], isReadOnly: false)
    }
    public static func focus(_ direction: FocusDrive) throws -> GH7CommandRecipe {
        var value = Data(); PTPCodec.append(direction.rawValue, to: &value)
        return GH7CommandRecipe(opcode: 0x9416, parameters: [0x03010011],
                                outData: try PTPCodec.tlv(tag: 0x03010011, value: value), isReadOnly: false)
    }
    public static func menu(open: Bool) throws -> GH7CommandRecipe {
        let tag: UInt32 = open ? 0x09000021 : 0x09000022
        return GH7CommandRecipe(opcode: 0x9416, parameters: [tag],
                                outData: try PTPCodec.tlv(tag: tag, value: Data()), isReadOnly: false)
    }
    public static func parseParameter(_ parameter: CameraParameter, data: Data) throws -> UInt32 {
        let tag: UInt32; let width: Int
        switch parameter {
        case .iso: tag = 0x02000021; width = 4
        case .shutter: tag = 0x02000031; width = 4
        case .aperture: tag = 0x02000041; width = 2
        case .whiteBalance: tag = 0x02000051; width = 2
        }
        let records = try VendorTLV.parseAll(data)
        let matches = records.filter { $0.tag == tag }
        guard matches.count == 1, let record = matches.first, record.value.count == width else {
            throw GH7CameraError.malformed("参数 TLV 缺失、重复或长度不符。")
        }
        return width == 2 ? UInt32(try PTPCodec.uint16(record.value, at: 0)) : try PTPCodec.uint32(record.value, at: 0)
    }
    /// Do not infer recording/stopped from these values until the enum is validated.
    public static func parseCameraStatusRaw(_ data: Data) throws -> UInt16 {
        let matches = try VendorTLV.parseAll(data).filter { $0.tag == 0x12000013 }
        guard matches.count == 1, let match = matches.first, match.value.count == 2 else {
            throw GH7CameraError.malformed("CameraStatus TLV 结构不符。")
        }
        return try PTPCodec.uint16(match.value, at: 0)
    }
    /// Unit, rollover and sentinel values remain UNKNOWN.
    public static func parseRecordingElapsedRaw(_ data: Data) throws -> Int32 {
        let matches = try VendorTLV.parseAll(data).filter { $0.tag == 0x12000014 }
        guard matches.count == 1, let match = matches.first, match.value.count == 4 else {
            throw GH7CameraError.malformed("录像 elapsed TLV 结构不符。")
        }
        return Int32(bitPattern: try PTPCodec.uint32(match.value, at: 0))
    }
}
