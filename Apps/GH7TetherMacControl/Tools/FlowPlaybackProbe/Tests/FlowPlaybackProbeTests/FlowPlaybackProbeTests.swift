import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import GH7TetherCore
import ImageIO
import XCTest
@testable import FlowPlaybackKit

final class FlowPlaybackProbeTests: XCTestCase {
    @MainActor func testDryRunValidatesPlanAndExportsAllFourCountersAtZero() throws {
        let report = try PlaybackProbe.dryRun()
        let output = try PlaybackReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        try PlaybackReport.prepareOutput(output)
        try report.write(to: output)
        let bytes = try Data(contentsOf: output.appendingPathComponent("playback-probe.json"))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(raw["status"] as? String, "dry_run")
        XCTAssertEqual(raw["counters"] as? [String: Int],
                       ["usbEnumerations": 0, "transportInstances": 0, "deviceBrowsers": 0, "hardwareRequests": 0])
        XCTAssertTrue(report.validatedWhitelist.contains("0x940F[0x05000020]"))
        XCTAssertTrue(report.receipts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("samples").path))
        XCTAssertThrowsError(try report.write(to: output))
        XCTAssertThrowsError(try PlaybackReport.outputDirectory(path: "/private/tmp/outside-playback-probe"))
    }

    func testEveryForbiddenOpcodeAndNonAllowlistedShapeIsDenied() {
        let forbidden: [UInt16] = [
            0x100b,0x100c,0x100d,0x100e,0x100f,0x1010,0x1012,0x1013,0x1016,0x1019,0x101a,
            0x9403,0x9404,0x9405,0x9406,0x9409,0x940b,0x940c,0x940d,0x9415,0x9416,0x9422,0x9423,
            0x9605,0x9606,0x9607,0x9902,0x9903,0x9904,0x9911,0x9916,0x9918,0x9922,0x9923,0x9924
        ]
        for opcode in forbidden {
            XCTAssertThrowsError(try PlaybackCommand(opcode).validate(), hex(opcode))
            XCTAssertThrowsError(try PlaybackCommand(opcode,[0]).validate(), hex(opcode))
        }
        for invalid in [PlaybackCommand(0x1002,[1]), PlaybackCommand(0x1003), PlaybackCommand(0x101b,[1,0,4096]),
                        PlaybackCommand(0x940e,[0x05000011,2]), PlaybackCommand(0x9905,[3]), PlaybackCommand(0x9905,[1,0]),
                        PlaybackCommand(0x9906,[0x07000021]), PlaybackCommand(0x9907,[0x07000022]),
                        PlaybackCommand(0x9414,[0x12000011]), PlaybackCommand(0x9421)] {
            XCTAssertThrowsError(try invalid.validate(), invalid.display)
        }
        for command in PlaybackCommand.whitelist where command.opcode != 0x940f && command.opcode != 0x9905 && command.opcode != 0x9415 {
            XCTAssertNoThrow(try command.validate(), command.display)
            XCTAssertThrowsError(try PlaybackCommand(command.opcode, command.parameters, outData: Data()).validate())
            XCTAssertThrowsError(try PlaybackCommand(command.opcode, command.parameters, outData: Data([0])).validate())
        }
    }

    func testOnlyExactTwentyEightBytePlaybackCommandsCarryData() {
        for control in PlaybackCommand.Playback.allCases {
            let command = control.command
            let expected = Fixture.dwords([control.rawValue, 20, 0, 0, 0, 0, 0])
            XCTAssertEqual(command.outData, expected)
            XCTAssertEqual(expected.count, 28)
            XCTAssertNoThrow(try command.validate())
            XCTAssertThrowsError(try PlaybackCommand(0x940f, command.parameters).validate())
            XCTAssertThrowsError(try PlaybackCommand(0x940f, command.parameters, outData: Data(expected.dropLast())).validate())
            for offset in expected.indices {
                var corrupt = expected
                corrupt[offset] ^= 0x01
                XCTAssertThrowsError(try PlaybackCommand(0x940f, command.parameters, outData: corrupt).validate())
            }
        }
        for tag: UInt32 in [0x05000023, 0x07000021, 0x07000022] {
            XCTAssertThrowsError(try PlaybackCommand(0x940f,[tag],outData: Fixture.dwords([tag,20,0,0,0,0,0])).validate())
        }
    }

    func testExactSixFlowCommandsAndNoEmptyOrLegacyPayload() throws {
        let clip = FlowRecordingInfo(handle: 0x12345678, videoName: "テスト.MOV", globalClipID: "CLIP-1")
        let start = PlaybackCommand.FlowControl.start(clip).command
        let handEncodedName: [UInt8] = [0x83, 0x65, 0x83, 0x58, 0x83, 0x67] + Array(".MOV".utf8)
        let expectedStart = Fixture.dwords([0x52000011, 94, 0x12345678])
            + Data(handEncodedName) + Data(repeating: 0, count: 25 - handEncodedName.count)
            + Data("CLIP-1".utf8) + Data(repeating: 0, count: 59)
        XCTAssertEqual(start.parameters, [0x52000011])
        XCTAssertEqual(start.outData, expectedStart)
        XCTAssertEqual(start.outData?.count, 102)
        let controls: [(PlaybackCommand.FlowControl, [UInt32], Data)] = [
            (.end,[0x52000012],Fixture.dwords([0x52000012,0])),
            (.pause,[0x52000013],Fixture.dwords([0x52000013,0])),
            (.resume,[0x52000014],Fixture.dwords([0x52000014,0])),
            (.moveDrag(75),[0x52000015],Fixture.dwords([0x52000015,1])+Data([75])),
            (.moveDrop(42),[0x52000016],Fixture.dwords([0x52000016,4,42]))
        ]
        XCTAssertNoThrow(try start.validate())
        for (control, parameters, data) in controls {
            let command = control.command
            XCTAssertEqual(command.parameters, parameters)
            XCTAssertEqual(command.outData, data)
            XCTAssertNoThrow(try command.validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9905, parameters, outData: Data(data.dropLast())).validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9905, [0], outData: data).validate())
        }
        XCTAssertThrowsError(try PlaybackCommand.FlowControl.moveDrag(101).command.validate())
        XCTAssertThrowsError(try PlaybackCommand(0x9905, [0x52000011], outData: Data(expectedStart.dropLast())).validate())
        for parameters: [UInt32] in [[], [0], [0x52000010], [0x52000011]] {
            for invalid: Data? in [nil, Data(), Data([0,0,0,0]), Fixture.dwords([0x07000021]), Fixture.dwords([0x52000018])] {
                XCTAssertThrowsError(try PlaybackCommand(0x9905, parameters, outData: invalid).validate())
            }
        }
    }

    func testShortFlowWhitelistAcceptsOnlyThreeExactFormats() {
        for control in PlaybackCommand.ShortFlowControl.allCases {
            let tag = control.rawValue
            let accepted = [
                PlaybackCommand(0x9905, [tag], outData: Fixture.dwords([tag, 0])),
                PlaybackCommand(0x9905, [tag], outData: Fixture.dwords([tag])),
                PlaybackCommand(0x9905, [0x52000010], outData: Fixture.dwords([tag, 0]))
            ]
            XCTAssertEqual(PlaybackCommand.ShortFlowFormat.allCases.map { control.command(format: $0) }, accepted)
            for command in accepted { XCTAssertNoThrow(try command.validate()) }
            for bad in [
                PlaybackCommand(0x9905, [0x52000010], outData: Fixture.dwords([tag])),
                PlaybackCommand(0x9905, [tag], outData: Fixture.dwords([tag, 1])),
                PlaybackCommand(0x9905, [tag], outData: Fixture.dwords([tag, 0, 0])),
                PlaybackCommand(0x9905, [tag], outData: Data()),
                PlaybackCommand(0x9905, [tag], outData: Fixture.dwords([0x52000019, 0]))
            ] { XCTAssertThrowsError(try bad.validate()) }
        }
    }

    func testPhysicalCommandTimeoutsKeepStreamPollsShort() {
        XCTAssertEqual(ICCPlaybackTransport.commandTimeout(for: 0x940c), .seconds(3))
        XCTAssertEqual(ICCPlaybackTransport.commandTimeout(for: 0x9905), .seconds(2))
        XCTAssertEqual(ICCPlaybackTransport.commandTimeout(for: 0x9901), .seconds(2))
        XCTAssertEqual(ICCPlaybackTransport.commandTimeout(for: 0x1001), .seconds(1))
        for opcode: UInt16 in [0x9706, 0x9906, 0x9907, 0x9414] {
            XCTAssertEqual(ICCPlaybackTransport.commandTimeout(for: opcode), .milliseconds(625))
        }
    }

    @MainActor func testShortFlowFallbackLearnsBothRejectionsThenReusesFormatForResumeAndEnd() async throws {
        let stub = try Stub()
        stub.existingFlowClip = true
        stub.shortResponses = [
            PlaybackCommand.ShortFlowControl.pause.command(): 0x2006,
            PlaybackCommand.ShortFlowControl.pause.command(format: .directTag): 0x2002
        ]
        let report = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 2.5), stub)
        let shorts = stub.sent.map(\.command).filter {
            $0.opcode == 0x9905 && [UInt32(0x52000012), 0x52000013, 0x52000014].contains($0.outData?.dword(0) ?? 0)
        }
        let pause = PlaybackCommand.ShortFlowControl.pause
        XCTAssertEqual(shorts, [pause.command(), pause.command(format: .directTag), pause.command(format: .groupTLV),
                                PlaybackCommand.ShortFlowControl.resume.command(format: .groupTLV),
                                PlaybackCommand.ShortFlowControl.end.command(format: .groupTLV)])
        XCTAssertEqual(report.receipts.filter { $0.phase == "flow_controls" }.map(\.responseCode), ["0x2006", "0x2002", "0x2001"])
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertTrue(report.markdown().contains("13 00 00 52"))
    }

    @MainActor func testBusyShortControlIsNotRetriedWithAnotherShape() async throws {
        let stub = try Stub()
        stub.existingFlowClip = true
        let pause = PlaybackCommand.ShortFlowControl.pause.command()
        stub.shortResponses = [pause: 0x2019]
        let report = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 2.5), stub)
        XCTAssertEqual(stub.sent.map(\.command).filter { $0.opcode == 0x9905 && $0.outData?.dword(0) == 0x52000013 }, [pause])
        XCTAssertEqual(report.status, "partial")
        XCTAssertEqual(report.cleanup.clean, true)
    }

    func testGH7TwentyFourInThirtyTwoAudioUnpacksToPlayableWAV() throws {
        let sample = Data([0,0x34,0x12,0x01, 0,0xcd,0xab,0xff])
        let payload = Data((0..<1024).flatMap { _ in sample })
        let raw = Fixture.audio(channels: 2, bits: 24, pts: 3840, pcm: payload)
        XCTAssertEqual(raw.count, 8212)
        let (decoded, pcm) = try XCTUnwrap(FlowAudioPacket.decode(raw))
        XCTAssertEqual(decoded.containerFormat, "24-in-32")
        XCTAssertEqual(decoded.payloadLength, 8192)
        XCTAssertEqual(decoded.durationSeconds, 1024.0 / 48_000, accuracy: 1e-10)
        XCTAssertEqual(pcm.count, 6144)
        XCTAssertEqual(pcm.prefix(6), Data([0x34,0x12,0x01,0xcd,0xab,0xff]))
        XCTAssertEqual(try XCTUnwrap(FlowAudioPacket.decode(Fixture.audio(channels: 2,bits: 24,pts: 4800,pcm: payload))).0.pts - decoded.pts, 960)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("flow-gh7-24-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let writer = try FlowWAVWriter(folder: folder, audio: decoded)
        try writer.append(pcm, audio: decoded)
        let summary = try writer.finish()
        let file = try AVAudioFile(forReading: folder.appendingPathComponent("playback_audio.wav"))
        XCTAssertEqual(summary.bitDepth, 24)
        XCTAssertEqual(summary.durationSeconds, decoded.durationSeconds, accuracy: 1e-10)
        XCTAssertEqual(file.fileFormat.channelCount, 2)
        XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(file.length, 1024)
    }

    func testPackedTwentyFourAndAmbiguousZeroPaddedSlots() throws {
        let packed = Data(repeating: 0x31, count: 24)
        let (plain, passedThrough) = try XCTUnwrap(FlowAudioPacket.decode(Fixture.audio(channels: 2, bits: 24, pts: 0, pcm: packed)))
        XCTAssertEqual(plain.containerFormat, "packed-24")
        XCTAssertEqual(passedThrough, packed)

        let padded = Data((0..<6).flatMap { _ in [UInt8(0), 1, 2, 3] })
        let (zeroPadded, unpacked) = try XCTUnwrap(FlowAudioPacket.decode(Fixture.audio(channels: 2, bits: 24, pts: 0, pcm: padded)))
        XCTAssertEqual(zeroPadded.containerFormat, "24-in-32")
        XCTAssertEqual(unpacked.count, 18)
        XCTAssertNil(FlowAudioPacket.decode(Fixture.audio(channels: 2, bits: 24, pts: 0, pcm: Data(repeating: 0, count: 5))))
    }

    func testRecordingPermissionIsExactAndOffByDefault() {
        for command in [PlaybackCommand.recordStart, .recordStop, .recordStopTetherFallback] {
            XCTAssertThrowsError(try command.validate())
            XCTAssertNoThrow(try command.validate(allowTestRecord: true))
            XCTAssertThrowsError(try PlaybackCommand(0x940c, command.parameters, outData: Data()).validate(allowTestRecord: true))
        }
        XCTAssertEqual(PlaybackCommand.recordStop.parameters, [0x07000012])
        XCTAssertThrowsError(try PlaybackCommand(0x940c, [0x07000012, 2]).validate(allowTestRecord: true))
        for tag: UInt32 in [0, 0x07000021, 0x07000022, 0x07000013] {
            XCTAssertThrowsError(try PlaybackCommand(0x940c, [tag]).validate(allowTestRecord: true))
        }
    }

    func testFlowStateAllowsOnlyExactTenByteTLVAndTwoValues() {
        let tag: UInt32 = 0x51000021
        for (command, value) in [(PlaybackCommand.flowStateOff, UInt16(0)), (.flowStateOn, 1)] {
            let bytes = Fixture.dwords([tag, 2]) + Fixture.words([value])
            XCTAssertEqual(command.parameters, [tag])
            XCTAssertEqual(command.outData, bytes)
            XCTAssertEqual(bytes.count, 10)
            XCTAssertNoThrow(try command.validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9415, [tag]).validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9415, [], outData: bytes).validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9415, [tag, 0], outData: bytes).validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9415, [tag], outData: Data(bytes.dropLast())).validate())
            XCTAssertThrowsError(try PlaybackCommand(0x9415, [tag], outData: bytes + Data([0])).validate())
        }
        for bad in [
            PlaybackCommand(0x9415, [tag], outData: Fixture.dwords([tag, 2]) + Fixture.words([2])),
            PlaybackCommand(0x9415, [tag], outData: Fixture.dwords([tag, 4]) + Fixture.words([1])),
            PlaybackCommand(0x9415, [tag], outData: Fixture.dwords([0x51000020, 2]) + Fixture.words([1])),
            PlaybackCommand(0x9415, [0x0d800011], outData: Fixture.dwords([0x0d800011, 2]) + Fixture.words([1]))
        ] { XCTAssertThrowsError(try bad.validate(allowTestRecord: true)) }
    }

    func testClipOptionsAcceptDecimalHexAndOnlyCompleteManualFields() throws {
        let decimal = try XCTUnwrap(PlaybackMode.parseFlowVerification(["--clip-handle", "42"]))
        let hex = try XCTUnwrap(PlaybackMode.parseFlowVerification(["--clip-handle", "0X2a"]))
        XCTAssertEqual(decimal.mode, hex.mode)
        XCTAssertFalse(decimal.mode.allowsTestRecord)
        for args: [String] in [
            ["--clip-handle", "4294967296"], ["--clip-handle", "0xFFFFFFFF"], ["--clip-handle", "0"],
            ["--clip-handle", "0x07000021"], ["--clip-handle", "9", "--clip-name", "M.MOV"],
            ["--clip-name", "M.MOV", "--clip-id", "ID"],
            ["--clip-handle", "9", "--allow-test-record"],
            ["--clip-handle", "9", "--clip-handle", "10"]
        ] { XCTAssertNil(PlaybackMode.parseFlowVerification(args[...])) }
    }

    @MainActor func testDirectHandleQueriesOnlyThatClipAndNeverRecords() async throws {
        let transport = try Stub()
        transport.existingFlowClip = true
        let args = try XCTUnwrap(PlaybackMode.parseFlowVerification(["--clip-handle", "0x9"]))
        let report = try await simulate(args.mode, transport)
        let commands = transport.sent.map(\.command)
        XCTAssertEqual(Array(commands.prefix(4)), [.identity, .open, .flowStateOn, .flowInfo(handle: 9)])
        XCTAssertEqual(commands.filter { $0.opcode == 0x9901 }, [.flowInfo(handle: 9)])
        XCTAssertFalse(commands.contains { $0.opcode == 0x940c })
        XCTAssertEqual(report.flowClip?.handle, 9)
        XCTAssertEqual(report.flowStream?.decodedVideoFrames, 66)
        XCTAssertEqual(report.flowStream?.decodedAudioPackets, 65)
        XCTAssertEqual(report.cleanup.flowStateExitConfirmed, true)
        XCTAssertEqual(Array(commands.suffix(3)), [PlaybackCommand.FlowControl.end.command, .flowStateOff, .close])
        XCTAssertEqual(report.status, "complete")
    }

    @MainActor func testExplicitMetadataStartsSelectedClipEvenWhenDiagnosticReadIsRejected() async throws {
        let transport = try Stub()
        let options = try XCTUnwrap(PlaybackMode.parseFlowVerification(
            ["--clip-handle", "42", "--clip-name", "DIRECT.MOV", "--clip-id", "EXPLICIT-ID"]
        ))
        let report = try await simulate(options.mode, transport)
        let commands = transport.sent.map(\.command)
        XCTAssertEqual(commands.filter { $0.opcode == 0x9901 }, [.flowInfo(handle: 42)])
        XCTAssertFalse(commands.contains { $0.opcode == 0x940c })
        XCTAssertEqual(report.receipts.first { $0.opcode == "0x9901" }?.responseCode, "0x2002")
        let start = try XCTUnwrap(commands.first { $0.opcode == 0x9905 })
        let bytes = try XCTUnwrap(start.outData)
        XCTAssertEqual(bytes.dword(8), 42)
        XCTAssertEqual(WireText.decode(bytes.part(12..<37)), "DIRECT.MOV")
        XCTAssertEqual(WireText.decode(bytes.part(37..<102)), "EXPLICIT-ID")
        XCTAssertEqual(report.flowStream?.decodedAudioPackets, 65)
        XCTAssertEqual(report.cleanup.flowStateExitConfirmed, true)
        XCTAssertEqual(report.status, "complete")
    }

    @MainActor func testAmbiguousFlowEnableStillDrainsAndDisablesBeforeVendorClose() async throws {
        let transport = try Stub()
        transport.stallFlowStateOn = true
        let report = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 3), transport)
        XCTAssertEqual(transport.sent.map(\.command), [.identity, .open, .flowStateOn, .flowStateOff, .close])
        XCTAssertEqual(transport.drains, 1)
        XCTAssertEqual(report.cleanup.flowStateExitConfirmed, true)
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(report.status, "partial")
    }

    @MainActor func testUnconfirmedFlowStateExitCannotClaimCleanCleanup() async throws {
        let transport = try Stub()
        transport.flowStateOffReply = 0x2019
        let report = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 3), transport)
        XCTAssertEqual(Array(transport.sent.suffix(2).map(\.command)), [.flowStateOff, .close])
        XCTAssertEqual(report.cleanup.flowStateExitConfirmed, false)
        XCTAssertEqual(report.cleanup.clean, false)
        XCTAssertEqual(report.status, "cleanup_unconfirmed")
    }

    func testEventAndRecordingInfoAreBoundsChecked() throws {
        let event = try FlowPTPEvent.parse(Fixture.event(0xc217, [42, 9, 7]), uptime: 10)
        XCTAssertEqual(event.eventCode, 0xc217)
        XCTAssertEqual(event.params, [42, 9, 7])
        XCTAssertEqual(event.clipHandle, 42)
        XCTAssertEqual(event.receivedUptime, 10)
        XCTAssertThrowsError(try FlowPTPEvent.parse(Fixture.event(0xc217, [1,2,3,4])))
        XCTAssertThrowsError(try FlowPTPEvent.parse(Data(Fixture.event(0xc217, [1]).dropLast())))

        for wrapped in [false, true] {
            let bytes = Fixture.clip(handle: 42, wrapped: wrapped)
            let clip = try XCTUnwrap(FlowRecordingInfo.parse(bytes))
            XCTAssertEqual(clip.handle, 42)
            XCTAssertEqual(clip.videoName, "テスト.MOV")
            XCTAssertEqual(clip.globalClipID, "CLIP-42")
            XCTAssertEqual(clip.resolutionCode, 3)
            XCTAssertEqual(clip.scanAndFps, 0x301d)
            XCTAssertEqual(clip.fcnt, 4)
            XCTAssertEqual(clip.audioSampleRate, 48_000)
            XCTAssertEqual(clip.channel, 4)
            XCTAssertEqual(clip.audioBitDepth, 16)
            XCTAssertEqual(clip.hasTLVHeader, wrapped)
        }
        XCTAssertNil(FlowRecordingInfo.parse(Data(Fixture.clip(handle: 42, wrapped: true).dropLast())))
        XCTAssertNil(FlowRecordingInfo.parse(Data(repeating: 0, count: 107)))
    }

    @MainActor func testFlowEndToEndUsesNewClipEventDecodesJPEGAudioAndControls() async throws {
        let transport = try Stub()
        transport.flowFixture = true
        transport.permitRecord = true
        transport.needsZeroSelectors = true
        transport.decoderWarmup = 1.05
        transport.recordAckDelay = 1.05
        transport.eventDelay = 4.5
        let folder = try PlaybackReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let options = try XCTUnwrap(PlaybackMode.parseFlowVerification(["--allow-test-record"]))
        let report = try await simulate(options.mode, transport, output: folder)
        XCTAssertEqual(report.status, "complete")
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(report.cleanup.testRecordStopConfirmed, true)
        XCTAssertEqual(report.clipHandleEvent?.eventCode, 0xc217)
        XCTAssertEqual(report.flowClip?.handle, 42)
        XCTAssertEqual(report.events.map(\.eventCode), [0x4002, 0xc109, 0xc217])
        XCTAssertEqual(report.flowStream?.decodedVideoFrames, 66)
        XCTAssertEqual(report.flowStream?.decodedAudioPackets, 65)
        XCTAssertEqual(report.flowStream?.dimensions, ["32×18"])
        XCTAssertEqual(report.flowStream?.reachedInitialPTSAfterDrop, true)
        XCTAssertEqual(try XCTUnwrap(report.flowStream?.measuredVideoFPS), 1 / 0.030, accuracy: 1e-6)
        XCTAssertEqual(report.flowStream?.videoPTSDeltas.first, 3000)
        XCTAssertEqual(report.flowStream?.audioPTSDeltas.first, 960)
        XCTAssertEqual(report.flowStream?.ptsTimebaseHz, 45_000)
        XCTAssertEqual(try XCTUnwrap(report.flowStream?.audioPTSDeltasMilliseconds.first), 21.3333333333, accuracy: 1e-8)
        XCTAssertEqual(report.flowStream?.audioContainerFormats, ["pcm-16"])
        let record = try XCTUnwrap(transport.sent.first { $0.command == .recordStart })
        let stop = try XCTUnwrap(transport.sent.first { $0.command == .recordStop })
        let openedClip = try XCTUnwrap(transport.sent.first { $0.command == .flowInfo(handle: 42) })
        XCTAssertEqual(stop.at - record.at, 3.55, accuracy: 1e-8)
        XCTAssertGreaterThanOrEqual(openedClip.at - stop.at, 4.5 - 1e-8)
        XCTAssertLessThanOrEqual(openedClip.at - stop.at, 5.0)
        let warmup = report.receipts.filter { $0.phase == "flow_decoder_warmup" }
        XCTAssertTrue(warmup.contains { $0.responseCode == "0x2019" })
        XCTAssertEqual(warmup.last?.responseCode, "0x2001")
        XCTAssertEqual(report.receipts.filter { $0.phase == "flow_paused" }.map(\.responseCode), ["0x2019", "0x2019"])
        XCTAssertEqual(transport.sent.filter { $0.command.opcode == 0x940c }.map(\.command), [.recordStart,.recordStop])
        XCTAssertTrue(transport.sent.contains { $0.command == .flowInfo(handle: 42) })
        XCTAssertEqual(transport.sent.filter { $0.command.opcode == 0x9905 }.map { $0.command.outData?.dword(0) },
                       [0x52000011, 0x52000013, 0x52000014, 0x52000016, 0x52000012])
        for opcode: UInt16 in [0x9906, 0x9907] {
            let pulls = transport.sent.filter { $0.command.opcode == opcode }
            XCTAssertEqual(pulls.first?.command.parameters, [])
            let firstZero = try XCTUnwrap(pulls.firstIndex { $0.command.parameters == [0] })
            XCTAssertTrue(pulls[firstZero...].allSatisfy { $0.command.parameters == [0] })
        }
        let wav = try XCTUnwrap(report.wav)
        XCTAssertEqual(wav.channels, 4)
        XCTAssertEqual(wav.packetCount, 65)
        XCTAssertEqual(wav.pcmBytes, 65 * 8192)
        XCTAssertGreaterThan(wav.durationSeconds, 1.2)
        let audio = try AVAudioFile(forReading: folder.appendingPathComponent(wav.file))
        XCTAssertEqual(audio.fileFormat.channelCount, 4)
        XCTAssertEqual(audio.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(audio.length, 65 * 1024)
        for index in 1...5 {
            let file = folder.appendingPathComponent(String(format: "samples/frame_%02d.jpg", index))
            XCTAssertEqual(try Data(contentsOf: file), transport.jpeg)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("samples/frame_06.jpg").path))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("samples/flow_recinfo_9901.bin")),
                       Fixture.clip(handle: 42, wrapped: true))
        let inspected = report.receipts.filter { $0.phase == "flow_stream" }.compactMap(\.flowVideo)
        XCTAssertEqual(inspected[0].ptsHex?.split(separator: " ").count, 8)
        XCTAssertEqual(inspected[1].ptsHex?.split(separator: " ").count, 12)
        XCTAssertEqual(transport.sent.suffix(3).map(\.command), [PlaybackCommand.FlowControl.end.command, .flowStateOff, .close])
    }

    @MainActor func testFlowExistingClipNeverRecordsAndMissingMetadataNeverStartsPlayback() async throws {
        let existing = try Stub()
        existing.flowFixture = true
        existing.existingFlowClip = true
        let existingReport = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 3), existing)
        XCTAssertEqual(existingReport.status, "complete")
        XCTAssertEqual(existingReport.flowClip?.handle, 9)
        XCTAssertFalse(existing.sent.contains { $0.command.opcode == 0x940c })

        let missing = try Stub()
        let report = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 3), missing)
        XCTAssertEqual(report.status, "partial")
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertFalse(missing.sent.contains { [0x940c, 0x9905].contains($0.command.opcode) })
    }

    @MainActor func testFlowPlayStartTimeoutDrainsAndSendsOnlyEndBeforeClose() async throws {
        let transport = try Stub()
        transport.existingFlowClip = true
        transport.stallFlowStart = true
        let report = try await simulate(.verifyFlow(allowTestRecord: false, recordSeconds: 3), transport)
        XCTAssertEqual(report.status, "partial")
        XCTAssertEqual(transport.drains, 1)
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(transport.sent.filter { $0.command.opcode == 0x9905 }.map { $0.command.outData?.dword(0) },
                       [0x52000011, 0x52000012])
        XCTAssertEqual(transport.sent.suffix(3).map(\.command), [PlaybackCommand.FlowControl.end.command, .flowStateOff, .close])
    }

    @MainActor func testRecordingWaitsForThreeConsecutiveFramesAndRetriesBusyWithTwoPolls() async throws {
        let transport = try Stub()
        transport.permitRecord = true
        transport.flowFixture = true
        transport.liveFrameReplies = [0x2019, 0x2001, 0x2001, 0x2019, 0x2001, 0x2001, 0x2001]
        transport.recordStartReplies = [0x2019, 0x2001]
        let report = try await simulate(.verifyFlow(allowTestRecord: true, recordSeconds: 0.2), transport)

        let firstStart = try XCTUnwrap(transport.sent.firstIndex { $0.command == .recordStart })
        let nextStart = try XCTUnwrap(transport.sent.indices.dropFirst(firstStart + 1).first { transport.sent[$0].command == .recordStart })
        let warmFrames = transport.sent.prefix(firstStart).filter { $0.command == .liveFrame }
        XCTAssertEqual(warmFrames.count, 7)
        for (a, b) in zip(warmFrames, warmFrames.dropFirst()) { XCTAssertEqual(b.at - a.at, 0.100, accuracy: 1e-9) }
        XCTAssertEqual(transport.sent[firstStart - 1].command, .status)
        XCTAssertEqual(report.receipts.filter { $0.phase == "flow_test_record" && $0.opcode == "0x9414" }.count, 1)
        XCTAssertEqual(transport.sent[(firstStart + 1)..<nextStart].map(\.command), [.liveFrame, .liveFrame])
        XCTAssertEqual(transport.sent[nextStart].at - transport.sent[firstStart].at, 0.500, accuracy: 1e-9)
        XCTAssertEqual(report.receipts.filter { $0.command == PlaybackCommand.recordStart.display }.compactMap(\.responseCode),
                       ["0x2019", "0x2001"])
        XCTAssertEqual(transport.sent.filter { $0.command.parameters.first == 0x07000012 }.map(\.command.parameters),
                       [[0x07000012]])
        XCTAssertEqual(report.cleanup.testRecordStopConfirmed, true)
        XCTAssertEqual(report.status, "complete")
    }

    @MainActor func testRecordingDoesNotStartWhenFourSecondsOfFramesAreEmpty() async throws {
        let transport = try Stub()
        transport.permitRecord = true
        transport.emptyLiveFrames = true
        let report = try await simulate(.verifyFlow(allowTestRecord: true, recordSeconds: 3), transport)
        XCTAssertFalse(transport.sent.contains { $0.command.opcode == 0x940c })
        XCTAssertEqual(report.abortedPhases.map(\.cause), ["test_record_live_frames_not_ready"])
        XCTAssertEqual(transport.sent.suffix(4).map(\.command), [.liveStop, .monitorOff, .flowStateOff, .close])
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testBusyRecordingStartIsLimitedToThreeRetries() async throws {
        let transport = try Stub()
        transport.permitRecord = true
        transport.recordStartReplies = Array(repeating: 0x2019, count: 5)
        let report = try await simulate(.verifyFlow(allowTestRecord: true, recordSeconds: 3), transport)
        XCTAssertEqual(transport.sent.filter { $0.command == .recordStart }.count, 4)
        XCTAssertEqual(transport.sent.filter { $0.command == .liveFrame }.count, 9)
        XCTAssertEqual(report.status, "partial")
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testRecordingStopFallsBackOnlyForParameterNotSupported() async throws {
        for response: UInt16 in [0x2006, 0x2019] {
            let transport = try Stub()
            transport.permitRecord = true
            transport.flowFixture = true
            transport.preferredStopReply = response
            let report = try await simulate(.verifyFlow(allowTestRecord: true, recordSeconds: 0.2), transport)
            let stops = transport.sent.filter { $0.command.parameters.first == 0x07000012 }.map(\.command.parameters)
            if response == 0x2006 {
                XCTAssertEqual(stops, [[0x07000012], [0x07000012, 1]])
                XCTAssertEqual(report.cleanup.testRecordStopConfirmed, true)
            } else {
                XCTAssertEqual(stops, [[0x07000012], [0x07000012]])
                XCTAssertEqual(report.status, "cleanup_unconfirmed")
                XCTAssertEqual(report.cleanup.testRecordStopConfirmed, false)
            }
        }
    }

    @MainActor func testReportRetainsWholeRawEventEvenWhenContainerCannotBeParsed() throws {
        let knownBytes = Fixture.event(0xc217, [42])
        let malformedBytes = knownBytes + Data(repeating: 0xa7, count: 80)
        let known = FlowPTPEvent.capture(knownBytes, uptime: 2)
        let malformed = FlowPTPEvent.capture(malformedBytes, uptime: 3)
        XCTAssertEqual(known.clipHandle, 42)
        XCTAssertEqual(known.rawHex, "10 00 00 00 04 00 17 C2 11 00 00 00 2A 00 00 00")
        XCTAssertNil(malformed.eventCode)
        XCTAssertNil(malformed.clipHandle)
        XCTAssertNotNil(malformed.parseError)
        XCTAssertEqual(malformed.rawHex.split(separator: " ").count, malformedBytes.count)

        var report = PlaybackReport(mode: "fixture", status: "complete", startedAt: .now)
        report.events = [known, malformed]
        let data = try JSONEncoder().encode(report)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let events = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertEqual(events.compactMap { $0["rawHex"] as? String }, [known.rawHex, malformed.rawHex])
        XCTAssertTrue(report.markdown().contains(malformed.rawHex))
    }

    @MainActor func testFlowRecordStartTimeoutDrainsAndStopsBeforeVendorClose() async throws {
        let transport = try Stub()
        transport.permitRecord = true
        transport.stallRecordStart = true
        let report = try await simulate(.verifyFlow(allowTestRecord: true, recordSeconds: 3), transport)
        XCTAssertEqual(transport.drains, 1)
        XCTAssertEqual(transport.sent.suffix(5).map(\.command), [.recordStop, .liveStop, .monitorOff, .flowStateOff, .close])
        XCTAssertEqual(report.status, "partial")
        XCTAssertEqual(report.cleanup.testRecordStopConfirmed, true)
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testFlowRecordInterruptionStillStopsBeforeVendorClose() async throws {
        let transport = try Stub()
        transport.permitRecord = true
        let folder = try PlaybackReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        try PlaybackReport.prepareOutput(folder)
        let probe = PlaybackProbe(mode: .verifyFlow(allowTestRecord: true, recordSeconds: 3), output: folder, transport: transport)
        transport.onRecordStart = { [weak probe] in probe?.interrupt() }
        let report = await probe.run(usb: USBInventory(devices: [], error: nil))
        XCTAssertEqual(report.status, "interrupted")
        XCTAssertEqual(report.cleanup.testRecordStopConfirmed, true)
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(transport.sent.suffix(5).map(\.command), [.recordStop, .liveStop, .monitorOff, .flowStateOff, .close])
    }

    func testLPCMDepthsAndMuLawProducePlayableWAVIncludingOddPayloadPadding() throws {
        for bits: UInt16 in [8, 16, 24, 32] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("flow-wav-test-\(UUID())")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let payload = bits == 8 ? Data([0xff, 0x00, 0x80]) : Data(repeating: 0x30, count: Int(bits / 8))
            let raw = Fixture.audio(channels: 1, bits: bits, pts: 123, pcm: payload)
            let (decoded, pcm) = try XCTUnwrap(FlowAudioPacket.decode(raw))
            XCTAssertEqual(decoded.pts, 123)
            XCTAssertEqual(decoded.payloadLength, UInt32(payload.count))
            if bits == 8 { XCTAssertEqual(pcm, Data([0,0,0x84,0x82,0x7c,0x7d])) }
            let writer = try FlowWAVWriter(folder: folder, audio: decoded)
            try writer.append(pcm, audio: decoded)
            let summary = try writer.finish()
            XCTAssertEqual(summary.bitDepth, bits == 8 ? 16 : bits)
            let url = folder.appendingPathComponent("playback_audio.wav")
            let wav = try Data(contentsOf: url)
            XCTAssertEqual(wav.dword(4), UInt32(wav.count - 8))
            XCTAssertEqual(wav.dword(40), UInt32(pcm.count))
            XCTAssertEqual(try AVAudioFile(forReading: url).length, bits == 8 ? 3 : 1)
            XCTAssertNil(FlowAudioPacket.decode(Data(raw.dropLast())))
        }
    }

    @MainActor func testStageTwoStoresRawVideoTLVAndPCMWithByteIdenticalDigests() async throws {
        let transport = try Stub()
        let folder = try PlaybackReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = try await simulate(.stage2, transport, output: folder)
        XCTAssertEqual(report.status, "complete")
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(report.receipts.filter { $0.phase == "stage2_playback" && $0.opcode == "0x9906" }.count, 10)
        XCTAssertEqual(report.receipts.filter { $0.phase == "stage2_playback" && $0.opcode == "0x9901" }.count, 2)
        XCTAssertEqual(report.receipts.filter { $0.phase == "stage2_playback" && $0.opcode == "0x9706" }.count, 2)
        XCTAssertFalse(transport.sent.contains { $0.command.opcode == 0x9905 })
        let video = try XCTUnwrap(report.receipts.first { $0.packet?.sampleFile == "samples/video_9906_01.bin" }?.packet)
        XCTAssertEqual(video.vendorTLV.first?.tag, "0x17000005")
        XCTAssertEqual(video.vendorTLV.first?.length, 4)
        XCTAssertEqual(video.markers.first { $0.kind == "JPEG" }?.width, 32)
        XCTAssertEqual(video.markers.first { $0.kind == "JPEG" }?.height, 18)
        XCTAssertEqual(video.prefixHex.split(separator: " ").count, 128)
        let audio = try XCTUnwrap(report.receipts.first { $0.packet?.sampleFile == "samples/audio_9907_01.bin" }?.packet)
        XCTAssertTrue(audio.pcm.aligned4)
        XCTAssertEqual(audio.pcm.nonSilent, true)
        XCTAssertGreaterThan(audio.pcm.rmsInt16LE ?? 0, 0.2)
        for (packet, expected) in [(video, transport.videoBytes), (audio, transport.audioBytes)] {
            let saved = try Data(contentsOf: folder.appendingPathComponent(try XCTUnwrap(packet.sampleFile)))
            XCTAssertEqual(saved, expected)
            XCTAssertEqual(packet.sha256, SHA256.hash(data: saved).map { String(format: "%02x", $0) }.joined())
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("samples").path).count, 11)
        XCTAssertEqual(transport.sent.suffix(2).map(\.command), [PlaybackCommand.Playback.stop.command, .close])
        XCTAssertTrue(report.receipts.contains { $0.cameraStatus == 4 })
        XCTAssertTrue(report.receipts.contains { $0.cameraStatus == 3 })
        try report.write(to: folder)
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("playback-probe-report.md")).contains("JPEG @ 12 · 32×18"))
    }

    @MainActor func testPassiveReadsTwentyOfEachWithoutAnyPlaybackControl() async throws {
        let transport = try Stub()
        transport.passiveMedia = true
        let report = try await simulate(.passive(seconds: 12), transport)
        let queries = report.receipts.filter { $0.phase == "passive" }
        XCTAssertEqual(queries.filter { $0.opcode == "0x9906" && $0.packet != nil }.count, 20)
        XCTAssertEqual(queries.filter { $0.opcode == "0x9907" && $0.packet != nil }.count, 20)
        XCTAssertEqual(queries.filter { $0.opcode == "0x9414" }.count, 4)
        XCTAssertEqual(queries.filter { $0.opcode == "0x9901" }.count, 2)
        XCTAssertFalse(transport.sent.contains { [0x940e,0x940f,0x9905,0x9412,0x9705].contains($0.command.opcode) })
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testThreeTimeoutsDrainThenStopAndCloseSafely() async throws {
        let transport = try Stub()
        transport.stallPlayingVideo = true
        let report = try await simulate(.stage2, transport)
        let abort = try XCTUnwrap(report.abortedPhases.first)
        XCTAssertEqual(abort.phase, "stage2_playback")
        XCTAssertEqual(abort.cause, "aborted_consecutive_timeouts")
        XCTAssertTrue(abort.callbackDrained)
        XCTAssertEqual(transport.drains, 1)
        let failures = report.receipts.filter { $0.phase == "stage2_playback" && $0.timedOut }
        XCTAssertEqual(failures.map(\.outcome), ["timeout", "not_submitted_pending_callback", "not_submitted_pending_callback"])
        XCTAssertEqual(transport.sent.suffix(2).map(\.command), [PlaybackCommand.Playback.stop.command, .close])
        XCTAssertEqual(report.status, "partial")
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testInterruptDrainsAndStillStopsBeforeVendorClose() async throws {
        let transport = try Stub()
        let folder = try PlaybackReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        try PlaybackReport.prepareOutput(folder)
        let probe = PlaybackProbe(mode: .stage2, output: folder, transport: transport)
        transport.onStart = { [weak probe] in probe?.interrupt() }
        let report = await probe.run(usb: USBInventory(devices: [], error: nil))
        XCTAssertEqual(report.status, "interrupted")
        XCTAssertEqual(report.cleanup.clean, true)
        XCTAssertEqual(transport.sent.suffix(2).map(\.command), [PlaybackCommand.Playback.stop.command, .close])
    }

    @MainActor func testAfterRecCapturesAtStopAndExtractsAudioMetadataStrings() async throws {
        let transport = try Stub()
        transport.frameStates = [false, true, true, false]
        transport.infoReplies = [0x2002, 0x2019, 0x2005, 0x2001]
        let folder = try PlaybackReport.outputDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = try await simulate(.afterRec(seconds: 20), transport, output: folder)
        XCTAssertEqual(report.status, "complete")
        XCTAssertEqual(report.sawRecording, true)
        XCTAssertEqual(report.detectedRecordingStop, true)
        XCTAssertEqual(report.receipts.compactMap(\.frameRecording), [false, true, true, false])
        let info = report.receipts.filter { $0.phase == "after_rec_info" }
        XCTAssertEqual(info.map(\.responseCode), ["0x2002", "0x2019", "0x2005", "0x2001"])
        let packet = try XCTUnwrap(info.last?.packet)
        XCTAssertEqual(packet.sampleFile, "samples/flow_recinfo_9901.bin")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(try XCTUnwrap(packet.sampleFile))), transport.recordingInfoBytes)
        XCTAssertTrue(packet.recordingInfo?.ascii.contains("P1000001.MOV") == true)
        XCTAssertTrue(packet.recordingInfo?.utf16LE.contains("录像测试") == true)
        XCTAssertEqual(packet.recordingInfo?.first512Hex.split(separator: " ").count, 512)
        let requests = transport.sent
        let first = try XCTUnwrap(requests.firstIndex { $0.command == .info })
        XCTAssertEqual(requests[first - 1].command, .liveFrame)
        XCTAssertEqual(requests[first].at, requests[first - 1].at, accuracy: 1e-9)
        XCTAssertEqual(requests[first + 3].at - requests[first + 2].at, 0.400, accuracy: 1e-9)
        XCTAssertEqual(transport.sent.suffix(3).map(\.command), [.liveStop, .monitorOff, .close])
        XCTAssertFalse(transport.sent.contains { [0x940e, 0x940f, 0x9905].contains($0.command.opcode) })
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testAfterRecUsesBodyStatusWhenFramesHaveNoRecordFlag() async throws {
        let transport = try Stub()
        transport.bodyStates = [1, 0]
        transport.infoReplies = [0x2001]
        let report = try await simulate(.afterRec(seconds: 2), transport)
        XCTAssertEqual(report.sawRecording, true)
        XCTAssertEqual(report.detectedRecordingStop, true)
        XCTAssertEqual(report.receipts.compactMap(\.cameraStatus), [1, 0])
        XCTAssertEqual(report.receipts.first { $0.phase == "after_rec_info" }?.command, "0x9901")
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testAfterRecWithoutRecordingTakesOneTimeoutComparison() async throws {
        let transport = try Stub()
        let report = try await simulate(.afterRec(seconds: 0.35), transport)
        XCTAssertEqual(report.sawRecording, false)
        XCTAssertEqual(report.detectedRecordingStop, false)
        XCTAssertEqual(report.receipts.filter { $0.opcode == "0x9901" }.map(\.phase), ["after_rec_timeout_comparison"])
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testOversizedPacketKeepsDigestAndPreviewWithoutWritingRawFile() async throws {
        let transport = try Stub()
        transport.passiveMedia = true
        transport.videoBytes = Data(repeating: 0x31, count: PacketInspection.fileLimit + 1)
        let report = try await simulate(.passive(seconds: 0.05), transport)
        let videos = report.receipts.filter { $0.opcode == "0x9906" }.compactMap(\.packet)
        XCTAssertEqual(videos.count, 1)
        let video = try XCTUnwrap(videos.first)
        XCTAssertNil(video.sampleFile)
        XCTAssertNotNil(video.sampleError)
        XCTAssertEqual(video.bytes, PacketInspection.fileLimit + 1)
        XCTAssertEqual(video.sha256.count, 64)
        XCTAssertEqual(video.prefixHex.split(separator: " ").count, 128)
        XCTAssertEqual(report.cleanup.clean, true)
    }

    @MainActor func testNonFlowPIDDoesNotReachDeviceCommands() async throws {
        let transport = try Stub()
        transport.pid = "0x2382"
        let report = try await simulate(.stage2, transport)
        XCTAssertEqual(report.status, "identity_unverified")
        XCTAssertTrue(transport.sent.isEmpty)
        XCTAssertTrue(transport.closed)
    }

    func testByteMarkersAndSilenceAreReportedAsFeatures() {
        let signatures = Data([0,0,0,1, 0xff,0xf1]) + Data("RIFF0000WAVEftypmoovmdat".utf8)
        let found = Set(PacketInspection.inspect(signatures).markers.map(\.kind))
        XCTAssertEqual(found, ["AnnexB_H264_or_HEVC","ADTS_AAC","RIFF_WAVE","ISOBMFF_ftyp","ISOBMFF_moov","ISOBMFF_mdat"])
        XCTAssertEqual(PacketInspection.inspect(Data(repeating: 0, count: 32)).pcm.nonSilent, false)
        XCTAssertNil(PacketInspection.inspect(Data([1,2,3])).pcm.rmsInt16LE)
    }

    @MainActor private func simulate(_ mode: PlaybackMode, _ transport: Stub, output: URL? = nil) async throws -> PlaybackReport {
        let folder = try output ?? PlaybackReport.outputDirectory()
        defer { if output == nil { try? FileManager.default.removeItem(at: folder) } }
        try PlaybackReport.prepareOutput(folder)
        let probe = PlaybackProbe(mode: mode, output: folder, transport: transport, sleep: { delay in
            let parts = delay.components
            transport.clock += Double(parts.seconds) + Double(parts.attoseconds) / 1.0e18
        }, uptime: { transport.clock })
        return await probe.run(usb: USBInventory(devices: [], error: nil))
    }
}

@MainActor private final class Stub: PlaybackTransport {
    var discovered: [ICCDeviceSummary] { attemptedDevice.map { [$0] } ?? [] }
    var attemptedDevice: ICCDeviceSummary? {
        ICCDeviceSummary(name: "GH7", vendorID: "0x04DA", productID: pid, locationID: "0x00000001", ptpCommandsAvailable: true)
    }
    var pid = "0x2384"
    private var issuedEvents: [FlowPTPEvent] = []
    var events: [FlowPTPEvent] { issuedEvents.filter { $0.receivedUptime <= clock } }
    var recordAckDelay = 0.0
    var eventDelay = 0.0
    var decoderWarmup = 0.0
    var shortResponses: [PlaybackCommand: UInt16] = [:]
    private var decoderReadyAt = 0.0
    private var flowPaused = false
    var permitRecord = false
    var onRecordStart: (() -> Void)?
    var stallRecordStart = false
    var recordStartReplies: [UInt16] = []
    var liveFrameReplies: [UInt16] = []
    var emptyLiveFrames = false
    var preferredStopReply: UInt16 = 0x2001
    var stallFlowStart = false
    var flowFixture = false
    var existingFlowClip = false
    var stallFlowStateOn = false
    var flowStateOffReply: UInt16 = 0x2001
    var needsZeroSelectors = false
    private var flowIndex = 0
    private var flowPlaying = false
    private var recorded = false
    let jpeg: Data
    var frameStates: [Bool] = []
    var bodyStates: [UInt8] = []
    var infoReplies: [UInt16] = []
    var rejectStandardStart = false
    var passiveMedia = false
    var stallPlayingVideo = false
    var onStart: (() -> Void)?
    var clock = 0.0
    private(set) var closed = false
    private(set) var closeAcknowledged = false
    private(set) var pendingCallback = false
    private(set) var drains = 0
    private(set) var sent: [(command: PlaybackCommand, at: Double)] = []
    var submittedPTPCommands: Int { sent.count }
    private var playing = false
    private var selected = false

    var videoBytes: Data
    let audioBytes = Data(repeating: 0x30, count: 64)
    let recordingInfoBytes = Data("P1000001.MOV".utf8) + Data([0,0]) + Fixture.words(Array("录像测试".utf16) + [0])
        + Data(repeating: 0, count: 512)

    init() throws {
        let picture = try Fixture.jpeg()
        jpeg = picture
        videoBytes = Fixture.dwords([0x17000005,4,0x01020304]) + picture
    }

    func open() async throws {}

    func send(_ command: PlaybackCommand) async throws -> PlaybackReply {
        try command.validate(allowTestRecord: permitRecord)
        guard !pendingCallback else { throw PlaybackTransportError.awaitingCallback }
        sent.append((command, clock))

        var code: UInt16 = 0x2001
        var data = Data()
        switch command {
        case .identity: data = Fixture.identity()
        case .flowStateOn:
            if stallFlowStateOn {
                pendingCallback = true
                throw GH7CameraError.timeout
            }
        case .flowStateOff: code = flowStateOffReply
        case .recordStart:
            if stallRecordStart {
                pendingCallback = true
                throw GH7CameraError.timeout
            }
            if !recordStartReplies.isEmpty { code = recordStartReplies.removeFirst() }
            if code == 0x2001 { clock += recordAckDelay; onRecordStart?() }
        case .recordStop, .recordStopTetherFallback:
            if command == .recordStop { code = preferredStopReply }
            if code == 0x2001 {
                recorded = true
                let signals: [(UInt16, UInt32)] = [(0x4002, 41), (0xc109, 43), (0xc217, 42)]
                for (event, handle) in signals {
                    issuedEvents.append(FlowPTPEvent.capture(Fixture.event(event, [handle]), uptime: clock + eventDelay))
                }
            }
        case .entry: selected = true
        case PlaybackCommand.Playback.start.command:
            if rejectStandardStart { code = 0x2002 }
            else { playing = true; onStart?() }
        case PlaybackCommand.Playback.stop.command: playing = false
        case .status:
            let state: UInt8 = !bodyStates.isEmpty ? bodyStates.removeFirst()
                : ((playing || passiveMedia) ? 3 : (selected ? 4 : 0))
            data = Fixture.dwords([0x12000013, 2]) + Data([state,0])
        case _ where flowPlaying && command.opcode == 0x9906:
            if flowPaused || clock < decoderReadyAt { code = 0x2019 }
            else if needsZeroSelectors && command.parameters.isEmpty { code = 0x2006 }
            else { data = Fixture.frame(jpeg: jpeg, pts: UInt64(flowIndex * 3000), wrapped: !flowIndex.isMultiple(of: 2)) }
        case _ where flowPlaying && command.opcode == 0x9907:
            if flowPaused || clock < decoderReadyAt { code = 0x2019 }
            else if needsZeroSelectors && command.parameters.isEmpty { code = 0x2006 }
            else {
                data = Fixture.audio(channels: 4, bits: 16, pts: UInt64(flowIndex * 960), pcm: Data(repeating: 0x30, count: 8192))
                flowIndex += 1
            }
        case _ where command == .flowList || command.parameters.first == 0x51000011:
            if flowFixture && recorded && command == .flowInfo(handle: 42) { data = Fixture.clip(handle: 42, wrapped: true) }
            else if existingFlowClip { data = Fixture.clip(handle: 9, wrapped: false) }
            else { code = 0x2002 }
        case .video:
            if stallPlayingVideo && playing {
                pendingCallback = true
                throw GH7CameraError.timeout
            }
            if playing || passiveMedia { data = videoBytes }
            else { code = 0x2015 }
        case .audio:
            if playing || passiveMedia { data = audioBytes }
            else { code = 0x2015 }
        case _ where command.opcode == 0x9901:
            if !infoReplies.isEmpty {
                code = infoReplies.removeFirst()
                if code == 0x2001 { data = recordingInfoBytes }
            } else { data = Fixture.dwords([0x17000008,4,1]) }
        case .liveFrame:
            if !liveFrameReplies.isEmpty { code = liveFrameReplies.removeFirst() }
            if code != 0x2001 || emptyLiveFrames { break }
            if !frameStates.isEmpty {
                let recording = frameStates.removeFirst()
                data = Fixture.dwords([0x17000008, 4]) + Fixture.words([5, recording ? 1 : 0])
            } else { data = videoBytes }
        default:
            if let rejected = shortResponses[command] { code = rejected }
            else if command.opcode == 0x9905 {
                switch command.outData?.dword(0) {
                case 0x52000011:
                    if stallFlowStart {
                        pendingCallback = true
                        throw GH7CameraError.timeout
                    }
                    flowPlaying = true
                    decoderReadyAt = clock + decoderWarmup
                case 0x52000012: flowPlaying = false
                case 0x52000013: flowPaused = true
                case 0x52000014: flowPaused = false
                case 0x52000016: flowIndex = 0
                default: break
                }
            }
        }
        let container = Fixture.dwords([12]) + Fixture.words([3,code]) + Fixture.dwords([UInt32(sent.count)])
        return PlaybackReply(response: try PTPResponse.parse(container), data: data, receivedAt: clock)
    }

    func drain(for time: Duration) async -> Bool {
        drains += 1
        pendingCallback = false
        return true
    }

    func close() async throws {
        XCTAssertFalse(pendingCallback)
        closed = true
        closeAcknowledged = true
    }


}

private enum Fixture {
    static func dwords(_ words: [UInt32]) -> Data { words.reduce(into: Data()) { PTPCodec.append($1, to: &$0) } }
    static func words(_ words: [UInt16]) -> Data { words.reduce(into: Data()) { PTPCodec.append($1, to: &$0) } }

    static func event(_ code: UInt16, _ params: [UInt32]) -> Data {
        dwords([UInt32(12 + params.count * 4)]) + words([4,code]) + dwords([17] + params)
    }

    static func qword(_ word: UInt64) -> Data {
        dwords([UInt32(truncatingIfNeeded: word), UInt32(word >> 32)])
    }

    static func clip(handle: UInt32, wrapped: Bool) -> Data {
        let name = Data([0x83,0x65,0x83,0x58,0x83,0x67]) + Data(".MOV".utf8)
        let clip = Data("CLIP-\(handle)".utf8)
        var body = dwords([handle])
        body.append(name)
        body.append(Data(repeating: 0, count: 24 - name.count))
        body.append(clip)
        body.append(Data(repeating: 0, count: 64 - clip.count))
        body.append(words([3]))
        body.append(dwords([0x301d]))
        body.append(Data([1,2,3,4]))
        body.append(dwords([48_000]))
        body.append(Data([4,16]))
        body.append(dwords([17,100]))
        body.append(Data([0]))
        return wrapped ? dwords([0x51000011,UInt32(body.count)]) + body : body
    }

    static func frame(jpeg: Data, pts: UInt64, wrapped: Bool) -> Data {
        let offset: UInt32 = wrapped ? 52 : 40
        let descriptors = wrapped
            ? dwords([0x17000001, 8, 4, offset, 0x17000002, 8, 4, UInt32(jpeg.count + 12),
                      0x17000007, 12, 8])
            : dwords([0x17000001, 4, offset, 0x17000002, 4, UInt32(jpeg.count), 0x17000007, 8])
        return descriptors + qword(pts) + jpeg
    }

    static func audio(channels: UInt16, bits: UInt16, pts: UInt64, pcm: Data) -> Data {
        words([channels]) + dwords([48_000]) + words([bits]) + qword(pts) + dwords([UInt32(pcm.count)]) + pcm
    }

    static func identity() -> Data {
        func text(_ string: String) -> Data {
            let units = Array(string.utf16) + [0]
            return Data([UInt8(units.count)]) + words(units)
        }
        return words([100]) + dwords([0x4da]) + words([100]) + text("Panasonic") + words([0])
            + dwords([0,0,0,0,0]) + text("Panasonic") + text("DC-GH7") + text("1.8") + text("TEST")
    }

    static func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
