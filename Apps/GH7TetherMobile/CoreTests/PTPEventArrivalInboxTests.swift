import Foundation
import XCTest
@testable import GH7TetherCore

final class PTPEventArrivalInboxTests: XCTestCase {
    func testArrivalsSurviveCloseBeforeAsyncProcessingAndKeepSourceEpoch() {
        let inbox = PTPEventArrivalInbox(); let raw = Data([16,0,0,0,4,0,7,0xc1,255,255,255,255,16,0,0,18])
        let timestamp = Date(timeIntervalSince1970: 100)
        inbox.receive(packet: raw, sessionEpoch: 2, sourceDeviceIdentifier: "SYNTHETIC_OLD_DEVICE", receivedAt: timestamp, receivedUptime: 20)
        // Consumer can close before draining; pending records are not keyed by a live camera reference.
        let afterClose = inbox.drain(); XCTAssertEqual(afterClose.arrivals.count, 1)
        XCTAssertEqual(afterClose.arrivals[0].packet, raw); XCTAssertEqual(afterClose.arrivals[0].sessionEpoch, 2)
        XCTAssertEqual(afterClose.arrivals[0].receivedAt, timestamp); XCTAssertEqual(afterClose.arrivals[0].receivedUptime, 20)
        XCTAssertEqual(afterClose.arrivals[0].sourceDeviceIdentifier, "SYNTHETIC_OLD_DEVICE")
        XCTAssertEqual(inbox.drain().arrivals.count, 0)
    }
    func testConcurrentAdmissionsHaveUniqueSequenceAndExplicitOverflow() {
        let inbox = PTPEventArrivalInbox()
        DispatchQueue.concurrentPerform(iterations: 160) { i in
            inbox.receive(packet: Data([UInt8(i)]), sessionEpoch: UInt64(i % 2), sourceDeviceIdentifier: "SYNTHETIC",
                receivedAt: Date(timeIntervalSince1970: Double(i)), receivedUptime: Double(i))
        }
        let result = inbox.drain(); XCTAssertEqual(result.arrivals.count, 128); XCTAssertEqual(result.overflow, 32)
        XCTAssertEqual(Set(result.arrivals.map(\.sequence)).count, 128)
        XCTAssertEqual(result.arrivals.map(\.sequence), Array(1...128).map(UInt64.init))
    }

    func testExpandedInboxKeepsFiveMinuteEventBurstAndReportsOverflowAtItsBound() {
        let inbox = PTPEventArrivalInbox(maximumPending: 512)
        let time = Date(timeIntervalSince1970: 100)
        func receive(_ indices: Range<Int>) {
            for index in indices {
                inbox.receive(packet: Data([0]), sessionEpoch: 1, sourceDeviceIdentifier: "SYNTHETIC",
                              receivedAt: time, receivedUptime: Double(index))
            }
        }
        receive(0..<200)
        let expectedRun = inbox.drain()
        XCTAssertEqual(expectedRun.arrivals.count, 200)
        XCTAssertEqual(expectedRun.overflow, 0)

        receive(200..<713)
        let burst = inbox.drain()
        XCTAssertEqual(burst.arrivals.count, 512)
        XCTAssertEqual(burst.overflow, 1)
        XCTAssertEqual(burst.arrivals.first?.sequence, 201)
        XCTAssertEqual(burst.arrivals.last?.sequence, 712)
    }
}
