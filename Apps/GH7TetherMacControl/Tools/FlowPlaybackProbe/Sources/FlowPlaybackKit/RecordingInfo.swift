import Foundation

struct RecordingInfo: Encodable {
    let first512Hex: String
    let ascii: [String]
    let utf16LE: [String]

    static func inspect(_ data: Data) -> Self {
        let bytes = Array(data.prefix(65_536))
        var ascii: [String] = []
        var asciiRun: [UInt8] = []
        for byte in bytes {
            if (0x20...0x7e).contains(byte) {
                if asciiRun.count < 128 { asciiRun.append(byte) }
            } else {
                if asciiRun.count >= 4, ascii.count < 16 {
                    ascii.append(String(decoding: asciiRun, as: UTF8.self))
                }
                asciiRun.removeAll(keepingCapacity: true)
            }
        }
        if asciiRun.count >= 4, ascii.count < 16 { ascii.append(String(decoding: asciiRun, as: UTF8.self)) }

        var utf16: [String] = []
        let printable = CharacterSet.letters.union(.decimalDigits).union(.punctuationCharacters).union(.symbols).union(.whitespaces)
        for alignment in 0...1 {
            var run: [UInt16] = []
            var hasTerminationOrASCII = false
            var offset = alignment
            while offset + 1 < bytes.count && utf16.count < 16 {
                let word = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                if let scalar = UnicodeScalar(word), printable.contains(scalar) {
                    if run.count < 128 { run.append(word) }
                    hasTerminationOrASCII = hasTerminationOrASCII || (0x20...0x7e).contains(word)
                } else {
                    if run.count >= 4, word == 0 || hasTerminationOrASCII {
                        let text = String(decoding: run, as: UTF16.self)
                        if !utf16.contains(text) { utf16.append(text) }
                    }
                    run.removeAll(keepingCapacity: true)
                    hasTerminationOrASCII = false
                }
                offset += 2
            }
            if run.count >= 4, hasTerminationOrASCII, utf16.count < 16 {
                let text = String(decoding: run, as: UTF16.self)
                if !utf16.contains(text) { utf16.append(text) }
            }
        }
        return Self(first512Hex: hexPreview(data, limit: 512), ascii: ascii, utf16LE: utf16)
    }
}
