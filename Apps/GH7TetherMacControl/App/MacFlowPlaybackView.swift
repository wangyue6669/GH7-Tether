// This Mac UI translates notices from the shared playback engine locally.
import SwiftUI
#if os(macOS)
import GH7TetherCore
import GH7MacControlKit
#endif

private let flowAccent = Color(red: 45.0 / 255, green: 127.0 / 255, blue: 249.0 / 255)

@MainActor struct GH7FlowUnreadBadge: ViewModifier {
    private let playback: GH7FlowPlayback
    @State private var hasUnreadClips: Bool

    init(playback: GH7FlowPlayback) {
        self.playback = playback
        _hasUnreadClips = State(initialValue: playback.hasUnreadClips)
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if hasUnreadClips {
                    Circle()
                        .fill(flowAccent)
                        .frame(width: 6, height: 6)
                        .shadow(color: flowAccent.opacity(0.8), radius: 4)
                        .padding(3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(Text(hasUnreadClips ? "有新的 Flow 片段" : ""))
            .onReceive(playback.$hasUnreadClips) { hasUnreadClips = $0 }
    }
}

@MainActor struct GH7FlowClipLibrary: View {
    let playback: GH7FlowPlayback
    let flowMode: Bool
    let enabled: Bool
    private let drawer: Bool
    let play: (GH7FlowClipRecord) -> Void
    @State private var clips: [GH7FlowClipRecord]
    @State private var thumbnails: [String: CGImage]

    init(playback: GH7FlowPlayback, flowMode: Bool, enabled: Bool, play: @escaping (GH7FlowClipRecord) -> Void) {
        self.init(playback: playback, flowMode: flowMode, enabled: enabled, drawer: false, play: play)
    }

    fileprivate init(playback: GH7FlowPlayback, flowMode: Bool, enabled: Bool, drawer: Bool,
                     play: @escaping (GH7FlowClipRecord) -> Void) {
        self.playback = playback
        self.flowMode = flowMode
        self.enabled = enabled
        self.drawer = drawer
        self.play = play
        _clips = State(initialValue: playback.clips)
        _thumbnails = State(initialValue: playback.thumbnails)
    }

    var body: some View {
        Group {
            if clips.isEmpty || !flowMode { emptyState }
            else if drawer { posterDrawer }
            else { gallery }
        }
        .onReceive(playback.$clips) { clips = $0 }
        .onReceive(playback.$thumbnails) { thumbnails = $0 }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Flow 带声回放").font(.headline)
            Text(flowMode
                 ? "当前连接尚未录制新片段；在 LUMIX Flow 模式下录完自动入列，拔线或退出自动清空"
                 : "机内带声回放需将相机 USB 模式切换至 LUMIX Flow")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: drawer ? nil : .infinity, alignment: .topLeading)
        .padding(16)
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Flow 带声回放").font(.headline)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 12)], spacing: 12) {
                    ForEach(clips) { clip in
                        GH7FlowClipCard(clip: clip, image: thumbnails[clip.id], enabled: enabled,
                                        play: { play(clip) }, remove: { playback.remove(clip) })
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding([.top, .horizontal], 16)
    }

    private var posterDrawer: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(clips) { clip in
                    GH7FlowDrawerPoster(clip: clip, image: thumbnails[clip.id], enabled: enabled,
                                        selected: playback.clip?.id == clip.id, play: { play(clip) })
                }
            }
            .padding(8)
        }
        .scrollIndicators(.hidden)
    }
}

private struct GH7FlowClipCard: View {
    let clip: GH7FlowClipRecord
    let image: CGImage?
    let enabled: Bool
    let play: () -> Void
    let remove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: play) {
                VStack(alignment: .leading, spacing: 0) {
                    GH7FlowClipPoster(image: image, specification: "\(clip.resolutionLabel) · \(clip.frameRateLabel)",
                                      duration: flowTime(clip.durationSeconds), large: true)
                        .equatable()
                    details
                }
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel("播放 \(clip.videoName)")
            .accessibilityValue("\(clip.resolutionLabel) · \(clip.frameRateLabel) · \(flowTime(clip.durationSeconds)) · \(clip.timeCode.label) · \(clip.audioLabel)")

            Button(role: .destructive, action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 23, height: 23)
                    .background(.black.opacity(0.7), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("从列表移除 \(clip.videoName)")
            .help("从列表移除")
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(clip.videoName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(clip.timeCode.label)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
            Text(clip.audioLabel)
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
}

private struct GH7FlowDrawerPoster: View {
    let clip: GH7FlowClipRecord
    let image: CGImage?
    let enabled: Bool
    let selected: Bool
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 4) {
                GH7FlowClipPoster(image: image, specification: nil, duration: flowTime(clip.durationSeconds), large: false)
                    .equatable()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(selected ? .blue : .white.opacity(0.16), lineWidth: selected ? 1.5 : 0.5)
                            .allowsHitTesting(false)
                    }
                Text(clip.videoName)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: 116)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("播放 \(clip.videoName)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct GH7FlowClipPoster: View, Equatable {
    let image: CGImage?
    let specification: String?
    let duration: String
    let large: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.image === rhs.image && lhs.specification == rhs.specification &&
            lhs.duration == rhs.duration && lhs.large == rhs.large
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else {
                    Color(white: 0.08)
                    Image(systemName: "film")
                        .font(.system(size: large ? 51 : 34, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.22))
                }

                LinearGradient(colors: [.clear, .black.opacity(0.76)], startPoint: .center, endPoint: .bottom)
                Image(systemName: "play.fill")
                    .font(.system(size: large ? 15 : 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: large ? 38 : 27, height: large ? 38 : 27)
                    .background(.black.opacity(0.56), in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5) }
            }
            .overlay(alignment: .topLeading) {
                if let specification {
                    badge(specification)
                        .padding(7)
                        .frame(maxWidth: max(0, geometry.size.width - 42), alignment: .leading)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                badge(duration).padding(large ? 7 : 4)
            }
        }
        .aspectRatio(16.0 / 9, contentMode: .fit)
        .clipped()
        .accessibilityHidden(true)
    }

    private func badge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: large ? 10 : 8, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(.black.opacity(0.63), in: RoundedRectangle(cornerRadius: 4))
    }
}

@MainActor struct GH7FlowPlaybackLayer: View {
    @ObservedObject var playback: GH7FlowPlayback
    let enabled: Bool
    let play: (GH7FlowClipRecord) -> Void
    @State private var toastError: String?

    var body: some View {
        ZStack(alignment: .top) {
            if playback.isEngaged {
                GH7FlowCinemaPlayer(playback: playback, enabled: enabled, play: play)
                    .transition(.opacity)
            } else if let toastError {
                Text(toastError)
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onReceive(playback.$notice) { value in
            toastError = value.map { GH7UserNotice.plain($0, fallback: GH7UserNotice.playbackUnavailable) }
        }
        .task(id: toastError) {
            guard toastError != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            toastError = nil
        }
    }
}

@MainActor private struct GH7FlowCinemaPlayer: View {
    @ObservedObject var playback: GH7FlowPlayback
    let enabled: Bool
    let play: (GH7FlowClipRecord) -> Void
    @State private var showClips = false

    var body: some View {
        ZStack {
            Color.black
            if let frame = playback.frame {
                Image(decorative: frame, scale: 1)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("机内回放画面")
            }
            if playback.state == .loading { ProgressView().tint(.white) }

            VStack {
                HStack {
                    Text("PLAYBACK · 720p HD")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.black.opacity(0.8), in: Capsule())
                    Spacer()
                    GH7FlowRoundControl(symbol: "xmark", label: "返回取景", tooltip: "返回取景 (Esc)",
                                        action: playback.close)
                }
                Spacer()
                if let notice = playback.notice {
                    Text(GH7UserNotice.plain(notice, fallback: GH7UserNotice.playbackUnavailable)).font(.caption).padding(6).background(.black.opacity(0.85), in: Capsule())
                }
                if showClips {
                    GH7FlowClipLibrary(playback: playback, flowMode: true, enabled: enabled, drawer: true) {
                        play($0)
                        showClips = false
                    }
                    .frame(maxWidth: 620, maxHeight: 105)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                    .transition(.opacity)
                }
                controls
            }
            .padding(11)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                playbackToggle
                FlowPlaybackScrubber(playback: playback)
                Text("\(flowTime(playback.positionSeconds)) / \(flowTime(playback.durationSeconds))")
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                GH7FlowRoundControl(symbol: "rectangle.stack.fill", label: showClips ? "关闭片段抽屉" : "打开片段抽屉",
                                    active: showClips, count: playback.clips.count) { showClips.toggle() }
                    .disabled(playback.clips.isEmpty && !showClips)
            }
            HStack(spacing: 6) {
                if let clip = playback.clip {
                    Text("\(clip.videoName) · \(clip.resolutionLabel) · \(clip.frameRateLabel) · \(clip.audioLabel)")
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    meter(playback.meter?.leftPeakDBFS ?? -120, channel: "左声道")
                    meter(playback.meter?.rightPeakDBFS ?? -120, channel: "右声道")
                }
                GH7FlowRoundControl(symbol: playback.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                    label: playback.muted ? "取消静音" : "静音", active: playback.muted) {
                    playback.muted.toggle()
                }
                Slider(value: $playback.volume, in: 0...1)
                    .controlSize(.small)
                    .tint(flowAccent)
                    .frame(width: 64)
                    .accessibilityLabel("回放音量")
            }
        }
        .padding(.leading, 8).padding(.trailing, 12)
        .frame(maxWidth: 640)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    private var playbackToggle: some View {
        let label: String
        let symbol: String
        switch playback.state {
        case .ended: (label, symbol) = ("重播", "arrow.counterclockwise")
        case .playing: (label, symbol) = ("暂停", "pause.fill")
        case .idle, .loading, .paused: (label, symbol) = ("播放", "play.fill")
        }
        return GH7FlowRoundControl(symbol: symbol, label: label, tooltip: "\(label) (Space)", action: playback.togglePlay)
            .disabled(playback.state == .loading)
    }

    private func meter(_ db: Double, channel: String) -> some View {
        GeometryReader { proxy in
            let amount = min(1, max(0, (db + 60) / 60))
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.13))
                Capsule().fill(db > -2 ? .red : .green)
                    .frame(height: proxy.size.height * amount)
            }
        }
        .frame(width: 4, height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(channel)
        .accessibilityValue("\(Int(db)) dBFS")
    }
}

private struct GH7FlowRoundControl: View {
    let symbol: String
    let label: String
    var tooltip: String? = nil
    var active = false
    var count: Int? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background {
                    Circle().fill(.ultraThinMaterial)
                        .overlay { Circle().fill(active ? flowAccent.opacity(0.38) : .black.opacity(0.58)) }
                }
                .overlay {
                    Circle().strokeBorder(active ? flowAccent.opacity(0.8) : .white.opacity(0.19), lineWidth: 0.5)
                }
                .overlay(alignment: .topTrailing) {
                    if let count, count > 0 {
                        Text(count, format: .number)
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 13, minHeight: 13)
                            .background(.black.opacity(0.86), in: Capsule())
                            .offset(x: 5, y: -2)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(count.map { "\($0) 个片段" } ?? "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(tooltip ?? label)
    }
}

@MainActor private struct FlowPlaybackScrubber: View {
    @ObservedObject var playback: GH7FlowPlayback
    @State private var draft: Double?

    var body: some View {
        GeometryReader { geometry in
            let fraction = draft ?? (playback.durationSeconds > 0 ? playback.positionSeconds / playback.durationSeconds : 0)
            let position = min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: 3)
                Capsule().fill(flowAccent).frame(width: geometry.size.width * position, height: 3)
                Circle().fill(.white).frame(width: 10, height: 10)
                    .offset(x: max(0, min(geometry.size.width - 10, geometry.size.width * position - 5)))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    let target = min(1, max(0, event.location.x / max(1, geometry.size.width)))
                    draft = target
                    playback.drag(to: target)
                }
                .onEnded { event in
                    let target = min(1, max(0, event.location.x / max(1, geometry.size.width)))
                    draft = nil
                    playback.seek(to: target)
                })
            .accessibilityLabel("回放进度")
            .accessibilityValue("\(Int(position * 100))%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.seek(to: position + 0.05)
                case .decrement: playback.seek(to: position - 0.05)
                @unknown default: break
                }
            }
        }
        .frame(height: 28)
    }
}

private func flowTime(_ seconds: Double) -> String {
    let tenths = Int(min(36_000_000, max(0, seconds * 10)))
    return String(format: "%02d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
}
