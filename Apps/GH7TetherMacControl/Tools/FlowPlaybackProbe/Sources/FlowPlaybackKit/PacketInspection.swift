import CryptoKit
import Foundation
import ImageIO

struct PacketInspection: Encodable {
    struct Record: Encodable {
        let offset: Int
        let tag: String
        let length: Int
        let prefixHex: String
    }

    struct Marker: Encodable {
        let kind: String
        let offset: Int
        var endOffsetExclusive: Int?
        var width: Int?
        var height: Int?
    }

    struct PCMFeatures: Encodable {
        let aligned2: Bool
        let aligned4: Bool
        let rmsInt16LE: Double?
        var nonSilent: Bool? { rmsInt16LE.map { $0 > 0 } }

        enum CodingKeys: String, CodingKey { case aligned2, aligned4, rmsInt16LE, nonSilent }
        func encode(to encoder: Encoder) throws {
            var out = encoder.container(keyedBy: CodingKeys.self)
            try out.encode(aligned2, forKey: .aligned2)
            try out.encode(aligned4, forKey: .aligned4)
            try out.encodeIfPresent(rmsInt16LE, forKey: .rmsInt16LE)
            try out.encodeIfPresent(nonSilent, forKey: .nonSilent)
        }
    }

    static let fileLimit = 4 * 1024 * 1024
    let bytes: Int
    let sha256: String
    let prefixHex: String
    let vendorTLV: [Record]
    let markers: [Marker]
    let pcm: PCMFeatures
    var recordingInfo: RecordingInfo?
    var sampleFile: String?
    var sampleError: String?

    static func inspect(_ data: Data) -> Self {
        let tlv = records(in: data)
        let result = data.withUnsafeBytes { buffer in
            (scanMarkers(buffer), rms(buffer))
        }
        var markers = result.0
        for index in markers.indices where markers[index].kind == "JPEG" {
            let start = markers[index].offset
            guard let end = markers[index].endOffsetExclusive, end - start <= fileLimit,
                  let source = CGImageSourceCreateWithData(data.part(start..<end) as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { continue }
            markers[index].width = props[kCGImagePropertyPixelWidth] as? Int
            markers[index].height = props[kCGImagePropertyPixelHeight] as? Int
        }
        return Self(bytes: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            prefixHex: hexPreview(data, limit: 128), vendorTLV: tlv, markers: markers,
            pcm: PCMFeatures(aligned2: data.count.isMultiple(of: 2),
                             aligned4: data.count.isMultiple(of: 4), rmsInt16LE: result.1))
    }

    private static func records(in data: Data) -> [Record] {
        guard data.count >= 8 else { return [] }
        // Recognize a contiguous 0x17 record header, optionally preceded by a small envelope.
        for base in 0...min(data.count - 8, 256) {
            var position = base
            var found: [Record] = []
            while found.count < 128, let tag = data.dword(position), tag >> 24 == 0x17,
                  let length = data.dword(position + 4), Int(length) <= data.count - position - 8 {
                let start = position + 8
                found.append(Record(offset: position, tag: hex(tag), length: Int(length),
                                    prefixHex: hexPreview(data.part(start..<min(start + Int(length), start + 32)), limit: 32)))
                position = start + Int(length)
            }
            if !found.isEmpty { return found }
        }
        return []
    }

    private static func scanMarkers(_ buffer: UnsafeRawBufferPointer) -> [Marker] {
        var result: [Marker] = []
        var found: [String: Int] = [:]
        var jpeg: Int?
        func append(_ kind: String, _ offset: Int, end: Int? = nil) {
            guard found[kind, default: 0] < 16 else { return }
            found[kind, default: 0] += 1
            result.append(Marker(kind: kind, offset: offset, endOffsetExclusive: end))
        }
        for index in buffer.indices {
            let remaining = buffer.count - index
            if remaining >= 2, buffer[index] == 0xff {
                switch buffer[index + 1] {
                case 0xd8 where remaining >= 3 && buffer[index + 2] == 0xff:
                    if jpeg == nil { jpeg = index }
                case 0xd9:
                    if let start = jpeg { append("JPEG", start, end: index + 2); jpeg = nil }
                case 0xf1, 0xf9: append("ADTS_AAC", index)
                default: break
                }
            }
            guard remaining >= 4 else { continue }
            let tag = UInt32(bigEndian: buffer.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            switch tag {
            case 1: append("AnnexB_H264_or_HEVC", index)
            case 0x52494646:
                let wave = remaining >= 12 && UInt32(bigEndian: buffer.loadUnaligned(fromByteOffset: index + 8, as: UInt32.self)) == 0x57415645
                append(wave ? "RIFF_WAVE" : "RIFF", index)
            case 0x66747970: append("ISOBMFF_ftyp", index)
            case 0x6d6f6f76: append("ISOBMFF_moov", index)
            case 0x6d646174: append("ISOBMFF_mdat", index)
            default: break
            }
        }
        if let jpeg { append("JPEG_start_only", jpeg) }
        return result.sorted { $0.offset < $1.offset }
    }

    private static func rms(_ buffer: UnsafeRawBufferPointer) -> Double? {
        guard !buffer.isEmpty, buffer.count.isMultiple(of: 2) else { return nil }
        let samples = buffer.count / 2
        var energy = 0.0
        for index in 0..<samples {
            let value = Int16(littleEndian: buffer.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
            let amplitude = Double(value) / 32_768
            energy += amplitude * amplitude
        }
        return sqrt(energy / Double(samples))
    }
}
