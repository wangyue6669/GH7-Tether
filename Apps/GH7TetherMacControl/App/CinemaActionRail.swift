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
            VStack(spacing: 6) {
                pressKey("构图参考线（G）", symbol: "grid", hint: "短按切换参考线，长按或右键打开构图参考线与水平仪",
                         panelName: "构图参考线与水平仪", selected: state.guide != .off,
                         panelOpen: state.panel == .workflow(.guides), toggle: { shortcut(.guides) }, open: openGuides)
                    .background { anchor(.guides) }
                key("电影跟焦（F）", symbol: "scope", selected: state.panel == .focus, action: openFocus)
                    .disabled(control.menu || menuRequestPending)
                key(control.opticalMagnifyActive ? "退出光学放大（Z）" : "4× 光学放大（Z）",
                    symbol: "plus.magnifyingglass", selected: control.opticalMagnifyActive, action: { shortcut(.loupe) })
                    .disabled(!canMagnify)
                pressKey("峰值对焦（P）", symbol: "mountain.2", hint: "短按开关峰值，长按或右键打开峰值对焦设置",
                         panelName: "峰值对焦设置", selected: peaking, panelOpen: state.panel == .peaking,
                         toggle: { shortcut(.peaking) }, open: openPeaking)
                    .background { anchor(.peaking) }
            }
            Spacer(minLength: 16)
            VStack(spacing: 8) {
                recordButton
                stillButton
            }
            Spacer(minLength: 16)
            VStack(spacing: 6) {
                key("AI 副导（⌘⇧A）", symbol: "sparkles", selected: aiEnabled, action: toggleAI)
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(!canToggleAI)
                if control.cameraMenuSupported {
                    key(control.menu ? "关闭机身菜单（M）" : "打开机身菜单（M）", symbol: "list.bullet.rectangle",
                        selected: menuTransitioningTo ?? control.menu, action: { shortcut(.menu) })
                        .background {
                            GeometryReader { proxy in
                                let frame = proxy.frame(in: .named("cinemaMonitorRow"))
                                Color.clear.preference(key: MenuOutletPreference.self,
                                    value: CGPoint(x: frame.midX, y: frame.midY))
                            }
                        }
                        .disabled(!canToggleMenu)
                }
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
        let size: CGFloat = active ? 18 : 28
        let title = active ? "停止录像" : "开始录像"
        return Button { dispatch(.record(!active)) } label: {
            ZStack {
                Circle().fill(CinemaColor.red.opacity(0.09))
                Circle().strokeBorder(CinemaColor.red, lineWidth: 2)
                    .shadow(color: CinemaColor.red.opacity(absorbed ? 0.8 : 0), radius: 7)
                    .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.record, value: absorbed)
                if stageHero != nil {
                    Color.clear.frame(width: size, height: size)
                        .stageHeroAnchor(CinemaConnectionHero.record.rawValue, in: stageHero)
                } else {
                    RoundedRectangle(cornerRadius: active ? 5 : 18)
                        .fill(CinemaColor.red)
                        .frame(width: size, height: size)
                }
            }
            .frame(width: 44, height: 44)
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

    private var stillButton: some View {
        Button { dispatch(.capturePhoto) } label: {
            Circle().strokeBorder(.white.opacity(0.80), lineWidth: 1.4)
                .overlay { Circle().fill(.white.opacity(0.85)).frame(width: 23, height: 23) }
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(CinemaButtonStyle())
        .disabled(!canControlCamera)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: visible)
        .accessibilityLabel("拍照")
        .help("拍照")
    }

    private func pressKey(_ title: String, symbol: String, hint: String, panelName: String,
                          selected: Bool, panelOpen: Bool, toggle: @escaping () -> Void,
                          open: @escaping () -> Void) -> some View {
        let panelTitle = (panelOpen ? "关闭" : "打开") + panelName
        let active = selected || panelOpen
        return CinemaRailPressButton(title: title, hint: hint, panelTitle: panelTitle, selected: active,
                                     ringColor: CinemaColor.cinemaBlue, toggle: toggle, openPanel: open) {
            CinemaGlassToolSlot(symbol: symbol, active: active)
        }
        .contextMenu { Button(panelTitle, action: open) }
        .opacity(visible ? 1 : 0)
        .offset(x: visible || reduceMotion ? 0 : 12)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: visible)
    }

    private func anchor(_ anchor: CinemaRailPanelAnchor) -> some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .named("cinemaMonitorRow"))
            Color.clear.preference(key: CinemaRailAnchorPreference.self, value: [anchor: frame.midY])
        }
    }

    private func key(_ title: String, symbol: String, selected: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CinemaGlassToolSlot(symbol: symbol, active: selected)
        }
        .buttonStyle(CinemaButtonStyle(disabledOpacity: 0.4))
        .opacity(visible ? 1 : 0)
        .offset(x: visible || reduceMotion ? 0 : 12)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: visible)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

private struct CinemaGlassToolSlot: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let symbol: String
    let active: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.white.opacity(active ? 1 : 0.68))
            .frame(width: 40, height: 40)
            .background {
                if active || (hovered && enabled) {
                    shape.fill(.clear)
                        .cinemaGlass(shape, tint: active ? CinemaColor.cinemaBlue.opacity(0.48) : .clear, shadow: false)
                        .transition(.opacity)
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: active)
            .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: hovered)
    }
}

struct CinemaRailAnchorPreference: PreferenceKey {
    static let defaultValue: [CinemaRailPanelAnchor: CGFloat] = [:]

    static func reduce(value: inout [CinemaRailPanelAnchor: CGFloat], nextValue: () -> [CinemaRailPanelAnchor: CGFloat]) {
        value.merge(nextValue()) { _, newest in newest }
    }
}

@MainActor struct CinemaNavigationRail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            .foregroundStyle(selected ? .white : CinemaColor.muted)
            .background {
                if selected {
                    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                    shape.fill(.clear)
                        .cinemaGlass(shape, tint: CinemaColor.cinemaBlue.opacity(0.36), shadow: false)
                        .transition(.opacity)
                }
            }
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
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: selected)
        .accessibilityValue(proxyUnread ? "有新场记" : "")
        .help(workspace == .media ? "媒体（V）" : workspace.rawValue)
    }
}
