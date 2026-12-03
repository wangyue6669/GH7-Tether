import AppKit
import AVFoundation
import GH7MacControlKit
import SwiftUI

struct ShutterCaptureOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let frame: CGImage
    let image: CGRect
    let began: TimeInterval
    let showDestination: Bool
    static let duration: TimeInterval = 0.62

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { _ in
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - began)
            let p = max(0, min(1, (elapsed - 0.075) / (Self.duration - 0.075)))
            ZStack {
                if elapsed < 0.110 {
                    if reduceMotion {
                        Color.black.opacity(0.44 * (1 - elapsed / 0.110))
                            .frame(width: image.width, height: image.height).position(x: image.midX, y: image.midY)
                    } else {
                        blades(progress: min(1, elapsed / 0.044) * min(1, (0.110 - elapsed) / 0.043))
                            .frame(width: image.width, height: image.height).position(x: image.midX, y: image.midY)
                    }
                }
                if elapsed >= 0.075 && showDestination {
                    let destination = Self.destination(in: image)
                    let start = CGPoint(x: image.midX, y: image.midY)
                    filmPicture(frame, width: reduceMotion ? 70 : 200 - 130 * p,
                                height: reduceMotion ? 43 : 126 - 83 * p)
                        .rotationEffect(.degrees(reduceMotion ? 0 : 13 * sin(.pi * p)))
                        .opacity(reduceMotion ? 1 - p : (1 - pow(p, 5)))
                        .position(reduceMotion ? destination : CinemaOptics.filmPath(progress: p, from: start, to: destination))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func destination(in image: CGRect) -> CGPoint {
        CGPoint(x: image.maxX - 49, y: image.maxY - 34)
    }

    private func blades(progress: Double) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = hypot(size.width, size.height) * 0.72
            let opening = 1 - max(0, min(1, progress))
            let step = 2 * Double.pi / Double(CinemaOptics.bladeCount)
            func p(_ angle: Double, _ r: CGFloat) -> CGPoint {
                CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
            }
            for blade in 0..<CinemaOptics.bladeCount {
                let a = Double(blade) * step
                var shape = Path()
                shape.move(to: p(a - 0.08, radius))
                shape.addArc(center: center, radius: radius, startAngle: .radians(a - 0.08),
                             endAngle: .radians(a + step + 0.08), clockwise: false)
                shape.addLine(to: p(a + step + 0.48, radius * opening))
                shape.addLine(to: p(a + 0.48, radius * opening))
                shape.closeSubpath()
                context.fill(shape, with: .color(blade.isMultiple(of: 2) ? .black : Color(white: 0.025)))
            }
        }
        .clipped()
    }
}

func filmPicture(_ frame: CGImage, width: CGFloat, height: CGFloat) -> some View {
    Image(decorative: frame, scale: 1).resizable().scaledToFill()
        .frame(width: width, height: height)
        .clipped()
        .overlay { Rectangle().strokeBorder(.white.opacity(0.95), lineWidth: 2.5).allowsHitTesting(false) }
}

struct FilmSlot: View {
    let frame: CGImage
    let count: Int
    let image: CGRect
    let review: () -> Void

    var body: some View {
        Button(action: review) {
            filmPicture(frame, width: 70, height: 43)
                .overlay(alignment: .topTrailing) {
                    Text(String(count)).font(.cinemaMono)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.87), in: Capsule())
                        .offset(x: 6, y: -6)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle())
        .accessibilityLabel("回看最近一张取景抓拍，当前会话 \(count) 张")
        .position(ShutterCaptureOverlay.destination(in: image))
    }
}


// MARK: - Screening room

struct CinemaScreeningPreview {
    var image: CGImage?
    var title: String?
    var duration: Double?
    var position: Double = 0
    var zoomed = false
    var exif: String?
    var buffered: [ClosedRange<Double>] = []
    var interactive = false
}

@MainActor struct CinemaScreeningRoom: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var channel: CinemaScreeningChannel
    let connected: Bool
    let cardPhase: GH7CardBrowsePhase
    let takes: [CinemaProxyTake]
    let objects: [GH7CardMediaObject]
    let cached: [UInt32: URL]
    let progress: GH7CardDownloadProgress?
    let loading: Bool
    let hasMore: Bool
    var storages: [UInt32] = []
    var selectedStorage: UInt32?
    let error: String?
    let takeID: UUID?
    let objectID: UInt32?
    @ObservedObject var playback: CinemaScreeningPlayer
    var preview = CinemaScreeningPreview()
    var still: CGImage?
    var cardFilter: Binding<GH7CardMediaFilter> = .constant(.all)
    var cardPhoto: (handle: UInt32, image: CGImage, isEmbeddedPreview: Bool)?
    var cardPhotoLoading = false
    var returnToCamera: (() -> Void)?
    let back: () -> Void
    let selectChannel: (CinemaScreeningChannel) -> Void
    let selectTake: (UUID) -> Void
    let selectObject: (UInt32) -> Void
    let selectStorage: (UInt32) -> Void
    let loadMore: () -> Void
    let cancel: () -> Void
    var download: (UInt32) -> Void = { _ in }
    let toggleStar: (UUID) -> Void
    var showsChannelTabs = true

    @State private var mediaError: String?
    @State private var savedURL: URL?
    @State private var exportAttempt: UUID?
    @State private var exportPending = false
    @State private var zoomed = false
    @State private var simulatedPlaying = false
    @State private var simulatedPosition = 0.0
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    private var take: CinemaProxyTake? { takes.first { $0.id == takeID } }
    private var object: GH7CardMediaObject? { objects.first { $0.id == objectID } }
    private var cachedURL: URL? { objectID.flatMap { cached[$0] } }
    private var isPhoto: Bool { channel == .card && [.jpeg, .raw].contains(object?.kind) }
    private var cardImage: CGImage? { cardPhoto?.handle == objectID ? cardPhoto?.image : nil }
    private var showTransport: Bool { preview.duration != nil || take != nil || object?.kind == .movie }
    private var activeZoom: Bool { zoomed || preview.zoomed }
    private var animation: Animation { reduceMotion ? CinemaMotion.fade : CinemaMotion.panel }

    var body: some View {
        VStack(spacing: 0) {
            header
            viewport.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            filmstrip
        }
        .background(Color(red: 0.025, green: 0.025, blue: 0.037))
        .foregroundStyle(CinemaColor.ink)
        .task(id: take?.fileURL) {
            if channel == .takes, preview.image == nil { playback.load(take?.fileURL) }
        }
        .task(id: simulatedPlaying) {
            guard preview.interactive, simulatedPlaying, let duration = preview.duration else { return }
            while simulatedPlaying {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                simulatedPosition = min(duration, simulatedPosition + 0.1 * playback.speed)
                if simulatedPosition == duration { simulatedPlaying = false }
            }
        }
        .onChange(of: takeID) { resetSimulatedPlayback() }
        .onChange(of: objectID) {
            resetSimulatedPlayback()
            mediaError = nil
            savedURL = nil
            exportAttempt = nil
            exportPending = false
            zoomed = false
            pan = .zero
        }
        .onChange(of: cachedURL) { _, ready in
            guard exportPending, let ready else { return }
            exportPending = false
            saveOriginal(ready)
        }
        .onChange(of: error) { if error != nil { exportPending = false } }
    }

    private var header: some View {
        Group {
            if channel == .card { cardHeader }
            else {
                HStack(spacing: 10) {
                    pill("返回素材", "arrow.left", action: back)
                    Spacer()
                    if showsChannelTabs {
                        pill("相机卡", "memorycard") { selectChannel(.card) }.disabled(!connected)
                    }
                    pill(take?.starred == true ? "已标记精选" : "标记精选",
                         take?.starred == true ? "star.fill" : "star", accent: take?.starred == true) {
                        if let take { toggleStar(take.id) }
                    }.disabled(take == nil)
                }
            }
        }
        .padding(.horizontal, 14).frame(height: 54)
        .background(.black.opacity(0.38))
        .overlay(alignment: .bottom) { Rectangle().fill(CinemaColor.line).frame(height: 1) }
    }

    private var cardHeader: some View {
        HStack(spacing: 10) {
            pill("", "chevron.left", action: back).help("返回素材").accessibilityLabel("返回素材")
            if !storages.isEmpty {
                Menu {
                    ForEach(storages, id: \.self) { storage in Button(storageLabel(storage)) { selectStorage(storage) } }
                } label: {
                    Label(selectedStorage.map(storageLabel) ?? "存储卡", systemImage: "memorycard")
                        .font(.system(size: 11, weight: .semibold))
                }.menuStyle(.borderlessButton).fixedSize()
            }
            Picker("素材类型", selection: cardFilter) {
                ForEach(GH7CardMediaFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 150)
            Spacer(minLength: 5)
            if let object {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(object.filename).font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .truncationMode(.middle)
                    Text(mediaLine(object)).font(.system(size: 10, design: .monospaced)).foregroundStyle(CinemaColor.muted)
                }
                .lineLimit(1).padding(.horizontal, 9).padding(.vertical, 5)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }
            if let cached = savedURL ?? cachedURL {
                pill("", "folder") { NSWorkspace.shared.activateFileViewerSelecting([cached]) }
                    .help("在访达中显示").accessibilityLabel("在访达中显示")
            }
            pill("导出原片", "arrow.down.to.line", accent: true, action: startExport)
                .disabled(object == nil || cardPhase != .reading || exportPending || progress != nil || preview.image != nil)
            pill("返回取景", "video", action: returnToCamera ?? back)
        }
    }

    private var viewport: some View {
        ZStack {
            Color(red: 0.014, green: 0.014, blue: 0.022)
            if let image = cardImage ?? preview.image ?? (channel == .takes && take == nil ? still : nil) {
                photoCanvas(image)
            } else if showTransport {
                CinemaAVPlayerSurface(player: playback.player).allowsHitTesting(false)
                if playback.loading { ProgressView("正在准备播放").controlSize(.small) }
            } else {
                if let thumbnail = object?.thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().opacity(0.32)
                }
                VStack(spacing: 9) {
                    if loading || cardPhotoLoading { ProgressView().controlSize(.small) }
                    else { Image(systemName: channel == .takes ? "film.stack" : "memorycard").font(.system(size: 26)) }
                    Text(cardPhotoLoading ? "正在读取高清预览" : "从下方胶片条选择素材").font(.system(size: 13))
                }.foregroundStyle(CinemaColor.muted)
            }
            VStack(spacing: 8) {
                HStack(alignment: .top) {
                    if channel == .takes, let title = preview.title ?? take?.title {
                        Text(title).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .padding(9).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                    }
                    Spacer()
                    if isPhoto && (cardImage != nil || preview.image != nil) {
                        pill(activeZoom ? "2.5× 查焦中" : "2.5× 查焦点", "magnifyingglass", accent: activeZoom) {
                            withAnimation(animation) { zoomed.toggle(); pan = .zero }
                        }.help(activeZoom ? "退出放大" : "放大后拖动查看细节")
                    }
                }
                if let progress { HStack { Spacer(); transferBadge(progress) } }
                Spacer()
                if let error = mediaError ?? playback.error ?? error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(CinemaColor.red)
                        .padding(9).background(.black.opacity(0.84), in: Capsule())
                }
                if showTransport { transportBar }
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(CinemaColor.line).allowsHitTesting(false) }
    }

    private func mediaLine(_ item: GH7CardMediaObject) -> String {
        let size = item.byteCount.flatMap(Int64.init(exactly:)).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        let status: String?
        if item.kind == .movie { status = playback.error == nil && (playback.hasItem || preview.duration != nil) ? "流式回看" : nil }
        else if cardPhoto?.isEmbeddedPreview == true || (item.kind == .raw && preview.image != nil) { status = "内嵌高清预览" }
        else if cardImage != nil || preview.image != nil { status = "高清预览" }
        else { status = nil }
        return [item.formatLabel, size, status].compactMap { $0 }.joined(separator: " · ")
    }

    private func photoCanvas(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let width = CGFloat(image.width)
            let height = CGFloat(image.height)
            let scale = min(geometry.size.width / width, geometry.size.height / height)
            let zoom = 2.5
            let limitX = max(0, (width * scale * zoom - geometry.size.width) / 2)
            let limitY = max(0, (height * scale * zoom - geometry.size.height) / 2)
            Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(activeZoom ? zoom : 1)
                .offset(x: activeZoom ? max(-limitX, min(limitX, pan.width + drag.width)) : 0,
                        y: activeZoom ? max(-limitY, min(limitY, pan.height + drag.height)) : 0)
                .gesture(DragGesture().updating($drag) { event, state, _ in
                    if activeZoom { state = event.translation }
                }.onEnded { event in
                    guard activeZoom else { return }
                    pan = CGSize(width: max(-limitX, min(limitX, pan.width + event.translation.width)),
                                 height: max(-limitY, min(limitY, pan.height + event.translation.height)))
                })
        }.clipped()
    }

    private var transportBar: some View {
        let duration = preview.duration ?? playback.duration
        let time = preview.interactive ? simulatedPosition : (preview.duration == nil ? playback.time : preview.position)
        let playing = preview.interactive ? simulatedPlaying : (playback.playing || preview.duration != nil)
        return HStack(spacing: 10) {
            pill("", playing ? "pause.fill" : "play.fill") {
                if preview.interactive {
                    if simulatedPosition >= duration { simulatedPosition = 0 }
                    simulatedPlaying.toggle()
                } else { playback.togglePlayback() }
            }.accessibilityLabel("播放或暂停")
            if channel == .card {
                pill("", "chevron.left") { stepPlayback(-1) }.help("上一帧").accessibilityLabel("上一帧")
                pill("", "chevron.right") { stepPlayback(1) }.help("下一帧").accessibilityLabel("下一帧")
            }
            Text(CinemaProxyTake.timecode(time)).monospacedDigit()
            ScreeningScrubber(time: time, duration: duration,
                              buffered: preview.duration == nil ? playback.buffered : preview.buffered) { position in
                if preview.interactive { simulatedPosition = position }
                else { playback.seek(position) }
            }
            Text(CinemaProxyTake.timecode(duration)).monospacedDigit()
            pill("\(playback.speed.formatted())×", "speedometer", action: playback.cycleSpeed)
            Image(systemName: channel == .card ? "speaker.wave.2" : "speaker.slash")
                .help(channel == .card ? "使用原片音轨" : "监看代理无音轨")
        }
        .font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 7)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(CinemaColor.line).allowsHitTesting(false) }
    }

    private func transferBadge(_ transfer: GH7CardDownloadProgress) -> some View {
        HStack(spacing: 8) {
            if let fraction = transfer.fraction { ProgressView(value: fraction).frame(width: 64) }
            else { ProgressView().controlSize(.small) }
            Text(String(format: "导出 %.1f / %@ MB · %.2f MB/s", Double(transfer.bytesWritten) / 1_000_000,
                        transfer.totalBytes.map { String(format: "%.1f", Double($0) / 1_000_000) } ?? "—",
                        transfer.megabytesPerSecond)).font(.cinemaMono)
            pill("", "xmark") { exportPending = false; cancel() }.accessibilityLabel("取消导出")
        }
        .padding(6).background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 8))
    }

    private func resetSimulatedPlayback() {
        simulatedPlaying = false
        simulatedPosition = 0
    }

    private func stepPlayback(_ frames: Int) {
        if preview.interactive, let duration = preview.duration {
            simulatedPlaying = false
            simulatedPosition = min(duration, max(0, simulatedPosition + Double(frames) / 30))
        } else { playback.step(frames) }
    }

    private var filmstrip: some View {
        ScrollViewReader { strip in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    if channel == .takes {
                        ForEach(takes) { item in
                            clip(title: item.title, badge: item.starred ? "★ 精选" : "代理",
                                 info: CinemaProxyTake.timecode(item.duration), image: item.thumbnail,
                                 selected: item.id == takeID) { selectTake(item.id) }
                        }
                    } else {
                        ForEach(objects.filter { cardFilter.wrappedValue.includes($0.kind) }) { item in
                            clip(title: item.filename, badge: item.formatLabel,
                                 info: cached[item.id] == nil ? "" : "已缓存", image: item.thumbnail,
                                 selected: item.id == objectID) { selectObject(item.id) }.id(item.id)
                        }
                        if hasMore {
                            let pageTrigger = CinemaCardPagination.automaticTrigger(
                                filter: cardFilter.wrappedValue, objectCount: objects.count)
                            pill("加载更多", "ellipsis", action: loadMore).disabled(loading || progress != nil)
                                .task(id: pageTrigger) {
                                    guard pageTrigger != nil, cardFilter.wrappedValue == .all,
                                          !Task.isCancelled, !loading, progress == nil else { return }
                                    loadMore()
                                }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .animation(animation, value: cardFilter.wrappedValue)
            }
            .scrollIndicators(.hidden)
            .onChange(of: objectID, initial: true) { _, id in
                if let id { strip.scrollTo(id, anchor: .center) }
            }
        }
        .frame(height: 94)
        .background(.black.opacity(0.33))
        .overlay(alignment: .top) { Rectangle().fill(CinemaColor.line).frame(height: 1).allowsHitTesting(false) }
    }

    private func clip(title: String, badge: String, info: String, image: CGImage?, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Color(red: 0.065, green: 0.07, blue: 0.09)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill().opacity(selected ? 0.80 : 0.58)
                } else {
                    Image(systemName: "film").font(.system(size: 18)).foregroundStyle(CinemaColor.muted)
                }
                LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(badge).foregroundStyle(CinemaColor.cinemaBlue)
                    Spacer()
                    Text(title).lineLimit(1).truncationMode(.middle)
                    if !info.isEmpty { Text(info).font(.system(size: 9)).foregroundStyle(CinemaColor.muted) }
                }.font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 132, height: 74).clipShape(RoundedRectangle(cornerRadius: 8))
            .modifier(CinemaMediaCardFeedback(radius: 8, selected: selected))
        }.buttonStyle(CinemaButtonStyle())
    }

    private func pill(_ title: String, _ icon: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                if !title.isEmpty { Text(title) }
            }.font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent ? CinemaColor.cinemaBlue : CinemaColor.ink)
                .padding(.horizontal, 10).frame(minHeight: 29)
                .background(.white.opacity(accent ? 0.12 : 0.07), in: Capsule())
                .overlay { Capsule().strokeBorder(accent ? CinemaColor.cinemaBlue.opacity(0.45) : CinemaColor.line).allowsHitTesting(false) }
                .contentShape(Capsule())
        }.buttonStyle(CinemaButtonStyle())
    }

    private func storageLabel(_ id: UInt32) -> String {
        switch id {
        case .max: return "全部卡槽"
        case 0x00010001: return "卡 1"
        case 0x00020001: return "卡 2"
        default: return String(format: "0x%08X", id)
        }
    }

    private func startExport() {
        guard let object else { return }
        if let cachedURL, FileManager.default.fileExists(atPath: cachedURL.path) { saveOriginal(cachedURL) }
        else { exportPending = true; download(object.handle) }
    }

    private func saveOriginal(_ source: URL) {
        guard let object, preview.image == nil else { return }
        let attempt = UUID()
        exportAttempt = attempt
        let panel = NSSavePanel()
        let name = object.filename.replacingOccurrences(of: "\\", with: "/")
        panel.nameFieldStringValue = (name as NSString).lastPathComponent
        panel.begin { result in
            guard result == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                do {
                    try await Task.detached(priority: .utility) {
                        let accessed = destination.startAccessingSecurityScopedResource()
                        defer { if accessed { destination.stopAccessingSecurityScopedResource() } }
                        try CinemaOriginalExport.save(source, to: destination)
                    }.value
                    guard exportAttempt == attempt else { return }
                    savedURL = destination
                    mediaError = nil
                } catch {
                    if exportAttempt == attempt { mediaError = "无法保存原片，请检查目标文件夹权限和剩余空间。" }
                }
            }
        }
    }
}

private struct ScreeningScrubber: View {
    let time: Double
    let duration: Double
    let buffered: [ClosedRange<Double>]
    let seek: (Double) -> Void
    @GestureState private var dragTime: Double?
    private func fraction(_ seconds: Double) -> Double { duration > 0 ? min(1, max(0, seconds / duration)) : 0 }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 12)
            let played = fraction(dragTime ?? time)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14)).frame(height: 3.5).padding(.horizontal, 6)
                ForEach(Array(buffered.enumerated()), id: \.offset) { _, range in
                    let start = fraction(range.lowerBound)
                    Capsule().fill(CinemaColor.cinemaBlue.opacity(0.85))
                        .frame(width: width * (fraction(range.upperBound) - start), height: 3.5)
                        .offset(x: 6 + width * start)
                }
                Capsule().fill(CinemaColor.cinemaBlue).frame(width: width * played, height: 3.5).offset(x: 6)
                Circle().fill(.white).frame(width: 11, height: 11).offset(x: 0.5 + width * played)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragTime) { value, time, _ in
                    time = duration * min(1, max(0, (value.location.x - 6) / width))
                }
                .onEnded { value in
                    if duration > 0 { seek(duration * min(1, max(0, (value.location.x - 6) / width))) }
                })
        }
        .frame(height: 22)
        .accessibilityLabel("播放进度").accessibilityValue(CinemaProxyTake.timecode(time))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: seek(min(duration, time + 5))
            case .decrement: seek(max(0, time - 5))
            @unknown default: break
            }
        }
    }
}

private struct CinemaAVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.wantsLayer = true
        if let layer = view.layer as? AVPlayerLayer {
            layer.player = player
            layer.videoGravity = .resizeAspect
        }
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }

    final class PlayerView: NSView {
        override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    }
}

struct CinemaMediaLibrary: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let channel: CinemaScreeningChannel
    let takes: [CinemaProxyTake]
    let objects: [GH7CardMediaObject]
    let loading: Bool
    let error: String?
    let hasMore: Bool
    let storages: [UInt32]
    let selectedStorage: UInt32?
    let selectChannel: (CinemaScreeningChannel) -> Void
    let selectTake: (UUID) -> Void
    let selectPhoto: (UInt32) -> Void
    let selectStorage: (UInt32) -> Void
    let loadMore: () -> Void
    let toggleStar: (UUID) -> Void
    let proxyBytes: Int64
    let clearProxy: () -> Void
    var showsChannelTabs = true
    var noExposedVideoNotice = GH7CardMediaFilter.noExposedVideoNotice
    var noExposedVideoAction = "查看场记代理"
    var openVideoFallback: (() -> Void)?
    @Binding var filter: GH7CardMediaFilter
    private var filteredObjects: [GH7CardMediaObject] { objects.filter { filter.includes($0.kind) } }
    private var showsNoVideoNotice: Bool {
        !loading && (filter.showsNoVideoNotice(in: objects) || (filter == .video && objects.isEmpty && error == nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                if showsChannelTabs {
                    HStack(spacing: 3) {
                        ForEach(CinemaScreeningChannel.allCases, id: \.self) { entry in
                            Button { selectChannel(entry) } label: {
                                Label(entry.title, systemImage: entry == .card ? "sdcard" : "play.rectangle")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(channel == entry ? CinemaColor.cinemaBlue : CinemaColor.muted)
                                    .padding(.horizontal, 11).frame(height: 31)
                                    .background(channel == entry ? CinemaColor.cinemaBlueSurface : .clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(CinemaButtonStyle())
                            .accessibilityAddTraits(entry == channel ? .isSelected : [])
                        }
                    }
                    .padding(3).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer()
                if channel == .takes {
                    Text(ByteCountFormatter.string(fromByteCount: proxyBytes, countStyle: .file))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(CinemaColor.muted)
                    Button("清空缓存", systemImage: "trash", action: clearProxy)
                        .buttonStyle(CinemaButtonStyle()).foregroundStyle(CinemaColor.red)
                        .disabled(proxyBytes == 0)
                }
                if channel == .card {
                    Picker("素材", selection: $filter) {
                        ForEach(GH7CardMediaFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 176)
                }
                if channel == .card && storages.count > 1 {
                    Menu {
                        ForEach(storages, id: \.self) { id in Button(storageLabel(id)) { selectStorage(id) } }
                    } label: {
                        Text(selectedStorage.map(storageLabel) ?? "存储卡")
                    }.menuStyle(.borderlessButton).frame(width: 92)
                }
            }
            if channel == .takes && takes.isEmpty {
                ContentUnavailableView("尚无场记", systemImage: "play.rectangle",
                                       description: Text("录像结束后可在此播放本次会话的 720p 代理。"))
            } else if channel == .card && objects.isEmpty && !loading && !showsNoVideoNotice {
                ContentUnavailableView("暂无卡内素材", systemImage: "sdcard",
                                       description: Text(error ?? "相机目录未返回照片或视频。"))
            } else {
                ScrollView {
                    if channel == .takes {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 135), spacing: 12), count: 3), spacing: 12) {
                            ForEach(takes) { take in takeCard(take) }
                        }
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 110), spacing: 10), count: 4), spacing: 10) {
                            ForEach(filteredObjects) { item in photoCard(item) }
                        }
                        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel, value: filter)
                        if showsNoVideoNotice {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(noExposedVideoNotice)
                                    .font(.system(size: 12)).foregroundStyle(CinemaColor.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button(noExposedVideoAction) {
                                    if let openVideoFallback { openVideoFallback() }
                                    else { selectChannel(.takes) }
                                }.buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                        } else if filteredObjects.isEmpty && !loading {
                            Text("当前筛选页没有符合条件的素材").foregroundStyle(CinemaColor.muted)
                        }
                        if loading { ProgressView().controlSize(.small).padding() }
                        if hasMore && !loading { Button("加载更多", action: loadMore).padding() }
                        if let error { Text(error).font(.system(size: 12)).foregroundStyle(CinemaColor.red) }
                    }
                }.scrollIndicators(.visible)
            }
            Spacer(minLength: 0)
        }
        .padding(17).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CinemaColor.railOuter)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: channel)
    }

    private func takeCard(_ take: CinemaProxyTake) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { selectTake(take.id) } label: {
                thumbnail(take.thumbnail, ratio: 16 / 9, fallback: "video")
                    .overlay { Image(systemName: "play.fill").font(.system(size: 14, weight: .semibold))
                        .frame(width: 38, height: 38).background(.black.opacity(0.66), in: Circle())
                        .overlay { Circle().strokeBorder(.white.opacity(0.23)) } }
                    .overlay(alignment: .topLeading) { badge("720P", tint: CinemaColor.cinemaBlue).padding(7) }
                    .overlay(alignment: .bottomTrailing) { badge(CinemaProxyTake.timecode(take.duration), tint: .white).padding(7) }
                    .contentShape(Rectangle())
            }.buttonStyle(CinemaButtonStyle()).accessibilityLabel("播放 \(take.title)")
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(take.title).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text("1280×720 · H.264").font(.system(size: 10, design: .monospaced)).foregroundStyle(CinemaColor.muted)
                }
                Spacer()
                Button { toggleStar(take.id) } label: {
                    Image(systemName: take.starred ? "star.fill" : "star")
                        .foregroundStyle(take.starred ? CinemaColor.cinemaBlue : CinemaColor.muted)
                }.buttonStyle(CinemaButtonStyle()).accessibilityLabel(take.starred ? "取消精选" : "标记精选")
            }.padding(9)
        }
        .background(CinemaColor.railInner)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .modifier(CinemaMediaCardFeedback(radius: 9, selected: false))
    }

    private func photoCard(_ item: GH7CardMediaObject) -> some View {
        Button { selectPhoto(item.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                thumbnail(item.thumbnail, ratio: 4 / 3, fallback: item.kind == .movie ? "play.circle.fill" : "photo")
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(alignment: .topLeading) { badge(item.formatLabel, tint: CinemaColor.cinemaBlue).padding(5) }
                Text(item.filename).font(.system(size: 11, weight: .medium, design: .monospaced)).lineLimit(1)
                if item.kind == .movie {
                    Text(item.mediaDetails).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(CinemaColor.muted).lineLimit(2)
                }
            }
            .padding(8).background(CinemaColor.railInner, in: RoundedRectangle(cornerRadius: 8))
            .modifier(CinemaMediaCardFeedback(radius: 8, selected: false))
            .contentShape(Rectangle())
        }.buttonStyle(CinemaButtonStyle())
    }

    private func thumbnail(_ image: CGImage?, ratio: CGFloat, fallback: String) -> some View {
        Color.clear.aspectRatio(ratio, contentMode: .fit)
            .background {
                GeometryReader { rect in
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .frame(width: rect.size.width, height: rect.size.height)
                    } else {
                        Image(systemName: fallback).font(.system(size: 22))
                            .foregroundStyle(CinemaColor.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.background(CinemaColor.cinemaBlueSurface)
            }
            .clipped()
    }

    private func badge(_ title: String, tint: Color) -> some View {
        Text(title).font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(tint).padding(.horizontal, 5).padding(.vertical, 3)
            .background(.black.opacity(0.73), in: RoundedRectangle(cornerRadius: 3))
    }

    private func storageLabel(_ id: UInt32) -> String {
        switch id {
        case .max: return "全部卡槽"
        case 0x10001: return "卡 1"
        case 0x20001: return "卡 2"
        default: return String(format: "0x%08X", id)
        }
    }
}


private struct CinemaMediaCardFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let radius: CGFloat
    let selected: Bool

    func body(content: Content) -> some View {
        let motion = reduceMotion ? CinemaMotion.fade : CinemaMotion.hud
        return content
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(selected ? CinemaColor.cinemaBlue : (hovered ? .white.opacity(0.26) : CinemaColor.line),
                                  lineWidth: selected ? 1.25 : 1)
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
            .animation(motion, value: hovered)
            .animation(motion, value: selected)
    }
}
