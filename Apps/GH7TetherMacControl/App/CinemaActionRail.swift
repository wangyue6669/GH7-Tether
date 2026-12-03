import GH7MacControlKit
import GH7TetherCore
import SwiftUI

struct CinemaActionRail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let control: ControlDisplay
    let state: CinemaInteraction
    let cameraWorkspace: Bool
    let menuTransitioningTo: Bool?
    let menuRequestPending: Bool
    let peaking: Bool
    let peakingColor: PeakingColor
    let shortcut: (CinemaShortcut) -> Void
    let openGuides: () -> Void
    let openPeaking: () -> Void
    let openFocus: () -> Void
    let dispatch: (GH7ControlAction) -> Void
    var stageHero: Namespace.ID?
    var animateEntrance = false
    var absorbed = false
    var canControlCamera = true
    var canToggleMenu = true
    var canMagnify = false
    var aiEnabled = false
    var canToggleAI = false
    var toggleAI: () -> Void = {}
    @State private var arrived = false

    private var visible: Bool { arrived || !animateEntrance }
    private var enabled: Bool { cameraWorkspace && control.streaming && !control.switchingQuality }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                pressKey("构图参考线（G）", hint: "短按切换参考线，长按或右键展开或收起构图参考线与水平仪",
                         panelName: "构图参考线与水平仪", selected: state.guide != .off,
                         panelOpen: state.panel == .workflow(.guides), ringColor: CinemaColor.cinemaBlue,
                         toggle: { shortcut(.guides) }, open: openGuides) {
                    Image(systemName: "grid").font(.system(size: 20, weight: .medium))
                        .foregroundStyle(state.guide != .off || state.panel == .workflow(.guides)
                            ? CinemaColor.cinemaBlue : CinemaColor.ink)
                }
                .background { anchor(.guides) }
                pressKey("单次对焦（A）", hint: "短按单次对焦，长按或右键展开或收起对焦栏",
                         panelName: "对焦栏", selected: false, panelOpen: state.panel == .focus,
                         ringColor: CinemaColor.cinemaBlue, toggle: { shortcut(.afOneshot) }, open: openFocus) {
                    Text("AF").font(.system(size: 12, weight: .bold)).tracking(1)
                        .foregroundStyle(state.panel == .focus ? CinemaColor.cinemaBlue : CinemaColor.ink)
                }
                .disabled(control.menu || menuRequestPending || !canControlCamera)
                key(control.opticalMagnifyActive ? "退出传感器放大（Z）" : "传感器 4×（Z）",
                    selected: control.opticalMagnifyActive, action: { shortcut(.loupe) }) {
                    CinemaOpticalMagnifyMark(active: control.opticalMagnifyActive)
                }
                .disabled(!canMagnify)
            }
            Spacer(minLength: 18)
            recordButton
            Spacer(minLength: 18)
            VStack(spacing: 10) {
                key("拍照", action: { dispatch(.capturePhoto) }) {
                    Circle().strokeBorder(.white.opacity(0.86), lineWidth: 1.6)
                        .frame(width: 27, height: 27)
                        .overlay { Circle().fill(.white.opacity(0.86)).frame(width: 13, height: 13) }
                }
                .disabled(!canControlCamera)
                pressKey("峰值对焦（P）", hint: "短按开关峰值，长按或右键展开或收起峰值对焦设置",
                         panelName: "峰值对焦设置", selected: peaking, panelOpen: state.panel == .peaking,
                         ringColor: peakingColor.color, toggle: { shortcut(.peaking) }, open: openPeaking) {
                    CinemaPeakingMark(active: peaking, color: peakingColor.color)
                }
                .background { anchor(.peaking) }
                if control.cameraMenuSupported {
                    key(control.menu ? "关闭菜单（M）" : "打开菜单（M）",
                        selected: menuTransitioningTo ?? control.menu, action: { shortcut(.menu) }) {
                        Image(systemName: "list.bullet.rectangle").font(.system(size: 20, weight: .medium))
                    }
                    .background {
                        GeometryReader { proxy in
                            let frame = proxy.frame(in: .named("cinemaMonitorRow"))
                            Color.clear.preference(key: MenuOutletPreference.self, value: CGPoint(x: frame.midX, y: frame.midY))
                        }
                    }
                    .disabled(!canToggleMenu)
                    .help("机身菜单")
                }
                key("AI 副导（⌘⇧A）", selected: aiEnabled, height: 28, action: toggleAI) {
                    Label("AI", systemImage: "sparkle")
                        .font(.system(size: 11, weight: .semibold))
                        .labelStyle(.titleAndIcon)
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!canToggleAI)
            }
        }
        .padding(.vertical, 14)
        .frame(width: CinemaMonitorWidth.actionRail)
        .frame(maxHeight: .infinity)
        .foregroundStyle(CinemaColor.ink)
        .background(CinemaColor.railInner)
        .overlay(alignment: .leading) { Rectangle().fill(CinemaColor.line).frame(width: 1).allowsHitTesting(false) }
        .disabled(!enabled)
        .task {
            guard animateEntrance else { return }
            do { try await Task.sleep(for: .milliseconds(18)) } catch { return }
            arrived = true
        }
    }

    private var recordButton: some View {
        let active = control.recordingStart != nil
        let size: CGFloat = active ? 23 : 36
        let title = active ? "停止录像" : "开始录像"
        return Button { dispatch(.record(!active)) } label: {
            ZStack {
                Circle().fill(.black.opacity(0.40))
                Circle().strokeBorder(.white.opacity(0.96), lineWidth: 2)
                    .shadow(color: CinemaColor.red.opacity(absorbed ? 0.8 : 0), radius: 7)
                    .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.record, value: absorbed)
                if stageHero != nil {
                    Color.clear.frame(width: size, height: size)
                        .stageHeroAnchor(CinemaConnectionHero.record.rawValue, in: stageHero)
                } else {
                    RoundedRectangle(cornerRadius: active ? 5 : 18)
                        .fill(active ? CinemaColor.red : CinemaColor.recordIdle)
                        .frame(width: size, height: size)
                }
            }
            .frame(width: 56, height: 56)
            .contentShape(Circle())
        }
        .buttonStyle(CinemaButtonStyle())
        .disabled(!canControlCamera)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.record, value: active)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: visible)
        .accessibilityLabel(title)
        .help(title)
    }

    private func pressKey<Content: View>(_ title: String, hint: String, panelName: String,
                                         selected: Bool, panelOpen: Bool, ringColor: Color, toggle: @escaping () -> Void,
                                         open: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) -> some View {
        let panelTitle = (panelOpen ? "关闭" : "打开") + panelName
        return CinemaRailPressButton(title: title, hint: hint, panelTitle: panelTitle, selected: selected,
                              panelOpen: panelOpen, ringColor: ringColor, toggle: toggle, openPanel: open) {
            content().frame(width: 46, height: 40)
        }
        .contextMenu { Button(panelTitle, action: open) }
        .opacity(visible ? 1 : 0)
        .offset(x: visible || reduceMotion ? 0 : 12)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: visible)
    }

    private func anchor(_ anchor: CinemaRailPanelAnchor) -> some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .named("cinemaMonitorRow"))
            Color.clear.preference(key: CinemaRailAnchorPreference.self, value: [anchor: frame.midY])
        }
    }

    private func key(_ title: String, selected: Bool = false, height: CGFloat = 40, action: @escaping () -> Void,
                     @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            content().frame(width: 46, height: height)
                .foregroundStyle(selected ? CinemaColor.cinemaBlue : CinemaColor.ink)
                .background(selected ? CinemaColor.cinemaBlueSurface : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle(disabledOpacity: 0.6))
        .opacity(visible ? 1 : 0)
        .offset(x: visible || reduceMotion ? 0 : 12)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: visible)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

struct CinemaRailAnchorPreference: PreferenceKey {
    static let defaultValue: [CinemaRailPanelAnchor: CGFloat] = [:]

    static func reduce(value: inout [CinemaRailPanelAnchor: CGFloat], nextValue: () -> [CinemaRailPanelAnchor: CGFloat]) {
        value.merge(nextValue()) { _, newest in newest }
    }
}

private struct CinemaOpticalMagnifyMark: View {
    let active: Bool

    var body: some View {
        let tint = active ? CinemaColor.cinemaBlue : .white.opacity(0.8)
        VStack(spacing: 4) {
            Text("4×").font(.system(size: 10, weight: .bold)).tracking(0.5)
                .padding(.horizontal, 5).padding(.vertical, 3)
                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(tint) }
            Circle().fill(active ? tint : .white.opacity(0.35)).frame(width: 5, height: 5)
        }
        .foregroundStyle(tint)
    }
}

@MainActor struct CinemaNavigationRail: View {
    let navigation: CinemaNavigationState
    let select: (CinemaWorkspace) -> Void
    let showsProxyBadge: Bool
    let flowPlayback: GH7FlowPlayback?

    var body: some View {
        VStack(spacing: 8) {
            ForEach(CinemaWorkspace.allCases) { workspace in
                if workspace == .media, let flowPlayback {
                    workspaceKey(workspace).modifier(GH7FlowUnreadBadge(playback: flowPlayback))
                } else {
                    workspaceKey(workspace)
                }
            }
        }
        .frame(width: CinemaMonitorWidth.navigationRail)
        .frame(maxHeight: .infinity)
        .background(CinemaColor.railOuter)
        .overlay(alignment: .leading) { Rectangle().fill(CinemaColor.line).frame(width: 1).allowsHitTesting(false) }
    }

    private func workspaceKey(_ workspace: CinemaWorkspace) -> some View {
        let selected = navigation.workspace == workspace
        let proxyUnread = workspace == .media && showsProxyBadge && navigation.unreadMedia
        return Button { select(workspace) } label: {
            VStack(spacing: 5) {
                Image(systemName: workspace.icon).font(.system(size: 20, weight: .medium))
                Text(workspace.rawValue).font(.system(size: 10, weight: .semibold))
            }
            .frame(width: 52, height: 58)
            .foregroundStyle(selected ? CinemaColor.cinemaBlue : CinemaColor.muted)
            .background(selected ? CinemaColor.cinemaBlueSurface : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if proxyUnread {
                    Circle().fill(CinemaColor.cinemaBlue).frame(width: 5, height: 5)
                        .padding(8).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle())
        .accessibilityLabel(workspace.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(proxyUnread ? "有新场记" : "")
        .help(workspace == .media ? "媒体（V）" : workspace.rawValue)
    }
}
