import AppKit
import GH7MacControlKit
import SwiftUI

struct DiagnosticsDrawer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied: UUID?
    let entries: [GH7ControlLogEntry]
    let url: URL?
    let dismiss: () -> Void
    var embedded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("会话日志", systemImage: "terminal").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    guard let url else { return }
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(url.path, forType: .string) { copied = UUID() }
                } label: {
                    Label(copied == nil ? "复制日志路径" : "已复制",
                          systemImage: copied == nil ? "doc.on.doc" : "checkmark")
                        .foregroundStyle(copied == nil ? CinemaColor.ink : CinemaColor.green)
                        .contentTransition(.opacity)
                }
                .buttonStyle(CinemaButtonStyle())
                .font(.system(size: 11))
                .disabled(url == nil)
                if embedded {
                    Button("打开日志目录", systemImage: "folder") {
                        if let url { NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()]) }
                    }
                    .buttonStyle(CinemaButtonStyle())
                    .font(.system(size: 11))
                    .disabled(url == nil)
                } else {
                    CinemaIconButton(icon: "xmark", title: "关闭日志（Esc）", action: dismiss)
                }
            }
            .padding(.horizontal, 12)
            Rectangle().fill(CinemaColor.line).frame(height: 1)
            if entries.isEmpty {
                Text("暂无会话日志").font(.system(size: 12)).foregroundStyle(CinemaColor.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DiagnosticRows(entries: entries).equatable()
            }
        }
        .frame(maxWidth: 1_180)
        .frame(height: 160)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: copied != nil)
        .task(id: copied) {
            guard let id = copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            if copied == id { copied = nil }
        }
        .onChange(of: url) { copied = nil }
    }
}

private struct DiagnosticRows: View, Equatable {
    let entries: [GH7ControlLogEntry]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries.count == rhs.entries.count && lhs.entries.last?.id == rhs.entries.last?.id
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(entries.reversed()) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                            .foregroundStyle(CinemaColor.muted)
                        Text(entry.opcode ?? entry.operation).frame(width: 89, alignment: .leading)
                        Text(entry.responseCode ?? "—").frame(width: 53, alignment: .leading)
                            .foregroundStyle(entry.error == nil ? CinemaColor.ink : CinemaColor.amber)
                        if let elapsed = entry.elapsedMilliseconds { Text(String(format: "%.1f ms", elapsed)) }
                        Text(entry.params.map { String(format: "0x%08X", $0) }.joined(separator: " "))
                        if let out = entry.outHex { Text(out).foregroundStyle(CinemaColor.muted) }
                        if let error = entry.error { Text(error).foregroundStyle(CinemaColor.amber) }
                    }
                    .font(.cinemaMono)
                    .textSelection(.enabled)
                }
            }
            .padding(12)
        }
        .defaultScrollAnchor(.topLeading)
    }
}

struct CinemaSettingsStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsDiagnostics = false
    let control: ControlDisplay
    let clean: Bool
    let canDisconnect: Bool
    let toggleClean: () -> Void
    let refresh: () -> Void
    let disconnect: () -> Void
    let chooseQuality: (GH7LiveViewQuality) -> Void
    @Binding var autoClearProxyOnExit: Bool
    let proxyBytes: Int64
    let clearProxy: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    qualityCard
                    deviceCard
                }
                VStack(alignment: .leading, spacing: 9) {
                    title("本地回看缓存", icon: "film")
                    Toggle("退出自动清空", isOn: $autoClearProxyOnExit)
                        .toggleStyle(.switch).font(.system(size: 12))
                    row("占用空间", ByteCountFormatter.string(fromByteCount: proxyBytes, countStyle: .file),
                        transition: reduceMotion ? .opacity : .numericText(value: Double(proxyBytes)))
                    Button("立即清空缓存", systemImage: "trash", action: clearProxy)
                        .buttonStyle(CinemaButtonStyle()).foregroundStyle(CinemaColor.red)
                        .disabled(proxyBytes == 0)
                }
                .modifier(SettingsCard())
                .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: proxyBytes)
                DisclosureGroup("高级 · 开发者诊断", isExpanded: $showsDiagnostics) {
                    DiagnosticsDrawer(entries: control.logs, url: control.logURL, dismiss: {}, embedded: true)
                        .padding(.top, 10)
                }
                .modifier(SettingsCard())
                .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel, value: showsDiagnostics)
            }
            .padding(19)
        }
        .background(CinemaColor.railOuter)
    }

    private var qualityCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            title("USB 实时图传画质", icon: "cable.connector")
            if control.liveViewQualities.isEmpty {
                Text("暂无机身画质档位").foregroundStyle(CinemaColor.muted)
                    .font(.system(size: 12)).padding(.vertical, 20)
            }
            ForEach(control.liveViewQualities.reversed()) { quality in
                let selected = control.currentLiveViewQuality == quality
                Button { chooseQuality(quality) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(quality.shortLabel.replacingOccurrences(of: "p", with: "P"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(quality.detailLabel).font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(CinemaColor.muted)
                        }
                        Spacer()
                        if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
                    }
                    .padding(10)
                    .foregroundStyle(selected ? CinemaColor.cinemaBlue : CinemaColor.ink)
                    .background(selected ? CinemaColor.cinemaBlueSurface : .white.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? CinemaColor.cinemaBlue.opacity(0.42) : .clear) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(CinemaButtonStyle(disabledOpacity: 0.72))
                .disabled(!control.canChooseLiveViewQuality)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if let reason = qualityStatus {
                Text(reason).font(.system(size: 11)).foregroundStyle(CinemaColor.muted)
            }
        }.modifier(SettingsCard())
    }

    private var qualityStatus: String? {
        if control.switchingQuality { return "正在切换图传并重新启动取景。" }
        if control.recordingStart != nil { return "停录后可切换图传画质。" }
        if control.menu || control.previewIsMenu == true { return "关闭机身菜单后可切换。" }
        if control.cardBrowsePhase != .idle { return "正在恢复取景，请稍候。" }
        return nil
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            title("机身与会话", icon: "camera")
            row("机身型号", [control.model, control.firmware.map { "FW \($0)" }].compactMap { $0 }.joined(separator: " · "))
            if let mode = control.usbMode { row("相机 USB 模式", mode.label) }
            row("录像规格", control.recordingFormat?.summary ?? "—")
            row("会话状态", control.phase.rawValue, color: control.streaming ? CinemaColor.green : CinemaColor.muted)
            Toggle("纯净监看（H）", isOn: Binding(get: { clean }, set: { if $0 != clean { toggleClean() } }))
                .toggleStyle(.switch).font(.system(size: 12))
            HStack(spacing: 9) {
                Button("刷新参数", systemImage: "arrow.clockwise", action: refresh)
                    .foregroundStyle(CinemaColor.cinemaBlue)
                    .disabled(!control.streaming || control.cardBrowsePhase != .idle || control.switchingQuality)
                Button("安全断开 GH7", systemImage: "power", action: disconnect)
                    .foregroundStyle(CinemaColor.red).disabled(!canDisconnect)
            }
            .font(.system(size: 12, weight: .semibold)).buttonStyle(CinemaButtonStyle())
            .padding(.top, 5)
        }.modifier(SettingsCard())
    }

    private func title(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(CinemaColor.cinemaBlue)
            .padding(.bottom, 3)
    }

    private func row(_ label: String, _ value: String, color: Color = CinemaColor.ink,
                     transition: ContentTransition = .identity) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).foregroundStyle(CinemaColor.muted).fixedSize()
            Spacer(minLength: 4)
            Text(value.isEmpty ? "—" : value).foregroundStyle(color).multilineTextAlignment(.trailing)
                .contentTransition(transition).textSelection(.enabled)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(CinemaColor.line).frame(height: 1) }
    }
}

private struct SettingsCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(14).frame(maxWidth: .infinity, alignment: .topLeading).cinemaPanel(cornerRadius: 12)
    }
}
