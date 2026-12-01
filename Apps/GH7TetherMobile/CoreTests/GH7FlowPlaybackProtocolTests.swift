import CoreGraphics
import Foundation
import GH7TetherCore
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class GH7FlowPlaybackProtocolTests: XCTestCase {
    func testClipEventAndMetadataUseObservedWireOffsets() throws {
        let event = Data([16, 0, 0, 0, 4, 0, 0x17, 0xC2, 7, 0, 0, 0, 0x1A, 0x80, 0, 0x63])
        XCTAssertEqual(try GH7FlowPlaybackCommand.clipHandle(eventData: event), 0x6300801A)
        XCTAssertNil(GH7FlowPlaybackCommand.clipHandle(eventCode: 0xC216, parameters: [0x6300801A]))
        XCTAssertThrowsError(try GH7FlowPlaybackCommand.clipHandle(eventData: event.dropLast()))

        let packet = metadata()
        XCTAssertEqual(packet.count, 126)
        let clip = try GH7FlowClipRecord.parse(packet)
        XCTAssertEqual(clip.handle, 0x6300801A)
        XCTAssertEqual(clip.videoName, "A005C026_261201_I405.MOV")
        XCTAssertEqual(clip.globalClipID, String(repeating: "0123456789abcdef", count: 4))
        XCTAssertEqual(clip.resolutionCode, 4)
        XCTAssertEqual(clip.scanFPSx100, 2397)
        XCTAssertEqual(clip.timeCode.label, "01:02:03:04")
        XCTAssertEqual(clip.audioSampleRate, 48_000)
        XCTAssertEqual(clip.audioChannels, 2)
        XCTAssertEqual(clip.audioBitDepth, 24)
        XCTAssertEqual(clip.reserved, 0)
        XCTAssertEqual(clip.totalFrames, 72)
        XCTAssertEqual(clip.audioType, 1)
        XCTAssertEqual(clip.durationSeconds, 72 / 23.97, accuracy: 0.0001)
        XCTAssertThrowsError(try GH7FlowClipRecord.parse(packet.dropLast()))
        XCTAssertThrowsError(try GH7FlowClipRecord.parse(metadata(id: String(repeating: "g", count: 64))))
        XCTAssertThrowsError(try GH7FlowClipRecord.parse(metadata(name: Data([65, 0, 65]))))
        XCTAssertThrowsError(try GH7FlowClipRecord.parse(metadata(name: Data(repeating: 65, count: 25))))
    }

    func testFlowStateAndPlaybackCommandsEnforceExactGrammar() throws {
        let enabled = GH7FlowPlaybackCommand.flowState(true)
        XCTAssertEqual(enabled.parameters, [0x51000021])
        XCTAssertEqual(enabled.outData, Data([0x21, 0, 0, 0x51, 2, 0, 0, 0, 1, 0]))
        XCTAssertEqual(GH7FlowPlaybackCommand.flowState(false).outData, Data([0x21, 0, 0, 0x51, 2, 0, 0, 0, 0, 0]))
        XCTAssertEqual(GH7FlowPlaybackCommand.recordStop.parameters, [0x07000012])
        XCTAssertEqual(GH7FlowPlaybackCommand.moveDrop(0x1234).outData, Data([0x16, 0, 0, 0x52, 4, 0, 0, 0, 0x34, 0x12, 0, 0]))
        XCTAssertEqual(try GH7FlowPlaybackCommand.moveDrag(100).outData, Data([0x15, 0, 0, 0x52, 1, 0, 0, 0, 100]))
        XCTAssertThrowsError(try GH7FlowPlaybackCommand.moveDrag(101))

        typealias Command = GH7FlowPlaybackCommand
        for (recipe, tag) in [(Command.playEnd, UInt8(0x12)), (Command.playPause, 0x13), (Command.playResume, 0x14)] {
            XCTAssertEqual(recipe.parameters, [0x52000000 | UInt32(tag)])
            XCTAssertEqual(recipe.outData, Data([tag, 0, 0, 0x52, 0, 0, 0, 0]))
            XCTAssertTrue(GH7FlowPlaybackCommand.validate(recipe))
            for data in [nil, Data(), Data([tag, 0, 0, 0x52])] as [Data?] {
                XCTAssertFalse(GH7FlowPlaybackCommand.validate(GH7CommandRecipe(
                    opcode: 0x9905, parameters: recipe.parameters, outData: data, isReadOnly: false)))
            }
        }

        let validState = try XCTUnwrap(enabled.outData)
        for (params, data) in [([UInt32(0x51000020)], validState), ([0x51000021], validState.dropLast()),
                              ([0x51000021], validState.prefix(8) + Data([2, 0]))] {
            XCTAssertFalse(GH7FlowPlaybackCommand.validate(GH7CommandRecipe(
                opcode: 0x9415, parameters: params, outData: data, isReadOnly: false)))
        }
        for opcode in [0x100B, 0x940D, 0x9406, 0x9605, 0x9606, 0x9607] as [UInt16] {
            XCTAssertFalse(GH7FlowPlaybackCommand.validate(GH7CommandRecipe(
                opcode: opcode, parameters: [], outData: nil, isReadOnly: true)))
        }
        for tag in [0x07000021, 0x07000022] as [UInt32] {
            XCTAssertFalse(GH7FlowPlaybackCommand.validate(GH7CommandRecipe(
                opcode: 0x940C, parameters: [tag], outData: nil, isReadOnly: false)))
        }
        XCTAssertTrue(GH7FlowPlaybackCommand.validate(enabled))
        for recipe in [Command.video, Command.videoIndexed, Command.audio, Command.audioIndexed, Command.clipInfo(0x6300801A)] {
            XCTAssertTrue(recipe.isReadOnly)
            XCTAssertTrue(GH7FlowPlaybackCommand.validate(recipe))
        }
    }

    func testPlayStartPacksShiftJISAndClipIDInto102Bytes() throws {
        let name = Data([0x83, 0x65, 0x83, 0x58, 0x83, 0x67]) + Data(".MOV".utf8)
        let clip = try GH7FlowClipRecord.parse(metadata(name: name))
        XCTAssertEqual(clip.videoName, "テスト.MOV")
        let start = try GH7FlowPlaybackCommand.playStart(clip)
        XCTAssertEqual(start.parameters, [0x52000011])
        let payload = try XCTUnwrap(start.outData)
        XCTAssertEqual(payload.count, 102)
        XCTAssertEqual(payload.prefix(12), Data([0x11, 0, 0, 0x52, 94, 0, 0, 0, 0x1A, 0x80, 0, 0x63]))
        XCTAssertEqual(payload[12..<37], name + Data(repeating: 0, count: 25 - name.count))
        XCTAssertEqual(payload.suffix(65), Data(clip.globalClipID.utf8) + Data([0]))
        XCTAssertTrue(GH7FlowPlaybackCommand.validate(start))
        var malformed = payload
        malformed[37] = 0x47
        XCTAssertFalse(GH7FlowPlaybackCommand.validate(GH7CommandRecipe(
            opcode: 0x9905, parameters: start.parameters, outData: malformed, isReadOnly: false)))
    }

    @MainActor func testClipLibraryRemovesLegacyFileAndOnlyRetains200CurrentClips() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let playback = GH7FlowPlayback(legacyLibraryDirectory: directory)
        let legacyFile = directory.appendingPathComponent("flow_clips.json")
        let sentinel = directory.appendingPathComponent("unrelated.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sentinel)

        let records = try (1...201).map { index in
            try GH7FlowClipRecord.parse(
                metadata(handle: UInt32(index), id: String(format: "%064d", index)),
                capturedAt: Date(timeIntervalSince1970: Double(index)))
        }
        try JSONEncoder().encode([records[0]]).write(to: legacyFile)
        XCTAssertTrue(playback.clips.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyFile.path))
        playback.beginSession()
        XCTAssertTrue(playback.clips.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path))

        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let poster = try XCTUnwrap(context.makeImage())
        playback.ingest(records[0], thumbnail: poster)
        XCTAssertNotNil(playback.thumbnails[records[0].id])
        for clip in records.dropFirst() { playback.ingest(clip) }
        XCTAssertEqual(playback.clips.count, 200)
        XCTAssertEqual(playback.clips.first?.handle, 201)
        XCTAssertEqual(playback.clips.last?.handle, 2)
        XCTAssertNil(playback.thumbnails[records[0].id])

        let updated = try GH7FlowClipRecord.parse(
            metadata(handle: 900, id: records[39].id), capturedAt: Date(timeIntervalSince1970: 900))
        playback.ingest(updated, thumbnail: poster)
        XCTAssertEqual(playback.clips.count, 200)
        XCTAssertEqual(playback.clips.first, updated)
        XCTAssertEqual(playback.clips.filter { $0.id == updated.id }, [updated])
        XCTAssertNotNil(playback.thumbnails[updated.id])
        playback.remove(updated)
        XCTAssertEqual(playback.clips.count, 199)
        XCTAssertNil(playback.thumbnails[updated.id])
        XCTAssertNil(playback.latestRecorded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))

        playback.ingest(updated, thumbnail: poster)
        playback.resetSession(clearClips: true)
        playback.ingest(updated, thumbnail: poster)
        XCTAssertTrue(playback.clips.isEmpty)
        XCTAssertTrue(playback.thumbnails.isEmpty)
        XCTAssertNil(playback.latestRecorded)
        playback.beginSession()
        XCTAssertTrue(playback.clips.isEmpty)
        playback.ingest(updated, thumbnail: poster)
        XCTAssertEqual(playback.clips, [updated])
        XCTAssertNotNil(playback.thumbnails[updated.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
    }

    func testFlowModeSuppressesProxyAndUsesFlowCardEmptyAction() {
        let flow = GH7FlowMediaPolicy(isFlowMode: true)
        XCTAssertFalse(flow.allowsProxy)
        XCTAssertEqual(flow.sources, [.card, .flow])
        XCTAssertEqual(flow.defaultSource, .flow)
        XCTAssertEqual(flow.resolve(.proxy), .flow)
        XCTAssertEqual(flow.resolve(.card), .card)
        XCTAssertEqual(flow.noExposedVideoAction, "查看 Flow 带声回放")
        XCTAssertFalse(flow.noExposedVideoNotice.contains("场记代理"))

        let tether = GH7FlowMediaPolicy(isFlowMode: false)
        XCTAssertTrue(tether.allowsProxy)
        XCTAssertEqual(tether.defaultSource, .proxy)
        XCTAssertTrue(tether.sources.contains(.proxy))
        XCTAssertEqual(tether.resolve(.proxy), .proxy)
        XCTAssertEqual(tether.noExposedVideoAction, "查看场记代理")
        XCTAssertEqual(tether.noExposedVideoNotice, GH7CardMediaFilter.noExposedVideoNotice)
    }

    @MainActor func testUnreadClipsClearOnGalleryOpenAndSessionEnd() throws {
        let playback = GH7FlowPlayback(legacyLibraryDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        let first = try GH7FlowClipRecord.parse(metadata(handle: 7, id: String(repeating: "1", count: 64)))
        let second = try GH7FlowClipRecord.parse(metadata(handle: 8, id: String(repeating: "2", count: 64)))
        let third = try GH7FlowClipRecord.parse(metadata(handle: 9, id: String(repeating: "3", count: 64)))

        playback.beginSession()
        XCTAssertFalse(playback.hasUnreadClips)
        playback.ingest(first)
        XCTAssertTrue(playback.hasUnreadClips)
        playback.markClipsRead()
        XCTAssertFalse(playback.hasUnreadClips)
        XCTAssertEqual(playback.clips, [first])
        XCTAssertEqual(playback.latestRecorded, first)
        playback.ingest(first)
        XCTAssertFalse(playback.hasUnreadClips, "A duplicate event is already read")

        playback.ingest(second)
        playback.ingest(third)
        playback.remove(third)
        XCTAssertTrue(playback.hasUnreadClips)
        playback.remove(second)
        XCTAssertFalse(playback.hasUnreadClips)
        playback.ingest(third)
        playback.resetSession(clearClips: true)
        XCTAssertFalse(playback.hasUnreadClips)
        XCTAssertTrue(playback.clips.isEmpty)
    }

    func testObservedPaddedPCMUnpacksAndMetersStereo() throws {
        let oneFrame: [UInt8] = [0, 0, 0, 0x40, 0, 0, 0, 0xC0]
        let pcm = audio(bits: 24, channels: 2, pts: 3840, body: Array(repeating: oneFrame, count: 1024).flatMap { $0 })
        XCTAssertEqual(pcm.count, 8212)
        let packet = try GH7FlowAudioPacket.decode(pcm)
        XCTAssertEqual(packet.pts, 3840)
        XCTAssertEqual(packet.sampleRate, 48_000)
        XCTAssertEqual(packet.frameCount, 1024)
        XCTAssertEqual(packet.durationSeconds, 960.0 / 45_000, accuracy: 0.000_001)
        XCTAssertEqual(packet.left, Array(repeating: 0.5, count: 1024))
        XCTAssertEqual(packet.right, Array(repeating: -0.5, count: 1024))
        XCTAssertEqual(packet.meter.leftPeakDBFS, -6.0206, accuracy: 0.001)
        XCTAssertEqual(packet.meter.rightRMSDBFS, -6.0206, accuracy: 0.001)
        XCTAssertThrowsError(try GH7FlowAudioPacket.decode(pcm.dropLast()))
    }

    func testPackedPCMCompatibilityAndFourChannelDownmix() throws {
        let packed = try GH7FlowAudioPacket.decode(audio(bits: 24, channels: 2, body: [0, 0, 0x40, 0, 0, 0xC0]))
        XCTAssertEqual(packed.left, [0.5])
        XCTAssertEqual(packed.right, [-0.5])
        let four = try GH7FlowAudioPacket.decode(audio(bits: 16, channels: 4, body: [0, 0x60, 0, 0xC0, 0, 0x60, 0, 0x20]))
        XCTAssertEqual(four.left, [1])
        XCTAssertEqual(four.right[0], -0.17675, accuracy: 0.0001)
        let pcm32 = try GH7FlowAudioPacket.decode(audio(bits: 32, channels: 2, body: [0, 0, 0, 0x40, 0, 0, 0, 0xC0]))
        XCTAssertEqual(pcm32.left, [0.5])
        XCTAssertEqual(pcm32.right, [-0.5])
        let muLaw = try GH7FlowAudioPacket.decode(audio(bits: 8, channels: 1, body: [0xFF, 0x00, 0x80]))
        XCTAssertEqual(muLaw.left, muLaw.right)
        XCTAssertEqual(muLaw.left, [0, -32124.0 / 32768, 32124.0 / 32768])
    }

    func testJPEGWrapperAndBoundedAudioClockQueue() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.4, green: 0.2, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        let image = try XCTUnwrap(context.makeImage())
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        var wrapper = Data([0x01, 0, 0, 0x17, 8, 0, 0, 0, 0, 0, 0, 0, 116, 0, 0, 0])
        wrapper += Data([0x02, 0, 0, 0x17, 8, 0, 0, 0, 0, 0, 0, 0])
        appendLE(UInt32(jpeg.length + 12), to: &wrapper)
        wrapper += Data([0x07, 0, 0, 0x17, 12, 0, 0, 0, 0, 0, 0, 0])
        appendLE(UInt64(4800), to: &wrapper)
        wrapper += Data([0x03, 0, 0, 0x17, 56, 0, 0, 0]) + Data(repeating: 0, count: 56)
        XCTAssertEqual(wrapper.count, 116)
        let jpegData = jpeg as Data
        let frame = try GH7FlowVideoFrame.decode(wrapper + jpegData)
        XCTAssertEqual(frame.pts, 4800)
        XCTAssertEqual(frame.image.width, 32)
        XCTAssertEqual(frame.image.height, 18)
        XCTAssertThrowsError(try GH7FlowVideoFrame.decode(wrapper + jpegData.dropLast()))

        var queue = GH7FlowVideoQueue(capacity: 3)
        for pts in [9600, 4800, 6000, 12_000] as [UInt64] { queue.enqueue(.init(image: frame.image, pts: pts)) }
        XCTAssertEqual(queue.count, 3)
        XCTAssertNil(queue.take(through: 1000))
        XCTAssertEqual(queue.take(through: 4400)?.pts, 6000)
        queue.enqueue(frame)
        XCTAssertEqual(queue.take(through: 7900)?.pts, 9600)
        XCTAssertNil(queue.take(through: 20_000))
        queue.reset()
        queue.enqueue(frame)
        XCTAssertEqual(queue.take(through: 4800)?.pts, 4800)
    }

    private func metadata(handle: UInt32 = 0x6300801A, name: Data = Data("A005C026_261201_I405.MOV".utf8),
                          id: String = String(repeating: "0123456789abcdef", count: 4)) -> Data {
        var data = Data([0x11, 0, 0, 0x51, 118, 0, 0, 0])
        appendLE(handle, to: &data)
        data += name + Data(repeating: 0, count: 25 - name.count)
        data += Data(id.utf8) + Data(repeating: 0, count: 65 - id.utf8.count)
        data += Data([4, 0, 0x5D, 0x09, 0, 0, 1, 2, 3, 4, 0x80, 0xBB, 0, 0, 2, 24, 0, 0, 72, 0, 0, 0, 1, 0])
        return data
    }

    private func audio(bits: UInt16, channels: UInt16, pts: UInt64 = 0, body: [UInt8]) -> Data {
        var data = Data()
        appendLE(channels, to: &data)
        appendLE(UInt32(48_000), to: &data)
        appendLE(bits, to: &data)
        appendLE(pts, to: &data)
        appendLE(UInt32(body.count), to: &data)
        return data + Data(body)
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
