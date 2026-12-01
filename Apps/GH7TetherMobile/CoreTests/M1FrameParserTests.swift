import Foundation
import XCTest
@testable import GH7TetherCore

/// Every payload below is SYNTHETIC, not captured from GH7 hardware.
/// In particular the 308-byte fixture reproduces reported boundaries and scalars
/// only; the historical logs do not retain the raw 308 bytes.
final class M1FrameParserTests: XCTestCase {
    func testSynthetic308ByteMetadataOnlyDoesNotBecomeAFrame() throws {
        for unknownWord: UInt32 in [0, 0x03ff2b50] {
            let payload = syntheticMetadataOnly308(unknownWord: unknownWord)
            let result = LiveViewFrameParser.inspect(payload)
            XCTAssertNil(result.frame)
            XCTAssertEqual(result.diagnostics.status, .metadataOnly)
            XCTAssertEqual(result.diagnostics.failureReason, .noImagePayload)
            XCTAssertEqual(result.diagnostics.receivedByteCount, 308)
            XCTAssertEqual(result.diagnostics.imageOffset, 308)
            XCTAssertEqual(result.diagnostics.declaredSize, 12)
            XCTAssertEqual(result.diagnostics.imageByteCount, 0)
            XCTAssertEqual(result.diagnostics.knownMetadata.count, 6)
            XCTAssertEqual(result.diagnostics.knownMetadata.last?.record.end, 162)
            XCTAssertEqual(result.diagnostics.opaqueTail, LiveViewByteRange(offset: 162, length: 146))
            XCTAssertEqual(result.diagnostics.firstUnknownWord, unknownWord)
            XCTAssertThrowsError(try LiveViewFrameParser.parse(payload))
            XCTAssertNoThrow(try JSONEncoder().encode(result.diagnostics))
        }
    }

    func testUnknownNonzeroTailIsOpaqueAndImageIsExactDeclaredSlice() throws {
        // These bytes carry a JPEG signature but are deliberately undecodable.
        let candidate = Data([0xff, 0xd8, 0x42, 0xff, 0xd9])
        var payload = syntheticDeclarations(offset: 40, declaredSize: 17)
        payload.append(Data([0x50, 0x2b, 0xff, 0x03, 0x90, 0x2d, 0, 0]))
        payload.append(candidate)
        payload.append(Data([0xff, 0xd8, 0xff, 0xd9]))
        let result = LiveViewFrameParser.inspect(payload)
        XCTAssertEqual(result.diagnostics.status, .imageCandidate)
        XCTAssertEqual(result.frame?.imageData, candidate)
        XCTAssertEqual(result.diagnostics.encodingCandidate, .jpeg)
        XCTAssertEqual(result.diagnostics.opaqueTail, LiveViewByteRange(offset: 32, length: 8))
        XCTAssertEqual(result.diagnostics.trailingData, LiveViewByteRange(offset: 45, length: 4))
        XCTAssertNil(result.diagnostics.failureReason)
        XCTAssertEqual(try LiveViewFrameParser.parse(payload).sourceOffset, 40)
    }

    func testNoSignatureSearchOutsideDeclaredImageAndNoTruncationClamp() {
        var payload = syntheticDeclarations(offset: 40, declaredSize: 15)
        payload.append(Data([0xff, 0xd8, 0xff, 0xd9, 0, 0, 0, 0]))
        payload.append(Data([1, 2, 3]))
        XCTAssertEqual(LiveViewFrameParser.inspect(payload).diagnostics.encodingCandidate, .unknown)
        let truncated = LiveViewFrameParser.inspect(Data(payload.dropLast()))
        XCTAssertNil(truncated.frame)
        XCTAssertEqual(truncated.diagnostics.failureReason, .imageTruncated)
        XCTAssertEqual(truncated.diagnostics.imageByteCount, 3)
    }

    func testZeroLengthDuplicateAndUInt32MaxCannotLoopOrOverflow() {
        let zero = Data([0, 0, 0, 0x17, 0, 0, 0, 0])
        XCTAssertEqual(LiveViewFrameParser.inspect(zero).diagnostics.failureReason, .zeroLengthKnownRecord)
        var duplicate = syntheticDeclarations(offset: 48, declaredSize: 16)
        duplicate.append(duplicate.prefix(16))
        duplicate.append(Data([0xff, 0xd8, 0xff, 0xd9]))
        XCTAssertEqual(LiveViewFrameParser.inspect(duplicate).diagnostics.failureReason, .duplicateKnownTag)
        var tooLarge = syntheticDeclarations(offset: 32, declaredSize: UInt32.max)
        tooLarge.append(Data([0xff, 0xd8, 0xff, 0xd9]))
        XCTAssertEqual(LiveViewFrameParser.inspect(tooLarge).diagnostics.failureReason, .imageTruncated)
        let hugeRecord = Data([1, 0, 0, 0x17, 0xff, 0xff, 0xff, 0xff])
        XCTAssertEqual(LiveViewFrameParser.inspect(hugeRecord).diagnostics.failureReason, .knownRecordTruncated)
    }

    func testUnknownBeforeRequiredFieldsNeverSalvagesLaterRecords() {
        var payload = Data([0xff, 0xd8, 0xff, 0xd9, 0, 0, 0, 0])
        payload.append(syntheticDeclarations(offset: 40, declaredSize: 16))
        payload.append(Data([0xff, 0xd8, 0xff, 0xd9]))
        let result = LiveViewFrameParser.inspect(payload)
        XCTAssertNil(result.frame)
        XCTAssertEqual(result.diagnostics.failureReason, .missingImageDeclaration)
        XCTAssertEqual(result.diagnostics.knownMetadata.count, 0)
    }
}

private func syntheticDeclarations(offset: UInt32, declaredSize: UInt32) -> Data {
    var payload = Data([1, 0, 0, 0x17, 8, 0, 0, 0, 0, 0, 0, 0])
    payload.append(syntheticLE32(offset))
    payload.append(Data([2, 0, 0, 0x17, 8, 0, 0, 0, 0, 0, 0, 0]))
    payload.append(syntheticLE32(declaredSize))
    return payload
}

private func syntheticMetadataOnly308(unknownWord: UInt32) -> Data {
    var payload = Data([0, 0, 0, 0x17, 4, 0, 0, 0, 0xa5, 0xa5, 0xa5, 0xa5])
    payload.append(syntheticDeclarations(offset: 308, declaredSize: 12))
    for (tag, valueLength): (UInt8, Int) in [(3, 80), (4, 6), (5, 8)] {
        payload.append(Data([tag, 0, 0, 0x17, UInt8(valueLength), 0, 0, 0]))
        payload.append(Data(repeating: 0xa5, count: valueLength))
    }
    precondition(payload.count == 162)
    payload.append(syntheticLE32(unknownWord))
    payload.append(syntheticLE32(unknownWord == 0 ? 0 : 11_664))
    payload.append(Data(repeating: 0xa5, count: 138))
    return payload
}

private func syntheticLE32(_ value: UInt32) -> Data {
    Data([UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
          UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)])
}
