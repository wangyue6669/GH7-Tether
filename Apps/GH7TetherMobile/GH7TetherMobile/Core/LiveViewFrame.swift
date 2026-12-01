import Foundation

public enum LiveViewEncoding: String, Codable, Sendable { case jpeg, unknown, simulated }
public struct LiveViewFrame: Equatable, Sendable {
    public let imageData: Data
    public let encoding: LiveViewEncoding
    public let receivedAt: Date
    public let metadata: [UInt32: Data]
    public let sourceOffset: Int
    public var isSimulated: Bool { encoding == .simulated }
    public init(imageData: Data, encoding: LiveViewEncoding, receivedAt: Date,
                metadata: [UInt32: Data] = [:], sourceOffset: Int = 0) {
        self.imageData = imageData; self.encoding = encoding; self.receivedAt = receivedAt
        self.metadata = metadata; self.sourceOffset = sourceOffset
    }
}

/// All ranges are relative to raw ImageCaptureCore inData, not a USB container.
public struct LiveViewByteRange: Equatable, Codable, Sendable {
    public let offset: Int
    public let length: Int
    public var end: Int { offset + length }
}

public struct LiveViewMetadataRange: Equatable, Codable, Sendable {
    public let tag: UInt32
    public let record: LiveViewByteRange
    public let value: LiveViewByteRange
    public let scalarFieldOffset: Int?
}

public enum LiveViewParseStatus: String, Codable, Sendable {
    case imageCandidate, metadataOnly, malformed
}

public enum LiveViewParseFailure: String, Codable, Sendable {
    case emptyData, receiveCapacityExceeded, truncatedKnownHeader, zeroLengthKnownRecord
    case duplicateKnownTag, knownRecordTruncated, imageFieldTruncated, missingImageDeclaration
    case invalidImageOffset, declaredSizeUnderflow, imageTruncated, noImagePayload
}

/// A JPEG signature is only a candidate: platform image decoding must succeed separately.
/// metadataOnly does not establish a legal camera not-ready state or valid unknown schema.
public struct LiveViewParseDiagnostics: Equatable, Codable, Sendable {
    public fileprivate(set) var status: LiveViewParseStatus = .malformed
    public let receivedByteCount: Int
    public fileprivate(set) var knownMetadata: [LiveViewMetadataRange] = []
    public fileprivate(set) var imageOffset: Int?
    public fileprivate(set) var declaredSize: Int?
    public fileprivate(set) var imageByteCount: Int?
    public fileprivate(set) var imageRange: LiveViewByteRange?
    public fileprivate(set) var opaqueTail: LiveViewByteRange?
    public fileprivate(set) var trailingData: LiveViewByteRange?
    public fileprivate(set) var firstUnknownWord: UInt32?
    public fileprivate(set) var encodingCandidate: LiveViewEncoding = .unknown
    public fileprivate(set) var failureReason: LiveViewParseFailure?
    public fileprivate(set) var failureOffset: Int?
}

public struct LiveViewFrameParseResult: Equatable, Sendable {
    public let diagnostics: LiveViewParseDiagnostics
    /// Bounded encoded candidate, not a decoded image or hardware acceptance result.
    public let frame: LiveViewFrame?
}

/// Static evidence: Get_StreamData2 at 0x3cd4c extracts two little-endian u32
/// fields at tag record+0x0c. Image length is tag 0x17000002's scalar minus 12.
/// The first unknown word stops known parsing; bytes up to the declared image
/// boundary stay opaque. Unlike Tether's memcpy minimum, truncation is rejected.
/// No JPEG search, unknown TLV interpretation, or padding assumption is made.
public enum LiveViewFrameParser {
    public static func parse(_ data: Data, receivedAt: Date = Date()) throws -> LiveViewFrame {
        let result = inspect(data, receivedAt: receivedAt)
        guard let frame = result.frame else {
            throw GH7CameraError.malformed("取景数据未产生可解码图像候选：\(result.diagnostics.failureReason?.rawValue ?? "unknown")。")
        }
        return frame
    }

    public static func inspect(_ data: Data, receivedAt: Date = Date()) -> LiveViewFrameParseResult {
        var diagnostics = LiveViewParseDiagnostics(receivedByteCount: data.count)
        var position = 0
        func fail(_ reason: LiveViewParseFailure) -> LiveViewFrameParseResult {
            diagnostics.failureReason = reason
            diagnostics.failureOffset = position
            return LiveViewFrameParseResult(diagnostics: diagnostics, frame: nil)
        }
        guard !data.isEmpty else { return fail(.emptyData) }
        guard data.count <= 1_048_576 else { return fail(.receiveCapacityExceeded) }
        let bytes = Array(data) // Normalize Data.SubSequence indices before bounded reads.
        func uint32(at offset: Int) -> UInt32 {
            UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
            UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        }
        var records: [UInt32: Data] = [:]
        var unknownStart: Int?
        while position < bytes.count {
            if let offset = diagnostics.imageOffset {
                guard offset >= position, offset <= bytes.count else { return fail(.invalidImageOffset) }
                if position == offset { break }
            }
            // Only known records need a TLV header. Unknown bytes are opaque.
            if bytes.count - position < 4 { unknownStart = position; break }
            let tag = uint32(at: position)
            guard (0x17000000...0x17000005).contains(tag) else {
                unknownStart = position; diagnostics.firstUnknownWord = tag; break
            }
            guard bytes.count - position >= 8 else { return fail(.truncatedKnownHeader) }
            guard records[tag] == nil else { return fail(.duplicateKnownTag) }
            let valueLength = Int(uint32(at: position + 4))
            // Original zero-length records fail to advance. Reject rather than loop.
            guard valueLength > 0 else { return fail(.zeroLengthKnownRecord) }
            guard valueLength <= bytes.count - position - 8 else { return fail(.knownRecordTruncated) }
            let recordEnd = position + 8 + valueLength // Bounded before addition.
            if tag == 0x17000001 || tag == 0x17000002 {
                guard valueLength >= 8 else { return fail(.imageFieldTruncated) }
                let scalar = Int(uint32(at: position + 12))
                if tag == 0x17000001 { diagnostics.imageOffset = scalar }
                else { diagnostics.declaredSize = scalar }
            }
            records[tag] = Data(bytes[(position + 8)..<recordEnd])
            diagnostics.knownMetadata.append(LiveViewMetadataRange(tag: tag,
                record: LiveViewByteRange(offset: position, length: recordEnd - position),
                value: LiveViewByteRange(offset: position + 8, length: valueLength),
                scalarFieldOffset: tag == 0x17000001 || tag == 0x17000002 ? position + 12 : nil))
            position = recordEnd
            if let offset = diagnostics.imageOffset, offset < position || offset > bytes.count {
                return fail(.invalidImageOffset)
            }
        }
        guard let offset = diagnostics.imageOffset, let declared = diagnostics.declaredSize else {
            return fail(.missingImageDeclaration)
        }
        guard offset >= position, offset <= bytes.count else { return fail(.invalidImageOffset) }
        guard declared >= 12 else { return fail(.declaredSizeUnderflow) }
        let imageLength = declared - 12
        diagnostics.imageByteCount = imageLength
        guard imageLength <= bytes.count - offset else { return fail(.imageTruncated) }
        diagnostics.imageRange = LiveViewByteRange(offset: offset, length: imageLength)
        if let unknownStart, unknownStart < offset {
            diagnostics.opaqueTail = LiveViewByteRange(offset: unknownStart, length: offset - unknownStart)
        }
        let imageEnd = offset + imageLength
        if imageEnd < bytes.count {
            diagnostics.trailingData = LiveViewByteRange(offset: imageEnd, length: bytes.count - imageEnd)
        }
        guard imageLength > 0 else {
            diagnostics.status = .metadataOnly
            return fail(.noImagePayload)
        }
        let image = Data(bytes[offset..<imageEnd])
        diagnostics.encodingCandidate = image.starts(with: [0xff, 0xd8]) ? .jpeg : .unknown
        diagnostics.status = .imageCandidate
        return LiveViewFrameParseResult(diagnostics: diagnostics,
            frame: LiveViewFrame(imageData: image, encoding: diagnostics.encodingCandidate,
                receivedAt: receivedAt, metadata: records, sourceOffset: offset))
    }
}
