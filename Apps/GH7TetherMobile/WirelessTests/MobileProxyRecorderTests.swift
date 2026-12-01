import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import XCTest
@testable import GH7MobileWireless

final class MobileProxyRecorderTests: XCTestCase {
    func testTimelineKeepsChronologicalThirtyFrameGridAcrossGaps() {
        var timeline = MobileProxyTimeline()
        XCTAssertNil(timeline.accept(.nan))
        XCTAssertEqual(timeline.accept(1_000), 0)
        XCTAssertNil(timeline.accept(1_000.001))
        XCTAssertEqual(timeline.accept(1_000 + 1.0 / 30), 1)
        XCTAssertNil(timeline.accept(999.95))
        XCTAssertEqual(timeline.accept(1_001), 30)
        XCTAssertEqual(timeline.lastFrame, 30)
    }

    func testOfflineWriterFinishesPlayableH264AndPersistsThumbnailAndStar() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GH7MobileProxyTest-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let still = try XCTUnwrap(CGContext(data: nil, width: 96, height: 54, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        still.setFillColor(red: 0.2, green: 0.45, blue: 0.8, alpha: 1)
        still.fill(CGRect(x: 0, y: 0, width: 96, height: 54))
        let image = try XCTUnwrap(still.makeImage())
        let writer = MobileProxyClipWriter(root: folder, cameraStart: Date(timeIntervalSince1970: 120),
                                           sourceHeight: 720, format: "4K · 29.97p")
        for index in 0..<8 {
            await writer.submitFixture(image, uptime: Double(index) / 30)
        }
        let completed = try await writer.finish()
        var clip = try XCTUnwrap(completed)
        XCTAssertEqual(clip.metadata.height, 720)
        XCTAssertEqual(clip.metadata.duration, 8.0 / 30.0, accuracy: 0.001)
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: clip.thumbnailURL.path))

        let asset = AVURLAsset(url: clip.movieURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let formats = try await track.load(.formatDescriptions)
        let description = try XCTUnwrap(formats.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(description), kCMVideoCodecType_H264)
        let observed = try await asset.load(.duration)
        XCTAssertEqual(observed.seconds, clip.metadata.duration, accuracy: 0.035)

        clip.metadata.starred = true
        try clip.persist()
        let reloaded = MobileProxyClip.load(in: folder)
        XCTAssertEqual(reloaded, [clip])
    }

    func testFinishingWithoutFramesLeavesNoLibraryEntry() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GH7EmptyProxyTest-\(UUID())", isDirectory: true)
        let writer = MobileProxyClipWriter(root: folder, cameraStart: Date(), sourceHeight: 960, format: nil)
        let result = try await writer.finish()
        XCTAssertNil(result)
        XCTAssertTrue(MobileProxyClip.load(in: folder).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}

extension MobileProxyRecorderTests {
    @MainActor
    func testAutomaticCleanupLeavesCustomStorageUntouchedAndManualPurgeCountsOnlyClips() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GH7ProxyPurgeTest-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID()
        let directory = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let clip = MobileProxyClip(metadata: .init(id: id, cameraStart: Date(), duration: 1,
            width: 1280, height: 720, format: nil), directory: directory)
        try Data(repeating: 0xAA, count: 100).write(to: clip.movieURL)
        try Data(repeating: 0xBB, count: 25).write(to: clip.thumbnailURL)
        try clip.persist()
        let unrelated = folder.appendingPathComponent("preserve.txt")
        try Data("retain".utf8).write(to: unrelated)
        let recorder = MobileProxyRecorder(root: folder)
        recorder.prepareAtLaunch(autoClear: true)
        await recorder.loadLibrary()
        XCTAssertEqual(recorder.clips.map(\.id), [id])
        XCTAssertGreaterThan(recorder.totalBytes, 125)
        recorder.applicationWillTerminate(autoClear: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clip.movieURL.path))
        recorder.clearAllClips()
        XCTAssertTrue(recorder.clips.isEmpty)
        XCTAssertEqual(recorder.totalBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }
}
