import AVFoundation
import XCTest
@testable import GH7ControlPresentation

final class CinemaScreeningLifecycleTests: XCTestCase {
    func testExporterReplacesSameNameAndPreservesDestinationWhenStagingFails() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.mov")
        let destination = directory.appendingPathComponent("export.mov")
        let clip = Data("new clip".utf8)
        try clip.write(to: source)
        try Data("previous export".utf8).write(to: destination)
        try CinemaOriginalExport.save(source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), clip)
        XCTAssertEqual(try Data(contentsOf: source), clip)
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try CinemaOriginalExport.save(source, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), clip)
    }

    @MainActor func testObserverExistsOnlyWithItemAndIsRemovedOnClearAndRelease() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: source) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let audio = try AVAudioFile(forWriting: source, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800))
        buffer.frameLength = 800
        let channel = try XCTUnwrap(buffer.floatChannelData?.pointee)
        channel.update(repeating: 0, count: Int(buffer.frameLength))
        try audio.write(from: buffer)

        let player = AVPlayer()
        player.isMuted = true
        var removals = 0
        var screening: CinemaScreeningPlayer? = .init(player: player, removeObserver: { player, token in
            removals += 1
            player.removeTimeObserver(token)
        })
        XCTAssertFalse(try XCTUnwrap(screening).hasTimeObserver)
        XCTAssertEqual(removals, 0)
        screening?.load(source)
        XCTAssertTrue(try XCTUnwrap(screening).hasTimeObserver)
        screening?.load(source)
        XCTAssertEqual(removals, 0)
        screening?.load(nil)
        XCTAssertFalse(try XCTUnwrap(screening).hasTimeObserver)
        XCTAssertNil(player.currentItem)
        XCTAssertEqual(removals, 1)
        screening?.load(source)
        XCTAssertTrue(try XCTUnwrap(screening).hasTimeObserver)
        weak var released = screening
        screening = nil
        XCTAssertNil(released)
        XCTAssertEqual(removals, 2)
    }
}
