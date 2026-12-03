import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import GH7MacControlKit

private actor StreamingCardFixture {
    struct Read: Equatable {
        let handle: UInt32
        let offset: UInt64
        let length: Int
    }

    var calls: [Read] = []
    var cancelled = 0
    let contents: Data?
    let hold: Bool

    init(contents: Data? = nil, hold: Bool = false) {
        self.contents = contents
        self.hold = hold
    }

    func fetch(_ handle: UInt32, _ offset: UInt64, _ length: Int) async throws -> Data {
        calls.append(Read(handle: handle, offset: offset, length: length))
        if hold {
            do { try await Task.sleep(for: .seconds(30)) }
            catch { cancelled += 1; throw error }
        }
        if let contents { return Data(contents.dropFirst(Int(offset)).prefix(length)) }
        return Data(repeating: UInt8(truncatingIfNeeded: offset / UInt64(GH7CardPartialChunkCache.blockBytes)),
                    count: length)
    }
}

@MainActor private final class StreamingLoadingRequest: GH7CardLoadingRequest {
    let range: GH7CardLoadingRange?
    var information: GH7CardAssetInformation?
    var bytes = Data()
    var chunks: [Int] = []
    var completion: Result<Void, Error>?

    init(range: GH7CardLoadingRange? = nil) { self.range = range }

    func provide(_ information: GH7CardAssetInformation) { self.information = information }
    func respond(with data: Data) { chunks.append(data.count); bytes.append(data) }
    func finish(_ error: Error?) { completion = error.map(Result.failure) ?? .success(()) }
}

final class GH7CardStreamingPlaybackTests: XCTestCase {
    private let block = GH7CardPartialChunkCache.blockBytes

    func testChunkCacheAlignsCrossBlockReadsAndEvictsLeastRecentlyUsed() async throws {
        let camera = StreamingCardFixture()
        let cache = GH7CardPartialChunkCache(capacityBytes: block * 2)
        func read(_ handle: UInt32 = 21, _ offset: Int, _ length: Int) async throws -> Data {
            try await cache.read(handle: handle, offset: UInt64(offset), length: length, size: UInt64(block * 3)) {
                try await camera.fetch($0, $1, $2)
            }
        }
        let crossed = try await read(21, block - 3, 7)
        XCTAssertEqual(crossed, Data([0, 0, 0, 1, 1, 1, 1]))
        _ = try await read(21, 20, 5)
        _ = try await read(21, block * 2 + 12, 4)
        let retained = await cache.bytesStored
        XCTAssertEqual(retained, block * 2)
        _ = try await read(21, block + 20, 5)
        let offsets = await camera.calls.map(\.offset)
        XCTAssertEqual(offsets, [0, UInt64(block), UInt64(block * 2), UInt64(block)])
        _ = try await read(22, 0, 5)
        await cache.clear(handle: 21)
        let remaining = await cache.bytesStored
        XCTAssertEqual(remaining, block)
        await cache.clear()
        let empty = await cache.bytesStored
        XCTAssertEqual(empty, 0)
    }

    func testDefaultChunkCacheIsBoundedAndDoesNotReReadCachedHead() async throws {
        let cache = GH7CardPartialChunkCache()
        let camera = StreamingCardFixture()
        let capacity = GH7CardPartialChunkCache.capacityBytes
        for i in 0...capacity / block {
            _ = try await cache.read(handle: 21, offset: UInt64(i * block), length: 1, size: UInt64(capacity + block)) {
                try await camera.fetch($0, $1, $2)
            }
        }
        let stored = await cache.bytesStored
        XCTAssertEqual(stored, capacity)
        let reads = await camera.calls.count
        _ = try await cache.read(handle: 21, offset: UInt64(block), length: 10, size: UInt64(capacity + block)) {
            try await camera.fetch($0, $1, $2)
        }
        let cachedReads = await camera.calls.count
        XCTAssertEqual(cachedReads, reads)
    }

    @MainActor func testLoaderReportsMP4AndMOVMetadataAndReadsHeadTailAndAllDataIncrementally() async throws {
        let contents = Data((0..<(block * 2 + 128)).map { UInt8(truncatingIfNeeded: $0) })
        for (name, type) in [("Card clip #1.mp4", UTType.mpeg4Movie), ("卡内片段.MOV", UTType.quickTimeMovie)] {
            let camera = StreamingCardFixture(contents: contents)
            let object = movie(name, size: UInt64(contents.count))
            let loader = try GH7CardAVAssetLoader(object: object) { try await camera.fetch($0, $1, $2) }
            defer { loader.cancel() }
            let asset = loader.makeAsset()
            XCTAssertEqual(asset.url.scheme, "gh7card")
            XCTAssertEqual(asset.url.lastPathComponent, name)
            let head = StreamingLoadingRequest(range: .init(requestedOffset: 0, currentOffset: 0,
                                                              requestedLength: 16, allToEnd: false))
            XCTAssertTrue(loader.start(head, id: ObjectIdentifier(head)))
            try await waitForCardTest { head.completion != nil }
            try XCTUnwrap(head.completion).get()
            XCTAssertEqual(head.information, .init(contentLength: Int64(contents.count), contentType: type.identifier))
            XCTAssertEqual(head.bytes, Data(contents.prefix(16)))

            let offset = contents.count - 24
            let tail = StreamingLoadingRequest(range: .init(requestedOffset: Int64(offset), currentOffset: Int64(offset + 3),
                                                              requestedLength: 24, allToEnd: false))
            XCTAssertTrue(loader.start(tail, id: ObjectIdentifier(tail)))
            try await waitForCardTest { tail.completion != nil }
            try XCTUnwrap(tail.completion).get()
            XCTAssertEqual(tail.bytes, Data(contents.suffix(21)))

            let crossing = StreamingLoadingRequest(range: .init(requestedOffset: Int64(block - 8), currentOffset: 0,
                                                                  requestedLength: 0, allToEnd: true))
            XCTAssertTrue(loader.start(crossing, id: ObjectIdentifier(crossing)))
            try await waitForCardTest { crossing.completion != nil }
            try XCTUnwrap(crossing.completion).get()
            XCTAssertEqual(crossing.bytes, Data(contents.dropFirst(block - 8)))
            XCTAssertEqual(crossing.chunks, [8, block, 128])
            let offsets = await camera.calls.map(\.offset)
            XCTAssertEqual(offsets, [0, UInt64(block * 2), UInt64(block)])
        }
    }

    @MainActor func testRealAVFoundationLoadsQuickTimeThroughCustomScheme() async throws {
        let data = try await makeOfflineQuickTimeClip()
        let card = StreamingCardFixture(contents: data)
        let loader = try GH7CardAVAssetLoader(object: movie("Capture.MOV", size: UInt64(data.count))) {
            try await card.fetch($0, $1, $2)
        }
        let asset = loader.makeAsset()
        let generator = AVAssetImageGenerator(asset: asset)
        var loaded: Result<(CMTime, CGImage), Error>?
        let loading = Task {
            do {
                let duration = try await asset.load(.duration)
                let frame = try await generator.image(at: CMTime(value: 3, timescale: 24))
                loaded = .success((duration, frame.image))
            } catch { loaded = .failure(error) }
        }
        defer { loading.cancel(); generator.cancelAllCGImageGeneration(); loader.cancel(); asset.cancelLoading() }
        try await waitForCardTest { loaded != nil }
        let (duration, decoded) = try XCTUnwrap(loaded).get()
        XCTAssertGreaterThan(duration.seconds, 0)
        XCTAssertEqual(decoded.width, 64)
        XCTAssertEqual(decoded.height, 64)
        let reads = await card.calls
        XCTAssertFalse(reads.isEmpty)
        XCTAssertTrue(reads.allSatisfy { $0.handle == 21 })
    }

    @MainActor func testLoaderCancellationCancelsLastOutstandingReadAndNeverResponds() async throws {
        let camera = StreamingCardFixture(hold: true)
        let loader = try GH7CardAVAssetLoader(object: movie("clip.MOV", size: UInt64(block))) {
            try await camera.fetch($0, $1, $2)
        }
        defer { loader.cancel() }
        let wanted = GH7CardLoadingRange(requestedOffset: 0, currentOffset: 0, requestedLength: 256, allToEnd: false)
        let first = StreamingLoadingRequest(range: wanted)
        let latest = StreamingLoadingRequest(range: wanted)
        loader.start(first, id: ObjectIdentifier(first))
        loader.start(latest, id: ObjectIdentifier(latest))
        try await waitForCardTest { await camera.calls.count == 1 && latest.information != nil }
        loader.cancelRequest(ObjectIdentifier(first))
        XCTAssertNil(first.completion)
        loader.cancelRequest(ObjectIdentifier(latest))
        try await waitForCardTest { await camera.cancelled == 1 }
        let reads = await camera.calls.count
        XCTAssertEqual(reads, 1)
        XCTAssertNil(latest.completion)
        XCTAssertTrue(first.bytes.isEmpty && latest.bytes.isEmpty)
        loader.cancel()
        XCTAssertFalse(loader.start(first, id: ObjectIdentifier(first)))
    }

    @MainActor func testUnsupportedLengthFailsWithAnExportFallback() {
        let fetch: GH7CardPartialChunkCache.Fetch = { _, _, _ in
            XCTFail("unsupported sizes must not reach the transport")
            return Data()
        }
        for size: UInt64? in [nil, UInt64(UInt32.max) + 2] {
            XCTAssertThrowsError(try GH7CardAVAssetLoader(object: movie("clip.MOV", size: size), fetch: fetch)) {
                XCTAssertTrue($0.localizedDescription.contains("导出原片"))
            }
        }
    }

    func testRAWExtractorSkipsThumbnailAndChoosesLargestValidEmbeddedJPEG() throws {
        let thumb = try streamingJPEG(width: 160, height: 120)
        let good = try streamingJPEG(width: 1280, height: 720)
        let largest = try streamingJPEG(width: 1920, height: 1080)
        // Also put an EXIF-sized JPEG inside an APP marker to exercise length-aware scanning.
        let count = thumb.count + 2
        let appMarker = Data([0xff, 0xe1, UInt8(count >> 8), UInt8(count & 0xff)]) + thumb
        let nested = Data(largest.prefix(2)) + appMarker + largest.dropFirst(2)
        var raw = Data([0x49, 0x49, 0x55, 0])
        raw.append(thumb)
        raw.append(Data(repeating: 0, count: 71))
        raw.append(good)
        raw.append(nested)
        raw.append(largest.dropLast(12))
        let image = try XCTUnwrap(GH7CardPreviewExtractor.embeddedPreview(in: raw))
        XCTAssertEqual(image.width, 1920)
        XCTAssertEqual(image.height, 1080)
        XCTAssertNil(GH7CardPreviewExtractor.embeddedPreview(in: thumb))
        XCTAssertNil(GH7CardPreviewExtractor.embeddedPreview(in: Data(largest.dropLast(12))))
    }

    private func movie(_ name: String, size: UInt64?) -> GH7CardMediaObject {
        .init(handle: 21, storageID: 0x10001, kind: .movie, filename: name, byteCount: size,
              thumbnailBytes: 0, width: 1920, height: 1080, captureDate: "")
    }
}

@MainActor final class GH7CardStreamingSessionTests: XCTestCase {
    func testPartialReadUsesExactPTPParametersAndRejectsWideOffsets() async throws {
        let mock = SessionMock()
        try await withBrowse(mock) { session in
            let before = mock.calls.count
            let result = try await session.readCardPartial(handle: 21, offset: 123, length: 349)
            XCTAssertEqual(result, Data(repeating: 0x41, count: 349))
            let large = try await session.readCardPartial(handle: 21, offset: 512, length: 1_200_000)
            XCTAssertEqual(large.count, 1_048_576)
            do {
                _ = try await session.readCardPartial(handle: 21, offset: UInt64(UInt32.max) + 1, length: 1024)
                XCTFail("Expected offset error")
            } catch let error as GH7CardStreamingError {
                guard case .offsetTooLarge = error else { return XCTFail("Unexpected offset error: \(error)") }
                XCTAssertEqual(error.localizedDescription, "这段视频太大，请导出原片后播放。")
            }
            let reads = mock.calls.dropFirst(before).map(\.request)
            XCTAssertEqual(reads.map(\.opcode), [0x101b, 0x101b])
            XCTAssertEqual(reads.map(\.parameters), [[21, 123, 349], [21, 512, 1_048_576]])
            XCTAssertTrue(reads.allSatisfy { $0.isReadOnly && $0.outData == nil })
            XCTAssertTrue(session.cachedCardFiles.isEmpty)
            XCTAssertEqual(mock.maximumOutstanding, 1)
        }
    }

    func testExitCancelsActiveReadImmediatelyAndRestartsPreviewOnlyAfterDraining() async throws {
        let mock = SessionMock()
        try await withBrowse(mock) { session in
            mock.holdCardBlock = true
            let reading = Task { try await session.readCardPartial(handle: 21, offset: 100, length: 200) }
            try await waitForCardTest { mock.heldCardBlock != nil }
            let boundary = mock.calls.count
            session.exitCardBrowse()
            do { _ = try await reading.value; XCTFail("Old read completed") }
            catch is CancellationError {}
            XCTAssertEqual(mock.outstanding, 1)
            XCTAssertEqual(mock.calls.count, boundary)
            release(mock)
            try await waitForCardTest { mock.calls.dropFirst(boundary).contains { $0.request.opcode == 0x9706 } }
            XCTAssertEqual(mock.calls.dropFirst(boundary).first?.request.parameters, [0x0d000010])
            XCTAssertFalse(mock.calls.dropFirst(boundary).contains { $0.request.opcode == 0x101b })
            XCTAssertEqual(mock.maximumOutstanding, 1)
        }
    }

    func testStorageAndAssetChangesCancelOutstandingReadsBeforeNextObject() async throws {
        for switchStorage in [true, false] {
            let mock = SessionMock()
            try await withBrowse(mock) { session in
                mock.holdCardBlock = true
                let reading = Task { try await session.readCardPartial(handle: 21, offset: 100, length: 200) }
                try await waitForCardTest { mock.heldCardBlock != nil }
                let boundary = mock.calls.count
                if switchStorage { session.selectCardStorage(0x10001) }
                else { session.cancelCardMedia() }
                do { _ = try await reading.value; XCTFail("Old read completed") }
                catch is CancellationError {}
                XCTAssertEqual(mock.calls.count, boundary)
                release(mock)
                if switchStorage { try await waitForCardTest { session.selectedCardStorage == 0x10001 && !session.cardLoading } }
                let result = try await session.readCardPartial(handle: 20, offset: 0, length: 8)
                XCTAssertEqual(result.count, 8)
                XCTAssertEqual(mock.calls.dropFirst(boundary).map(\.request).filter { $0.opcode == 0x101b }
                    .map(\.parameters), [[20, 0, 8]])
                XCTAssertEqual(mock.maximumOutstanding, 1)
            }
        }
    }

    func testRAWPreviewExtendsReadOnlyOnceAndJPGReadsCompleteImageWithoutCachingOriginal() async throws {
        let small = try streamingJPEG(width: 160, height: 120)
        let jpeg = try streamingJPEG(width: 1920, height: 1080)
        for raw in [true, false] {
            let mock = SessionMock()
            mock.cardRAWPhoto = raw
            let front = GH7CardPartialChunkCache.blockBytes * 4
            var file = raw ? Data([0x49, 0x49, 0x55, 0]) + small : Data()
            if raw { file.append(Data(repeating: 0, count: front - file.count - 3)) }
            file.append(jpeg)
            let previewReadEnd = file.count
            if raw { file.append(Data(repeating: 0, count: front * 3)) }
            mock.cardPayloads[20] = file
            try await withBrowse(mock) { session in
                session.loadCardPreview(handle: 20)
                try await waitForCardTest { !session.cardPreviewLoading }
                let snapshot = try XCTUnwrap(session.cardPreviewImage, session.cardMediaError ?? "")
                XCTAssertEqual(snapshot.handle, 20)
                XCTAssertEqual(snapshot.isEmbeddedPreview, raw)
                XCTAssertEqual(snapshot.image.width, 1920)
                XCTAssertTrue(session.cachedCardFiles.isEmpty)
                let reads = mock.calls.map(\.request).filter { $0.opcode == 0x101b }
                XCTAssertEqual(reads.count, raw ? 8 : 1)
                XCTAssertEqual(reads.last?.parameters.last, raw ? UInt32(front / 4) : UInt32(previewReadEnd))
                session.cancelCardPreview()
                XCTAssertNil(session.cardPreviewImage)
            }
        }
    }

    private func withBrowse(_ mock: SessionMock, operation: (GH7MacControlSession) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gh7-streaming-\(UUID())")
        let session = GH7MacControlSession(makeTransport: { mock }, logRoot: { root },
            cardCacheRoot: { root.appendingPathComponent("cache") }, now: { mock.time }, sleep: { await mock.wait($0) })
        defer {
            release(mock)
            session.disconnect()
            try? FileManager.default.removeItem(at: root)
        }
        mock.cardFixture = true
        session.connect()
        try await waitForCardTest { session.phase == .streaming }
        XCTAssertTrue(session.enterCardBrowse())
        try await waitForCardTest { !session.cardLoading && session.cardObjects.count == 2 }
        try await operation(session)
        session.disconnect()
        try await waitForCardTest { session.canExit }
    }

    private func release(_ mock: SessionMock) {
        mock.holdCardBlock = false
        mock.heldCardBlock?.resume()
        mock.heldCardBlock = nil
    }
}

@MainActor private func waitForCardTest(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while !(await condition()) {
        guard ContinuousClock.now < deadline else {
            XCTFail("Card fixture timed out")
            throw CocoaError(.coderValueNotFound)
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

private func streamingJPEG(width: Int, height: Int) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.19, green: 0.53, blue: 0.86, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try XCTUnwrap(context.makeImage())
    let data = NSMutableData()
    let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return data as Data
}


@MainActor private func makeOfflineQuickTimeClip() async throws -> Data {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
    defer { try? FileManager.default.removeItem(at: file) }
    let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
        sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                                      kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let pool = try XCTUnwrap(adaptor.pixelBufferPool)
    var buffer: CVPixelBuffer?
    XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer), kCVReturnSuccess)
    let pixels = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(pixels, [])
    if let base = CVPixelBufferGetBaseAddress(pixels) {
        memset(base, 65, CVPixelBufferGetBytesPerRow(pixels) * CVPixelBufferGetHeight(pixels))
    }
    CVPixelBufferUnlockBaseAddress(pixels, [])
    for frame in 0..<8 {
        try await waitForCardTest { input.isReadyForMoreMediaData }
        XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: 24)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")

    return try Data(contentsOf: file)
}
