import Foundation
import XCTest
@testable import GH7TetherCore

final class PTPCodecTests: XCTestCase {
    func testISOCommandMatchesSavedWireEvidence() throws {
        let recipe = try GH7CommandRecipes.writeParameter(.iso, rawValue: 800)
        XCTAssertEqual(try PTPCodec.command(opcode: recipe.opcode, transactionID: 0x12345678, parameters: recipe.parameters),
            Data([0x10,0,0,0, 1,0, 3,0x94, 0x78,0x56,0x34,0x12, 0x21,0,0,2]))
        XCTAssertEqual(recipe.outData, Data([0x21,0,0,2, 4,0,0,0, 0x20,3,0,0]))
    }
    func testCommandRefusesExcessParametersAndOversizedAperture() {
        XCTAssertThrowsError(try PTPCodec.command(opcode: 0x1001, transactionID: 1, parameters: Array(repeating: 0, count: 6)))
        XCTAssertThrowsError(try GH7CommandRecipes.writeParameter(.aperture, rawValue: 65_536))
    }
    func testEveryTruncatedResponseIsRejected() {
        let response = Data([12,0,0,0, 3,0, 1,0x20, 42,0,0,0])
        for length in 0..<response.count { XCTAssertThrowsError(try PTPResponse.parse(response.prefix(length))) }
        XCTAssertNoThrow(try PTPResponse.parse(response, expectedTransactionID: 42))
    }
    func testResponseRejectsWrongDeclaredLengthAndWrongTransaction() {
        let response = Data([12,0,0,0, 3,0, 1,0x20, 42,0,0,0])
        XCTAssertThrowsError(try PTPResponse.parse(response, expectedTransactionID: 43)) { error in
            XCTAssertEqual(error as? GH7CameraError, .transactionMismatch(expected: 43, received: 42))
        }
        var changed = response; changed[0] = 16
        XCTAssertThrowsError(try PTPResponse.parse(changed))
        XCTAssertThrowsError(try PTPResponse.parse(response + Data([0])))
    }
    func testTLVRejectsHugeOrTruncatedLengthsAndKeepsUnknownTag() throws {
        let unknown = Data([0x98,0xba,0xdc,0xfe, 2,0,0,0, 0x11,0x22])
        let records = try VendorTLV.parseAll(unknown)
        XCTAssertEqual(records.first?.tag, 0xfedcba98)
        XCTAssertEqual(records.first?.value, Data([0x11,0x22]))
        for length in 1..<unknown.count { XCTAssertThrowsError(try VendorTLV.parseAll(unknown.prefix(length))) }
        XCTAssertThrowsError(try VendorTLV.parseAll(Data([1,0,0,0, 0xff,0xff,0xff,0xff])))
    }
    func testDeviceInfoRejectsAllTruncations() throws {
        let info = makeDeviceInfo()
        XCTAssertEqual(try CameraDeviceInfo.parse(info).model, "DC-GH7")
        for length in 0..<info.count { XCTAssertThrowsError(try CameraDeviceInfo.parse(info.prefix(length))) }
    }
    func testLiveViewExtractsOffsetSizeAndDetectsEncoding() throws {
        let image = Data([0xff,0xd8,0x00,0xff,0xd9])
        let frame = try LiveViewFrameParser.parse(makeLiveView(image: image))
        XCTAssertEqual(frame.imageData, image); XCTAssertEqual(frame.encoding, .jpeg)
        XCTAssertEqual(frame.sourceOffset, 32)
        XCTAssertEqual(try LiveViewFrameParser.parse(makeLiveView(image: Data([1,2,3]))).encoding, .unknown)
    }
    func testLiveViewRejectsOverlappingOffsetAndUnderflowSize() {
        var overlap = makeLiveView(image: Data([0xff,0xd8,0xff,0xd9])); overlap[12] = 8
        XCTAssertThrowsError(try LiveViewFrameParser.parse(overlap))
        var underflow = makeLiveView(image: Data([0xff,0xd8,0xff,0xd9])); underflow[28] = 11
        XCTAssertThrowsError(try LiveViewFrameParser.parse(underflow))
        var oversized = makeLiveView(image: Data([0xff,0xd8,0xff,0xd9])); oversized[28] = 200
        XCTAssertThrowsError(try LiveViewFrameParser.parse(oversized))
    }
    func testLiveViewRejectsTruncationInsteadOfClampingImage() {
        let data = makeLiveView(image: Data([0xff,0xd8,0,0,0xff,0xd9]))
        for length in 0..<data.count { XCTAssertThrowsError(try LiveViewFrameParser.parse(data.prefix(length))) }
    }
}

func makeLiveView(image: Data) -> Data {
    // Fixtures deliberately spell bytes; they do not use the parser's own encoder.
    var bytes = Data([1,0,0,0x17, 8,0,0,0, 0,0,0,0, 32,0,0,0,
                      2,0,0,0x17, 8,0,0,0, 0,0,0,0, UInt8(image.count + 12),0,0,0])
    bytes.append(image); return bytes
}

func makeDeviceInfo(includeRecording: Bool = false) -> Data {
    var data = Data([100,0, 0xda,4,0,0, 100,0, 0, 0,0])
    data.append(Data([includeRecording ? 5 : 4,0,0,0, 1,0x10, 2,0x94, 3,0x94, 6,0x97]))
    if includeRecording { data.append(Data([0x0c,0x94])) }
    for _ in 0..<4 { data.append(Data([0,0,0,0])) }
    for string in ["Panasonic", "DC-GH7", "1.0", "TEST"] {
        let units = Array(string.utf16) + [0]
        data.append(UInt8(units.count))
        for value in units {
            data.append(UInt8(truncatingIfNeeded: value)); data.append(UInt8(truncatingIfNeeded: value >> 8))
        }
    }
    return data
}
