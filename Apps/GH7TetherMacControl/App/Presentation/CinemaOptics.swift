import GH7TetherCore
import AVFoundation
import Combine
import VideoToolbox
import CoreGraphics
import Foundation

enum CinemaOptics {
    static let bladeCount = 9
    static let apertureBladeCount = 7
    static let loupeScale = 2.5

    static func inverseRank(index: Int?, count: Int) -> Double {
        guard let index, count > 1 else { return 1 }
        return 1 - max(0, min(1, Double(index) / Double(count - 1)))
    }

    static func aperture(value: UInt32?, choices: [UInt32]) -> Double {
        GH7DialValueDomain.apertureOpening(value: value, choices: choices)
    }

    static func shutter(angle: UInt32?, speed: UInt32?, choices: [UInt32]) -> Double {
        if let angle { return min(357, max(11, Double(angle) / 100)) }
        let durations = choices.compactMap(exposureDuration)
        let rank = speed.flatMap(exposureDuration).map { exposure in durations.reduce(0) { $0 + ($1 > exposure ? 1 : 0) } }
        return 11 + 346 * inverseRank(index: rank, count: durations.count)
    }

    private static func exposureDuration(_ raw: UInt32) -> Double? {
        guard raw > 0, raw < UInt32.max - 1 else { return nil }
        if raw & 0x8000_0000 != 0 { return Double(raw & 0x7fff_ffff) / 1_000 }
        return 1_000 / Double(raw)
    }

    static let whiteBalanceAnchor = (5600.0 - 2500) / 7500

    static func temperature(_ kelvin: UInt32) -> Double {
        max(0, min(1, (Double(kelvin) - 2500) / 7500))
    }

    static func laserVertices(in image: CGRect, inset: CGFloat = 1.25) -> [[CGPoint]] {
        let rect = image.insetBy(dx: inset, dy: inset)
        let origin = CGPoint(x: rect.maxX, y: rect.midY)
        let end = CGPoint(x: rect.minX, y: rect.midY)
        return [rect.minY, rect.maxY].map { y in
            [origin, CGPoint(x: rect.maxX, y: y), CGPoint(x: rect.minX, y: y), end]
        }
    }

    static func filmSlotVisible(hasFrame: Bool, panel: CinemaPanel?, menu: Bool, clean: Bool) -> Bool {
        hasFrame && panel == nil && allowsMonitoring(menu: menu, clean: clean)
    }

    static func allowsMonitoring(menu: Bool, clean: Bool) -> Bool { !menu && !clean }

    static func filmPath(progress: Double, from: CGPoint, to: CGPoint) -> CGPoint {
        let p = max(0, min(1, progress))
        return CGPoint(x: from.x + (to.x - from.x) * p,
                       y: from.y + (to.y - from.y) * p - 96 * 4 * p * (1 - p))
    }
}

struct PreviewFilmRoll {
    private(set) var latest: CGImage?
    private(set) var count = 0

    mutating func capture(_ image: CGImage) {
        latest = image
        count += 1
    }

    mutating func reset() { self = PreviewFilmRoll() }
}

// MARK: - Local monitoring proxies

enum CinemaScreeningChannel: String, CaseIterable {
    case takes, card

    var title: String { self == .takes ? "本次场记 · 720p 即播" : "存储卡照片 · JPG / RW2" }
    var icon: String { self == .takes ? "bolt.fill" : "film" }

    func status(connected: Bool, cardPaused: Bool, changing: Bool) -> String {
        guard connected else { return "相机未连接" }
        if changing { return self == .card ? "正在暂停图传" : "正在恢复实时图传" }
        if cardPaused { return "图传已暂停 · 卡内读取通道" }
        return self == .takes ? "实时图传保持中" : "待读取存储卡"
    }
}

struct CinemaProxyTake: Identifiable {
    let id: UUID
    let takeNumber: Int
    let recordedAt: Date
    let duration: Double
    let fileURL: URL
    let thumbnail: CGImage
    var starred = false

    var title: String { String(format: "TAKE %02d", takeNumber) }

    static func timecode(_ time: Double) -> String {
        let seconds = time.isFinite ? Int(max(0, time.rounded(.down))) : 0
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

@MainActor final class CinemaProxyRecorder: ObservableObject {
    @Published private(set) var takes: [CinemaProxyTake] = []
    @Published private(set) var error: String?
    @Published private(set) var totalBytes: Int64 = 0
    static let autoClearPreferenceKey = "autoClearProxyOnExit"
    private static var startupCacheHandled = false
    private let writer: CinemaProxyWriter
    private let automaticCleanup: Bool
    private let preferences: UserDefaults
    private var clearGeneration = 0
    private var current: (id: UUID, began: Date)?
    private var nextNumber = 1
    private let capacity: Int

    init(cacheRoot: URL? = nil, capacity: Int = 20, automaticCleanup: Bool = true,
         preferences: UserDefaults = .standard) {
        self.capacity = max(1, capacity)
        let arguments = ProcessInfo.processInfo.arguments
        let offline = ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] == "1" ||
            arguments.contains("--offline") || arguments.contains("--offline-app-audit") ||
            arguments.contains("--offline-ui-showcase")
        self.automaticCleanup = automaticCleanup && cacheRoot == nil && !offline
        self.preferences = preferences
        writer = CinemaProxyWriter(root: cacheRoot, capacity: max(1, capacity))
        if self.automaticCleanup && !Self.startupCacheHandled {
            Self.startupCacheHandled = true
            if shouldAutoClear { clearAllClips() }
            else { totalBytes = writer.totalBytes() }
        } else if self.automaticCleanup || cacheRoot != nil { totalBytes = writer.totalBytes() }
    }

    private var shouldAutoClear: Bool {
        preferences.object(forKey: Self.autoClearPreferenceKey) as? Bool ?? true
    }

    func clearOnExit() {
        if automaticCleanup && shouldAutoClear { clearAllClips() }
    }

    func clearAllClips() {
        clearGeneration &+= 1
        current = nil
        takes = []
        error = nil
        let result = writer.clear()
        totalBytes = result.bytes
        if let failure = result.failure { error = "本地代理清空失败：\(failure.localizedDescription)" }
    }

    func observeRecording(_ started: Date?) {
        if current?.began == started { return }
        if let current {
            let generation = clearGeneration
            writer.finish(current.id) { [weak self] result in
                Task { @MainActor in
                    guard self?.clearGeneration == generation else { return }
                    self?.complete(result)
                }
            }
        }
        current = nil
        if let started {
            let id = UUID()
            current = (id, started)
            error = nil
            writer.begin(id, number: nextNumber, date: started)
            nextNumber += 1
        }
    }

    func append(_ image: CGImage, uptime: Double = ProcessInfo.processInfo.systemUptime) {
        guard let current else { return }
        writer.submit(image, id: current.id, uptime: uptime)
    }

    func toggleStar(_ id: UUID) {
        if let i = takes.firstIndex(where: { $0.id == id }) { takes[i].starred.toggle() }
    }

    private func complete(_ result: Result<CinemaProxyTake?, Error>) {
        totalBytes = writer.totalBytes()
        switch result {
        case .success(let take):
            guard let take else { return }
            takes = Array((takes + [take]).sorted { $0.takeNumber > $1.takeNumber }.prefix(capacity))
        case .failure(let failure): error = "本地代理录制失败：\(failure.localizedDescription)"
        }
    }
}

private final class CinemaProxyWriter: @unchecked Sendable {
    private static let width = 1280
    private static let height = 720
    private static let averageBitRate = 6_000_000

    private let queue = DispatchQueue(label: "gh7.proxy.encoder", qos: .userInitiated)
    private let availableFrames = DispatchSemaphore(value: 3)
    private let root: URL?
    private let capacity: Int
    private var active: Capture?
    private var finishing: [URL: AVAssetWriter] = [:]
    private var clearGeneration = 0

    private struct Capture {
        let id: UUID
        let number: Int
        let date: Date
        let asset: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        var thumbnail: CGImage?
        var firstTime: Double?
        var lastFrame: Int64 = -1
        var failure: Error?
    }

    init(root: URL?, capacity: Int) {
        self.root = root
        self.capacity = capacity
    }

    func begin(_ id: UUID, number: Int, date: Date) {
        queue.async {
            do {
                let folder = try self.cacheFolder()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // A symlink is never a managed clip directory, even when at the expected cache path.
                guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                let url = folder.appendingPathComponent("GH7Proxy-\(id.uuidString).mp4")
                let asset = try AVAssetWriter(outputURL: url, fileType: .mp4)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.width, AVVideoHeightKey: Self.height,
                    AVVideoEncoderSpecificationKey: [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true],
                    AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: 30,
                                                       AVVideoAverageBitRateKey: Self.averageBitRate]
                ])
                input.expectsMediaDataInRealTime = true
                guard asset.canAdd(input) else { throw CocoaError(.featureUnsupported) }
                asset.add(input)
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: Self.height,
                    kCVPixelBufferCGImageCompatibilityKey as String: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
                ])
                guard asset.startWriting() else { throw asset.error ?? CocoaError(.fileWriteUnknown) }
                asset.startSession(atSourceTime: .zero)
                self.active = Capture(id: id, number: number, date: date, asset: asset, input: input, adaptor: adaptor)
            } catch {
                self.startError = (id, error)
            }
        }
    }

    private var startError: (id: UUID, error: Error)?

    func submit(_ image: CGImage, id: UUID, uptime: Double) {
        guard availableFrames.wait(timeout: .now()) == .success else { return }
        queue.async {
            defer { self.availableFrames.signal() }
            guard var capture = self.active, capture.id == id,
                  capture.asset.status == .writing, capture.input.isReadyForMoreMediaData,
                  let pool = capture.adaptor.pixelBufferPool else { return }
            let from = capture.firstTime ?? uptime
            let frame = Int64(max(0, (uptime - from) * 30).rounded())
            guard frame > capture.lastFrame, let buffer = Self.pixelBuffer(image, pool: pool) else { return }
            if capture.adaptor.append(buffer, withPresentationTime: CMTime(value: frame, timescale: 30)) {
                capture.thumbnail = capture.thumbnail ?? image
                capture.firstTime = from
                capture.lastFrame = frame
            } else {
                capture.failure = capture.asset.error ?? CocoaError(.fileWriteUnknown)
            }
            self.active = capture
        }
    }

    private static func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var candidate: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &candidate) == kCVReturnSuccess,
              let buffer = candidate, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        let canvas = CGSize(width: width, height: height)
        let scale = min(canvas.width / CGFloat(image.width), canvas.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(origin: .zero, size: canvas))
        context.draw(image, in: CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                                       width: size.width, height: size.height))
        return buffer
    }

    func finish(_ id: UUID, completion: @escaping (Result<CinemaProxyTake?, Error>) -> Void) {
        queue.async {
            if let failure = self.startError, failure.id == id {
                self.startError = nil
                completion(.failure(failure.error))
                return
            }
            guard let capture = self.active, capture.id == id else { completion(.success(nil)); return }
            self.active = nil
            guard let image = capture.thumbnail, capture.failure == nil, capture.asset.status == .writing else {
                let failure = capture.failure ?? capture.asset.error
                capture.asset.cancelWriting()
                try? FileManager.default.removeItem(at: capture.asset.outputURL)
                completion(failure.map { .failure($0) } ?? .success(nil))
                return
            }
            let end = CMTime(value: capture.lastFrame + 1, timescale: 30)
            let url = capture.asset.outputURL
            let generation = self.clearGeneration
            self.finishing[url] = capture.asset
            capture.asset.endSession(atSourceTime: end)
            capture.input.markAsFinished()
            capture.asset.finishWriting {
                self.queue.async {
                    self.finishing.removeValue(forKey: url)
                    guard self.clearGeneration == generation else {
                        try? FileManager.default.removeItem(at: url)
                        completion(.success(nil))
                        return
                    }
                    guard capture.asset.status == .completed else {
                        try? FileManager.default.removeItem(at: url)
                        completion(.failure(capture.asset.error ?? CocoaError(.fileWriteUnknown)))
                        return
                    }
                    self.prune(folder: url.deletingLastPathComponent())
                    completion(.success(CinemaProxyTake(id: id, takeNumber: capture.number, recordedAt: capture.date,
                                                       duration: end.seconds, fileURL: url, thumbnail: image)))
                }
            }
        }
    }

    func clear() -> (bytes: Int64, failure: Error?) {
        queue.sync {
            clearGeneration &+= 1
            if let asset = active?.asset, asset.status == .writing { asset.cancelWriting() }
            for asset in finishing.values where asset.status == .writing { asset.cancelWriting() }
            active = nil
            finishing.removeAll()
            startError = nil
            do {
                let folder = try cacheFolder()
                var failure: Error?
                for clip in managedClips(in: folder) {
                    do { try FileManager.default.removeItem(at: clip) }
                    catch { if failure == nil { failure = error } }
                }
                return (byteCount(in: folder), failure)
            } catch {
                return (0, error)
            }
        }
    }

    func totalBytes() -> Int64 {
        queue.sync { (try? cacheFolder()).map(byteCount) ?? 0 }
    }

    private func cacheFolder() throws -> URL {
        if let root { return root }
        return try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false).appendingPathComponent("GH7ProxyTakes", isDirectory: true)
    }

    private func managedClips(in folder: URL) -> [URL] {
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys:
            [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .fileSizeKey])) ?? []
        return files.filter { url in
            let stem = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "mp4", stem.hasPrefix("GH7Proxy-"),
                  UUID(uuidString: String(stem.dropFirst("GH7Proxy-".count))) != nil,
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return info.isRegularFile == true && info.isSymbolicLink != true
        }
    }

    private func byteCount(in folder: URL) -> Int64 {
        managedClips(in: folder).reduce(0) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private func prune(folder: URL) {
        let writing = Set(finishing.keys).union(active.map { [$0.asset.outputURL] } ?? [])
        let ordered = managedClips(in: folder).filter { !writing.contains($0) }.sorted {
            let first = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let second = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return first > second
        }
        for clip in ordered.dropFirst(capacity) { try? FileManager.default.removeItem(at: clip) }
    }
}

@MainActor final class CinemaDisplayWakeLock: ObservableObject {
    private final class Lease {
        static let lock = NSLock()
        static var count = 0

        private let activity: any NSObjectProtocol

        init() {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                reason: "GH7 Tether 实时监看与控制"
            )
            Self.lock.withLock { Self.count += 1 }
        }

        deinit {
            ProcessInfo.processInfo.endActivity(activity)
            Self.lock.withLock { Self.count -= 1 }
        }
    }

    private var lease: Lease?

    static var activeCount: Int { Lease.lock.withLock { Lease.count } }

    static func shouldHold(live: Bool, streaming: Bool, recording: Bool, transmitting: Bool, closing: Bool) -> Bool {
        live && !closing && (streaming || recording || transmitting)
    }

    func update(_ needed: Bool) {
        if needed {
            if lease == nil { lease = Lease() }
        } else {
            lease = nil
        }
    }
}
