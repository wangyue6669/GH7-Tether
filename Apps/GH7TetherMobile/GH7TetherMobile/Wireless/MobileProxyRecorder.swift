import AVFoundation
import Combine
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

struct MobileProxyClip: Equatable, Identifiable, Sendable {
    struct Metadata: Codable, Equatable, Sendable {
        let id: UUID
        let cameraStart: Date
        let duration: Double
        let width: Int
        let height: Int
        let format: String?
        var starred = false
    }

    var metadata: Metadata
    let directory: URL
    init(metadata: Metadata, directory: URL) {
        self.metadata = metadata
        self.directory = directory.resolvingSymlinksInPath().standardizedFileURL
    }

    var id: UUID { metadata.id }
    var movieURL: URL { directory.appendingPathComponent("proxy.mp4") }
    var thumbnailURL: URL { directory.appendingPathComponent("thumbnail.jpg") }

    func persist() throws {
        try JSONEncoder().encode(metadata)
            .write(to: directory.appendingPathComponent("clip.json"), options: .atomic)
    }

    static func load(in root: URL) -> [Self] {
        let directories = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
        return directories.compactMap { directory -> Self? in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  let properties = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  properties.isDirectory == true, properties.isSymbolicLink != true,
                  let data = try? Data(contentsOf: directory.appendingPathComponent("clip.json")),
                  let metadata = try? JSONDecoder().decode(Metadata.self, from: data), metadata.id == id,
                  metadata.duration.isFinite, metadata.duration > 0, metadata.width == 1280,
                  [720, 960].contains(metadata.height) else { return nil }
            let clip = Self(metadata: metadata, directory: directory)
            return FileManager.default.isReadableFile(atPath: clip.movieURL.path) ? clip : nil
        }.sorted { $0.metadata.cameraStart > $1.metadata.cameraStart }
    }
}

struct MobileProxyTimeline {
    private(set) var first: TimeInterval?
    private(set) var lastFrame: Int64 = -1

    mutating func accept(_ uptime: TimeInterval) -> Int64? {
        guard uptime.isFinite else { return nil }
        let origin = first ?? uptime
        let ticks = (uptime - origin) * 30
        guard ticks >= 0, ticks < Double(Int64.max) - 2048 else { return nil }
        let frame = Int64(ticks.rounded())
        guard frame > lastFrame else { return nil }
        first = origin
        lastFrame = frame
        return frame
    }
}

@MainActor
final class MobileProxyRecorder: ObservableObject {
    @Published private(set) var clips: [MobileProxyClip] = []
    @Published private(set) var error: String?
    @Published private(set) var totalBytes: Int64 = 0

    private let root: URL
    private let automaticCleanupAllowed: Bool
    private static var preparedManagedLibrary = false
    private var generation: UInt64 = 0
    private var startedAt: Date?
    private var discardedRecording: Date?
    private var writer: MobileProxyClipWriter?
    private var finishingWriters: [UUID: MobileProxyClipWriter] = [:]
    private var loadTask: Task<[MobileProxyClip], Never>?

    init(root: URL? = nil, offline: Bool = false) {
        self.root = root ?? URL.applicationSupportDirectory.appendingPathComponent("GH7MobileProxies", isDirectory: true)
        automaticCleanupAllowed = root == nil && !GH7MobileWirelessSession.isOffline(offline)
    }

    func prepareAtLaunch(autoClear: Bool) {
        guard automaticCleanupAllowed, !Self.preparedManagedLibrary else { return }
        Self.preparedManagedLibrary = true
        if autoClear { clearAllClips() }
    }

    func applicationWillTerminate(autoClear: Bool) {
        if autoClear && automaticCleanupAllowed { clearAllClips() }
    }

    func clearAllClips() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        discardedRecording = startedAt
        writer?.discard()
        writer = nil
        for finishing in finishingWriters.values { finishing.discard() }
        finishingWriters.removeAll()
        error = nil
        do {
            if FileManager.default.fileExists(atPath: root.path) {
                let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true && values.isSymbolicLink == false else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                let entries = try FileManager.default.contentsOfDirectory(at: root,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
                    let properties = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if properties.isDirectory == true && properties.isSymbolicLink == false {
                        try FileManager.default.removeItem(at: entry)
                    }
                }
            }
        } catch {
            self.error = "本地代理清空失败：\(error.localizedDescription)"
        }
        clips = MobileProxyClip.load(in: root)
        updateTotalBytes()
    }

    private func updateTotalBytes() {
        totalBytes = clips.reduce(0) { total, clip in
            total + [clip.movieURL, clip.thumbnailURL, clip.directory.appendingPathComponent("clip.json")]
                .reduce(Int64(0)) { partial, url in
                    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                          values.isRegularFile == true, values.isSymbolicLink == false else { return partial }
                    return partial + Int64(values.fileSize ?? 0)
                }
        }
    }

    func loadLibrary() async {
        guard loadTask == nil else { return }
        let expectedGeneration = generation
        let directory = root
        let task = Task.detached(priority: .utility) { MobileProxyClip.load(in: directory) }
        loadTask = task
        let existing = await task.value
        guard generation == expectedGeneration else { return }
        let seen = Set(clips.map(\.id))
        clips.append(contentsOf: existing.filter { !seen.contains($0.id) })
        clips.sort { $0.metadata.cameraStart > $1.metadata.cameraStart }
        updateTotalBytes()
    }

    func observe(_ snapshot: GH7MobileWirelessSnapshot?) {
        let next = snapshot?.recordingStart
        guard next != startedAt else { return }
        startedAt = next
        discardedRecording = nil
        guard let writer else { return }
        self.writer = nil
        let token = UUID()
        let expectedGeneration = generation
        finishingWriters[token] = writer
        Task {
            defer { finishingWriters.removeValue(forKey: token) }
            do {
                if let clip = try await writer.finish(), generation == expectedGeneration {
                    clips.append(clip)
                    clips.sort { $0.metadata.cameraStart > $1.metadata.cameraStart }
                    updateTotalBytes()
                }
            } catch {
                if generation == expectedGeneration { self.error = "本地代理录制失败：\(error.localizedDescription)" }
            }
        }
    }

    func receive(_ frame: CGImage, snapshot: GH7MobileWirelessSnapshot?,
                 uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        observe(snapshot)
        guard let start = startedAt, start != discardedRecording, start.timeIntervalSinceReferenceDate.isFinite,
              snapshot?.menu == false, (frame.width, frame.height) != (960, 640) else { return }
        if writer == nil {
            writer = MobileProxyClipWriter(root: root, cameraStart: start, sourceHeight: frame.height,
                                           format: snapshot?.recordingFormat?.summary)
        }
        writer?.submit(frame, uptime: uptime)
    }

    func toggleStar(_ id: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        var changed = clips[index]
        changed.metadata.starred.toggle()
        do {
            try changed.persist()
            clips[index] = changed
            updateTotalBytes()
        } catch { self.error = "星标保存失败：\(error.localizedDescription)" }
    }

    func delete(_ id: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        let clip = clips[index]
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        guard directory.resolvingSymlinksInPath().standardizedFileURL == clip.directory else { return }
        do {
            try FileManager.default.removeItem(at: directory)
            clips.remove(at: index)
            updateTotalBytes()
        } catch { self.error = "片段删除失败：\(error.localizedDescription)" }
    }

    private static var showcaseTask: Task<[MobileProxyClip], Never>?

    static func prepareShowcase() async -> [MobileProxyClip] {
        if let showcaseTask { return await showcaseTask.value }
        let task = Task.detached {
            guard let url = Bundle.main.url(forResource: "declared-image", withExtension: "jpg"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let frame = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [MobileProxyClip]() }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GH7Showcase-\(UUID())",
                                                                                       isDirectory: true)
            var result = [MobileProxyClip]()
            for (index, height) in [960, 720].enumerated() {
                let writer = MobileProxyClipWriter(root: folder,
                    cameraStart: Date(timeIntervalSince1970: 1_795_824_000 - Double(index) * 63),
                    sourceHeight: height, format: index == 0 ? "5.8K · 4:3 · 29.97p" : "4K · 16:9 · 29.97p")
                for frameIndex in 0..<36 {
                    await writer.submitFixture(frame, uptime: Double(frameIndex) / 30)
                }
                if let clip = try? await writer.finish(starred: index == 0) { result.append(clip) }
            }
            return result
        }
        showcaseTask = task
        return await task.value
    }
}

final class MobileProxyClipWriter: @unchecked Sendable {
    private struct Capture {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        var timeline = MobileProxyTimeline()
        var thumbnail: CGImage?
    }

    private let queue = DispatchQueue(label: "gh7.mobile-proxy.encoder", qos: .utility)
    private let availableFrames = DispatchSemaphore(value: 3)
    private let directory: URL
    private let id = UUID()
    private let cameraStart: Date
    private let format: String?
    private let height: Int
    private let width = 1280
    private var capture: Capture?
    private var failure: Error?
    private var finished = false
    private var discarded = false

    init(root: URL, cameraStart: Date, sourceHeight: Int, format: String?) {
        self.directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        self.cameraStart = cameraStart
        self.format = format
        self.height = sourceHeight >= 900 ? 960 : 720
    }

    func submit(_ source: CGImage, uptime: TimeInterval) {
        guard availableFrames.wait(timeout: .now()) == .success else { return }
        queue.async {
            defer { self.availableFrames.signal() }
            self.append(source, uptime: uptime)
        }
    }

    func submitFixture(_ source: CGImage, uptime: TimeInterval) async {
        for _ in 0..<50 {
            let retry = await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: self.append(source, uptime: uptime)) }
            }
            if !retry || Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(6))
        }
    }

    private func start() throws -> Capture {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: directory.appendingPathComponent("proxy.mp4"), fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000,
                                               AVVideoExpectedSourceFrameRateKey: 30]
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CocoaError(.featureUnsupported) }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        return Capture(writer: writer, input: input, adaptor: adaptor)
    }

    // Only fixture creation retries a busy encoder. Live capture drops frames at the queue boundary.
    @discardableResult private func append(_ source: CGImage, uptime: TimeInterval) -> Bool {
        guard !finished, failure == nil else { return false }
        do {
            if capture == nil { capture = try start() }
            guard var recording = capture else { return false }
            guard recording.writer.status == .writing else {
                throw recording.writer.error ?? CocoaError(.fileWriteUnknown)
            }
            guard recording.input.isReadyForMoreMediaData,
                  let pool = recording.adaptor.pixelBufferPool else { return true }
            guard let index = recording.timeline.accept(uptime), let buffer = pixelBuffer(source, pool: pool) else {
                return false
            }
            guard recording.adaptor.append(buffer, withPresentationTime: CMTime(value: index, timescale: 30)) else {
                throw recording.writer.error ?? CocoaError(.fileWriteUnknown)
            }
            recording.thumbnail = recording.thumbnail ?? source
            capture = recording
        } catch { failure = error }
        return false
    }

    private func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var candidate: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &candidate) == kCVReturnSuccess,
              let buffer = candidate, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let pixelFormat = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let bitmap = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: pixelFormat) else { return nil }
        let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        bitmap.setFillColor(gray: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.interpolationQuality = .medium
        bitmap.draw(image, in: CGRect(x: (Double(width) - size.width) / 2, y: (Double(height) - size.height) / 2,
                                      width: size.width, height: size.height))
        return buffer
    }

    func discard() {
        queue.sync {
            discarded = true
            finished = true
            capture?.writer.cancelWriting()
            capture = nil
        }
    }

    func finish(starred: Bool = false) async throws -> MobileProxyClip? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !self.finished else { continuation.resume(returning: nil); return }
                self.finished = true
                let capture = self.capture
                self.capture = nil
                if let error = self.failure {
                    capture?.writer.cancelWriting()
                    try? FileManager.default.removeItem(at: self.directory)
                    continuation.resume(throwing: error)
                    return
                }
                guard let capture, let thumbnail = capture.thumbnail else {
                    capture?.writer.cancelWriting()
                    try? FileManager.default.removeItem(at: self.directory)
                    continuation.resume(returning: nil)
                    return
                }
                let frames = capture.timeline.lastFrame + 1
                let end = CMTime(value: frames, timescale: 30)
                capture.writer.endSession(atSourceTime: end)
                capture.input.markAsFinished()
                capture.writer.finishWriting {
                    self.queue.async {
                        guard !self.discarded else { continuation.resume(returning: nil); return }
                        do {
                            guard capture.writer.status == .completed else {
                                throw capture.writer.error ?? CocoaError(.fileWriteUnknown)
                            }
                            let clip = MobileProxyClip(metadata: .init(id: self.id, cameraStart: self.cameraStart,
                                duration: end.seconds, width: self.width, height: self.height,
                                format: self.format, starred: starred), directory: self.directory)
                            try Self.writeThumbnail(thumbnail, to: clip.thumbnailURL)
                            try clip.persist()
                            continuation.resume(returning: clip)
                        } catch {
                            try? FileManager.default.removeItem(at: self.directory)
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    private static func writeThumbnail(_ source: CGImage, to url: URL) throws {
        let width = min(384, source.width)
        let height = max(1, source.height * width / source.width)
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        canvas.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = canvas.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                              "public.jpeg" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
