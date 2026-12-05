import Foundation
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

// Enumerated Panasonic USB-C recipes and parsers. The UI can enqueue typed commands only.

enum MobileUSBCapabilityParser {
    fileprivate static let headerSize = 28

    static func parse(_ bytes: Data, expectedMainTag: UInt32) throws -> [GH7ControlParameter: GH7Capability] {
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

enum MobileUSBStateParser {
    static func battery(_ data: Data) throws -> Int? {
        guard let payload = try VendorTLV.parseAll(data).first(where: { $0.tag == 0x16000011 })?.value,
              payload.count >= 8 else { return nil }
        let selector = try PTPCodec.uint16(payload, at: 2)
        let percent = try PTPCodec.uint16(payload, at: selector == 0 ? 4 : 6)
        return percent <= 100 ? Int(percent) : nil
    }

    static func parameters(_ data: Data) throws -> [GH7ControlParameter: UInt32] {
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

    static func body(_ data: Data) throws -> GH7BodyState {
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

enum MobileUSBCommand {
    static let recordingFormat = GH7CommandRecipe(opcode: 0x9408, parameters: [0x06000010], isReadOnly: true)
    static let recordingFormatCapability =
        GH7CommandRecipe(opcode: 0x9108, parameters: [0x06000010, 0, 0], isReadOnly: true)
    static let recordingFilterStatus = GH7CommandRecipe(opcode: 0x9408, parameters: [0x06000030], isReadOnly: true)
    static let recordingFilterCapability =
        GH7CommandRecipe(opcode: 0x9108, parameters: [0x06000030, 0, 0], isReadOnly: true)

    static func setRecordingFormatCode(_ code: UInt16) throws -> GH7CommandRecipe {
        var payload = Data()
        PTPCodec.append(code, to: &payload)
        return try recordingSetter(tag: 0x06000014, payload: payload)
    }

    static func setRecordingQualityID(_ id: UInt16) throws -> GH7CommandRecipe {
        var payload = Data()
        PTPCodec.append(id, to: &payload)
        return try recordingSetter(tag: 0x06000013, payload: payload)
    }

    static func setRecordingFrameRateFilter(_ raw: UInt32) throws -> GH7CommandRecipe {
        var payload = Data()
        PTPCodec.append(raw, to: &payload)
        return try recordingSetter(tag: 0x06000031, payload: payload)
    }

    private static func recordingSetter(tag: UInt32, payload: Data) throws -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x9409, parameters: [tag],
                         outData: try PTPCodec.tlv(tag: tag, value: payload), isReadOnly: false)
    }

    static let battery = GH7CommandRecipe(opcode: 0x9414, parameters: [0x16000010], isReadOnly: true)

    static func write(_ parameter: GH7ControlParameter, value: UInt32) throws -> GH7CommandRecipe {
        var bytes = Data()
        if parameter.width == 2 {
            guard let narrow = UInt16(exactly: value) else { throw GH7CameraError.malformed("参数值超出 u16。") }
            PTPCodec.append(narrow, to: &bytes)
        } else { PTPCodec.append(value, to: &bytes) }
        return GH7CommandRecipe(opcode: 0x9403, parameters: [parameter.rawValue],
                                outData: try PTPCodec.tlv(tag: parameter.rawValue, value: bytes), isReadOnly: false)
    }

    static func read(_ parameter: GH7ControlParameter) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: 0x9402, parameters: [parameter.mainTag], isReadOnly: true)
    }

    static func capability(mainTag: UInt32, sizeOnly: Bool) -> GH7CommandRecipe {
        GH7CommandRecipe(opcode: sizeOnly ? 0x9107 : 0x9108, parameters: [mainTag, 0, 0], isReadOnly: true)
    }

    static func menu(open: Bool) throws -> GH7CommandRecipe { try GH7CommandRecipes.menu(open: open) }
    static func focusEncoderPosition(_ position: Int32, speed: UInt32) throws -> GH7CommandRecipe {
        guard GH7FocusEncoderScale.travel.contains(position), speed <= 5 else {
            throw GH7CameraError.unsupported("无法移到此焦点。")
        }
        var value = Data()
        PTPCodec.append(UInt32(bitPattern: position), to: &value)
        PTPCodec.append(speed, to: &value)
        return try autofocusRecipe(tag: 0x03010032, value: value)
    }

    static func focus(_ direction: FocusDrive) throws -> GH7CommandRecipe { try GH7CommandRecipes.focus(direction) }
    static let capturePhoto = GH7CommandRecipes.captureSinglePhoto
    static let startRecording = GH7CommandRecipes.movieStart()
    static let stopRecording = GH7CommandRecipes.movieStopFromTetherEvidence
    static let stopFlowRecording = GH7FlowPlaybackCommand.recordStop

    static let afOneshot = GH7CommandRecipe(opcode: 0x9405, parameters: [0x03000024], isReadOnly: false)

    static func touchAF(x: UInt16, y: UInt16) throws -> GH7CommandRecipe {
        var value = try autofocusCoordinates(x: x, y: y)
        PTPCodec.append(UInt16(0), to: &value)
        return try autofocusRecipe(tag: 0x03000026, value: value)
    }

    static func afAreaStart(x: UInt16, y: UInt16) throws -> GH7CommandRecipe {
        try autofocusRecipe(tag: 0x030000a1, value: autofocusCoordinates(x: x, y: y))
    }

    static func afAreaEnd() throws -> GH7CommandRecipe {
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

    static func touch(down: Bool, x: UInt16, y: UInt16) throws -> GH7CommandRecipe {
        let tag: UInt32 = down ? 0x09000023 : 0x09000024
        var bytes = Data()
        PTPCodec.append(x, to: &bytes)
        PTPCodec.append(y, to: &bytes)
        return GH7CommandRecipe(opcode: 0x9416, parameters: [tag],
                                outData: try PTPCodec.tlv(tag: tag, value: bytes), isReadOnly: false)
    }
}

enum MobileUSBRecordingParser {
    static func parse(_ data: Data) throws -> GH7RecordingFormat? {
        try catalog(data, capability: nil)?.current?.recordingFormat
    }

    static func catalog(_ status: Data, capability: Data?) throws -> GH7RecordingFormatCatalog? {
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
            try formatEntry(table, at: layout.start + $0 * layout.stride)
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

    static func filter(status: Data?, capability: Data?) throws -> GH7RecordingFilterState {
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
        let headerSize = MobileUSBCapabilityParser.headerSize
        let root = try MobileUSBCapabilityParser.header(data, at: 0, limit: data.count)
        guard root.tag == rootTag, root.end == data.count,
              root.entries <= (root.end - headerSize) / headerSize else {
            throw malformed("录像规格能力表头不符")
        }

        var result: [UInt32: [UInt32]] = [:]
        var offset = headerSize
        for _ in 0..<root.entries {
            let sub = try MobileUSBCapabilityParser.header(data, at: offset, limit: root.end)
            guard sub.entries <= (sub.end - offset - headerSize) / 32 else {
                throw malformed("录像规格能力表条目数量不符")
            }
            offset += headerSize
            for _ in 0..<sub.entries {
                guard sub.end - offset >= 32 else { throw malformed("录像规格能力表条目头截断") }
                let length = Int(MobileUSBCapabilityParser.read(data, at: offset + 4))
                guard length >= 24, length <= sub.end - offset - 8 else {
                    throw malformed("录像规格能力表条目长度无效")
                }
                let end = offset + 8 + length
                if let width = widths[sub.tag], MobileUSBCapabilityParser.read(data, at: offset + 28) == 2 {
                    let descriptorType = MobileUSBCapabilityParser.read(data, at: offset + 24)
                    let valueOffset = offset + 32
                    guard descriptorType == (width == 2 ? 4 : 6), end - valueOffset >= width + 4 else {
                        throw malformed("录像规格能力表枚举类型无效")
                    }
                    let count = Int(MobileUSBCapabilityParser.read(data, at: valueOffset + width))
                    let start = valueOffset + width + 4
                    guard count <= 512, count <= (end - start) / width, start + count * width == end else {
                        throw malformed("录像规格能力表枚举数量不符")
                    }
                    var seen = Set<UInt32>()
                    let choices = (0..<count).map {
                        MobileUSBCapabilityParser.read(data, at: start + $0 * width, width: width)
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

    private static func formatEntry(_ bytes: Data, at start: Int) throws -> GH7RecordingFormatEntry {
        func word(_ offset: Int) throws -> UInt16 { try PTPCodec.uint16(bytes, at: start + offset) }
        let rate = try PTPCodec.uint32(bytes, at: start + 2)
        guard (1...120_000).contains(rate & 0x7fff_ffff) else { throw malformed("录像帧率超出边界") }
        let code = try word(6)
        let resolution: GH7RecordingResolution
        if Int(code) < pixelSizes.count {
            let (width, height) = pixelSizes[Int(code)]
            resolution = GH7RecordingResolution(width: width, height: height)
        } else {
            resolution = GH7RecordingResolution(width: 0, height: 0, unknownCode: code)
        }
        return try GH7RecordingFormatEntry(id: word(0), rateRaw: rate, pixelsCode: code,
            compressionBits: word(8), bitrateMbps: Int(word(10)), vfr: word(12) == 1,
            hlg: word(14) == 1, slowAndQuick: word(16) == 1, cfexpress: word(18) == 1,
            sd: word(20) == 1, ssd: word(22) == 1, resolution: resolution)
    }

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

extension MobileUSBCommand {
    static let monitorOn = GH7CommandRecipe(opcode: 0x9705, parameters: [0x800500f0], isReadOnly: false)
    static let monitorOff = GH7CommandRecipe(opcode: 0x9705, parameters: [0x800500f1], isReadOnly: false)
    static let vendorOpen = GH7CommandRecipe(opcode: 0x9102, parameters: [0x00010001], isReadOnly: false)
    static let vendorClose = GH7CommandRecipe(opcode: 0x9103, parameters: [], isReadOnly: false)
    static let parameterGroups: [UInt32] = [0x02000020, 0x02000030, 0x02000040, 0x02000050]

    static func permitted(_ recipe: GH7CommandRecipe) -> Bool {
        if GH7FlowPlaybackCommand.validate(recipe) { return true }
        if GH7WorkflowCodec.isPermitted(recipe) { return true }
        let selectors = recipe.parameters
        let selector = selectors.first
        switch recipe.opcode {
        case 0x1004:
            return recipe == GH7CardCommand.storageIDs.recipe
        case 0x1006, 0x1007:
            guard let selector else { return false }
            return recipe == (recipe.opcode == 0x1006 ? GH7CardCommand.count(selector) : .handles(selector)).recipe
        case 0x1008, 0x100a:
            guard let selector, selector != 0 else { return false }
            return recipe == (recipe.opcode == 0x1008 ? GH7CardCommand.info(selector) : .thumb(selector)).recipe
        case 0x101b, 0x9112:
            let wide = recipe.opcode == 0x9112
            guard selectors.count == (wide ? 4 : 3), let selector, selector != 0, let count = selectors.last,
                  (1...GH7CardCommand.blockBytes).contains(count) else { return false }
            let offset = UInt64(selectors[1]) | (wide ? UInt64(selectors[2]) << 32 : 0)
            return recipe == GH7CardCommand.block(selector, offset, count, wide: wide).recipe
        case 0x1001, 0x9706: return selectors.isEmpty && recipe.outData == nil
        case 0x9102: return recipe == vendorOpen
        case 0x9103: return recipe == vendorClose
        case 0x9705: return recipe == monitorOff || recipe == monitorOn
        case 0x9412:
            return recipe == GH7CommandRecipes.liveView(start: true)
                || recipe == GH7CommandRecipes.liveView(start: false)
        case 0x9402:
            return selectors.count == 1 && parameterGroups.contains(selector ?? 0) && recipe.outData == nil
        case 0x9107, 0x9108:
            return selectors.count == 3 && selectors[1] == 0 && selectors[2] == 0 && recipe.outData == nil
                && (parameterGroups + [0x06000010, 0x06000030]).contains(selector ?? 0)
        case 0x9408:
            return recipe == recordingFormat || recipe == recordingFilterStatus
        case 0x9414:
            return [GH7CommandRecipes.cameraStatus, GH7CommandRecipes.focusBar, battery,
                    LiveViewConfigurationCodec.readCurrent, LiveViewConfigurationCodec.readRecommended].contains(recipe)
        case 0x9415:
            return selectors == [0x0d800011] && payload(recipe, tag: 0x0d800011)?.count == 8
        case 0x9403:
            guard let selector, selectors.count == 1, let parameter = GH7ControlParameter(rawValue: selector) else { return false }
            return payload(recipe, tag: selector)?.count == parameter.width
        case 0x9409:
            guard selectors.count == 1, let selector else { return false }
            switch selector {
            case 0x06000013, 0x06000014: return payload(recipe, tag: selector)?.count == 2
            case 0x06000031: return payload(recipe, tag: selector)?.count == 4
            default: return false
            }
        case 0x9416:
            guard selectors.count == 1, let selector, let value = payload(recipe, tag: selector) else { return false }
            switch selector {
            case 0x09000021, 0x09000022, 0x030000a4: return value.isEmpty
            case 0x09000023, 0x09000024, 0x030000a1: return value.count == 4
            case 0x03000026: return value.count == 6
            case 0x03010011: return value.count == 2
            case 0x03010032:
                guard value.count == 8, let target = try? PTPCodec.uint32(value, at: 0),
                      let speed = try? PTPCodec.uint32(value, at: 4) else { return false }
                return GH7FocusEncoderScale.travel.contains(Int32(bitPattern: target)) && speed <= 5
            case 0x030000D1:
                guard value.count == 6, let assist = try? PTPCodec.uint16(value, at: 0),
                      GH7OpticalMagnificationCommands.Assist(rawValue: assist) != nil else { return false }
                return opticalCoordinates(value, offset: 2)
            case 0x030000D2, 0x03000052:
                let photo = selector == 0x03000052
                guard value.count == (photo ? 6 : 4),
                      let direction = try? PTPCodec.uint16(value, at: 0),
                      GH7OpticalMagnificationCommands.RatioDirection(rawValue: direction) != nil,
                      let difference = try? PTPCodec.uint16(value, at: photo ? 4 : 2),
                      (1...2000).contains(difference) else { return false }
                return !photo || (try? PTPCodec.uint16(value, at: 2)) == 0
            case 0x03000051:
                guard value.count == 10, let assist = try? PTPCodec.uint16(value, at: 0),
                      GH7OpticalMagnificationCommands.Assist(rawValue: assist) != nil,
                      (try? PTPCodec.uint16(value, at: 2)) == 0, (try? PTPCodec.uint16(value, at: 8)) == 0 else { return false }
                return opticalCoordinates(value, offset: 4)
            case 0x030000D3, 0x03000053: return value.count == 4 && opticalCoordinates(value, offset: 0)
            case 0x030000D5, 0x030000D6, 0x03000054: return value.isEmpty
            default: return false
            }
        case 0x9404: return recipe == capturePhoto
        case 0x9405: return recipe == afOneshot
        case 0x940c: return recipe == startRecording || recipe == stopRecording
        default: return false
        }
    }

    private static func opticalCoordinates(_ value: Data, offset: Int) -> Bool {
        guard let x = try? PTPCodec.uint16(value, at: offset),
              let y = try? PTPCodec.uint16(value, at: offset + 2) else { return false }
        return x <= 1000 && y <= 1000
    }

    private static func payload(_ recipe: GH7CommandRecipe, tag: UInt32) -> Data? {
        guard let bytes = recipe.outData, let records = try? VendorTLV.parseAll(bytes),
              records.count == 1, records[0].tag == tag else { return nil }
        return records[0].value
    }

    static func highestLiveViewQuality(_ data: Data) throws -> LiveViewConfigurationRecord? {
        let table = try LiveViewConfigurationCodec.recommended(data)
        guard table.unknownHeaderWord == 8 else { return nil }
        func area(_ record: LiveViewConfigurationRecord) -> UInt32 {
            (record.raw32 & 0xffff) * (record.raw32 >> 16)
        }
        return table.records.filter {
            let height = $0.raw32 & 0xffff
            let width = $0.raw32 >> 16
            // Keep within the already supported Mac camera preview dimensions.
            return (1...1280).contains(width) && (1...960).contains(height)
        }.max { area($0) < area($1) }
    }

    static func setLiveViewQuality(_ quality: LiveViewConfigurationRecord) throws -> GH7CommandRecipe {
        var bytes = Data()
        PTPCodec.append(quality.raw32, to: &bytes)
        PTPCodec.append(quality.raw16A, to: &bytes)
        PTPCodec.append(quality.raw16B, to: &bytes)
        let tag: UInt32 = 0x0d800011
        return GH7CommandRecipe(opcode: 0x9415, parameters: [tag],
            outData: try PTPCodec.tlv(tag: tag, value: bytes), isReadOnly: false)
    }
}

