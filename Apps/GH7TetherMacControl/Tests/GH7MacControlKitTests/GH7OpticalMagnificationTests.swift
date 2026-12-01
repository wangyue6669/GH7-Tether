import CoreGraphics
import Foundation
import GH7TetherCore
import XCTest
@testable import GH7MacControlKit

final class GH7OpticalMagnificationTests: XCTestCase {
    func testWireRecipesUseTheExactTagLengthAndLittleEndianFieldOrder() throws {
        let point = GH7OpticalPoint(x: 321, y: 654)
        let commands = GH7OpticalMagnificationCommands.self
        let cases: [(GH7CommandRecipe, UInt32, [UInt8])] = [
            (try commands.start(.lvMag, point: point), 0x030000d1, [0xd1, 0, 0, 3, 6, 0, 0, 0, 1, 0, 0x41, 1, 0x8e, 2]),
            (try commands.start(.lvMag, point: point, assist: .pictureInPicture), 0x030000d1,
                [0xd1, 0, 0, 3, 6, 0, 0, 0, 2, 0, 0x41, 1, 0x8e, 2]),
            (try commands.move(.lvMag, point: point), 0x030000d3, [0xd3, 0, 0, 3, 4, 0, 0, 0, 0x41, 1, 0x8e, 2]),
            (try commands.resetLV(), 0x030000d5, [0xd5, 0, 0, 3, 0, 0, 0, 0]),
            (try commands.end(.lvMag), 0x030000d6, [0xd6, 0, 0, 3, 0, 0, 0, 0]),
            (try commands.start(.mfAssist, point: point), 0x03000051, [0x51, 0, 0, 3, 10, 0, 0, 0, 1, 0, 0, 0, 0x41, 1, 0x8e, 2, 0, 0]),
            (try commands.move(.mfAssist, point: point), 0x03000053, [0x53, 0, 0, 3, 4, 0, 0, 0, 0x41, 1, 0x8e, 2]),
            (try commands.end(.mfAssist), 0x03000054, [0x54, 0, 0, 3, 0, 0, 0, 0])
        ]
        for (command, tag, bytes) in cases {
            XCTAssertEqual(command.opcode, 0x9416)
            XCTAssertEqual(command.parameters, [tag])
            XCTAssertEqual(command.outData, Data(bytes))
            XCTAssertFalse(command.isReadOnly)
        }
        XCTAssertNil(GH7OpticalMagnificationCommands.Assist(rawValue: 0))
    }

    func testCoordinatesIncludeBothEndpointsAndClampDrags() {
        let rect = CGRect(x: 10, y: 50, width: 200, height: 100)
        XCTAssertEqual(GH7OpticalPoint(location: CGPoint(x: 110, y: 100), in: rect), .center)
        XCTAssertEqual(GH7OpticalPoint(location: CGPoint(x: 0, y: 200), in: rect), .init(x: 0, y: 1000))
        XCTAssertEqual(GH7OpticalPoint(location: CGPoint(x: 210, y: 50), in: rect), .init(x: 1000, y: 0))
        XCTAssertEqual(GH7OpticalPoint(x: .max, y: .max), .init(x: 1000, y: 1000))
        XCTAssertNil(GH7OpticalPoint(location: .zero, in: .zero))
    }

    func testIncrementalPanAndMinimapViewportStayWithinReachableSensorBounds() {
        let image = CGRect(x: 0, y: 0, width: 400, height: 200)
        // Dragging left by 25% of width moves 4x sensor window right by 62.5 (rounds to 63) -> 563.
        let pannedLeft = GH7OpticalPoint.center.panned(by: CGSize(width: -100, height: 50), in: image, zoomFactor: 4)
        XCTAssertEqual(pannedLeft, GH7OpticalPoint(x: 563, y: 438))

        // Extreme drags clamp inside [125, 875] for 4x so minimap box never leaves the frame.
        XCTAssertEqual(GH7OpticalPoint.center.panned(by: CGSize(width: 2000, height: 2000), in: image, zoomFactor: 4),
                       GH7OpticalPoint(x: 125, y: 125))
        XCTAssertEqual(GH7OpticalPoint.center.panned(by: CGSize(width: -2000, height: -2000), in: image, zoomFactor: 4),
                       GH7OpticalPoint(x: 875, y: 875))

        let box = GH7OpticalPoint.center.minimapRect(in: CGSize(width: 160, height: 90), zoomFactor: 4)
        XCTAssertEqual(box.width, 40, accuracy: 0.01)
        XCTAssertEqual(box.height, 22.5, accuracy: 0.01)
        XCTAssertEqual(box.midX, 80, accuracy: 0.01)
        XCTAssertEqual(box.midY, 45, accuracy: 0.01)
    }

    func testThrottleKeepsFinalPointWithoutSendingMoreThanEvery100Milliseconds() {
        var throttle = GH7OpticalMoveThrottle()
        throttle.offer(.center)
        XCTAssertEqual(throttle.take(at: 1), .center)
        throttle.offer(.init(x: 600, y: 600))
        XCTAssertNil(throttle.take(at: 1.099))
        let final = GH7OpticalPoint(x: 920, y: 950)
        throttle.offer(final)
        XCTAssertEqual(throttle.take(at: 1.100), final)
        throttle.offer(final)
        XCTAssertNil(throttle.take(at: 1.201))
    }

    @MainActor func testTimeoutNeverTriggersFallback() async throws {
        var tags: [UInt32] = []
        do {
            _ = try await GH7OpticalMagnificationCommands.startWithFallback(point: .center) { recipe in
                tags += recipe.parameters
                throw GH7CameraError.timeout
            }
            XCTFail("Expected the transport timeout")
        } catch GH7CameraError.timeout {
            XCTAssertEqual(tags, [0x030000d1])
        }
    }
    func testSetRatioPacksDirectionAndHundredthsInBothProtocolFamilies() throws {
        let zoom = try GH7OpticalMagnificationCommands.setRatio(.lvMag, direction: .increase, differenceHundredths: 200)
        XCTAssertEqual(zoom.opcode, 0x9416)
        XCTAssertEqual(zoom.parameters, [0x030000d2])
        XCTAssertEqual(zoom.outData, Data([0xd2, 0, 0, 3, 4, 0, 0, 0, 1, 0, 0xc8, 0]))
        let wide = try GH7OpticalMagnificationCommands.setRatio(.mfAssist, direction: .decrease, differenceHundredths: 500)
        XCTAssertEqual(wide.opcode, 0x9416)
        XCTAssertEqual(wide.parameters, [0x03000052])
        XCTAssertEqual(wide.outData, Data([0x52, 0, 0, 3, 6, 0, 0, 0, 0, 0, 0, 0, 0xf4, 1]))
        let pip = try GH7OpticalMagnificationCommands.start(.mfAssist, point: .center, assist: .pictureInPicture)
        XCTAssertEqual(pip.outData, Data([0x51, 0, 0, 3, 10, 0, 0, 0, 2, 0, 0, 0, 0xf4, 1, 0xf4, 1, 0, 0]))
    }

    func testConfirmedMagnificationResizesTheMinimapAndPansInSensorScale() throws {
        let data = try PTPCodec.tlv(tag: 0x020001d2,
                                   value: Data([0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0x20, 3]))
        let ratio = try XCTUnwrap(GH7OpticalMagnificationCommands.readRatio(data, assist: .pictureInPicture))
        XCTAssertNil(GH7OpticalMagnificationCommands.readRatio(data, assist: .zoom))
        let focus = GH7OpticalFocusState(assist: .pictureInPicture, ratioHundredths: ratio, ratioConfirmed: true)
        XCTAssertEqual(focus.label, "8×")
        XCTAssertEqual(focus.zoomFactor, 8)
        let map = CGSize(width: 160, height: 80)
        XCTAssertEqual(GH7OpticalPoint.center.minimapRect(in: map, zoomFactor: focus.zoomFactor).size,
                       CGSize(width: 20, height: 10))
        let image = CGRect(x: 0, y: 0, width: 800, height: 400)
        let drag = CGSize(width: 160, height: 80)
        XCTAssertEqual(GH7OpticalPoint.center.panned(by: drag, in: image, zoomFactor: focus.zoomFactor),
                       GH7OpticalPoint(x: 475, y: 475))
        XCTAssertEqual(GH7OpticalPoint.center.panned(by: drag, in: image, zoomFactor: 4),
                       GH7OpticalPoint(x: 450, y: 450))
    }

    @MainActor func testRejectedPinPRestartsThePreviousModeWithTheSamePoint() async throws {
        let point = GH7OpticalPoint(x: 620, y: 730)
        var sent: [GH7CommandRecipe] = []
        let outcome = try await GH7OpticalMagnificationCommands.switchAssist(
            .lvMag, from: .zoom, to: .pictureInPicture, point: point
        ) { recipe in
            sent.append(recipe)
            if sent.count == 2 { throw GH7CameraError.responseCode(0x201d) }
        }
        XCTAssertEqual(outcome, .restored(0x201d))
        XCTAssertEqual(sent, try [GH7OpticalMagnificationCommands.end(.lvMag),
                                  GH7OpticalMagnificationCommands.start(.lvMag, point: point, assist: .pictureInPicture),
                                  GH7OpticalMagnificationCommands.start(.lvMag, point: point, assist: .zoom)])
    }

}
