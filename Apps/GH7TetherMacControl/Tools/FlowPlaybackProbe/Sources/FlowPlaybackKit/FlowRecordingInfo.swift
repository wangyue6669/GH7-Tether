import Foundation
import GH7TetherCore

struct FlowPTPEvent: Encodable {
    let receivedAt: Date
    let receivedUptime: Double
    let eventCode: UInt16?
    let transactionID: UInt32?
    let params: [UInt32]
    let rawHex: String
    let parseError: String?

    static func parse(_ data: Data, at time: Date = .now,
                      uptime: Double = ProcessInfo.processInfo.systemUptime) throws -> Self {
        let value = try PTPEvent.parse(data)
        return Self(receivedAt: time, receivedUptime: uptime, eventCode: value.code,
                    transactionID: value.transactionID, params: value.parameters,
                    rawHex: hexPreview(data, limit: data.count), parseError: nil)
    }

    static func capture(_ data: Data, at time: Date = .now,
                        uptime: Double = ProcessInfo.processInfo.systemUptime) -> Self {
        do { return try parse(data, at: time, uptime: uptime) }
        catch {
            return Self(receivedAt: time, receivedUptime: uptime, eventCode: nil, transactionID: nil, params: [],
                        rawHex: hexPreview(data, limit: data.count), parseError: error.localizedDescription)
        }
    }

    var clipHandle: UInt32? {
        guard let eventCode, [0xc217, 0xc109, 0x4002].contains(eventCode),
              let handle = params.first, FlowRecordingInfo.validHandle(handle) else { return nil }
        return handle
    }
}

enum WireText {
    static func decode(_ data: Data) -> String? {
        let bytes = data.prefix { $0 != 0 }
        guard data.dropFirst(bytes.count).allSatisfy({ $0 == 0 }) else { return nil }
        let value: String?
        if bytes.allSatisfy({ $0 < 0x80 }) { value = String(data: bytes, encoding: .ascii) }
        else { value = String(data: bytes, encoding: .shiftJIS) ?? String(data: bytes, encoding: .utf8) }
        guard let value, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return value
    }

    static func fixed(_ value: String, size: Int) -> Data {
        let encoding: String.Encoding = value.data(using: .shiftJIS) == nil ? .ascii : .shiftJIS
        var data = Data()
        for character in value {
            guard let bytes = String(character).data(using: encoding, allowLossyConversion: encoding == .ascii),
                  data.count + bytes.count <= size else { break }
            data.append(bytes)
        }
        data.append(Data(repeating: 0, count: size - data.count))
        return data
    }
}

struct FlowRecordingInfo: Encodable {
    let handle: UInt32
    let videoName: String
    let globalClipID: String
    var resolutionCode: UInt16?
    var scanAndFps: UInt32?
    var hour: UInt8?
    var min: UInt8?
    var sec: UInt8?
    var fcnt: UInt8?
    var audioSampleRate: UInt32?
    var channel: UInt8?
    var audioBitDepth: UInt8?
    var timeCode: UInt32?
    var totalFrame: UInt32?
    var audioType: UInt8?
    var hasTLVHeader = false
    var first256Hex: String?
    var trailingHex: String?

    static func validHandle(_ handle: UInt32) -> Bool {
        handle != 0 && handle != .max && !PlaybackCommand.forbiddenTags.contains(handle)
    }

    static func parse(_ data: Data) -> Self? {
        let wrapped = data.dword(0) == 0x51000011
        let body: Data
        if wrapped {
            guard let length = data.dword(4), Int(length) <= data.count - 8 else { return nil }
            body = data.part(8..<(8 + Int(length)))
        } else { body = data }
        guard body.count >= 108, let handle = body.dword(0), validHandle(handle),
              let name = WireText.decode(body.part(4..<28)), !name.isEmpty,
              let clipID = WireText.decode(body.part(28..<92)), !clipID.isEmpty else { return nil }

        let start = body.startIndex
        return Self(handle: handle, videoName: name, globalClipID: clipID,
                    resolutionCode: body.word(92), scanAndFps: body.dword(94),
                    hour: body[start + 98], min: body[start + 99], sec: body[start + 100], fcnt: body[start + 101],
                    audioSampleRate: body.dword(102), channel: body[start + 106], audioBitDepth: body[start + 107],
                    timeCode: body.dword(108), totalFrame: body.dword(112),
                    audioType: body.count > 116 ? body[start + 116] : nil,
                    hasTLVHeader: wrapped, first256Hex: hexPreview(data, limit: 256),
                    trailingHex: hexPreview(body.dropFirst(108), limit: 148))
    }
}
