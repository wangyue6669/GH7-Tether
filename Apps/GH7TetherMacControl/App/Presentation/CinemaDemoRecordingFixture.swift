import Foundation
import GH7MacControlKit

struct RecordingShowcaseFixture: Decodable {
    struct Format: Decodable { let status: String; let capability: String }
    let captureLogSHA256: String
    let formats: [String: Format]
    let filterStatus: String
    let filterCapability: String

    func catalog(_ code: String, selecting quality: UInt16? = nil) throws -> GH7RecordingFormatCatalog {
        guard let format = formats[code] else { throw CocoaError(.fileReadCorruptFile) }
        var status = try Self.bytes(format.status)
        if let quality {
            let header = Data([0x13, 0, 0, 6, 2, 0, 0, 0])
            guard let record = status.range(of: header), status.count - record.upperBound >= 2 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            status.replaceSubrange(record.upperBound..<record.upperBound + 2,
                with: [UInt8(truncatingIfNeeded: quality), UInt8(quality >> 8)])
        }
        guard let catalog = try GH7RecordingFormatParser.catalog(status, capability: Self.bytes(format.capability)),
              quality == nil || catalog.current != nil else { throw CocoaError(.fileReadCorruptFile) }
        return catalog
    }

    static func bytes(_ hex: String) throws -> Data {
        let characters = Array(hex.utf8)
        guard characters.count.isMultiple(of: 2) else { throw CocoaError(.fileReadCorruptFile) }
        return Data(try stride(from: 0, to: characters.count, by: 2).map { offset in
            guard let value = UInt8(String(decoding: characters[offset..<offset + 2], as: UTF8.self), radix: 16) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        })
    }
}

