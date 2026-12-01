import Foundation
import XCTest
@testable import GH7TetherCore

/// Hand-written SYNTHETIC bytes exercise static field positions; meanings UNKNOWN.
final class M1ConfigurationTests: XCTestCase {
    private let current = Data([0x11, 0, 0x80, 0x0d, 8, 0, 0, 0,
                                0x44, 0x33, 0x22, 0x11, 0x66, 0x55, 0x88, 0x77])
    private let recommended = Data([0x12, 0, 0x80, 0x0d, 20, 0, 0, 0, 2, 0, 0xef, 0xbe,
        0x44, 0x33, 0x22, 0x11, 0x66, 0x55, 0x88, 0x77,
        0xdd, 0xcc, 0xbb, 0xaa, 0xff, 0xee, 0x22, 0x11])
    func testExactLittleEndianCurrentAndCountedRecommendedRecordsWithoutInventedMeaning() throws {
        let value = try LiveViewConfigurationCodec.current(current)
        XCTAssertEqual(value.raw32, 0x11223344); XCTAssertEqual(value.raw16A, 0x5566); XCTAssertEqual(value.raw16B, 0x7788)
        let list = try LiveViewConfigurationCodec.recommended(recommended)
        XCTAssertEqual(list.unknownHeaderWord, 0xbeef); XCTAssertEqual(list.records.count, 2)
        XCTAssertEqual(list.records[0], value)
        XCTAssertEqual(list.records[1].raw32, 0xaabbccdd)
        XCTAssertEqual(list.records[1].raw16A, 0xeeff); XCTAssertEqual(list.records[1].raw16B, 0x1122)
        XCTAssertEqual(LiveViewConfigurationCodec.readCurrent.parameters, [0x0d800011])
        XCTAssertTrue(LiveViewConfigurationCodec.readCurrent.isReadOnly)
        XCTAssertTrue(LiveViewConfigurationCodec.readRecommended.isReadOnly)
    }
    func testTruncationDuplicatesAndCountLengthMismatchCannotProduceConfiguration() {
        for size in 0..<current.count { XCTAssertThrowsError(try LiveViewConfigurationCodec.current(current.prefix(size))) }
        for size in 0..<recommended.count { XCTAssertThrowsError(try LiveViewConfigurationCodec.recommended(recommended.prefix(size))) }
        XCTAssertThrowsError(try LiveViewConfigurationCodec.current(current + current))
        XCTAssertThrowsError(try LiveViewConfigurationCodec.recommended(recommended + recommended))
        var oversizedCount = recommended; oversizedCount[8] = 0xff; oversizedCount[9] = 0xff
        XCTAssertThrowsError(try LiveViewConfigurationCodec.recommended(oversizedCount))
        var shortCount = recommended; shortCount[8] = 1
        XCTAssertThrowsError(try LiveViewConfigurationCodec.recommended(shortCount))
        var trailingValue = current; trailingValue[4] = 9; trailingValue.append(0)
        XCTAssertThrowsError(try LiveViewConfigurationCodec.current(trailingValue))
    }
}
