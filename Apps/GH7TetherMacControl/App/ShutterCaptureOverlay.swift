import AppKit
import AVFoundation
import GH7MacControlKit
import ImageIO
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

    @State private var photo: ScreeningPhoto?
    @State private var mediaError: String?
    @State private var zoomed = false
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @Namespace private var tabFlight

    private var take: CinemaProxyTake? { takes.first { $0.id == takeID } }
    private var object: GH7CardMediaObject? { objects.first { $0.id == objectID } }
    private var localURL: URL? {
        channel == .takes ? take?.fileURL : objectID.flatMap { cached[$0] }
    }
    private var isPhoto: Bool { channel == .card && [.jpeg, .raw].contains(object?.kind) }
    private var showTransport: Bool { preview.duration != nil || (localURL != nil && !isPhoto) }
    private var activeZoom: Bool { zoomed || preview.zoomed }
    private var cardPaused: Bool { cardPhase == .reading }
    private var changing: Bool { cardPhase == .pausing || cardPhase == .resuming }
    private var animation: Animation { reduceMotion ? CinemaMotion.fade : CinemaMotion.panel }

    var body: some View {
        VStack(spacing: 0) {
            header
            viewport
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            filmstrip
        }
        .background(.ultraThinMaterial)
        .background(Color(red: 0.025, green: 0.025, blue: 0.037))
        .foregroundStyle(CinemaColor.ink)
        .task(id: localURL) {
            photo = nil
            mediaError = nil
            zoomed = false
            pan = .zero
            guard preview.image == nil else { return }
            playback.load(isPhoto ? nil : localURL)
            guard let localURL, isPhoto else { return }
            let result = await Task.detached(priority: .userInitiated) { ScreeningPhoto.load(localURL) }.value
            guard !Task.isCancelled else { return }
            photo = result
            if result == nil { mediaError = "无法解码原片。仍可保存已缓存的文件。" }
        }
        .onDisappear { playback.load(nil) }
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                pill("返回素材", "arrow.left", action: back)
                Circle().fill(connected ? (cardPaused || changing ? CinemaColor.amber : CinemaColor.green) : CinemaColor.muted)
                    .frame(width: 6, height: 6)
                Text(channel.status(connected: connected, cardPaused: cardPaused, changing: changing))
                    .font(.system(size: 11)).foregroundStyle(CinemaColor.muted).lineLimit(1)
                Spacer()
                if channel == .takes {
                    pill(take?.starred == true ? "已标记精选" : "标记精选",
                         take?.starred == true ? "star.fill" : "star", accent: take?.starred == true) {
                        if let take { toggleStar(take.id) }
                    }
                    .disabled(take == nil)
                } else {
                    pill("保存原片到 Mac", "arrow.down.to.line", accent: localURL != nil, action: saveOriginal)
                        .disabled(localURL == nil)
                }
            }
            if showsChannelTabs { pickerTabs }
        }
        .padding(.horizontal, 14).frame(height: 52)
        .background(.black.opacity(0.38))
        .overlay(alignment: .bottom) { Rectangle().fill(CinemaColor.line).frame(height: 1).allowsHitTesting(false) }
    }

    private var pickerTabs: some View {
        HStack(spacing: 0) {
            ForEach(CinemaScreeningChannel.allCases, id: \.self) { option in
                Button {
                    withAnimation(animation) { selectChannel(option) }
                } label: {
                    Label(option.title, systemImage: option.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(channel == option ? CinemaColor.ink : CinemaColor.muted)
                        .frame(width: 126, height: 30)
                        .background {
                            if channel == option {
                                if reduceMotion { Capsule().fill(CinemaColor.cinemaBlueSurface) }
                                else {
                                    Capsule().fill(CinemaColor.cinemaBlueSurface)
                                        .matchedGeometryEffect(id: "screening-channel", in: tabFlight)
                                }
                            }
                        }
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(.white.opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(CinemaColor.line).allowsHitTesting(false) }
    }

    private var viewport: some View {
        ZStack {
            Color(red: 0.014, green: 0.014, blue: 0.022)
            if let image = photo?.image ?? preview.image ?? (channel == .takes && take == nil ? still : nil) ?? (progress != nil ? object?.thumbnail : nil) {
                photoCanvas(image)
            } else if showTransport {
                CinemaAVPlayerSurface(player: playback.player).allowsHitTesting(false)
            } else {
                VStack(spacing: 9) {
                    if loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: channel == .takes ? "film.stack" : "memorycard").font(.system(size: 26)) }
                    if let object, progress == nil, !loading, localURL == nil {
                        pill(object.downloadLabel, object.kind == .movie ? "play.fill" : "arrow.down",
                             accent: true) { download(object.handle) }
                        .disabled(!cardPaused)
                    } else {
                        Text(loading ? "正在读取卡内素材" : emptyMessage).font(.system(size: 13))
                    }
                }
                .foregroundStyle(CinemaColor.muted)
            }
            if let progress { transferVeil(progress) }

            VStack {
                HStack(alignment: .top) {
                    if let title = preview.title ?? (channel == .takes ? take?.title : object?.filename) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            Text(channel == .takes ? "监看代理 · 720p H.264" : mediaLine)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(CinemaColor.muted)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Spacer()
                    if channel == .takes {
                        pill("拉取卡内原片", "arrow.up.right") { selectChannel(.card) }.disabled(!connected)
                    } else if isPhoto && progress == nil && (photo != nil || preview.image != nil) {
                        pill(activeZoom ? "2× 查焦中" : "2× 放大查焦点", "magnifyingglass", accent: activeZoom) {
                            withAnimation(animation) { zoomed.toggle(); pan = .zero }
                        }
                        .help(activeZoom ? "退出放大" : "放大后拖动查看细节")
                    }
                }
                Spacer()
                if let error = mediaError ?? error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(CinemaColor.amber)
                        .padding(9).background(.black.opacity(0.84), in: Capsule())
                } else if showTransport {
                    transportBar
                }
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(CinemaColor.line).allowsHitTesting(false) }
    }

    private var emptyMessage: String {
        if channel == .takes { return "录像结束后，监看代理会显示在这里" }
        if !connected { return "连接 GH7 后可读取卡内原片" }
        if objects.isEmpty { return "没有可回看的卡内素材" }
        return object == nil ? "从下方胶片带选择原片" : "点选素材以读取原片"
    }

    private var mediaLine: String {
        guard let object else { return "卡内原片" }
        return [object.formatLabel, object.mediaDetails, (photo?.exif ?? preview.exif)].compactMap { $0 }.joined(separator: " · ")
    }

    private func photoCanvas(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let width = CGFloat(image.width)
            let height = CGFloat(image.height)
            let scale = min(geometry.size.width / width, geometry.size.height / height)
            let limitX = max(0, width * scale - geometry.size.width / 2)
            let limitY = max(0, height * scale - geometry.size.height / 2)
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(activeZoom ? 2 : 1)
                .offset(x: activeZoom ? max(-limitX, min(limitX, pan.width + drag.width)) : 0,
                        y: activeZoom ? max(-limitY, min(limitY, pan.height + drag.height)) : 0)
                .gesture(DragGesture().updating($drag) { event, state, _ in
                    if activeZoom { state = event.translation }
                }.onEnded { event in
                    guard activeZoom else { return }
                    pan = CGSize(width: max(-limitX, min(limitX, pan.width + event.translation.width)),
                                 height: max(-limitY, min(limitY, pan.height + event.translation.height)))
                })
        }
        .clipped()
    }

    private var transportBar: some View {
        let duration = preview.duration ?? playback.duration
        let time = preview.duration == nil ? playback.time : preview.position
        return HStack(spacing: 11) {
            pill("", playback.playing || preview.duration != nil ? "pause.fill" : "play.fill",
                 action: playback.togglePlayback).accessibilityLabel("播放或暂停")
            Text(CinemaProxyTake.timecode(time)).monospacedDigit()
            ScreeningScrubber(time: time, duration: duration) { playback.seek($0) }
            Text(CinemaProxyTake.timecode(duration)).monospacedDigit()
            pill("\(playback.speed.formatted())×", "speedometer", action: playback.cycleSpeed)
            Image(systemName: channel == .card ? "speaker.wave.2" : "speaker.slash")
                .help(channel == .card ? "使用原片音轨" : "监看代理无音轨")
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.black.opacity(0.79), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(CinemaColor.line).allowsHitTesting(false) }
    }

    private func transferVeil(_ transfer: GH7CardDownloadProgress) -> some View {
        VStack(spacing: 11) {
            ZStack {
                if let fraction = transfer.fraction {
                    Circle().stroke(.white.opacity(0.14), lineWidth: 3.5)
                    Circle().trim(from: 0, to: fraction)
                        .stroke(CinemaColor.amber, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: fraction)
                    Text("\(Int(fraction * 100))%").font(.system(size: 15, weight: .semibold)).monospacedDigit()
                } else { ProgressView() }
            }.frame(width: 62, height: 62)
            Text("正在拉取卡内原片").font(.system(size: 14, weight: .semibold))
            let total = transfer.totalBytes.map { String(format: "%.1f", Double($0) / 1_000_000) } ?? "未知"
            Text(String(format: "%.1f / %@ MB · %.2f MB/s", Double(transfer.bytesWritten) / 1_000_000,
                        total, transfer.megabytesPerSecond))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(CinemaColor.muted)
            pill("取消传输", "xmark", action: cancel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.75))
    }

    private var filmstrip: some View {
        HStack(spacing: 0) {
            if channel == .card && storages.count > 1 {
                Menu {
                    ForEach(storages, id: \.self) { storage in
                        Button(storageLabel(storage)) { selectStorage(storage) }
                    }
                } label: {
                    Label(selectedStorage.map(storageLabel) ?? "存储卡", systemImage: "memorycard")
                        .font(.system(size: 11, weight: .semibold))
                }.menuStyle(.borderlessButton).frame(width: 96).padding(.leading, 12)
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    if channel == .takes {
                        ForEach(takes) { item in
                            clip(title: item.title, badge: item.starred ? "★ 精选" : "代理",
                                 info: CinemaProxyTake.timecode(item.duration), image: item.thumbnail,
                                 selected: item.id == takeID) { selectTake(item.id) }
                        }
                    } else {
                        ForEach(objects) { item in
                            clip(title: item.filename, badge: item.formatLabel,
                                 info: cached[item.id] == nil ? "☁ 卡内" : "✓ 已缓存", image: item.thumbnail,
                                 selected: item.id == objectID) { selectObject(item.id) }
                        }
                        if hasMore { pill("加载更多", "ellipsis", action: loadMore).disabled(loading || progress != nil) }
                    }
                }.padding(.horizontal, 14)
            }.scrollIndicators(.hidden)
        }
        .frame(height: 76)
        .background(.black.opacity(0.33))
        .overlay(alignment: .top) { Rectangle().fill(CinemaColor.line).frame(height: 1).allowsHitTesting(false) }
    }

    private func clip(title: String, badge: String, info: String, image: CGImage?, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Color(red: 0.065, green: 0.07, blue: 0.09)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill().opacity(0.48)
                }
                LinearGradient(colors: [.black.opacity(0.74), .clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 0) {
                    Text(badge).foregroundStyle(CinemaColor.amber)
                    Spacer()
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Text(info).font(.system(size: 9)).foregroundStyle(CinemaColor.muted)
                }.font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 116, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? CinemaColor.cinemaBlue : CinemaColor.line, lineWidth: 1.25).allowsHitTesting(false) }
        }.buttonStyle(CinemaButtonStyle())
    }

    private func pill(_ title: String, _ icon: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                if !title.isEmpty { Text(title) }
            }
            .font(.system(size: 11, weight: .semibold))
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

    private func saveOriginal() {
        guard let object, let localURL else { return }
        let panel = NSSavePanel()
        guard preview.image == nil else { return }
        let name = object.filename.replacingOccurrences(of: "\\", with: "/")
        panel.nameFieldStringValue = (name as NSString).lastPathComponent
        panel.begin { result in
            guard result == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                do {
                    try await Task.detached(priority: .utility) {
                        let accessed = destination.startAccessingSecurityScopedResource()
                        defer { if accessed { destination.stopAccessingSecurityScopedResource() } }
                        try FileManager.default.copyItem(at: localURL, to: destination)
                    }.value
                    mediaError = nil
                } catch { mediaError = "保存失败：\(error.localizedDescription)" }
            }
        }
    }
}

private struct ScreeningScrubber: View {
    let time: Double
    let duration: Double
    let seek: (Double) -> Void
    private var fraction: Double { duration > 0 ? min(1, max(0, time / duration)) : 0 }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 12)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14)).frame(height: 3.5).padding(.horizontal, 6)
                Capsule().fill(LinearGradient(colors: [CinemaColor.amber, Color(red: 1, green: 0.83, blue: 0.42)],
                                               startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * fraction, height: 3.5).offset(x: 6)
                Circle().fill(.white).frame(width: 11, height: 11)
                    .shadow(color: CinemaColor.amber.opacity(0.62), radius: 4)
                    .offset(x: 0.5 + width * fraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard duration > 0 else { return }
                seek(duration * min(1, max(0, (value.location.x - 6) / width)))
            })
        }
        .frame(height: 22)
        .accessibilityLabel("播放进度")
        .accessibilityValue(CinemaProxyTake.timecode(time))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: seek(min(duration, time + 5))
            case .decrement: seek(max(0, time - 5))
            @unknown default: break
            }
        }
    }
}

private struct ScreeningPhoto {
    let image: CGImage
    let exif: String?

    static func load(_ url: URL) -> Self? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let extent = max(properties?[kCGImagePropertyPixelWidth as String] as? Int ?? 0,
                         properties?[kCGImagePropertyPixelHeight as String] as? Int ?? 0)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: extent > 0 ? extent : 8_192,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { return nil }
        let exif = properties?[kCGImagePropertyExifDictionary as String] as? [String: Any]
        var detail: [String] = []
        if let f = exif?[kCGImagePropertyExifFNumber as String] as? Double { detail.append(String(format: "ƒ/%.1f", f)) }
        if let time = exif?[kCGImagePropertyExifExposureTime as String] as? Double, time > 0 {
            detail.append(time >= 1 ? String(format: "%.1fs", time) : String(format: "1/%.0fs", 1 / time))
        }
        if let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first { detail.append("ISO \(iso)") }
        return Self(image: image, exif: detail.isEmpty ? nil : detail.joined(separator: " · "))
    }
}

@MainActor final class CinemaScreeningPlayer: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var playing = false
    @Published private(set) var speed = 1.0
    private var token: Any?
    private var url: URL?

    init() {
        token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] position in
            Task { @MainActor in self?.observePosition(position) }
        }
    }

    deinit { if let token { player.removeTimeObserver(token) } }

    func load(_ url: URL?) {
        guard self.url != url else { return }
        self.url = url
        time = 0
        duration = 0
        playing = url != nil
        player.pause()
        player.replaceCurrentItem(with: url.map { AVPlayerItem(url: $0) })
        if url != nil { player.playImmediately(atRate: Float(speed)) }
    }

    func togglePlayback() {
        guard url != nil else { return }
        playing.toggle()
        if playing {
            if duration > 0 && time >= duration - 0.04 { seek(0) }
            player.playImmediately(atRate: Float(speed))
        } else { player.pause() }
    }

    func seek(_ seconds: Double) {
        time = max(0, seconds)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func cycleSpeed() {
        speed = speed == 0.5 ? 1 : speed == 1 ? 2 : 0.5
        if playing { player.playImmediately(atRate: Float(speed)) }
    }

    private func observePosition(_ position: CMTime) {
        guard url != nil, position.seconds.isFinite else { return }
        time = max(0, position.seconds)
        if let seconds = player.currentItem?.duration.seconds, seconds.isFinite { duration = seconds }
        if duration > 0, time >= duration - 0.025, player.rate == 0 { playing = false }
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
    @State private var filter = GH7CardMediaFilter.all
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
                        if let error { Text(error).font(.system(size: 12)).foregroundStyle(CinemaColor.batteryAmber) }
                    }
                }.scrollIndicators(.visible)
            }
            Spacer(minLength: 0)
        }
        .padding(17).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CinemaColor.railOuter)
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
                        .foregroundStyle(take.starred ? CinemaColor.amber : CinemaColor.muted)
                }.buttonStyle(CinemaButtonStyle()).accessibilityLabel(take.starred ? "取消精选" : "标记精选")
            }.padding(9)
        }
        .background(CinemaColor.railInner)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(CinemaColor.line) }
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
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(CinemaColor.line) }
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
