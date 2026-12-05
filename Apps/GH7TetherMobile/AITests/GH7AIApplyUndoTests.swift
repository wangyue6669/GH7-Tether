import XCTest
@testable import GH7MobileAI

final class GH7AIApplyUndoTests: XCTestCase {
    func testApplyAndUndoRequireExpectedCameraValue() async throws {
        let action = GH7AICameraAdjustment(parameter: .iso, value: 400)
        var writes: [UInt32] = []
        let receipt = try await GH7AIAdjustmentReceipt.apply(action, originalValue: 320) { key, expected, value in
            XCTAssertEqual(key, .iso)
            XCTAssertEqual(expected, 320)
            writes.append(value)
        }
        try await receipt.undo { key, expected, value in
            XCTAssertEqual(key, .iso)
            XCTAssertEqual(expected, 400)
            writes.append(value)
        }
        XCTAssertEqual(writes, [400, 320])
    }
}
