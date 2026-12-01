import Foundation
import XCTest
@testable import GH7MacControlKit

final class GH7LiveViewAudioTests: XCTestCase {
    func testLittleEndianFourChannelWordsUseOneBasedLevels() {
        let record = tlv(0x17000006, Data([0x01, 0, 0x11, 0, 0x19, 0, 0x00, 0x01, 0xFF]))
        let inspection = GH7LiveViewAudioParser.inspect(rawPayload: record)
        XCTAssertEqual(inspection.audio, GH7AudioLevel(leftLevel: 0, rightLevel: 16, leftPeak: 24, rightPeak: 24))
        XCTAssertEqual(inspection.tags, [0x17000006])

        let zero = GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000006, Data(repeating: 0, count: 8)))
        XCTAssertEqual(zero.audio, GH7AudioLevel(leftLevel: 0, rightLevel: 0, leftPeak: 0, rightPeak: 0))
    }

    func testOrderedTagInventoryStopsAtDeclaredImageOffset() {
        let beforeImage = tlv(0x17000002, Data(words(0, 28))) + tlv(0x170000AB, Data([1, 2]))
        let imageOffset = UInt32(16 + beforeImage.count)
        let header = tlv(0x17000001, Data(words(0, imageOffset)))
        // Even bytes resembling a complete audio record are ignored past the image boundary.
        let fakeImage = tlv(0x17000006, Data([8, 0, 9, 0, 13, 0, 15, 0]))
        let payload = Data([0xFF]) + header + beforeImage + fakeImage
        let inspection = GH7LiveViewAudioParser.inspect(rawPayload: payload.dropFirst())
        XCTAssertEqual(inspection.tags, [0x17000001, 0x17000002, 0x170000AB])
        XCTAssertNil(inspection.audio)
    }

    func testOpaqueAndIncompleteRecordsNeverProvideAudio() {
        let short = tlv(0x17000006, Data(repeating: 0, count: 7))
        let opaque = tlv(0x18000001, Data())
        let audio = tlv(0x17000006, Data([8, 0, 9, 0, 13, 0, 15, 0]))
        let beforeOpaque = GH7LiveViewAudioParser.inspect(rawPayload: short + opaque + audio)
        XCTAssertEqual(beforeOpaque.tags, [0x17000006])
        XCTAssertNil(beforeOpaque.audio)

        let crossing = tlv(0x17000001, Data(words(0, 23))) + audio
        let invalidLength = Data(words(0x17000006, .max)) + Data(repeating: 0, count: 8)
        for payload in [crossing, invalidLength, Data()] {
            XCTAssertNil(GH7LiveViewAudioParser.inspect(rawPayload: payload).audio)
        }
    }

    func testWirelessAudioObjectRoundTripsFourNormalizedValues() throws {
        let json = Data(#"{"leftLevel":-1,"rightLevel":16,"leftPeak":24,"rightPeak":30}"#.utf8)
        let value = try JSONDecoder().decode(GH7AudioLevel.self, from: json)
        XCTAssertEqual(value, GH7AudioLevel(leftLevel: 0, rightLevel: 16, leftPeak: 24, rightPeak: 24))
        let output = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Int]
        XCTAssertEqual(output, ["leftLevel": 0, "rightLevel": 16, "leftPeak": 24, "rightPeak": 24])
    }


    func testFlowMeterUsesPeakAndDBWhenInstantaneousLevelIsZero() throws {
        var payload = Data([
            1, 0, 1, 0, 0, 0, 0, 0, 8, 0, 6, 0, 0xea, 0xff, 0xe6, 0xff,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 25, 0, 0, 0
        ])
        let quieter = try XCTUnwrap(GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000006, payload)).audio)
        XCTAssertEqual(quieter.leftLevel, 0)
        XCTAssertEqual(quieter.leftMeterLevel, 26.0 / 48, accuracy: 1e-9)
        XCTAssertEqual(quieter.rightMeterLevel, 22.0 / 48, accuracy: 1e-9)
        payload.replaceSubrange(12..<14, with: [0xf3, 0xff])
        let louder = try XCTUnwrap(GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000006, payload)).audio)
        XCTAssertEqual(louder.leftMeterLevel, 35.0 / 48, accuracy: 1e-9)
        XCTAssertGreaterThan(louder.leftMeterLevel, quieter.leftMeterLevel)
        XCTAssertEqual(louder.decibels, "-13 dB")
        let emptyRight = GH7AudioLevel(leftLevel: 0, rightLevel: 0, leftPeak: 8, rightPeak: 0, leftDB: -13, rightDB: 0, scale: 25)
        XCTAssertEqual(emptyRight.decibels, "-13 dB")
        XCTAssertEqual(emptyRight.rightMeterLevel, 0)
        let quietLeftClippedRight = GH7AudioLevel(leftLevel: 0, rightLevel: 0, leftPeak: 8, rightPeak: 25,
                                                leftDB: -13, rightDB: 0, scale: 25)
        XCTAssertEqual(quietLeftClippedRight.decibels, "0 dB")
        XCTAssertEqual(quietLeftClippedRight.rightMeterLevel, 1)

        let peakOnly = GH7AudioLevel(leftLevel: 0, rightLevel: 0, leftPeak: 8, rightPeak: 0, scale: 25)
        XCTAssertEqual(peakOnly.leftMeterLevel, 8.0 / 25, accuracy: 1e-9)
        let silent = GH7AudioLevel(leftLevel: 0, rightLevel: 0, leftPeak: 0, rightPeak: 0, leftDB: 0, rightDB: 0, scale: 25)
        XCTAssertEqual(silent.leftMeterLevel, 0)
        XCTAssertEqual(silent.rightMeterLevel, 0)
    }

    func testRealFlowAudioPayloadKeepsSignedDBAndAllFourLevels() throws {
        let frameOne = Data([
            1, 0, 1, 0, 2, 0, 1, 0, 8, 0, 6, 0, 0xea, 0xff, 0xe6, 0xff,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 25, 0, 0, 0
        ])
        var frameTwo = frameOne
        frameTwo.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        for (payload, left, right) in [(frameOne, 2, 1), (frameTwo, 0, 0)] {
            let audio = try XCTUnwrap(GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000006, payload)).audio)
            XCTAssertEqual(audio, GH7AudioLevel(leftLevel: left, rightLevel: right, leftPeak: 8, rightPeak: 6,
                                               leftDB: -22, rightDB: -26, scale: 25))
            XCTAssertEqual(audio.decibels, "-22 dB")
            XCTAssertEqual(audio.litSegments(25), 12)
            XCTAssertEqual(audio.peakIndex(25), 11)
            XCTAssertEqual(try JSONDecoder().decode(GH7AudioLevel.self, from: JSONEncoder().encode(audio)), audio)
        }
        var silent = frameTwo
        silent.replaceSubrange(8..<16, with: Data(repeating: 0, count: 8))
        XCTAssertEqual(GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000006, silent)).audio?.decibels, "−∞ dB")
        XCTAssertEqual(GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000006, frameOne.prefix(16))).audio?.scale, 25)
        let full = GH7AudioLevel(leftLevel: 25, rightLevel: 25, leftPeak: 25, rightPeak: 25, scale: 25)
        let encoded = try JSONEncoder().encode(full)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Int])
        XCTAssertEqual(legacy["leftLevel"], 24)
        XCTAssertEqual(try JSONDecoder().decode(GH7AudioLevel.self, from: encoded), full)
    }

    func testFlowMetadataDiagnosticsTrackStateChangesAndThrottlePTS() {
        let first = GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000007, Data([1])) + tlv(0x17000008, Data([0])))
        let second = GH7LiveViewAudioParser.inspect(rawPayload: tlv(0x17000007, Data([2])) + tlv(0x17000008, Data([1])))
        XCTAssertTrue(first.hasFlowTelemetry)
        var log = GH7LiveViewMetadataLog()
        XCTAssertEqual(log.changes(first, at: 0).count, 2)
        let changes = log.changes(second, at: 0.1)
        XCTAssertEqual(changes.count, 1)
        XCTAssertTrue(changes.first?.contains("0x17000008") == true)
        XCTAssertTrue(log.changes(second, at: 1.01).first?.contains("0x17000007") == true)
    }

    func testRecoveryEscalatesAndWaitsAfterEachCompletedRound() throws {
        var recovering = GH7FlowFrameRecovery()
        var attempts: [(at: Double, action: GH7FlowFrameRecovery.Action)] = []
        for index in 0..<120 {
            let time = Double(index) * 0.03
            if let action = recovering.observeFailure(response: 0x2015, at: time) {
                attempts.append((time, action))
                // Model slow acknowledgments independently of the cooldown itself.
                recovering.roundDidFinish(at: time + 0.15)
            }
        }
        XCTAssertEqual(attempts.map(\.action), [.softEnable, .fullRestart, .fullRestart])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(attempts.first).at, 0.250)
        for (previous, next) in zip(attempts, attempts.dropFirst()) {
            XCTAssertGreaterThanOrEqual(next.at - previous.at - 0.150, 0.800 - 1e-9)
        }
        XCTAssertEqual(recovering.rounds, 3)
        XCTAssertEqual(GH7USBMode(productID: 0x2384), .flow)
        XCTAssertEqual(GH7USBMode(productID: 0x2382), .tether)
        XCTAssertNil(GH7USBMode(productID: 0x2387))

        var mixed = GH7FlowFrameRecovery()
        for index in 0..<120 {
            let response: UInt16 = index.isMultiple(of: 4) ? 0x2019 : 0x2015
            XCTAssertNil(mixed.observeFailure(response: response, at: Double(index) * 0.03))
        }
        XCTAssertEqual(mixed.rounds, 0)
    }

    func testRecordingChangeUsesAFullRestartAndNineSecondsUntilTheFirstImage() {
        var recovery = GH7FlowFrameRecovery()
        recovery.recordingDidChange()
        XCTAssertEqual(recovery.observeFailure(response: 0x2015, at: 0), .fullRestart)
        recovery.roundDidFinish(at: 0.120)
        for index in 1...90 {
            XCTAssertNil(recovery.observeFailure(response: 0x2019, at: Double(index) * 0.090))
        }
        XCTAssertFalse(recovery.hasTimedOut(at: 8.999))
        XCTAssertTrue(recovery.hasTimedOut(at: 9.000))

        recovery.frameDidArrive()
        XCTAssertEqual(recovery.rounds, 0)
        for index in 0..<20 {
            XCTAssertNil(recovery.observeFailure(response: nil, at: 10 + Double(index) * 0.200))
        }
        XCTAssertFalse(recovery.hasTimedOut(at: 14.999))
        XCTAssertTrue(recovery.hasTimedOut(at: 15.000))

        recovery.recordingDidChange()
        XCTAssertEqual(recovery.observeFailure(response: 0x2015, at: 16), .fullRestart)
        XCTAssertEqual(recovery.rounds, 1)
    }


    private func tlv(_ tag: UInt32, _ value: Data) -> Data {
        Data(words(tag, UInt32(value.count))) + value
    }

    private func words(_ values: UInt32...) -> [UInt8] {
        values.flatMap { value in
            stride(from: 0, to: 32, by: 8).map { UInt8(truncatingIfNeeded: value >> $0) }
        }
    }
}
