import Foundation
import GH7TetherCore
import ImageIO

struct FlowVideoFrame: Encodable {
    let offset: Int
    let length: Int
    let width: Int
    let height: Int
    let pts: UInt64?
    let ptsHex: String?
    var sampleFile: String?

    static func decode(_ data: Data, records: [PacketInspection.Record]) -> (Self, Data)? {
        func value(_ tag: String) -> Data? {
            guard let record = records.first(where: { $0.tag == tag }) else { return nil }
            let start = record.offset + 8
            return data.part(start..<(start + record.length))
        }
        func scalar(_ value: Data) -> UInt32? { value.dword(value.count == 4 ? 0 : 4) }

        guard let offsetField = value("0x17000001"), let lengthField = value("0x17000002"),
              let rawOffset = scalar(offsetField), let rawLength = scalar(lengthField) else { return nil }
        let offset = Int(rawOffset)
        let length = Int(rawLength)
        guard offset >= 0, offset < data.count else { return nil }
        let declaredLengths = lengthField.count >= 8 && length > 12 ? [length - 12, length] : [length]
        for count in declaredLengths where count >= 4 && count <= min(PacketInspection.fileLimit, data.count - offset) {
            let jpeg = data.part(offset..<(offset + count))
            guard jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]),
                  let image = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...8192).contains(width), (1...8192).contains(height) else { continue }
            let pts = value("0x17000007")
            let timestamp = pts.flatMap { field -> UInt64? in
                switch field.count {
                case 8: return field.qword(0)
                case 12: return field.qword(4)
                default: return nil
                }
            }
            return (Self(offset: offset, length: count, width: width, height: height,
                         pts: timestamp, ptsHex: pts.map { hexPreview($0, limit: 12) }), jpeg)
        }
        return nil
    }
}

struct FlowAudioPacket: Encodable {
    let channels: UInt16
    let sampleRate: UInt32
    let bitDepth: UInt16
    let pts: UInt64
    let payloadLength: UInt32
    let containerFormat: String

    var durationSeconds: Double {
        let bytesPerSample = containerFormat == "24-in-32" ? 4 : Int(bitDepth / 8)
        return Double(payloadLength) / (Double(channels) * Double(bytesPerSample) * Double(sampleRate))
    }

    static func decode(_ data: Data) -> (Self, Data)? {
        guard data.count >= 20, let channels = data.word(0), channels > 0,
              let rate = data.dword(2), rate > 0,
              let bits = data.word(6), [8, 16, 24, 32].contains(bits),
              let pts = data.qword(8), let length = data.dword(16),
              length > 0, Int(length) <= data.count - 20 else { return nil }
        let payload = data.part(20..<(20 + Int(length)))
        func packet(_ format: String) -> Self {
            Self(channels: channels, sampleRate: rate, bitDepth: bits, pts: pts,
                 payloadLength: length, containerFormat: format)
        }
        if bits == 24 {
            let isPacked = payload.count.isMultiple(of: Int(channels) * 3)
            let isPadded = payload.count.isMultiple(of: Int(channels) * 4)
                && (!isPacked || stride(from: payload.startIndex, to: payload.endIndex, by: 4).allSatisfy { payload[$0] == 0 })
            if isPadded {
                var pcm = Data(capacity: payload.count / 4 * 3)
                for start in stride(from: payload.startIndex, to: payload.endIndex, by: 4) {
                    pcm.append(contentsOf: payload[(start + 1)..<(start + 4)])
                }
                return (packet("24-in-32"), pcm)
            }
            return isPacked ? (packet("packed-24"), payload) : nil
        }
        guard payload.count.isMultiple(of: Int(channels) * Int(bits / 8)) else { return nil }
        if bits != 8 { return (packet("pcm-\(bits)"), payload) }

        var pcm = Data(capacity: payload.count * 2)
        for byte in payload {
            let inverted = ~byte
            let magnitude = ((Int(inverted & 0x0f) << 3) + 0x84) << Int((inverted >> 4) & 7)
            let sample = inverted & 0x80 == 0 ? magnitude - 0x84 : 0x84 - magnitude
            PTPCodec.append(UInt16(bitPattern: Int16(sample)), to: &pcm)
        }
        return (packet("g711-ulaw"), pcm)
    }
}

struct FlowWAVSummary: Encodable {
    let file: String
    let channels: UInt16
    let sampleRate: UInt32
    let bitDepth: UInt16
    let pcmBytes: UInt32
    let packetCount: Int
    let durationSeconds: Double
}

final class FlowWAVWriter {
    private let staging: URL
    private let final: URL
    private let file: FileHandle
    private let channels: UInt16
    private let sampleRate: UInt32
    private let bitDepth: UInt16
    private let sourceBitDepth: UInt16
    private let blockAlign: UInt16
    private let byteRate: UInt32
    private var count: UInt32 = 0
    private var packets = 0

    init(folder: URL, audio: FlowAudioPacket) throws {
        channels = audio.channels
        sampleRate = audio.sampleRate
        sourceBitDepth = audio.bitDepth
        bitDepth = audio.bitDepth == 8 ? 16 : audio.bitDepth
        guard let alignment = UInt16(exactly: UInt32(channels) * UInt32(bitDepth / 8)),
              let rate = UInt32(exactly: UInt64(sampleRate) * UInt64(alignment)) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        blockAlign = alignment
        byteRate = rate
        staging = folder.appendingPathComponent(".playback_audio-\(UUID().uuidString).partial")
        final = folder.appendingPathComponent("playback_audio.wav")
        try Data(repeating: 0, count: 44).write(to: staging, options: .withoutOverwriting)
        file = try FileHandle(forUpdating: staging)
        try file.seekToEnd()
    }

    deinit {
        try? file.close()
        try? FileManager.default.removeItem(at: staging)
    }

    func append(_ pcm: Data, audio: FlowAudioPacket) throws {
        guard audio.channels == channels, audio.sampleRate == sampleRate, audio.bitDepth == sourceBitDepth,
              UInt64(count) + UInt64(pcm.count) <= UInt64(UInt32.max - 37) else {
            throw GH7CameraError.malformed("音频格式发生变化或 WAV 超出 RIFF 长度上限。")
        }
        try file.write(contentsOf: pcm)
        count += UInt32(pcm.count)
        packets += 1
    }

    func finish() throws -> FlowWAVSummary {
        guard packets > 0 else { throw GH7CameraError.malformed("没有可写入 WAV 的音频包。") }
        let padding = count % 2
        if padding != 0 { try file.write(contentsOf: Data([0])) }
        var header = Data("RIFF".utf8)
        PTPCodec.append(36 + count + padding, to: &header)
        header.append(Data("WAVEfmt ".utf8))
        PTPCodec.append(UInt32(16), to: &header)
        PTPCodec.append(UInt16(1), to: &header)
        PTPCodec.append(channels, to: &header)
        PTPCodec.append(sampleRate, to: &header)
        PTPCodec.append(byteRate, to: &header)
        PTPCodec.append(blockAlign, to: &header)
        PTPCodec.append(bitDepth, to: &header)
        header.append(Data("data".utf8))
        PTPCodec.append(count, to: &header)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header)
        try file.close()
        try FileManager.default.moveItem(at: staging, to: final)
        return FlowWAVSummary(file: "samples/playback_audio.wav", channels: channels, sampleRate: sampleRate,
                              bitDepth: bitDepth, pcmBytes: count, packetCount: packets,
                              durationSeconds: Double(count) / Double(byteRate))
    }
}
