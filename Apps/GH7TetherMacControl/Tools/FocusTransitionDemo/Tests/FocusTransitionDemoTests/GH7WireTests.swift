import Foundation
@testable import FocusDemoCore
import Testing

struct GH7WireTests {
    @Test func outboundShapesExcludeAllForbiddenOpcodesAndTags() {
        let operations: [GH7Operation] = [.identify, .vendorOpen, .vendorClose, .liveOn, .liveOff,
                                          .monitorOn, .monitorOff, .frame, .focusBar]
            + FocusDrive.allCases.map(GH7Operation.focus)
        let forbiddenOpcodes: Set<UInt16> = [0x100B, 0x940D, 0x9406]
        let forbiddenTags: [[UInt8]] = [[0x21, 0, 0, 7], [0x22, 0, 0, 7]]
        for operation in operations {
            let (command, outbound) = operation.packet(transaction: 12)
            #expect(!forbiddenOpcodes.contains(operation.opcode))
            for tag in forbiddenTags {
                #expect(command.range(of: Data(tag)) == nil)
                #expect(outbound?.range(of: Data(tag)) == nil)
            }
            if case .focus(let direction) = operation {
                #expect(outbound == Data([0x11, 0, 1, 3, 2, 0, 0, 0, UInt8(direction.rawValue), 0]))
            } else {
                #expect(outbound == nil)
            }
        }
        #expect(GH7Operation.focusBar.packet(transaction: 12).command.suffix(4) == Data([0x40, 0, 1, 0x12]))
        #expect(GH7USBMode(rawValue: 0x2382) == .tether)
        #expect(GH7USBMode(rawValue: 0x2384) == .flow)
    }

    @Test func focusBarUsesReplyTagAndRejectsTruncation() throws {
        let record = Data([0x41, 0, 1, 0x12, 2, 0, 0, 0, 0x34, 0x12])
        #expect(try GH7Wire.focusBar(record) == 0x1234)
        #expect(throws: CameraError.self) { try GH7Wire.focusBar(record.dropLast()) }
        #expect(throws: CameraError.self) { try GH7Wire.focusBar(record + record) }
    }

    @Test func liveViewReadsDeclaredJPEGThroughOpaqueMetadata() throws {
        let jpeg = Data([0xff, 0xd8, 1, 2, 0xff, 0xd9])
        let header = Data([1, 0, 0, 0x17, 8, 0, 0, 0, 0, 0, 0, 0, 36, 0, 0, 0,
                           2, 0, 0, 0x17, 8, 0, 0, 0, 0, 0, 0, 0, 18, 0, 0, 0,
                           8, 0, 0, 0x17])
        #expect(try GH7Wire.jpeg(header + jpeg + Data([0])) == jpeg)
        #expect(throws: CameraError.self) { try GH7Wire.jpeg(header + jpeg.dropLast()) }
    }

    @Test func flowResponse2015DefersOnlyFramePullAndRecovers() {
        var retry = FrameRetry()
        #expect(retry.isDue(at: 5))
        let retrySoftFailure = retry.shouldRetry(response: 0x2015, at: 5)
        #expect(retrySoftFailure)
        #expect(!retry.isDue(at: 5.01))
        #expect(retry.isDue(at: 5.04))
        retry.receivedFrame(at: 5.04)
        #expect(retry.lastFrameAt == 5.04)
        #expect(retry.isDue(at: 5.07))
        let retryHardFailure = retry.shouldRetry(response: 0x2005, at: 5.07)
        #expect(!retryHardFailure)
    }
}
