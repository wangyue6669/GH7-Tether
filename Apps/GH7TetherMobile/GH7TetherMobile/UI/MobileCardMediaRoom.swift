import AVKit
import SwiftUI
import UIKit

@MainActor struct MobileCardMediaRoom: View {
    @ObservedObject var usb: GH7MobileUSBSession
    let policy: GH7FlowMediaPolicy
    let showAlternative: () -> Void
    @State private var filter = GH7CardMediaFilter.all
    @State private var selected: GH7CardMediaObject?

    var body: some View {
        Group {
            if let selected {
                MobileCardMediaDetail(object: selected, localURL: usb.cachedCardFiles[selected.id],
                    progress: usb.cardProgress, error: usb.cardError,
                    download: { usb.downloadCardObject(handle: selected.id) },
                    cancel: usb.cancelCardDownload, back: {
                        usb.cancelCardDownload()
                        self.selected = nil
                    })
            } else {
                library
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .onAppear { _ = usb.enterCardBrowse() }
        .onDisappear { usb.exitCardBrowse() }
    }

    private var library: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("素材", selection: $filter) {
                    ForEach(GH7CardMediaFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 230)
                Spacer()
                if usb.cardStorages.count > 1 {
                    Menu {
                        ForEach(usb.cardStorages, id: \.self) { storage in
                            Button(storageName(storage)) { usb.selectCardStorage(storage) }
                        }
                    } label: {
                        Label(usb.selectedCardStorage.map(storageName) ?? "相机卡", systemImage: "sdcard")
                    }
                }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    ForEach(usb.cardObjects.filter { filter.includes($0.kind) }) { object in
                        Button { open(object) } label: { MobileCardMediaTile(object: object) }
                            .buttonStyle(.plain)
                    }
                }
                if !usb.cardLoading && filter.showsNoVideoNotice(in: usb.cardObjects) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(policy.noExposedVideoNotice)
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(policy.noExposedVideoAction, action: showAlternative).buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                if usb.cardLoading { ProgressView().padding() }
                if let error = usb.cardError { Text(error).foregroundStyle(.orange).padding(6) }
                if usb.cardHasMore && !usb.cardLoading {
                    Button("加载更多", action: usb.loadMoreCardObjects).padding(8)
                } else if usb.cardObjects.isEmpty && !usb.cardLoading && usb.cardError == nil {
                    Text("相机目录暂无可回看的素材").foregroundStyle(.secondary).padding()
                }
                if usb.cardBrowsePhase == .idle && !usb.cardLoading {
                    Button("重新读取相机卡") { _ = usb.enterCardBrowse() }
                }
            }
        }.padding(.horizontal, 12)
    }

    private func open(_ object: GH7CardMediaObject) {
        selected = object
        if !object.needsDownloadConfirmation { usb.downloadCardObject(handle: object.id) }
    }

    private func storageName(_ value: UInt32) -> String {
        switch value {
        case .max: return "全部卡槽"
        case 0x10001: return "卡 1"
        case 0x20001: return "卡 2"
        default: return String(format: "0x%08X", value)
        }
    }
}

private struct MobileCardMediaTile: View {
    let object: GH7CardMediaObject

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color(white: 0.06)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let thumbnail = object.thumbnail {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                    } else {
                        Image(systemName: object.kind == .movie ? "play.circle.fill" : "photo")
                            .font(.title2).foregroundStyle(.white.opacity(0.65))
                    }
                }
                .overlay(alignment: .topLeading) {
                    Text(object.formatLabel).font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(4).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4)).padding(4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            Text(object.filename).font(.system(size: 11, weight: .semibold, design: .monospaced)).lineLimit(1)
            Text(object.mediaDetails).font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(7).foregroundStyle(.white)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

@MainActor private struct MobileCardMediaDetail: View {
    let object: GH7CardMediaObject
    let localURL: URL?
    let progress: GH7CardDownloadProgress?
    let error: String?
    let download: () -> Void
    let cancel: () -> Void
    let back: () -> Void
    @State private var player: AVPlayer?
    @State private var photo: UIImage?
    @State private var playbackError: String?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button(action: back) { Label("返回", systemImage: "chevron.left") }.padding(8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(object.filename).font(.system(.subheadline, design: .monospaced)).lineLimit(1)
                    Text(object.mediaDetails).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let localURL { ShareLink(item: localURL) { Label("导出原片", systemImage: "square.and.arrow.up") }.padding(8) }
            }
            Group {
                if let player {
                    VideoPlayer(player: player)
                } else if let photo {
                    Image(uiImage: photo).resizable().scaledToFit()
                } else if let progress, progress.handle == object.id {
                    transferStatus(progress)
                } else if localURL == nil {
                    Button(action: download) { Label(object.downloadLabel, systemImage: "arrow.down.circle") }
                        .buttonStyle(.borderedProminent)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let warning = playbackError ?? error { Text(warning).font(.caption).foregroundStyle(.orange) }
        }
        .padding(.horizontal, 12)
        .task(id: localURL) {
            clearPlayback()
            guard let localURL else { return }
            if object.kind == .movie {
                do { try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }
                catch { playbackError = "无法配置视频音频输出。" }
                let newPlayer = AVPlayer(url: localURL)
                player = newPlayer
                newPlayer.play()
            } else {
                photo = await Task.detached { UIImage(contentsOfFile: localURL.path) }.value
                if photo == nil { playbackError = "无法预览原片，可导出后查看。" }
            }
        }
        .onDisappear(perform: clearPlayback)
    }

    private func transferStatus(_ progress: GH7CardDownloadProgress) -> some View {
        VStack(spacing: 10) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100))%")
            } else {
                ProgressView()
            }
            let total = progress.totalBytes.map { String(format: "%.1f", Double($0) / 1_000_000) } ?? "未知"
            Text(String(format: "%.1f / %@ MB · %.2f MB/s",
                Double(progress.bytesWritten) / 1_000_000, total, progress.megabytesPerSecond))
                .font(.system(.caption, design: .monospaced))
            Button("取消传输", action: cancel).buttonStyle(.bordered)
        }.frame(maxWidth: 250)
    }

    private func clearPlayback() {
        player?.pause()
        player = nil
        photo = nil
        playbackError = nil
    }
}
