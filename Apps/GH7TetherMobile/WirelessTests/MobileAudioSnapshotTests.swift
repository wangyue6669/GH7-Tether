import Foundation
import XCTest
@testable import GH7MobileWireless

final class MobileAudioSnapshotTests: XCTestCase {
    func testOlderAndNewWorkflowSnapshotsUseTheProductionDecoder() throws {
        var snapshot = GH7MobileWirelessSnapshot()
        XCTAssertNil(GH7MobileWirelessSnapshot.decode(try JSONEncoder().encode(snapshot))?.workflow)
        var workflow = GH7WorkflowSnapshot()
        workflow.values = [0x02000011: 40, 0x020001f1: 1]
        workflow.focalLengthMm = 25
        snapshot.workflow = workflow
        let wire = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(GH7MobileWirelessSnapshot.decode(wire)?.workflow?.value(.photoStyle), 40)
        XCTAssertEqual(GH7MobileWirelessSnapshot.decode(wire)?.workflow?.focalLengthMm, 25)
    }

    func testOpticalMagnificationSnapshotRemainsCompatibleWithOlderHosts() throws {
        let legacy = GH7MobileWirelessSnapshot()
        let oldWire = try JSONEncoder().encode(legacy)
        XCTAssertNil(try XCTUnwrap(GH7MobileWirelessSnapshot.decode(oldWire)).opticalMagnifyActive)
        var active = legacy
        active.opticalMagnifyActive = true
        active.switchingQuality = true
        XCTAssertEqual(GH7MobileWirelessSnapshot.decode(try JSONEncoder().encode(active))?.switchingQuality, true)
        XCTAssertEqual(GH7MobileWirelessSnapshot.decode(try JSONEncoder().encode(active))?.opticalMagnifyActive, true)
        active.opticalMagnifyActive = false
        XCTAssertEqual(GH7MobileWirelessSnapshot.decode(try JSONEncoder().encode(active))?.opticalMagnifyActive, false)
    }

    func testReadsFourChannelValuesFromMacSnapshot() throws {
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(GH7MobileWirelessSnapshot())) as? [String: Any])
        fields["audioLevel"] = ["leftLevel": 6, "rightLevel": 5, "leftPeak": 23, "rightPeak": 24]
        let snapshot = try XCTUnwrap(GH7MobileWirelessSnapshot.decode(JSONSerialization.data(withJSONObject: fields)))
        let expected = GH7AudioLevel(leftLevel: 6, rightLevel: 5, leftPeak: 23, rightPeak: 24)
        XCTAssertEqual(snapshot.audioLevel, expected)
        XCTAssertEqual(snapshot.audioLevel?.approximateDecibels, "-12 dB")
        XCTAssertTrue(GH7AudioLevel.illuminated(level: 6, segment: 2))
        XCTAssertFalse(GH7AudioLevel.illuminated(level: 6, segment: 3))
        XCTAssertTrue(GH7AudioLevel.isPeak(24, segment: 11))
        XCTAssertFalse(GH7AudioLevel.isPeak(0, segment: 0))
    }

    func testFlowSnapshotPreservesUSBModeTrueDBAndScaleWithoutOverflowingLegacyFields() throws {
        var snapshot = GH7MobileWirelessSnapshot()
        snapshot.usbMode = .flow
        snapshot.audioLevel = GH7AudioLevel(leftLevel: 25, rightLevel: 1, leftPeak: 25, rightPeak: 6,
                                            leftDB: -22, rightDB: -26, scale: 25)
        let data = try JSONEncoder().encode(snapshot)
        let legacyEnvelope = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let meter = try XCTUnwrap(legacyEnvelope["audioLevel"] as? [String: Int])
        XCTAssertEqual(meter["leftLevel"], 24)
        XCTAssertEqual(meter["rawLeftLevel"], 25)
        let decoded = try XCTUnwrap(GH7MobileWirelessSnapshot.decode(data))
        XCTAssertEqual(decoded.audioLevel, snapshot.audioLevel)
        XCTAssertEqual(decoded.audioLevel?.decibels, "-22 dB")
        XCTAssertEqual(decoded.usbMode, .flow)
    }

    func testOlderHostOmitsAudioAndOutOfRangeMetersAreRejected() throws {
        let baseline = try JSONEncoder().encode(GH7MobileWirelessSnapshot())
        XCTAssertNil(try XCTUnwrap(GH7MobileWirelessSnapshot.decode(baseline)).audioLevel)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
        fields["audioLevel"] = ["leftLevel": 25, "rightLevel": 0, "leftPeak": 0, "rightPeak": 0]
        XCTAssertNil(GH7MobileWirelessSnapshot.decode(try JSONSerialization.data(withJSONObject: fields)))
    }
}
