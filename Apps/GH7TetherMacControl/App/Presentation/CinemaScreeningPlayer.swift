import AVFoundation
import GH7MacControlKit
import SwiftUI

enum CinemaOriginalExport {
    static func save(_ source: URL, to destination: URL) throws {
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(destination.lastPathComponent)
        try files.copyItem(at: source, to: staged)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staged)
        } else {
            try files.moveItem(at: staged, to: destination)
        }
    }
}

@MainActor final class CinemaScreeningPlayer: ObservableObject {
    let player: AVPlayer
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var playing = false
    @Published private(set) var speed = 1.0
    @Published private(set) var buffered: [ClosedRange<Double>] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    var hasItem: Bool { player.currentItem != nil }

    private var token: Any?
    private let removeObserver: (AVPlayer, Any) -> Void
    private var observations: [NSKeyValueObservation] = []
    private var loadedAsset: AVURLAsset?
    private var loader: GH7CardAVAssetLoader?
    private var identifier: String?

    init(player: AVPlayer = AVPlayer(), removeObserver: @escaping (AVPlayer, Any) -> Void = { $0.removeTimeObserver($1) }) {
        self.player = player
        self.removeObserver = removeObserver
    }

    deinit {
        if let token { removeObserver(player, token) }
        token = nil
    }

    var hasTimeObserver: Bool { token != nil }

    func load(_ url: URL?) {
        if let url, url.isFileURL { load(asset: AVURLAsset(url: url), loader: nil, identifier: url.absoluteString) }
        else { replaceItem(asset: nil, loader: nil, identifier: nil) }
    }

    func load(asset: AVURLAsset, loader: GH7CardAVAssetLoader?, identifier: String) {
        guard self.identifier != identifier else { return }
        replaceItem(asset: asset, loader: loader, identifier: identifier)
    }

    private func replaceItem(asset: AVURLAsset?, loader: GH7CardAVAssetLoader?, identifier: String?) {
        guard self.identifier != nil || identifier != nil else { return }
        if let token { removeObserver(player, token) }
        token = nil
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        observations.removeAll()
        self.loader?.cancel()
        player.replaceCurrentItem(with: nil)
        loadedAsset?.cancelLoading()
        loadedAsset = asset
        self.loader = loader
        self.identifier = identifier

        time = 0
        duration = 0
        buffered = []
        error = nil
        loading = asset != nil
        playing = asset != nil
        guard let asset else { return }
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item else { return }
                self.observePosition()
            }
        }
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    self.loading = item.status == .unknown
                    if item.status == .failed {
                        self.error = "无法播放卡内视频，可尝试导出原片。"
                        self.playing = false
                    }
                    self.observePosition()
                }
            },
            item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    self.buffered = item.loadedTimeRanges.compactMap { value in
                        let range = value.timeRangeValue
                        let lower = range.start.seconds
                        let upper = range.end.seconds
                        guard lower.isFinite, upper.isFinite, lower <= upper else { return nil }
                        return lower...upper
                    }
                    self.observePosition()
                }
            }
        ]
        player.playImmediately(atRate: Float(speed))
    }

    func togglePlayback() {
        guard hasItem, error == nil else { return }
        playing.toggle()
        if playing {
            if duration > 0 && time >= duration - 0.04 { seek(0) }
            player.playImmediately(atRate: Float(speed))
        } else { player.pause() }
    }

    func seek(_ seconds: Double) {
        guard hasItem, seconds.isFinite else { return }
        time = max(0, seconds)
        player.currentItem?.cancelPendingSeeks()
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ frames: Int) {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        player.pause()
        playing = false
        item.step(byCount: frames)
    }

    func cycleSpeed() {
        speed = speed == 0.5 ? 1 : speed == 1 ? 2 : 0.5
        if playing { player.playImmediately(atRate: Float(speed)) }
    }

    private func observePosition() {
        guard let item = player.currentItem else { return }
        let position = player.currentTime().seconds
        if position.isFinite { time = max(0, position) }
        let seconds = item.duration.seconds
        if seconds.isFinite { duration = seconds }
        if duration > 0, time >= duration - 0.025, player.rate == 0 { playing = false }
    }
}

