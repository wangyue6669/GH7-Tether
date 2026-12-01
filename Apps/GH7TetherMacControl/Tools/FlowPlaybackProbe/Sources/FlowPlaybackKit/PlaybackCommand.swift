import Foundation
import GH7TetherCore

struct PlaybackCommand: Equatable, Hashable, Encodable {
    let opcode: UInt16
    let parameters: [UInt32]
    let outData: Data?

    init(_ opcode: UInt16, _ parameters: [UInt32] = [], outData: Data? = nil) {
        self.opcode = opcode
        self.parameters = parameters
        self.outData = outData
    }

    static let identity = Self(0x1001)
    static let open = Self(0x9102, [0x00010001])
    static let close = Self(0x9103)
    static let liveStart = Self(0x9412, [0x0d000010])
    static let monitorOn = Self(0x9705, [0x800500f0])
    static let liveStop = Self(0x9412, [0x0d000011])
    static let monitorOff = Self(0x9705, [0x800500f1])
    static let liveFrame = Self(0x9706)
    static let status = Self(0x9414, [0x12000010])
    static let entry = Self(0x940e, [0x05000011, 0])
    static let video = Self(0x9906)
    static let audio = Self(0x9907)
    static let info = Self(0x9901)

    enum Playback: UInt32, CaseIterable {
        case start = 0x05000020
        case stop = 0x05000021
        case pause = 0x05000022

        var payload: Data {
            [rawValue, 20, 0, 0, 0, 0, 0].reduce(into: Data()) { PTPCodec.append($1, to: &$0) }
        }
        var command: PlaybackCommand { PlaybackCommand(0x940f, [rawValue], outData: payload) }
    }

    static let infoVariants = [info, Self(0x9901, [0]), Self(0x9901, [1])]

    static let flowList = Self(0x9901, [0x51000010, 0])
    static func flowInfo(handle: UInt32) -> Self { Self(0x9901, [0x51000011, handle]) }
    static let recordStart = Self(0x940c, [0x07000011])
    static let recordStop = Self(0x940c, [0x07000012])
    static let recordStopTetherFallback = {
        let recipe = GH7CommandRecipes.movieStopFromTetherEvidence
        return Self(recipe.opcode, recipe.parameters)
    }()
    static let flowStateOn = flowState(enabled: true)
    static let flowStateOff = flowState(enabled: false)

    private static func flowState(enabled: Bool) -> Self {
        let tag: UInt32 = 0x51000021
        var data = words([tag, 2])
        PTPCodec.append(UInt16(enabled ? 1 : 0), to: &data)
        return Self(0x9415, [tag], outData: data)
    }

    enum FlowControl {
        case start(FlowRecordingInfo), end, pause, resume, moveDrag(UInt8), moveDrop(UInt32)

        var command: PlaybackCommand {
            switch self {
            case .start(let clip):
                let data = PlaybackCommand.words([0x52000011, 94, clip.handle])
                    + WireText.fixed(clip.videoName, size: 25) + WireText.fixed(clip.globalClipID, size: 65)
                return PlaybackCommand(0x9905, [0x52000011], outData: data)
            case .end: return ShortFlowControl.end.command()
            case .pause: return ShortFlowControl.pause.command()
            case .resume: return ShortFlowControl.resume.command()
            case .moveDrag(let percent):
                return PlaybackCommand(0x9905, [0x52000015], outData: PlaybackCommand.words([0x52000015, 1]) + Data([percent]))
            case .moveDrop(let position):
                return PlaybackCommand(0x9905, [0x52000016], outData: PlaybackCommand.words([0x52000016, 4, position]))
            }
        }

    }

    enum ShortFlowFormat: CaseIterable {
        case directTLV, directTag, groupTLV
    }

    enum ShortFlowControl: UInt32, CaseIterable {
        case end = 0x52000012
        case pause = 0x52000013
        case resume = 0x52000014

        func command(format: ShortFlowFormat = .directTLV) -> PlaybackCommand {
            let parameters = [format == .groupTLV ? 0x52000010 : rawValue]
            let payload = PlaybackCommand.words(format == .directTag ? [rawValue] : [rawValue, 0])
            return PlaybackCommand(0x9905, parameters, outData: payload)
        }
    }

    var isFlowEnd: Bool {
        ShortFlowFormat.allCases.contains { self == ShortFlowControl.end.command(format: $0) }
    }

    private static func words(_ values: [UInt32]) -> Data {
        values.reduce(into: Data()) { PTPCodec.append($1, to: &$0) }
    }

    private static let allowedWithoutData = Set([
        identity, open, close, liveStart, liveStop, monitorOn, monitorOff, liveFrame, status,
        entry, Self(0x940e, [0x05000011, 1]), Self(0x940e, [0x05000011, .max]),
        video, Self(0x9906, [0]), audio, Self(0x9907, [0])
    ] + infoVariants + [flowList])

    static let forbiddenOpcodes: Set<UInt16> = [
        0x100b,0x100c,0x100d,0x100e,0x100f,0x1010,0x1012,0x1013,0x1016,0x1017,0x1019,0x101a,0x101c,
        0x9403,0x9404,0x9405,0x9406,0x9409,0x940b,0x940d,0x9410,0x9411,0x9416,0x9418,0x9419,0x9422,0x9423,
        0x9605,0x9606,0x9607,0x9708,0x9801,0x9802,0x9902,0x9903,0x9904,0x9911,0x9916,0x9918,0x9922,0x9923,0x9924
    ]
    static let forbiddenTags: Set<UInt32> = [0x07000021,0x07000022]

    static var whitelist: [Self] {
        let fixture = FlowRecordingInfo(handle: 1, videoName: "DEMO.MOV", globalClipID: "DRY-RUN")
        let controls: [FlowControl] = [.start(fixture), .moveDrag(0), .moveDrop(0)]
        let shortControls = ShortFlowControl.allCases.flatMap { control in
            ShortFlowFormat.allCases.map { control.command(format: $0) }
        }
        return Array(allowedWithoutData) + Playback.allCases.map(\.command) + controls.map(\.command) + shortControls
            + [.flowInfo(handle: 0), .flowInfo(handle: 1), .flowStateOn, .flowStateOff]
    }

    func validate(allowTestRecord: Bool = false) throws {
        let denied = GH7CameraError.unverified("回放命令或出站数据不在白名单：\(display)")
        guard !Self.forbiddenOpcodes.contains(opcode),
              !parameters.contains(where: Self.forbiddenTags.contains) else { throw denied }
        switch opcode {
        case 0x940c:
            guard allowTestRecord, self == .recordStart || self == .recordStop || self == .recordStopTetherFallback else { throw denied }
        case 0x9415:
            guard self == .flowStateOn || self == .flowStateOff else { throw denied }
        case 0x9905:
            guard validFlowControl else { throw denied }
        case 0x940f:
            guard parameters.count == 1, let control = Playback(rawValue: parameters[0]),
                  outData == control.payload else { throw denied }
        case 0x9901 where parameters.first == 0x51000011:
            guard outData == nil, parameters.count == 2,
                  parameters[1] == 0 || FlowRecordingInfo.validHandle(parameters[1]) else { throw denied }
        default:
            guard outData == nil, Self.allowedWithoutData.contains(self) else { throw denied }
        }
    }

    private var validFlowControl: Bool {
        guard parameters.count == 1, let data = outData, let tag = data.dword(0) else { return false }
        switch (parameters[0], tag) {
        case (0x52000011, 0x52000011):
            guard data.count == 102, data.dword(4) == 94,
                  let h = data.dword(8), FlowRecordingInfo.validHandle(h),
                  let name = WireText.decode(data.part(12..<37)), !name.isEmpty,
                  let clipID = WireText.decode(data.part(37..<102)), !clipID.isEmpty else { return false }
            return true
        case (_, 0x52000012...0x52000014):
            guard let control = ShortFlowControl(rawValue: tag) else { return false }
            return ShortFlowFormat.allCases.contains { self == control.command(format: $0) }
        case (0x52000015, 0x52000015):
            return data.count == 9 && data.dword(4) == 1 && data[data.startIndex + 8] <= 100
        case (0x52000016, 0x52000016):
            return data.count == 12 && data.dword(4) == 4
        default:
            return false
        }
    }

    var display: String {
        parameters.isEmpty ? hex(opcode) : "\(hex(opcode))[\(parameters.map(hex).joined(separator: ", "))]"
    }
}

func hex(_ code: UInt16) -> String { String(format: "0x%04X", code) }
func hex(_ code: UInt32) -> String { String(format: "0x%08X", code) }
func hexPreview(_ data: Data, limit: Int) -> String {
    data.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
}

extension Data {
    func word(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        return withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    func qword(_ offset: Int) -> UInt64? {
        guard offset >= 0, offset <= count - 8 else { return nil }
        return withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }

    func dword(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        return withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    func part(_ range: Range<Int>) -> Data {
        self[(startIndex + range.lowerBound)..<(startIndex + range.upperBound)]
    }
}

func isGH7(_ identity: CameraDeviceInfo) -> Bool {
    ["DC-GH7", "GH7"].contains(identity.model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
}
