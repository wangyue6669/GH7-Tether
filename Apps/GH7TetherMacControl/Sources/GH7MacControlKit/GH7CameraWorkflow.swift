import CoreGraphics
import Foundation
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

public enum GH7WorkflowParameter: UInt32, CaseIterable, Codable, Sendable {
    case photoStyle = 0x02000011
    case dualISO = 0x020001f1, lut1 = 0x020001f3, lut2 = 0x020001f8, lutOpacity = 0x020001f9
    case focusMode = 0x02000071, focusArea = 0x02000072, animal = 0x02000075
    case subject = 0x02000076, recognition = 0x02000077, subjectPart = 0x02000078, afMF = 0x02000121
    case photoTele = 0x020000b2, movieTele = 0x06000015
    case wbMode = 0x02000051, wbKelvin = 0x02000052, wbAB = 0x02000053, wbGM = 0x02000054

    var group: UInt32 { rawValue & 0xfffffff0 }
    var isWritable: Bool { self != .wbMode && self != .wbKelvin }
    var isWBOffset: Bool { self == .wbAB || self == .wbGM }

    public func label(_ value: UInt32) -> String {
        switch self {
        case .photoStyle:
            return Self.photoStyles.indices.contains(Int(value)) ? Self.photoStyles[Int(value)] : hex(value)
        case .dualISO: return [0: "自动", 1: "LOW", 2: "HIGH"][value] ?? hex(value)
        case .lut1, .lut2: return [0: "关闭", 1: "开启"][value] ?? hex(value)
        case .lutOpacity: return value <= 100 ? "\(value)%" : hex(value)
        case .focusMode: return [0: "AF", 3: "MF", 4: "AF-S", 5: "AF-C", 6: "AF-F"][value] ?? hex(value)
        case .focusArea: return [0: "单点", 1: "人脸／人眼", 2: "追踪", 3: "精确定点", 6: "225 点",
                                 14: "单点+", 15: "横／竖区域", 16: "方形区域", 17: "区域", 21: "全域"][value] ?? hex(value)
        case .animal, .recognition: return [0: "关闭", 1: "开启"][value] ?? hex(value)
        case .subject: return [0: "关闭", 4: "人", 5: "动物", 6: "车", 7: "摩托车", 8: "火车",
                               9: "飞机", 10: "自行车"][value] ?? hex(value)
        case .subjectPart: return [0: "眼／脸／身体", 1: "眼／脸", 2: "动物身体", 3: "动物眼／身体"][value] ?? hex(value)
        case .afMF: return [0: "AF", 1: "MF"][value] ?? hex(value)
        case .movieTele: return [4096: "关闭", 4097: "开启"][value] ?? hex(value)
        case .photoTele: return [0: "关闭", 2: "开启"][value] ?? hex(value)
        case .wbAB, .wbGM:
            guard let offset = GH7WorkflowCodec.wbOffset(value) else { return hex(value) }
            if offset == 0 { return "0" }
            let axis = self == .wbAB ? (offset > 0 ? "A" : "B") : (offset > 0 ? "G" : "M")
            return "\(axis)+\(abs(offset))"
        case .wbKelvin: return "\(value)K"
        case .wbMode: return hex(value)
        }
    }

    private func hex(_ value: UInt32) -> String { String(format: "0x%04X", value) }

    public static let photoStyles = [
        "标准", "生动", "自然", "单色", "风景", "肖像", "自定义模式 1", "电影模式动态范围",
        "电影模式视频", "V-Log L", "Like2100(HLG)", "自定义模式 2", "自定义模式 3", "自定义模式 4",
        "Like709", "L.单色", "Like2100(HLG)", "L.单色 D", "平直",
        "自定义 1", "自定义 2", "自定义 3", "自定义 4", "自定义 5",
        "自定义 6", "自定义 7", "自定义 8", "自定义 9", "自定义 10",
        "标准(HLG)", "Vivid(HLG)", "Natural(HLG)", "Flat(HLG)", "Landscape(HLG)", "Portrait(HLG)",
        "单色(HLG)", "L.Monochrome (HLG)", "L.Monochrome D(HLG)", "Cinelike D(HLG)", "Cinelike V(HLG)",
        "V-Log", "Cinelike D2", "Cinelike V2", "HLG", "L.新经典", "L.单色 S",
        "L.单色 S (HLG)", "L.新经典 (HLG)", "Like2100(HLG) 全系列", "实时 LUT", "LEICA 单色",
        "ARRI LogC3", "Cinelike A2", "UE160"
    ]
}

public struct GH7WorkflowChoice: Codable, Equatable, Sendable {
    public let width: Int
    public let current: UInt32
    public let choices: [UInt32]

    public func permits(_ value: UInt32) -> Bool {
        (width == 2 || width == 4) && choices.count > 1 && choices.contains(value)
            && (width == 4 || value <= UInt16.max)
    }
}

public struct GH7LevelReading: Codable, Equatable, Sendable {
    public let rollTenths: Int16
    public let pitchTenths: Int16
}

public struct GH7CameraCardSlot: Codable, Equatable, Sendable {
    public let slot: Int
    public var rawStatus: UInt16?
    public var remainingShots: UInt32?
    public var remainingSeconds: UInt32?
    public var isPresent: Bool? { rawStatus.map { $0 != 0 } }
    public var isWriteProtected: Bool { rawStatus == 2 }
}

public struct GH7CameraFocusBox: Codable, Equatable, Sendable {
    public enum Tint: String, Codable, Sendable { case white, green, red }
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let tint: Tint

    public var isValid: Bool { [x, y, width, height].allSatisfy { (0...1).contains($0) } && width > 0 && height > 0 }

    public func rect(in aspectFit: CGRect) -> CGRect {
        CGRect(x: aspectFit.minX + x * aspectFit.width, y: aspectFit.minY + y * aspectFit.height,
               width: width * aspectFit.width, height: height * aspectFit.height).intersection(aspectFit)
    }
}

public struct GH7CameraClock: Codable, Equatable, Sendable {
    public let year: UInt16, month: UInt16, day: UInt16, hour: UInt16, minute: UInt16

    public init(date: Date = .now, calendar: Calendar = Calendar(identifier: .gregorian)) {
        let pieces = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        year = UInt16(clamping: pieces.year ?? 0)
        month = UInt16(clamping: pieces.month ?? 0)
        day = UInt16(clamping: pieces.day ?? 0)
        hour = UInt16(clamping: pieces.hour ?? 0)
        minute = UInt16(clamping: pieces.minute ?? 0)
    }

    init(_ words: [UInt16]) {
        (year, month, day, hour, minute) = (words[0], words[1], words[2], words[3], words[4])
    }

    var words: [UInt16] { [year, month, day, hour, minute] }
    public var isValid: Bool {
        guard (2000...2099).contains(year), (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60 else { return false }
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(year: Int(year), month: Int(month), day: Int(day))
        return calendar.date(from: components).map { calendar.component(.day, from: $0) == Int(day) } ?? false
    }
}

public enum GH7WorkflowDrawer: String, Equatable, Sendable {
    case lut, lens, tint, guides, body
}

public enum GH7WorkflowAction: Codable, Equatable, Sendable {
    case set(GH7WorkflowParameter, UInt32)
    case calibrateWB(x: UInt16, y: UInt16)
    case focusBoxes(Bool)
    case setLCDVisible(Bool)
    case syncClock(GH7CameraClock)

    public var valid: Bool {
        switch self {
        case let .set(parameter, raw):
            guard parameter.isWritable else { return false }
            if parameter == .wbAB || parameter == .wbGM { return GH7WorkflowCodec.wbOffset(raw) != nil }
            return true
        case let .calibrateWB(x, y): return x <= 1000 && y <= 1000
        case .syncClock(let clock): return clock.isValid
        case .focusBoxes, .setLCDVisible: return true
        }
    }
}

public struct GH7WorkflowSnapshot: Codable, Equatable, Sendable {
    public var level: GH7LevelReading?
    public var values: [UInt32: UInt32]?
    public var capabilities: [UInt32: GH7WorkflowChoice]?
    public var focusBoxes: [GH7CameraFocusBox]?
    public var focusBoxesEnabled: Bool?
    public var focalLengthMm: UInt32?
    public var exTeleEnabled: Bool?
    public var activeTeleTag: UInt32?
    public var slots: [GH7CameraCardSlot]?
    public var afState: UInt16?
    public var afaeState: UInt16?
    public var afDisplayExtra: UInt16?
    public var expDiffThirds: Int16?
    public var lcdVisible: Bool?
    public var lcdReadbackConfirmed: Bool?
    public var cameraClock: GH7CameraClock?
    public var feedback: String?
    public var setupResponse: UInt16?

    public init() {}
    public func value(_ parameter: GH7WorkflowParameter) -> UInt32? { values?[parameter.rawValue] }
    public func choice(_ parameter: GH7WorkflowParameter) -> GH7WorkflowChoice? { capabilities?[parameter.rawValue] }
    public var tele: GH7WorkflowParameter? { activeTeleTag.flatMap(GH7WorkflowParameter.init(rawValue:)) }
    public var isCustomWBSlot: Bool { value(.wbMode).map { (0x800b...0x800e).contains($0) } ?? false }
    public var canCalibrateWB: Bool {
        isCustomWBSlot || (value(.wbMode) != nil && choice(.wbMode)?.choices.contains(0x800b) == true)
    }

    public var canProbeLCD: Bool { setupResponse == nil && lcdVisible == nil }
    public var canChangeLCD: Bool { setupResponse == nil }

    public func wbOffsets(for parameter: GH7WorkflowParameter) -> [Int] {
        guard parameter.isWBOffset else { return [] }
        if let choices = choice(parameter)?.choices, !choices.isEmpty {
            return Set(choices.compactMap(GH7WorkflowCodec.wbOffset)).sorted()
        }
        guard value(.wbMode) != nil || value(parameter) != nil || choice(parameter) != nil else { return [] }
        return Array(-9...9)
    }
    public var valid: Bool {
        (values?.count ?? 0) <= GH7WorkflowParameter.allCases.count &&
        (capabilities?.count ?? 0) <= GH7WorkflowParameter.allCases.count &&
        capabilities?.values.allSatisfy { [2, 4].contains($0.width) && $0.choices.count <= 256 } != false &&
        (slots?.count ?? 0) <= 2 && (focusBoxes?.count ?? 0) <= 21 &&
        focusBoxes?.allSatisfy(\.isValid) != false &&
        level.map { abs(Int($0.rollTenths)) <= 1800 && abs(Int($0.pitchTenths)) <= 900 } != false
    }

    public var focusSummary: String? {
        let focus = value(.focusMode).map(GH7WorkflowParameter.focusMode.label)
            ?? value(.afMF).map(GH7WorkflowParameter.afMF.label)
        let detected: String? = switch value(.subject) {
        case 4: "人眼识别"
        case 5: "动物识别"
        default: value(.focusArea) == 0 ? "单点" : nil
        }
        let parts = [focus, value(.recognition) == 0 ? nil : detected].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var exposureSummary: String? {
        let iso: String? = value(.dualISO).map { "双原生 " + ([0: "AUTO", 1: "LO", 2: "HI"][$0] ?? "—") }
        let parts = [iso, expDiffThirds.map { String(format: "%+.1f EV", Double($0) / 3) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public enum GH7LiveViewTelemetry {
    public static func inspect(_ payload: Data, before imageOffset: Int? = nil) -> (level: GH7LevelReading?, histogram: [UInt8]?) {
        var level: GH7LevelReading?, histogram: [UInt8]?
        var offset = 0
        var end = min(payload.count, max(0, imageOffset ?? payload.count))
        while end - offset >= 8, let tag = GH7WorkflowCodec.u32(payload, offset), tag >> 24 == 0x17,
              let length = GH7WorkflowCodec.u32(payload, offset + 4), length <= end - offset - 8 {
            let value = offset + 8
            if tag == 0x17000001 {
                guard length >= 8, let boundary = GH7WorkflowCodec.u32(payload, value + 4),
                      (value + Int(length)...end).contains(Int(boundary)) else { break }
                end = Int(boundary)
            } else if tag == 0x17000005, length >= 8,
                      let roll = GH7WorkflowCodec.i16(payload, value + 4),
                      let pitch = GH7WorkflowCodec.i16(payload, value + 6),
                      abs(Int(roll)) <= 1800, abs(Int(pitch)) <= 900 {
                level = GH7LevelReading(rollTenths: roll, pitchTenths: pitch)
            } else if tag == 0x17000003, length >= 80, GH7WorkflowCodec.u32(payload, value + 12) == 64 {
                let start = payload.index(payload.startIndex, offsetBy: value + 16)
                histogram = Array(payload[start..<payload.index(start, offsetBy: 64)])
            }
            offset = value + Int(length)
        }
        return (level, histogram)
    }
}

public enum GH7WorkflowCodec {
    static let groups: [UInt32] = [0x02000010, 0x020001f0, 0x02000070, 0x02000120,
                                   0x02000050, 0x020000b0, 0x06000010]
    static let afInfo = read(root: 0x01000010, opcode: 0x9401)
    static let afPoint = read(root: 0x020001d0, opcode: 0x9402)
    static let lens = read(root: 0x120100a0, opcode: 0x9414)
    static let exposure = read(root: 0x12000020, opcode: 0x9414)
    static let setup = read(root: 0x08000010, opcode: 0x940a)

    static func u16(_ data: Data, _ offset: Int = 0) -> UInt16? { try? PTPCodec.uint16(data, at: offset) }
    static func i16(_ data: Data, _ offset: Int = 0) -> Int16? { u16(data, offset).map(Int16.init(bitPattern:)) }
    static func u32(_ data: Data, _ offset: Int = 0) -> UInt32? { try? PTPCodec.uint32(data, at: offset) }
    static func unsigned(_ data: Data) -> UInt32? {
        switch data.count {
        case 2: return u16(data).map(UInt32.init)
        case 4: return u32(data)
        default: return nil
        }
    }

    static func records(_ data: Data) -> [UInt32: Data] {
        (try? VendorTLV.parseAll(data))?.reduce(into: [:]) { $0[$1.tag] = $1.value } ?? [:]
    }

    public static func wbOffset(_ raw: UInt32) -> Int? {
        switch raw {
        case 0...10: return Int(raw)
        case 0x8001...0x800a: return -Int(raw - 0x8000)
        default: return nil
        }
    }

    public static func wbRaw(_ offset: Int) -> UInt32? {
        guard (-10...10).contains(offset) else { return nil }
        return UInt32(offset < 0 ? 0x8000 - offset : offset)
    }

    static func read(root: UInt32, opcode: UInt16? = nil) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: opcode ?? (root == 0x06000010 ? 0x9408 : 0x9402), parameters: [root], isReadOnly: true)
    }

    static func capability(_ root: UInt32, sizeOnly: Bool) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: sizeOnly ? 0x9107 : 0x9108, parameters: [root, 0, 0], isReadOnly: true)
    }

    static func capabilities(_ data: Data, root: UInt32) -> [UInt32: GH7WorkflowChoice] {
        guard data.count <= 1_048_576, u32(data) == root, let count = u32(data, 20), count <= 128,
              let size = u32(data, 24), Int(size) == data.count - 28 else { return [:] }
        var position = 28
        var result: [UInt32: GH7WorkflowChoice] = [:]
        for _ in 0..<count {
            guard data.count - position >= 28, u32(data, position + 4) == 20, u32(data, position + 8) == 20,
                  let tag = u32(data, position), tag & 0xfffffff0 == root,
                  let entries = u32(data, position + 20), entries <= 64,
                  let size = u32(data, position + 24), Int(size) <= data.count - position - 28 else { return [:] }
            let end = position + 28 + Int(size)
            position += 28
            for _ in 0..<entries {
                guard end - position >= 32, let length = u32(data, position + 4),
                      length >= 24, Int(length) <= end - position - 8 else { return [:] }
                let next = position + 8 + Int(length)
                if GH7WorkflowParameter(rawValue: tag) != nil, u32(data, position + 28) == 2 {
                    let width = u32(data, position + 24) == 4 ? 2 : u32(data, position + 24) == 6 ? 4 : 0
                    let valueAt = position + 32
                    if width > 0, next - valueAt >= width + 4, let count = u32(data, valueAt + width), count <= 256,
                       next - valueAt == width + 4 + Int(count) * width {
                        let number: (Int) -> UInt32? = { width == 2 ? u16(data, $0).map(UInt32.init) : u32(data, $0) }
                        if let current = number(valueAt) {
                            let choices = (0..<Int(count)).compactMap { number(valueAt + width + 4 + $0 * width) }
                            result[tag] = GH7WorkflowChoice(width: width, current: current, choices: choices)
                        }
                    }
                }
                position = next
            }
            guard position == end else { return [:] }
        }
        return position == data.count ? result : [:]
    }

    static func setter(_ parameter: GH7WorkflowParameter, value: UInt32, choice: GH7WorkflowChoice) throws -> GH7CommandRecipe? {
        let selectable = parameter.isWBOffset ? choice.choices.contains(value) : choice.permits(value)
        guard parameter.isWritable, selectable, [2, 4].contains(choice.width),
              choice.width == 4 || value <= UInt16.max else { return nil }
        return try parameterWrite(parameter, value: value, width: choice.width)
    }

    static func customWBSlot1(choice: GH7WorkflowChoice) throws -> GH7CommandRecipe? {
        guard choice.choices.contains(0x800b), [2, 4].contains(choice.width) else { return nil }
        return try parameterWrite(.wbMode, value: 0x800b, width: choice.width)
    }

    private static func parameterWrite(_ parameter: GH7WorkflowParameter, value: UInt32, width: Int) throws -> GH7CommandRecipe {
        var payload = Data()
        if width == 2 { PTPCodec.append(UInt16(value), to: &payload) }
        else { PTPCodec.append(value, to: &payload) }
        return try write(opcode: 0x9403, tag: parameter.rawValue, value: payload)
    }

    static func wbSequence(x: UInt16, y: UInt16) throws -> [GH7CommandRecipe] {
        var point = Data()
        PTPCodec.append(UInt32(min(x, 1000)), to: &point)
        PTPCodec.append(UInt32(min(y, 1000)), to: &point)
        return try [write(opcode: 0x9416, tag: 0x03000091, value: Data()),
                    write(opcode: 0x9416, tag: 0x03000092, value: point),
                    write(opcode: 0x9416, tag: 0x03000093, value: Data())]
    }

    static func lcd(_ visible: Bool) throws -> GH7CommandRecipe {
        try write(opcode: 0x940b, tag: 0x08000018, value: words([visible ? 1 : 0]))
    }

    static func clock(_ value: GH7CameraClock) throws -> GH7CommandRecipe {
        try write(opcode: 0x940b, tag: 0x08000011, value: words(value.words))
    }

    static func words(_ values: [UInt16]) -> Data {
        var payload = Data()
        for value in values { PTPCodec.append(value, to: &payload) }
        return payload
    }

    static func readClock(_ value: Data) -> GH7CameraClock? {
        guard value.count == 10 else { return nil }
        let fields = stride(from: 0, to: 10, by: 2).compactMap { u16(value, $0) }
        guard fields.count == 5 else { return nil }
        let clock = GH7CameraClock(fields)
        return clock.isValid ? clock : nil
    }

    private static func write(opcode: UInt16, tag: UInt32, value: Data) throws -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: opcode, parameters: [tag], outData: try PTPCodec.tlv(tag: tag, value: value), isReadOnly: false)
    }
}

extension GH7WorkflowCodec {
    static func status(_ data: Data, into state: inout GH7WorkflowSnapshot) {
        let tags = records(data)
        if tags[0x12000015] != nil || tags[0x12000016] != nil {
            var slots = state.slots ?? (1...2).map { GH7CameraCardSlot(slot: $0) }
            if let card = tags[0x12000015], let count = u16(card), count <= 16, card.count == 2 + Int(count) * 2 {
                for i in slots.indices {
                    slots[i].rawStatus = i < count ? u16(card, 2 + i * 2) : 0
                }
            }
            if let free = tags[0x12000016], let count = u16(free), count <= 16, free.count >= 10 {
                for i in slots.indices {
                    slots[i].remainingShots = i < count ? available(u32(free, 10 + i * 4)) : nil
                    slots[i].remainingSeconds = i < count ? available(u32(free, 18 + Int(count) * 8 + i * 4)) : nil
                }
            }
            for i in slots.indices where slots[i].isPresent == false {
                slots[i].remainingShots = nil
                slots[i].remainingSeconds = nil
            }
            state.slots = slots
        }
        if let focus = tags[0x12000017], focus.count >= 6 {
            state.afState = u16(focus)
            state.afaeState = u16(focus, 2)
            state.afDisplayExtra = u16(focus, 4)
        }
    }

    private static func available(_ raw: UInt32?) -> UInt32? {
        raw.flatMap { $0 < UInt32.max - 1 ? $0 : nil }
    }

    static func boxes(info: Data, point: Data, focus: UInt16?, display: UInt16?) -> [GH7CameraFocusBox] {
        let tags = records(info)
        func tint(_ code: UInt16?) -> GH7CameraFocusBox.Tint {
            switch code { case 1, 3: return .green; case 2, 4: return .red; default: return .white }
        }
        let status = tags[0x01000011].flatMap { u32($0) }
        let mode = display ?? focus
        let boxTint = status == 65535 ? .red : status == 65534 ? .white : tint(mode)
        func centered(_ x: UInt32?, _ y: UInt32?, _ w: UInt16?, _ h: UInt16?,
                      inWidth: Double = 1000, inHeight: Double = 1000,
                      color: GH7CameraFocusBox.Tint) -> GH7CameraFocusBox? {
            guard let x, let y, let w, let h, x <= UInt32(inWidth), y <= UInt32(inHeight),
                  w > 0, h > 0, Double(w) <= inWidth, Double(h) <= inHeight else { return nil }
            let width = Double(w) / inWidth, height = Double(h) / inHeight
            let left = Double(x) / inWidth - width / 2, top = Double(y) / inHeight - height / 2
            return GH7CameraFocusBox(x: max(0, left), y: max(0, top),
                width: min(1, left + width) - max(0, left), height: min(1, top + height) - max(0, top), tint: color)
        }
        var result: [GH7CameraFocusBox] = []
        if let faces = tags[0x01000013], faces.count >= 20 {
            for i in 0..<min(15, (faces.count - 20) / 22) {
                let at = 20 + i * 22
                guard let status = u16(faces, at + 20), status != 0 else { continue }
                if let box = centered(u32(faces, at), u32(faces, at + 4),
                                      u16(faces, at + 8), u16(faces, at + 10), color: boxTint) { result.append(box) }
            }
            if !result.isEmpty, tags[0x01000016].flatMap({ u16($0) }).map({ $0 != 0 }) == true {
                for at in [6, 10] {
                    let x = u16(faces, at), y = u16(faces, at + 2)
                    if x != 0, y != 0, let eye = centered(x.map(UInt32.init), y.map(UInt32.init), 22, 22, color: boxTint) {
                        result.append(eye)
                    }
                }
            }
        }
        if let track = tags[0x01000014], track.count >= 16 {
            let w = Double(u16(track, 12) ?? 0), h = Double(u16(track, 14) ?? 0)
            if w > 0, h > 0, let box = centered(u32(track), u32(track, 4), u16(track, 8), u16(track, 10),
                                                inWidth: w, inHeight: h, color: boxTint) { result.append(box) }
        }
        if let subjects = tags[0x01000017], subjects.count >= 24 {
            for i in 0..<min(3, (subjects.count - 4) / 20) {
                let at = 4 + i * 20
                guard let x = u32(subjects, at), let y = u32(subjects, at + 4),
                      let right = u32(subjects, at + 8), let bottom = u32(subjects, at + 12),
                      u16(subjects, at + 18).map({ $0 != 0 }) == true,
                      x < right, y < bottom, right <= 1000, bottom <= 1000 else { continue }
                result.append(GH7CameraFocusBox(x: Double(x) / 1000, y: Double(y) / 1000,
                    width: Double(right - x) / 1000, height: Double(bottom - y) / 1000, tint: boxTint))
            }
        }
        if result.isEmpty, status != 5, let center = records(point)[0x020001d1],
           let box = centered(u16(center).map(UInt32.init), u16(center, 2).map(UInt32.init),
                              u16(center, 4), u16(center, 6), color: boxTint) {
            result.append(box)
        }
        return result
    }

    // Called by the Mobile USB allowlist in addition to the session state gate.
    static func isPermitted(_ recipe: GH7CommandRecipe) -> Bool {
        if recipe.outData == nil &&
            [afInfo, setup].contains(where: { $0.opcode == recipe.opcode && $0.parameters == recipe.parameters }) { return true }
        if recipe.isReadOnly {
            if [afPoint, lens, exposure].contains(recipe) { return true }
            return groups.contains { root in
                [read(root: root), capability(root, sizeOnly: true), capability(root, sizeOnly: false)].contains(recipe)
            }
        }
        guard let tag = recipe.parameters.first, recipe.parameters.count == 1, let out = recipe.outData,
              let records = try? VendorTLV.parseAll(out), records.count == 1, records[0].tag == tag else { return false }
        let value = records[0].value
        switch (recipe.opcode, tag) {
        case (0x940b, 0x08000011): return readClock(value) != nil
        case (0x940b, 0x08000018): return value.count == 2 && u16(value).map { $0 <= 1 } == true
        case (0x9416, 0x03000091), (0x9416, 0x03000093): return value.isEmpty
        case (0x9416, 0x03000092):
            return value.count == 8 && u32(value).map { $0 <= 1000 } == true && u32(value, 4).map { $0 <= 1000 } == true
        case (0x9403, _):
            guard let parameter = GH7WorkflowParameter(rawValue: tag), parameter.isWritable, let raw = unsigned(value) else { return false }
            return GH7WorkflowAction.set(parameter, raw).valid
        default: return false
        }
    }
}

@MainActor final class GH7CameraWorkflow {
    typealias Exchange = (GH7CommandRecipe) async throws -> Data
    private(set) var state = GH7WorkflowSnapshot()
    private var pollQueue: [GH7CommandRecipe] = []
    private var refreshAt = -Double.infinity
    private var lensAt = -Double.infinity
    private var boxAt = -Double.infinity
    private var levelAt = -Double.infinity
    private var hasNewFrame = false
    private var afInfo: Data?
    private var afPoint = Data()
    private(set) var whiteBalanceInFlight = false

    func observeFrame(level reading: GH7LevelReading?, at time: Double) {
        hasNewFrame = true
        if reading == nil || state.level == nil || time >= levelAt + 0.08 {
            if state.level != reading {
                state.level = reading
                levelAt = time
            }
        }
    }

    func status(_ data: Data) { GH7WorkflowCodec.status(data, into: &state) }

    func requestRefresh() {
        pollQueue.removeAll()
        refreshAt = -.infinity
        lensAt = -.infinity
    }

    func suspendFocusBoxes() {
        afInfo = nil
        afPoint = Data()
        state.focusBoxes = nil
    }

    func nextPoll(at time: Double) -> GH7CommandRecipe? {
        guard hasNewFrame else { return nil }
        hasNewFrame = false
        if state.focusBoxesEnabled == true, time >= boxAt {
            boxAt = time + 0.075
            return afInfo == nil ? GH7WorkflowCodec.afInfo : GH7WorkflowCodec.afPoint
        }
        if time >= lensAt {
            lensAt = time + 1.5
            return GH7WorkflowCodec.lens
        }
        if pollQueue.isEmpty, time >= refreshAt {
            refreshAt = time + 12
            pollQueue = GH7WorkflowCodec.groups.flatMap { root in
                [GH7WorkflowCodec.read(root: root), GH7WorkflowCodec.capability(root, sizeOnly: true),
                 GH7WorkflowCodec.capability(root, sizeOnly: false)]
            } + [GH7WorkflowCodec.exposure, GH7WorkflowCodec.setup]
        }
        return pollQueue.isEmpty ? nil : pollQueue.removeFirst()
    }

    func poll(_ recipe: GH7CommandRecipe, video: Bool, exchange: Exchange) async throws {
        let data: Data
        do { data = try await exchange(recipe) }
        catch GH7CameraError.responseCode { data = Data() }
        let tag = recipe.parameters[0]
        switch recipe {
        case GH7WorkflowCodec.afInfo:
            afInfo = data
        case GH7WorkflowCodec.afPoint:
            afPoint = data
            state.focusBoxes = GH7WorkflowCodec.boxes(info: afInfo ?? Data(), point: afPoint,
                                                      focus: state.afState, display: state.afaeState)
            afInfo = nil
        case GH7WorkflowCodec.lens:
            state.focalLengthMm = GH7WorkflowCodec.records(data)[0x120100a1].flatMap(GH7WorkflowCodec.unsigned)
        case GH7WorkflowCodec.exposure:
            state.expDiffThirds = GH7WorkflowCodec.records(data)[0x12000024].flatMap { GH7WorkflowCodec.i16($0) }
        case GH7WorkflowCodec.setup:
            readSettings(data)
        default:
            if recipe.opcode == 0x9108 {
                var caps = state.capabilities ?? [:]
                caps = caps.filter { $0.key & 0xfffffff0 != tag }
                let entries = GH7WorkflowCodec.capabilities(data, root: tag)
                caps.merge(entries) { _, new in new }
                state.capabilities = caps
                // PhotoStyle2 only reports its current values in this table on some firmware.
                if tag == 0x020001f0 {
                    for (key, item) in entries { state.values = (state.values ?? [:]).merging([key: item.current]) { _, new in new } }
                }
            } else if recipe.opcode != 0x9107 {
                readGroup(data, root: tag)
            }
        }
        updateTele(video: video)
    }

    func perform(_ action: GH7WorkflowAction, video: Bool, exchange: Exchange) async throws {
        guard action.valid else { state.feedback = "命令超出相机支持范围。"; return }
        if case .setLCDVisible = action, !state.canChangeLCD { return }
        state.feedback = nil
        do {
            switch action {
            case let .focusBoxes(on):
                state.focusBoxesEnabled = on
                if !on { suspendFocusBoxes() }
            case let .set(parameter, raw):
                try await set(parameter, value: raw, exchange: exchange)
                updateTele(video: video)
            case let .calibrateWB(x, y):
                guard state.canCalibrateWB else {
                    state.feedback = "请先切换至支持白卡校准的自定义白平衡。"
                    return
                }
                whiteBalanceInFlight = true
                defer { whiteBalanceInFlight = false }
                if !state.isCustomWBSlot {
                    guard let choice = state.choice(.wbMode),
                          let select = try GH7WorkflowCodec.customWBSlot1(choice: choice) else { return }
                    _ = try await exchange(select)
                    let readback = try await exchange(GH7WorkflowCodec.read(root: 0x02000050))
                    readGroup(readback, root: 0x02000050)
                    guard state.value(.wbMode) == 0x800b else {
                        state.feedback = "机身尚未确认自定义白平衡 1，未执行采样。"
                        return
                    }
                }
                try await calibrate(x: x, y: y, exchange: exchange)
                readGroup(try await exchange(GH7WorkflowCodec.read(root: 0x02000050)), root: 0x02000050)
                state.feedback = "白卡校准完成，已重新读取白平衡。"
            case let .setLCDVisible(visible):
                try await setLCD(visible, exchange: exchange)
            case let .syncClock(clock):
                try await syncClock(clock, exchange: exchange)
            }
        } catch GH7CameraError.responseCode(let code) {
            let formatted = String(format: "0x%04X", code)
            switch action {
            case .setLCDVisible: state.feedback = "GH7 固件当前模式未开放远程关背屏（码 \(formatted)）。"
            case .syncClock: state.feedback = "GH7 当前模式未开放同步时间（码 \(formatted)）。"
            case .set(let p, _) where p.isWBOffset:
                state.feedback = "当前 WB 模式不支持色偏（\(formatted)）。"
            case .set(let p, _) where p.group == 0x020001f0:
                state.feedback = "相机当前仅只读（码 \(formatted)）。"
            default: state.feedback = "当前模式或固件不支持该操作（码 \(formatted)）。"
            }
        }
    }

    private func set(_ parameter: GH7WorkflowParameter, value: UInt32, exchange: Exchange) async throws {
        if parameter == .photoTele || parameter == .movieTele {
            guard state.tele == parameter else {
                state.feedback = "相机当前模式未提供扩展长焦。"
                return
            }
        }
        let choice: GH7WorkflowChoice?
        if parameter.isWBOffset {
            let rawChoices = state.wbOffsets(for: parameter).compactMap(GH7WorkflowCodec.wbRaw)
            choice = GH7WorkflowChoice(width: state.choice(parameter)?.width ?? 2,
                                      current: state.value(parameter) ?? 0, choices: rawChoices)
        } else {
            choice = state.choice(parameter)
        }
        guard let choice, let command = try GH7WorkflowCodec.setter(parameter, value: value, choice: choice) else {
            state.feedback = parameter.group == 0x020001f0 ? "相机当前仅只读。" : "当前模式或固件未提供此档位。"
            return
        }
        if state.value(parameter) == value { return }
        _ = try await exchange(command)
        if parameter.group == 0x020001f0 {
            let bytes = try await exchange(GH7WorkflowCodec.capability(parameter.group, sizeOnly: false))
            let entries = GH7WorkflowCodec.capabilities(bytes, root: parameter.group)
            for (tag, item) in entries {
                var values = state.values ?? [:]
                values[tag] = item.current
                state.values = values
            }
        } else {
            readGroup(try await exchange(GH7WorkflowCodec.read(root: parameter.group)), root: parameter.group)
        }
        state.feedback = state.value(parameter) == value ? "相机已确认。" : "相机尚未回读确认，请刷新后核对。"
        requestRefresh()
    }

    private func calibrate(x: UInt16, y: UInt16, exchange: Exchange) async throws {
        let sequence = try GH7WorkflowCodec.wbSequence(x: x, y: y)
        _ = try await exchange(sequence[0])
        do { _ = try await exchange(sequence[1]) }
        catch {
            _ = try? await exchange(sequence[2])
            throw error
        }
        _ = try await exchange(sequence[2])
    }

    private func readGroup(_ data: Data, root: UInt32) {
        var values = state.values ?? [:]
        for (tag, payload) in GH7WorkflowCodec.records(data) where tag & 0xfffffff0 == root {
            if GH7WorkflowParameter(rawValue: tag) != nil, let value = GH7WorkflowCodec.unsigned(payload) { values[tag] = value }
        }
        state.values = values.isEmpty ? nil : values
    }

    private func updateTele(video: Bool) {
        let preferred: GH7WorkflowParameter = video ? .movieTele : .photoTele
        let alternate: GH7WorkflowParameter = video ? .photoTele : .movieTele
        let tele = state.choice(preferred) != nil || state.value(preferred) != nil ? preferred : alternate
        state.activeTeleTag = state.choice(tele) != nil || state.value(tele) != nil ? tele.rawValue : nil
        let raw = state.value(tele) ?? state.choice(tele)?.current
        state.exTeleEnabled = raw.map { $0 == (tele == .movieTele ? 4097 : 2) }
    }

    private func readSettings(_ data: Data) {
        let records = GH7WorkflowCodec.records(data)
        if let lcd = records[0x08000018], lcd.count == 2, let raw = GH7WorkflowCodec.u16(lcd), raw <= 1 {
            state.lcdVisible = raw == 1
            state.lcdReadbackConfirmed = true
        }
        if let clock = records[0x08000011] { state.cameraClock = GH7WorkflowCodec.readClock(clock) }
    }

    private func setLCD(_ visible: Bool, exchange: Exchange) async throws {
        guard state.canChangeLCD else { return }
        try await readLCDSettings(exchange)
        if state.lcdVisible == visible { return }
        // The first unreported state can only be probed with the explicit off action.
        guard state.lcdVisible != nil || !visible else { return }
        do { _ = try await exchange(GH7WorkflowCodec.lcd(visible)) }
        catch GH7CameraError.responseCode(let code) {
            state.setupResponse = code
            throw GH7CameraError.responseCode(code)
        }
        state.lcdVisible = visible
        state.lcdReadbackConfirmed = false
        try await readLCDSettings(exchange)
        if state.lcdReadbackConfirmed != true {
            state.feedback = "相机已接受背屏命令，未回读到可见性记录。"
        } else if state.lcdVisible == visible {
            state.feedback = visible ? "背屏已开启。" : "背屏已关闭。"
        } else {
            state.feedback = "回读的背屏状态与命令不一致。"
        }
    }

    private func readLCDSettings(_ exchange: Exchange) async throws {
        do { readSettings(try await exchange(GH7WorkflowCodec.setup)) }
        catch GH7CameraError.responseCode { /* LCD visibility can be write-only in this mode. */ }
    }

    private func syncClock(_ clock: GH7CameraClock, exchange: Exchange) async throws {
        let before = try await exchange(GH7WorkflowCodec.setup)
        readSettings(before)
        guard GH7WorkflowCodec.records(before)[0x08000011].flatMap(GH7WorkflowCodec.readClock) != nil else {
            state.feedback = "相机未上报可写的 10 字节时钟记录。"
            return
        }
        _ = try await exchange(GH7WorkflowCodec.clock(clock))
        readSettings(try await exchange(GH7WorkflowCodec.setup))
        state.feedback = state.cameraClock == clock ? "机身时间已同步。" : "相机尚未回读确认同步时间。"
    }

}

public struct GH7WorkflowStorageSelection {
    let cards: [GH7CameraCardSlot]?
    let index: Int

    public init(cards: [GH7CameraCardSlot]?, index: Int) {
        self.cards = cards
        self.index = index
    }

    public var slot: GH7CameraCardSlot? {
        guard let cards else { return nil }
        return cards.first { $0.slot == index && $0.isPresent != false }
            ?? cards.first { $0.isPresent == true }
            ?? cards.first { $0.isPresent != false }
    }

    public var canSwitch: Bool { cards?.filter { $0.isPresent == true }.count == 2 }
    public var title: String { slot?.slot == 2 ? "查看槽2 · SD" : "查看槽1 · CFexpress" }
    public var icon: String { slot?.slot == 2 ? "sdcard" : "memorychip" }
    public var note: String? {
        if slot?.isWriteProtected == true { return "写保护" }
        if canSwitch { return "⇄" }
        if let slot, cards?.contains(where: { $0.slot != slot.slot && $0.isPresent == false }) == true {
            return slot.slot == 1 ? "槽2 空" : "槽1 空"
        }
        if let cards, cards.allSatisfy({ $0.isPresent == false }) { return "无存储卡" }
        return nil
    }

    public func seconds(fallback: UInt32?) -> UInt32? { cards == nil ? fallback : slot?.remainingSeconds }
}

