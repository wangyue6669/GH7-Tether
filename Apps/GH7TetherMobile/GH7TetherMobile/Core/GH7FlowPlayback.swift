import Combine
import CoreGraphics
import Foundation

/// A single camera-session worker calls service. UI handlers only post intent.
@MainActor public final class GH7FlowPlayback: ObservableObject {
    public enum State: Equatable { case idle, loading, playing, paused, ended }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var clips: [GH7FlowClipRecord] = []
    @Published public private(set) var thumbnails: [String: CGImage] = [:]
    @Published public private(set) var clip: GH7FlowClipRecord?
    @Published public private(set) var frame: CGImage?
    @Published public private(set) var meter: GH7FlowAudioMeter?
    @Published public private(set) var positionSeconds = 0.0
    @Published public private(set) var notice: String?
    @Published public private(set) var latestRecorded: GH7FlowClipRecord?
    @Published public private(set) var hasUnreadClips = false
    @Published public var volume: Float = 1 { didSet { audio?.volume = volume } }
    @Published public var muted = false { didSet { audio?.muted = muted } }

    public var isEngaged: Bool { state != .idle || pendingClip != nil || liveStopped }
    public var durationSeconds: Double {
        guard let clip, clip.scanFPSx100 > 0 else { return 0 }
        return Double(clip.totalFrames) * 100 / Double(clip.scanFPSx100)
    }

    private let legacyLibraryDirectory: URL?
    private let makeAudio: @MainActor () -> any GH7FlowAudioOutput
    private let uptime: () -> Double
    private var acceptsClips = false
    private var upgradedThumbnailIDs: Set<String> = []
    private var unreadClipIDs: Set<String> = []
    private var audio: (any GH7FlowAudioOutput)?
    private var videoQueue = GH7FlowVideoQueue()
    private var pendingClip: GH7FlowClipRecord?
    private var wantsClose = false
    private var wantsPause: Bool?
    private var pendingDrag: UInt8?
    private var pendingSeek: UInt32?
    private var lastDragAt = -Double.infinity
    private var liveStopped = false
    private var playbackMayBeActive = false
    private var warmDeadline: Double?
    private var pausedSeekDeadline: Double?
    private var emptySince: Double?
    private var lastProgressAt = 0.0
    private var firstPTS: UInt64?
    private var positionBase = 0.0
    private var scrubbing = false
    private var latestPTS: UInt64?
    private var video = GH7FlowPlaybackCommand.video
    private var audioPacket = GH7FlowPlaybackCommand.audio

    public init(legacyLibraryDirectory: URL? = nil,
                makeAudio: @escaping @MainActor () -> any GH7FlowAudioOutput = { GH7FlowAudioPlayer() },
                uptime: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.legacyLibraryDirectory = legacyLibraryDirectory
        self.makeAudio = makeAudio
        self.uptime = uptime
    }

    public func beginSession() {
        resetSession(clearClips: true)
        acceptsClips = true
        let directory = legacyLibraryDirectory ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "GH7Tether", isDirectory: true)
        let legacyFile = directory.appendingPathComponent("flow_clips.json")
        if (try? legacyFile.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            try? FileManager.default.removeItem(at: legacyFile)
        }
    }

    public func ingest(_ record: GH7FlowClipRecord, thumbnail: CGImage? = nil) {
        guard acceptsClips else { return }
        if !clips.contains(where: { $0.id == record.id }) { unreadClipIDs.insert(record.id) }
        var nextClips = [record] + clips.filter { $0.id != record.id }
        let evicted = nextClips.count > 200 ? nextClips.removeLast() : nil
        if !upgradedThumbnailIDs.contains(record.id), let thumbnail,
           let poster = Self.makePosterThumbnail(from: thumbnail) {
            thumbnails[record.id] = poster
        }
        if let evicted {
            thumbnails.removeValue(forKey: evicted.id)
            upgradedThumbnailIDs.remove(evicted.id)
            unreadClipIDs.remove(evicted.id)
        }
        clips = nextClips
        latestRecorded = record
        updateUnreadClips()
    }

    public func remove(_ record: GH7FlowClipRecord) {
        clips.removeAll { $0.id == record.id }
        thumbnails.removeValue(forKey: record.id)
        upgradedThumbnailIDs.remove(record.id)
        unreadClipIDs.remove(record.id)
        if latestRecorded?.id == record.id { latestRecorded = nil }
        updateUnreadClips()
    }

    public func markClipsRead() {
        unreadClipIDs.removeAll()
        updateUnreadClips()
    }

    private func updateUnreadClips() {
        let unread = !unreadClipIDs.isEmpty
        if hasUnreadClips != unread { hasUnreadClips = unread }
    }

    /// Hide the library immediately while the owning worker drains the camera transaction.
    public func clearLibrary() {
        acceptsClips = false
        if !clips.isEmpty { clips = [] }
        if !thumbnails.isEmpty { thumbnails = [:] }
        upgradedThumbnailIDs.removeAll()
        markClipsRead()
        if latestRecorded != nil { latestRecorded = nil }
        if notice != nil { notice = nil }
    }

    public nonisolated static func makePosterThumbnail(from image: CGImage, maxWidth: Int = 480) -> CGImage? {
        let units = min(maxWidth / 16, image.width / 16, image.height / 9)
        guard units > 0 else { return nil }
        let width = units * 16
        let height = units * 9
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let scale = max(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
        let scaledWidth = CGFloat(image.width) * scale
        let scaledHeight = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(width) - scaledWidth) / 2, y: (CGFloat(height) - scaledHeight) / 2,
                                       width: scaledWidth, height: scaledHeight))
        return context.makeImage()
    }

    public func open(_ record: GH7FlowClipRecord) {
        pendingClip = record
        wantsClose = false
        notice = nil
        if state == .idle { state = .loading }
    }

    public func close() {
        guard isEngaged else { return }
        wantsClose = true
        pendingClip = nil
    }

    public func togglePlay() {
        switch state {
        case .playing, .paused: wantsPause = !(wantsPause ?? (state == .paused))
        case .ended: if let clip { open(clip) }
        case .idle, .loading: break
        }
    }

    public func drag(to fraction: Double) {
        guard (state == .playing || state == .paused), fraction.isFinite else { return }
        if !scrubbing {
            scrubbing = true
            clearBuffers(keepAudio: true)
        }
        pendingDrag = UInt8((min(1, max(0, fraction)) * 100).rounded())
    }

    public func seek(to fraction: Double) {
        guard let clip, (state == .playing || state == .paused || state == .ended), fraction.isFinite else { return }
        if state == .ended { open(clip) }
        pendingDrag = nil
        let lastFrame = clip.totalFrames > 0 ? clip.totalFrames - 1 : 0
        pendingSeek = UInt32((Double(lastFrame) * min(1, max(0, fraction))).rounded())
    }

    public func service(send: (GH7CommandRecipe) async throws -> Data,
                        sleep: (Double) async throws -> Void) async throws -> Bool {
        guard isEngaged else { return false }
        if wantsClose {
            try await restoreLiveView(send, sleep: sleep)
            return true
        }
        if let next = pendingClip {
            pendingClip = nil
            do { try await stopPlayback(send, sleep: sleep) }
            catch GH7CameraError.responseCode(let code) {
                controlRefused(code)
                return true
            }
            try await openOnCamera(next, send: send)
            return true
        }
        if let pause = wantsPause {
            wantsPause = nil
            do {
                _ = try await send(pause ? GH7FlowPlaybackCommand.playPause : GH7FlowPlaybackCommand.playResume)
                positionBase = positionSeconds
                firstPTS = nil
                clearBuffers(keepAudio: true)
                state = pause ? .paused : .playing
                warmDeadline = pause ? nil : uptime() + 3
                pausedSeekDeadline = nil
            } catch GH7CameraError.responseCode(let code) { controlRefused(code) }
            return true
        }
        if let seek = pendingSeek {
            pendingSeek = nil
            scrubbing = false
            do {
                _ = try await send(GH7FlowPlaybackCommand.moveDrop(seek))
                clearBuffers(keepAudio: true)
                firstPTS = nil
                if let clip, clip.scanFPSx100 > 0 {
                    positionSeconds = Double(seek) * 100 / Double(clip.scanFPSx100)
                }
                positionBase = positionSeconds
                if state == .paused { pausedSeekDeadline = uptime() + 3 }
                else { warmDeadline = uptime() + 3 }
            } catch GH7CameraError.responseCode(let code) { controlRefused(code) }
            return true
        }
        if let drag = pendingDrag, uptime() - lastDragAt >= 0.12 {
            pendingDrag = nil
            lastDragAt = uptime()
            do {
                _ = try await send(GH7FlowPlaybackCommand.moveDrag(drag))
                _ = try await receiveVideo(send, preview: true)
            } catch GH7CameraError.responseCode(let code) { controlRefused(code) }
            return true
        }
        if let deadline = pausedSeekDeadline, state == .paused && !scrubbing {
            do {
                if try await receiveVideo(send, preview: true) || uptime() >= deadline {
                    pausedSeekDeadline = nil
                } else {
                    try await sleep(0.040)
                }
            } catch GH7CameraError.responseCode(let code) {
                pausedSeekDeadline = nil
                controlRefused(code)
            }
            return true
        }
        if state == .paused || state == .ended || scrubbing {
            try await sleep(0.020)
            return true
        }

        do {
            var sawAudio = false
            for _ in 0..<3 {
                guard !wantsClose, pendingClip == nil, (audio?.bufferedSeconds ?? 0) <= 0.250 else { break }
                guard try await receiveAudio(send) else { break }
                sawAudio = true
                presentFrame()
            }
            guard !wantsClose, pendingClip == nil else { return true }
            let sawVideo = try await receiveVideo(send)
            presentFrame()
            if let deadline = warmDeadline {
                if sawVideo || sawAudio {
                    warmDeadline = nil
                    state = .playing
                } else if uptime() >= deadline {
                    notice = "相机未在预热时间内返回带声回放数据。"
                    wantsClose = true
                }
            } else if !sawVideo && !sawAudio {
                let now = uptime()
                emptySince = emptySince ?? now
                if now - (emptySince ?? now) >= 0.7 && (positionSeconds >= durationSeconds - 0.3 || now - lastProgressAt >= 0.7) {
                    clearBuffers(keepAudio: true)
                    state = .ended
                }
            } else {
                emptySince = nil
            }
            if !sawVideo && !sawAudio { try await sleep(warmDeadline == nil ? 0.012 : 0.040) }
        } catch GH7CameraError.responseCode(let code) {
            controlRefused(code)
            wantsClose = true
        }
        return true
    }

    /// Retire an engaged playback while the owning session is being closed.
    public func shutdown(send: (GH7CommandRecipe) async throws -> Data,
                         sleep: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async throws {
        clearLibrary()
        defer { resetSession(clearClips: true) }
        try await stopPlayback(send, sleep: sleep)
    }

    private func openOnCamera(_ next: GH7FlowClipRecord, send: (GH7CommandRecipe) async throws -> Data) async throws {
        clip = next
        positionSeconds = 0
        positionBase = 0
        scrubbing = false
        pausedSeekDeadline = nil
        frame = nil
        firstPTS = nil
        state = .loading
        clearBuffers()
        video = GH7FlowPlaybackCommand.video
        audioPacket = GH7FlowPlaybackCommand.audio
        do {
            if !liveStopped {
                liveStopped = true
                _ = try await send(GH7CommandRecipes.liveView(start: false))
                _ = try await send(GH7FlowPlaybackCommand.monitorOff)
            }
            guard pendingClip == nil, !wantsClose else { return }
            let command = try GH7FlowPlaybackCommand.playStart(next)
            playbackMayBeActive = true
            do { _ = try await send(command) }
            catch GH7CameraError.responseCode(let code) {
                playbackMayBeActive = false
                throw GH7CameraError.responseCode(code)
            }
            warmDeadline = uptime() + 3
        } catch GH7CameraError.responseCode(let code) {
            if code == 0x2009 || code == 0x2002 {
                notice = "相机找不到这条片段。请核对存储卡，也可从 Flow 片段列表移除记录。"
            } else { controlRefused(code) }
            wantsClose = true
        } catch GH7CameraError.malformed {
            notice = "这条片段的文件名或 Clip ID 无法编码。"
            wantsClose = true
        }
    }

    private func stopPlayback(_ send: (GH7CommandRecipe) async throws -> Data,
                              sleep: (Double) async throws -> Void) async throws {
        clearBuffers()
        guard playbackMayBeActive else { return }
        if state == .paused { try await resumeBeforeEnding(send, sleep: sleep) }
        do { _ = try await send(GH7FlowPlaybackCommand.playEnd) }
        catch GH7CameraError.responseCode(let code) where code == 0x2006 || code == 0x2019 {
            try await resumeBeforeEnding(send, sleep: sleep)
            do { _ = try await send(GH7FlowPlaybackCommand.playEnd) }
            catch GH7CameraError.responseCode(0x2019) {
                try await sleep(0.120)
                _ = try await send(GH7FlowPlaybackCommand.playEnd)
            }
        }
        playbackMayBeActive = false
    }

    private func resumeBeforeEnding(_ send: (GH7CommandRecipe) async throws -> Data,
                                    sleep: (Double) async throws -> Void) async throws {
        do {
            _ = try await send(GH7FlowPlaybackCommand.playResume)
            if state == .paused { state = .playing }
        } catch GH7CameraError.responseCode {
            // The next PlayEnd reply determines whether the camera left playback.
        }
        try await sleep(0.080)
    }

    private func restoreLiveView(_ send: (GH7CommandRecipe) async throws -> Data,
                                 sleep: (Double) async throws -> Void) async throws {
        let endingPlayback = playbackMayBeActive
        do { try await stopPlayback(send, sleep: sleep) }
        catch GH7CameraError.responseCode(let code) {
            wantsClose = false
            controlRefused(code)
            return
        }
        if liveStopped {
            if endingPlayback { try await sleep(0.120) }
            _ = try await send(GH7CommandRecipes.liveView(start: true))
            do { _ = try await send(GH7FlowPlaybackCommand.monitorOn) }
            catch GH7CameraError.responseCode(let code) { controlRefused(code) }
        }
        let next = pendingClip
        resetSession()
        if let next { open(next) }
    }

    private func receiveVideo(_ send: (GH7CommandRecipe) async throws -> Data, preview: Bool = false) async throws -> Bool {
        let clipID = clip?.id
        let data: Data
        do { data = try await send(video) }
        catch GH7CameraError.responseCode(0x2019) { return false }
        catch GH7CameraError.responseCode(0x2006) where video.parameters.isEmpty {
            video = GH7FlowPlaybackCommand.videoIndexed
            return false
        }
        guard !data.isEmpty,
              let decoded = try? await Task.detached(priority: .userInitiated, operation: {
                  try GH7FlowVideoFrame.decode(data)
              }).value, clipID == clip?.id, !wantsClose else { return false }
        if acceptsClips, let clipID, !upgradedThumbnailIDs.contains(clipID),
           decoded.image.width >= 1280, decoded.image.height >= 720,
           clips.contains(where: { $0.id == clipID }),
           let poster = Self.makePosterThumbnail(from: decoded.image) {
            thumbnails[clipID] = poster
            upgradedThumbnailIDs.insert(clipID)
        }
        observePTS(decoded.pts)
        if preview || audio?.masterPTS == nil {
            frame = decoded.image
            if !preview { updatePosition(through: decoded.pts) }
        } else {
            videoQueue.enqueue(decoded)
        }
        return true
    }

    private func receiveAudio(_ send: (GH7CommandRecipe) async throws -> Data) async throws -> Bool {
        let data: Data
        do { data = try await send(audioPacket) }
        catch GH7CameraError.responseCode(0x2019) { return false }
        catch GH7CameraError.responseCode(0x2006) where audioPacket.parameters.isEmpty {
            audioPacket = GH7FlowPlaybackCommand.audioIndexed
            return false
        }
        guard !data.isEmpty,
              let packet = try? await Task.detached(priority: .userInitiated, operation: {
                  try GH7FlowAudioPacket.decode(data)
              }).value else { return false }
        if audio == nil {
            let output = makeAudio()
            output.volume = volume
            output.muted = muted
            audio = output
        }
        do { try audio?.enqueue(packet) }
        catch {
            notice = "无法启动回放音频。"
            wantsClose = true
            return false
        }
        observePTS(packet.pts)
        meter = packet.meter
        return true
    }

    private func observePTS(_ pts: UInt64) {
        firstPTS = firstPTS ?? pts
        if latestPTS.map({ pts > $0 }) ?? true {
            lastProgressAt = uptime()
            latestPTS = pts
        }
    }

    private func presentFrame() {
        guard let clock = audio?.masterPTS else { return }
        if let next = videoQueue.take(through: clock) { frame = next.image }
        updatePosition(through: clock)
    }

    private func updatePosition(through clock: UInt64) {
        if let firstPTS, clock >= firstPTS {
            let elapsed = positionBase + Double(clock - firstPTS) / 45_000
            positionSeconds = max(positionSeconds, durationSeconds > 0 ? min(durationSeconds, elapsed) : elapsed)
        }
    }

    private func clearBuffers(keepAudio: Bool = false) {
        if keepAudio {
            audio?.flush()
        } else {
            audio?.reset()
            audio = nil
        }
        videoQueue.reset()
        meter = nil
        latestPTS = nil
        emptySince = nil
        lastProgressAt = uptime()
    }

    public func resetSession(clearClips: Bool = false) {
        if clearClips { clearLibrary() }
        clearBuffers()
        pendingClip = nil
        wantsClose = false
        wantsPause = nil
        pendingDrag = nil
        pendingSeek = nil
        scrubbing = false
        positionBase = 0
        liveStopped = false
        playbackMayBeActive = false
        warmDeadline = nil
        pausedSeekDeadline = nil
        firstPTS = nil
        clip = nil
        frame = nil
        positionSeconds = 0
        state = .idle
    }

    private func controlRefused(_ code: UInt16) {
        notice = String(format: "相机拒绝带声回放操作（0x%04X）。", code)
    }
}
