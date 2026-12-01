import AVFoundation
import CoreGraphics
import XCTest
@testable import GH7ControlPresentation

final class CinemaScreeningChannelTests: XCTestCase {
    func testChannelStatusFollowsActualFlowAndCanRepresentTransitions() {
        XCTAssertEqual(CinemaScreeningChannel.takes.status(connected: true, cardPaused: false, changing: false), "实时图传保持中")
        XCTAssertEqual(CinemaScreeningChannel.card.status(connected: true, cardPaused: false, changing: true), "正在暂停图传")
        XCTAssertEqual(CinemaScreeningChannel.card.status(connected: true, cardPaused: true, changing: false), "图传已暂停 · 卡内读取通道")
        XCTAssertEqual(CinemaScreeningChannel.takes.status(connected: true, cardPaused: false, changing: true), "正在恢复实时图传")
        XCTAssertEqual(CinemaScreeningChannel.card.status(connected: false, cardPaused: false, changing: false), "相机未连接")
    }
}

@MainActor final class CinemaProxyRecorderTests: XCTestCase {
    func testWriterFinishesPlayable720pClipAndPrunesOldestTake() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorder = CinemaProxyRecorder(cacheRoot: folder, capacity: 1)
        let context = try XCTUnwrap(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.35, green: 0.22, blue: 0.08, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        let image = try XCTUnwrap(context.makeImage())

        for number in 1...2 {
            recorder.observeRecording(Date(timeIntervalSince1970: Double(number)))
            try await Task.sleep(for: .milliseconds(100))
            for index in 0..<12 {
                recorder.append(image, uptime: Double(index) / 30)
                try await Task.sleep(for: .milliseconds(34))
            }
            recorder.observeRecording(nil)
            let end = ContinuousClock.now.advanced(by: .seconds(6))
            while recorder.takes.first?.takeNumber != number && recorder.error == nil && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(recorder.error)
            let take = try XCTUnwrap(recorder.takes.first)
            XCTAssertEqual(take.takeNumber, number)
            XCTAssertGreaterThan(take.duration, 0.1)
            XCTAssertLessThanOrEqual(take.duration, 0.4 + 0.001)
            let asset = AVURLAsset(url: take.fileURL)
            let duration = try await asset.load(.duration)
            XCTAssertEqual(duration.seconds, take.duration, accuracy: 1.0 / 30)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let format = try await track.load(.naturalSize)
            let descriptions = try await track.load(.formatDescriptions)
            XCTAssertEqual(format, CGSize(width: 1280, height: 720))
            XCTAssertEqual(CMFormatDescriptionGetMediaSubType(try XCTUnwrap(descriptions.first)), kCMVideoCodecType_H264)
            recorder.toggleStar(take.id)
            XCTAssertTrue(recorder.takes[0].starred)
        }
        XCTAssertEqual(recorder.takes.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mp4") }.count, 1)
    }
}

extension CinemaProxyRecorderTests {
    func testExplicitClearRemovesOnlyOwnedFilesAndCustomPathSkipsAutomaticCleanup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = folder.appendingPathComponent("GH7Proxy-\(UUID()).mp4")
        let unrelated = folder.appendingPathComponent("evidence.mp4")
        let linked = folder.appendingPathComponent("GH7Proxy-\(UUID()).mp4")
        try Data([0, 1, 2]).write(to: clip)
        try Data([3, 4]).write(to: unrelated)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: unrelated)
        let recorder = CinemaProxyRecorder(cacheRoot: folder)
        recorder.clearOnExit()
        XCTAssertEqual(recorder.totalBytes, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clip.path))
        recorder.clearAllClips()
        XCTAssertEqual(recorder.totalBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.path))
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([3, 4]))
        XCTAssertEqual(try Data(contentsOf: linked), Data([3, 4]))
    }

    func testColdAndOfflineWakePolicyNeverAcquireDisplayActivity() {
        let lock = CinemaDisplayWakeLock()
        lock.update(CinemaDisplayWakeLock.shouldHold(live: true, streaming: false, recording: false,
                                                      transmitting: false, closing: false))
        lock.update(CinemaDisplayWakeLock.shouldHold(live: false, streaming: true, recording: true,
                                                      transmitting: true, closing: false))
        XCTAssertEqual(CinemaDisplayWakeLock.activeCount, 0)
        XCTAssertTrue(CinemaDisplayWakeLock.shouldHold(live: true, streaming: true, recording: false,
                                                       transmitting: false, closing: false))
        XCTAssertFalse(CinemaDisplayWakeLock.shouldHold(live: true, streaming: true, recording: true,
                                                        transmitting: true, closing: true))
    }
}
