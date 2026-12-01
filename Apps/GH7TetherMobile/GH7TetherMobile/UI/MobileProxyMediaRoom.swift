import AVFoundation
import SwiftUI
import UIKit

@MainActor struct MobileProxyMediaRoom: View {
    @ObservedObject var recorder: MobileProxyRecorder
    let showcase: Bool
    let back: (() -> Void)?
    @State private var fixtureClips = [MobileProxyClip]()
    @State private var selection: MobileProxyClip?
    @State private var pendingDelete: MobileProxyClip?

    private var clips: [MobileProxyClip] { showcase ? fixtureClips : recorder.clips }
    private let blue = Color(red: 0.18, green: 0.50, blue: 0.98)
    private let card = Color(red: 0.055, green: 0.064, blue: 0.084)

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                if let back {
                    Button(action: back) {
                        Label("返回", systemImage: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(MobileCinemaButtonStyle())
                    .padding(.trailing, 10)
                }
                Image(systemName: "film.stack")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(blue)
                    .accessibilityHidden(true)
                Text("媒体").font(.title3.weight(.semibold))
                Spacer()
                if !clips.isEmpty {
                    Text("\(clips.count) 段本地代理")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
                if !showcase {
                    Text(MobileCacheLabels.size(recorder.totalBytes))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    if !clips.isEmpty {
                        Button("清空缓存", role: .destructive) { recorder.clearAllClips() }
                            .font(.system(size: 11, weight: .medium))
                            .buttonStyle(MobileCinemaButtonStyle()).foregroundStyle(.red)
                    }
                }
            }
            if clips.isEmpty {
                ContentUnavailableView("暂无本地代理", systemImage: "film",
                    description: Text(recorder.error ?? "监看期间，机身录像会生成可回看的本地片段。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 260), spacing: 13)],
                              alignment: .leading, spacing: 13) {
                        ForEach(clips) { clip in tile(clip) }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black)
        .task {
            if showcase { fixtureClips = await MobileProxyRecorder.prepareShowcase() }
            else { await recorder.loadLibrary() }
        }
        .fullScreenCover(item: $selection) { clip in
            MobileProxyPlaybackRoom(initialClip: clip, recorder: recorder, canEdit: !showcase, onStar: {
                recorder.toggleStar(clip.id)
            }, onDelete: {
                selection = nil
                recorder.delete(clip.id)
            }, dismiss: { selection = nil })
        }
        .confirmationDialog("删除本地代理片段？", isPresented: Binding(get: {
            pendingDelete != nil
        }, set: { if !$0 { pendingDelete = nil } })) {
            Button("删除本地片段", role: .destructive) {
                if let pendingDelete { recorder.delete(pendingDelete.id) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
    }

    private func tile(_ clip: MobileProxyClip) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { selection = clip } label: {
                GeometryReader { proxy in
                    ZStack(alignment: .bottomTrailing) {
                        if let thumbnail = UIImage(contentsOfFile: clip.thumbnailURL.path) {
                            Image(uiImage: thumbnail).resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        } else {
                            Color.black.overlay(Image(systemName: "film").foregroundStyle(.secondary))
                        }
                        Text(Self.durationLabel(clip.metadata.duration))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .background(.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
            }
            .buttonStyle(MobileCinemaButtonStyle())
            .accessibilityLabel("播放本地代理片段")
            HStack(spacing: 3) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MobileCacheLabels.recordedAt(clip.metadata.cameraStart))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text(clip.metadata.format ?? "\(clip.metadata.height)p · H.264")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 3)
                Button {
                    recorder.toggleStar(clip.id)
                } label: {
                    Image(systemName: clip.metadata.starred ? "star.fill" : "star")
                        .foregroundStyle(clip.metadata.starred ? Color.orange : .secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(MobileCinemaButtonStyle())
                .disabled(showcase)
                .accessibilityLabel(clip.metadata.starred ? "移除星标" : "添加星标")
                if !showcase {
                    Button(role: .destructive) { pendingDelete = clip } label: {
                        Image(systemName: "trash").foregroundStyle(.secondary).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("删除本地片段")
                    .buttonStyle(MobileCinemaButtonStyle())
                }
            }
            .padding(.leading, 9)
        }
        .background(card)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
    }

    fileprivate static func durationLabel(_ duration: Double) -> String {
        let seconds = Int(min(359_999, max(0, duration.isFinite ? duration : 0)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

@MainActor private struct MobileProxyPlaybackRoom: View {
    let initialClip: MobileProxyClip
    @ObservedObject var recorder: MobileProxyRecorder
    let canEdit: Bool
    let onStar: () -> Void
    let onDelete: () -> Void
    let dismiss: () -> Void
    @State private var player = AVPlayer()
    @State private var playing = false
    @State private var scrub: Double?
    @State private var confirmDelete = false
    private var clip: MobileProxyClip { recorder.clips.first { $0.id == initialClip.id } ?? initialClip }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                action("chevron.left", label: "返回媒体", perform: dismiss)
                Text(clip.metadata.format ?? "\(clip.metadata.height)p · H.264")
                    .font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                ShareLink(item: clip.movieURL) {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(MobileCinemaButtonStyle())
                .accessibilityLabel("分享或保存视频")
                if canEdit {
                    action(clip.metadata.starred ? "star.fill" : "star",
                           label: clip.metadata.starred ? "移除星标" : "添加星标", perform: onStar)
                    action("trash", label: "删除片段") { confirmDelete = true }
                }
            }
            .padding(.horizontal, 12)
            MobileProxyPlayerSurface(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("本地代理回放画面")
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let duration = clip.metadata.duration
                let presented = player.currentTime().seconds
                let seconds = presented.isFinite ? min(duration, max(0, presented)) : 0
                HStack(spacing: 10) {
                    action(playing ? "pause.fill" : "play.fill", label: playing ? "暂停" : "播放") {
                        if playing { player.pause() }
                        else {
                            if duration - seconds < 0.15 { player.seek(to: .zero) }
                            player.play()
                        }
                        playing.toggle()
                    }
                    Text(MobileProxyMediaRoom.durationLabel(scrub ?? seconds))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    Slider(value: Binding(get: { scrub ?? seconds }, set: { scrub = $0 }),
                           in: 0...max(0.001, duration), onEditingChanged: { isEditing in
                        if !isEditing, let scrub {
                            player.seek(to: CMTime(seconds: scrub, preferredTimescale: 600),
                                        toleranceBefore: .zero, toleranceAfter: .zero)
                            self.scrub = nil
                        }
                    })
                    .accessibilityLabel("回放进度")
                    Text(MobileProxyMediaRoom.durationLabel(duration))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
                .padding(.horizontal, 16)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .statusBarHidden()
        .onAppear { player.replaceCurrentItem(with: AVPlayerItem(url: clip.movieURL)) }
        .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard let ended = event.object as? AVPlayerItem, ended === player.currentItem else { return }
            playing = false
        }
        .confirmationDialog("删除本地代理片段？", isPresented: $confirmDelete) {
            Button("删除本地片段", role: .destructive) {
                player.pause()
                player.replaceCurrentItem(with: nil)
                onDelete()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func action(_ icon: String, label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).frame(width: 44, height: 44)
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityLabel(label)
    }
}

private struct MobileProxyPlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        view.videoLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) { view.videoLayer.player = player }
}
