import CoreGraphics
import Foundation
import GH7TetherCore
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor final class GH7FlowPlaybackEngineTests: XCTestCase {
    func testWarmupAudioPriorityAudioClockScrubbingAndOrderedLiveViewRestore() async throws {
        let wire = Wire()
        let audio = AudioOutput()
        let engine = GH7FlowPlayback(makeAudio: { audio }, uptime: { wire.time })
        engine.open(clip)
        XCTAssertEqual(engine.state, .loading)
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [
            GH7CommandRecipes.liveView(start: false), GH7FlowPlaybackCommand.monitorOff,
            try GH7FlowPlaybackCommand.playStart(clip)
        ])

        wire.requests.removeAll()
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.audio, GH7FlowPlaybackCommand.video])
        XCTAssertEqual(wire.waits, [0.04])
        XCTAssertEqual(engine.state, .loading)
        XCTAssertNil(engine.notice)

        wire.requests.removeAll()
        wire.audio = [3840, 4800, 5760].map(pcm)
        wire.video = [try jpeg(width: 32, pts: 4500)]
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [
            GH7FlowPlaybackCommand.audio, GH7FlowPlaybackCommand.audio,
            GH7FlowPlaybackCommand.audio, GH7FlowPlaybackCommand.video
        ])
        XCTAssertEqual(audio.received.map(\.pts), [3840, 4800, 5760])
        XCTAssertEqual(audio.received.first?.left.first, 0.5)
        XCTAssertEqual(audio.received.first?.right.first, -0.5)
        XCTAssertNotNil(engine.meter)
        XCTAssertEqual(engine.state, .playing)
        XCTAssertEqual(engine.frame?.width, 32)

        wire.requests.removeAll()
        audio.bufferedSeconds = 0.251
        wire.audio = [pcm(6720)]
        wire.video = [try jpeg(width: 48, pts: 8400)]
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.video])
        XCTAssertEqual(wire.audio.count, 1)
        XCTAssertEqual(engine.frame?.width, 32)
        audio.masterPTS = 6800
        try await step(engine, wire)
        XCTAssertEqual(engine.frame?.width, 48)
        XCTAssertEqual(engine.positionSeconds, Double(6800 - 3840) / 45_000, accuracy: 0.0001)

        wire.requests.removeAll()
        engine.togglePlay()
        try await step(engine, wire)
        XCTAssertEqual(engine.state, .paused)
        XCTAssertNil(audio.masterPTS)
        XCTAssertNil(engine.meter)
        engine.togglePlay()
        try await step(engine, wire)
        XCTAssertEqual(engine.state, .playing)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.playPause, GH7FlowPlaybackCommand.playResume])

        wire.requests.removeAll()
        engine.drag(to: 0.67)
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [try GH7FlowPlaybackCommand.moveDrag(67), GH7FlowPlaybackCommand.video])
        engine.drag(to: 0.88)
        try await step(engine, wire)
        XCTAssertEqual(wire.requests.count, 2)
        wire.time += 0.12
        try await step(engine, wire)
        XCTAssertEqual(wire.requests.suffix(2), [try GH7FlowPlaybackCommand.moveDrag(88), GH7FlowPlaybackCommand.video])

        engine.seek(to: 0.5)
        try await step(engine, wire)
        XCTAssertEqual(wire.requests.last, GH7FlowPlaybackCommand.moveDrop(36))
        XCTAssertEqual(engine.positionSeconds, 3600.0 / 2397, accuracy: 0.0001)
        wire.audio = [pcm(1000)]
        wire.video = [try jpeg(width: 64, pts: 1000)]
        try await step(engine, wire)
        XCTAssertEqual(engine.frame?.width, 64)
        XCTAssertEqual(engine.positionSeconds, 3600.0 / 2397, accuracy: 0.0001)

        wire.trace.removeAll()
        wire.endResponses = [0x2006]
        engine.close()
        try await step(engine, wire)
        XCTAssertEqual(wire.trace, [
            .command(GH7FlowPlaybackCommand.playEnd), .command(GH7FlowPlaybackCommand.playResume), .wait(0.080),
            .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120),
            .command(GH7CommandRecipes.liveView(start: true)), .command(GH7FlowPlaybackCommand.monitorOn)
        ])
        XCTAssertFalse(engine.isEngaged)
        XCTAssertEqual(engine.state, .idle)
        XCTAssertNil(engine.frame)
        XCTAssertNil(engine.notice)
    }

    func testLoadingPlayingAndEndedCloseWithDirectPlayEndBeforeResumingLiveView() async throws {
        for state in [GH7FlowPlayback.State.loading, .playing, .ended] {
            let wire = Wire()
            let engine = try await startPlayback(in: state, on: wire)
            wire.trace.removeAll()
            engine.close()
            try await step(engine, wire)
            XCTAssertEqual(wire.trace, [
                .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120),
                .command(GH7CommandRecipes.liveView(start: true)), .command(GH7FlowPlaybackCommand.monitorOn)
            ], "Unexpected close sequence in \(state)")
            XCTAssertEqual(engine.state, .idle)
            XCTAssertFalse(engine.isEngaged)
        }
    }

    func testPausedCloseResumesAndSettlesBeforePlayEnd() async throws {
        let wire = Wire()
        let engine = try await startPlayback(in: .paused, on: wire)
        wire.trace.removeAll()
        engine.close()
        try await step(engine, wire)
        XCTAssertEqual(wire.trace, [
            .command(GH7FlowPlaybackCommand.playResume), .wait(0.080),
            .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120),
            .command(GH7CommandRecipes.liveView(start: true)), .command(GH7FlowPlaybackCommand.monitorOn)
        ])
        XCTAssertEqual(engine.state, .idle)
        XCTAssertFalse(engine.isEngaged)
    }

    func testBusyPlayEndRecoveryUsesOneResumeAndAtMostThreeEndAttempts() async throws {
        let wire = Wire()
        let engine = try await startPlayback(in: .playing, on: wire)
        wire.endResponses = [0x2019, 0x2019]
        wire.trace.removeAll()
        engine.close()
        try await step(engine, wire)
        XCTAssertEqual(wire.trace, [
            .command(GH7FlowPlaybackCommand.playEnd), .command(GH7FlowPlaybackCommand.playResume), .wait(0.080),
            .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120),
            .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120),
            .command(GH7CommandRecipes.liveView(start: true)), .command(GH7FlowPlaybackCommand.monitorOn)
        ])
        XCTAssertEqual(engine.state, .idle)
        XCTAssertNil(engine.notice)
    }

    func testExhaustedPlayEndRetriesLeavePlaybackEngagedWithoutStartingLiveView() async throws {
        let wire = Wire()
        let engine = try await startPlayback(in: .playing, on: wire)
        wire.endResponses = [0x2019, 0x2019, 0x2019]
        wire.trace.removeAll()
        engine.close()
        try await step(engine, wire)
        XCTAssertEqual(wire.trace, [
            .command(GH7FlowPlaybackCommand.playEnd), .command(GH7FlowPlaybackCommand.playResume), .wait(0.080),
            .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120), .command(GH7FlowPlaybackCommand.playEnd)
        ])
        XCTAssertTrue(engine.isEngaged)
        XCTAssertNotNil(engine.notice)
    }

    func testShutdownUsesPlaybackStateForTeardownWithoutTurningLiveViewBackOn() async throws {
        for state in [GH7FlowPlayback.State.loading, .playing, .paused, .ended] {
            let wire = Wire()
            let engine = try await startPlayback(in: state, on: wire)
            wire.trace.removeAll()
            try await engine.shutdown(send: { try wire.send($0) }, sleep: { wire.wait($0) })
            XCTAssertEqual(wire.trace, state == .paused ? [
                .command(GH7FlowPlaybackCommand.playResume), .wait(0.080), .command(GH7FlowPlaybackCommand.playEnd)
            ] : [.command(GH7FlowPlaybackCommand.playEnd)], "Unexpected shutdown sequence in \(state)")
            XCTAssertEqual(engine.state, .idle)
            XCTAssertFalse(engine.isEngaged)
        }

        let wire = Wire()
        let engine = try await startPlayback(in: .playing, on: wire)
        wire.endResponses = [0x2019, 0x2019]
        wire.trace.removeAll()
        try await engine.shutdown(send: { try wire.send($0) }, sleep: { wire.wait($0) })
        XCTAssertEqual(wire.trace, [
            .command(GH7FlowPlaybackCommand.playEnd), .command(GH7FlowPlaybackCommand.playResume), .wait(0.080),
            .command(GH7FlowPlaybackCommand.playEnd), .wait(0.120), .command(GH7FlowPlaybackCommand.playEnd)
        ])
        XCTAssertEqual(engine.state, .idle)
    }

    func testMissingClipRestoresLiveViewWithoutAttemptingToStopPlayback() async throws {
        let wire = Wire()
        wire.startResponse = 0x2009
        let engine = GH7FlowPlayback(makeAudio: { XCTFail("Missing clip must not create audio"); return AudioOutput() },
                                     uptime: { wire.time })
        engine.open(clip)
        try await step(engine, wire)
        XCTAssertNotNil(engine.notice)
        wire.requests.removeAll()
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7CommandRecipes.liveView(start: true), GH7FlowPlaybackCommand.monitorOn])
        XCTAssertFalse(engine.isEngaged)
        XCTAssertEqual(engine.state, .idle)
        XCTAssertNotNil(engine.notice)
    }

    func testVideoFramesAndPositionAdvanceBeforeAudioBecomesAvailable() async throws {
        let wire = Wire()
        let engine = GH7FlowPlayback(makeAudio: {
            XCTFail("Busy audio replies must not construct an audio output")
            return AudioOutput()
        }, uptime: { wire.time })
        engine.open(clip)
        try await step(engine, wire)
        wire.video = [try jpeg(width: 32, pts: 9000), try jpeg(width: 48, pts: 10877)]

        try await step(engine, wire)
        XCTAssertEqual(engine.state, .playing)
        XCTAssertEqual(engine.frame?.width, 32)
        XCTAssertEqual(engine.positionSeconds, 0)

        try await step(engine, wire)
        XCTAssertEqual(engine.frame?.width, 48)
        XCTAssertEqual(engine.positionSeconds, 1877.0 / 45_000, accuracy: 0.0001)
        XCTAssertNil(engine.meter)
    }

    func testPausedSeekRetriesBusyVideoAndShowsNewFrameWithoutResuming() async throws {
        let wire = Wire()
        let engine = GH7FlowPlayback(makeAudio: { AudioOutput() }, uptime: { wire.time })
        engine.open(clip)
        try await step(engine, wire)
        wire.video = [try jpeg(width: 32, pts: 9000)]
        try await step(engine, wire)
        XCTAssertEqual(engine.frame?.width, 32)

        engine.togglePlay()
        try await step(engine, wire)
        wire.requests.removeAll()
        engine.seek(to: 1)
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.moveDrop(71)])
        XCTAssertEqual(engine.state, .paused)
        XCTAssertEqual(engine.positionSeconds, 7100.0 / 2397, accuracy: 0.0001)

        wire.requests.removeAll()
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.video])
        XCTAssertEqual(wire.waits, [0.04])
        XCTAssertEqual(engine.state, .paused)
        XCTAssertEqual(engine.frame?.width, 32)

        wire.video = [try jpeg(width: 64, pts: 4500)]
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.video, GH7FlowPlaybackCommand.video])
        XCTAssertEqual(engine.frame?.width, 64)
        XCTAssertEqual(engine.state, .paused)
        XCTAssertEqual(engine.positionSeconds, 7100.0 / 2397, accuracy: 0.0001)
    }

    func testRecordingPosterUpgradesOnFirstHDPlaybackFrameWithoutExtraCommands() async throws {
        let wire = Wire()
        let clip = self.clip
        let engine = GH7FlowPlayback(legacyLibraryDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString), makeAudio: { AudioOutput() }, uptime: { wire.time })
        engine.beginSession()
        let liveImage = try image(width: 640, height: 480)
        engine.ingest(clip, thumbnail: liveImage)
        let preview = try XCTUnwrap(engine.thumbnails[clip.id])
        XCTAssertEqual(preview.width, 480)
        XCTAssertEqual(preview.height, 270)
        let smaller = try XCTUnwrap(GH7FlowPlayback.makePosterThumbnail(from: liveImage, maxWidth: 333))
        XCTAssertEqual(smaller.width, 320)
        XCTAssertEqual(smaller.height, 180)
        XCTAssertLessThanOrEqual(preview.bytesPerRow * preview.height, 520_000)

        engine.open(clip)
        try await step(engine, wire)
        wire.requests.removeAll()
        wire.video = [try jpeg(width: 1280, height: 720, pts: 9000), try jpeg(width: 1280, height: 720, pts: 10877)]
        try await step(engine, wire)
        XCTAssertEqual(wire.requests, [GH7FlowPlaybackCommand.audio, GH7FlowPlaybackCommand.video])
        let upgraded = try XCTUnwrap(engine.thumbnails[clip.id])
        XCTAssertFalse(upgraded === preview)
        XCTAssertEqual(upgraded.width, 480)
        XCTAssertEqual(upgraded.height, 270)
        try await step(engine, wire)
        engine.ingest(clip, thumbnail: liveImage)
        XCTAssertTrue(engine.thumbnails[clip.id] === upgraded)

        engine.close()
        try await step(engine, wire)
        XCTAssertEqual(engine.state, .idle)
        XCTAssertEqual(engine.clips, [clip])
        XCTAssertTrue(engine.thumbnails[clip.id] === upgraded)
        engine.remove(clip)
        XCTAssertNil(engine.thumbnails[clip.id])
        engine.ingest(clip, thumbnail: liveImage)
        XCTAssertFalse(engine.thumbnails[clip.id] === upgraded)
        try await engine.shutdown(send: { try wire.send($0) }, sleep: { wire.wait($0) })
        XCTAssertTrue(engine.clips.isEmpty)
        XCTAssertTrue(engine.thumbnails.isEmpty)
        XCTAssertNil(engine.latestRecorded)
        XCTAssertNil(engine.notice)
    }

    private var clip: GH7FlowClipRecord {
        GH7FlowClipRecord(handle: 0x6300801a, videoName: "A005C026_261201_I405.MOV",
                          globalClipID: String(repeating: "A0", count: 32), resolutionCode: 4,
                          scanFPSx100: 2397, timeCode: GH7FlowTimeCode(hour: 0, minute: 0, second: 0, frame: 0),
                          audioSampleRate: 48000, audioChannels: 2, audioBitDepth: 24, totalFrames: 72, audioType: 1)
    }

    private func step(_ engine: GH7FlowPlayback, _ wire: Wire) async throws {
        let ran = try await engine.service(send: { try wire.send($0) }, sleep: { wire.wait($0) })
        XCTAssertTrue(ran)
    }

    private func startPlayback(in state: GH7FlowPlayback.State, on wire: Wire) async throws -> GH7FlowPlayback {
        let engine = GH7FlowPlayback(makeAudio: { AudioOutput() }, uptime: { wire.time })
        engine.open(clip)
        try await step(engine, wire)
        if state != .loading {
            wire.video = [try jpeg(width: 32, pts: 9000)]
            try await step(engine, wire)
        }
        if state == .paused {
            engine.togglePlay()
            try await step(engine, wire)
        }
        if state == .ended {
            try await step(engine, wire)
            wire.time += 0.71
            try await step(engine, wire)
        }
        XCTAssertEqual(engine.state, state)
        return engine
    }

    private func pcm(_ pts: UInt64) -> Data {
        var data = Data()
        PTPCodec.append(UInt16(2), to: &data)
        PTPCodec.append(UInt32(48000), to: &data)
        PTPCodec.append(UInt16(24), to: &data)
        appendTime(pts, to: &data)
        PTPCodec.append(UInt32(8192), to: &data)
        for _ in 0..<1024 {
            PTPCodec.append(UInt32(0x40000000), to: &data)
            PTPCodec.append(UInt32(0xc0000000), to: &data)
        }
        return data
    }

    private func image(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.7, green: 0.3, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func jpeg(width: Int, height: Int = 18, pts: UInt64) throws -> Data {
        let image = try image(width: width, height: height)
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let offset: UInt32 = 0x74
        var data = try PTPCodec.tlv(tag: 0x17000001, value: word(offset))
        data.append(try PTPCodec.tlv(tag: 0x17000002, value: word(UInt32(jpeg.length))))
        var ptsData = word(0)
        appendTime(pts, to: &ptsData)
        data.append(try PTPCodec.tlv(tag: 0x17000007, value: ptsData))
        data.append(Data(repeating: 0, count: Int(offset) - data.count))
        data.append(jpeg as Data)
        return data
    }

    private func word(_ value: UInt32) -> Data {
        var data = Data()
        PTPCodec.append(value, to: &data)
        return data
    }

    private func appendTime(_ value: UInt64, to data: inout Data) {
        PTPCodec.append(UInt32(truncatingIfNeeded: value), to: &data)
        PTPCodec.append(UInt32(truncatingIfNeeded: value >> 32), to: &data)
    }

    private final class Wire {
        enum Event: Equatable {
            case command(GH7CommandRecipe)
            case wait(Double)
        }

        var time = 1.0
        var requests: [GH7CommandRecipe] = []
        var waits: [Double] = []
        var trace: [Event] = []
        var audio: [Data] = []
        var video: [Data] = []
        var startResponse: UInt16?
        var endResponses: [UInt16] = []

        func send(_ recipe: GH7CommandRecipe) throws -> Data {
            requests.append(recipe)
            trace.append(.command(recipe))
            switch recipe.opcode {
            case 0x9905:
                XCTAssertTrue(GH7FlowPlaybackCommand.validate(recipe))
                if recipe.parameters == [0x52000011], let startResponse { throw GH7CameraError.responseCode(startResponse) }
                if recipe == GH7FlowPlaybackCommand.playEnd, !endResponses.isEmpty {
                    throw GH7CameraError.responseCode(endResponses.removeFirst())
                }
            case 0x9906:
                guard !video.isEmpty else { throw GH7CameraError.responseCode(0x2019) }
                return video.removeFirst()
            case 0x9907:
                guard !audio.isEmpty else { throw GH7CameraError.responseCode(0x2019) }
                return audio.removeFirst()
            default: break
            }
            return Data()
        }

        func wait(_ duration: Double) {
            waits.append(duration)
            trace.append(.wait(duration))
            time += duration
        }
    }

    private final class AudioOutput: GH7FlowAudioOutput {
        var masterPTS: UInt64?
        var bufferedSeconds = 0.0
        var volume: Float = 1
        var muted = false
        var received: [GH7FlowAudioPacket] = []

        func enqueue(_ packet: GH7FlowAudioPacket) {
            masterPTS = masterPTS ?? packet.pts
            received.append(packet)
        }

        func reset() {
            masterPTS = nil
            bufferedSeconds = 0
        }
    }
}
