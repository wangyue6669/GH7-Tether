import AppKit
import GH7MacControlKit
import SwiftUI

private let focusPanelSpring = Animation.spring(response: 0.34, dampingFraction: 0.88)

struct FocusRockerBar: View {
    static let width: CGFloat = 74
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let focus: GH7CinemaFocusState
    let viewportWidth: CGFloat
    let electronicAvailable: Bool
    let autofocusEnabled: Bool
    let dispatch: (GH7ControlAction) -> Void

    private var motion: Animation { reduceMotion ? CinemaMotion.fade : focusPanelSpring }
    private var transition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .trailing).combined(with: .opacity)
    }
    private var manualEnabled: Bool { electronicAvailable && focus.isManualFocusMode }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if focus.rackDrawerExpanded || focus.isRacking {
                rackControls
                    .padding(.trailing, Self.width + 20)
                    .padding(.bottom, 10)
                    .transition(transition)
            }
            rail
                .padding(.vertical, 8)
                .padding(.trailing, 8)
        }
        .animation(motion, value: focus.rackDrawerExpanded)
        .animation(motion, value: focus.visibleBookmarkCount)
        .animation(motion, value: focus.isRacking)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("电影跟焦")
    }

    private var rail: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(spacing: 4) {
            Button { dispatch(.afOneshot) } label: {
                Text("AF-ON")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(width: 56, height: 30)
                    .cinemaGlass(RoundedRectangle(cornerRadius: 9, style: .continuous), shadow: false)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CinemaButtonStyle())
            .disabled(!autofocusEnabled)
            .help("单次自动对焦（A）")
            .accessibilityLabel("单次自动对焦")
            .overlay(alignment: .trailing) {
                if !focus.isManualFocusMode {
                    Text("机背拨杆切至 MF 后可用电子跟焦")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .cinemaGlass(Capsule())
                        .fixedSize().offset(x: -(Self.width + 8))
                        .allowsHitTesting(false)
                }
            }
            CinemaFocusWheel(focus: focus, enabled: manualEnabled) { dispatch(.focusScrubPosition($0)) }
            Button { dispatch(CinemaFocusBookmarkControls.farFocus) } label: {
                Image(systemName: "infinity")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 56, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CinemaButtonStyle())
            .disabled(!manualEnabled)
            .help("推至远焦 · 右键展开或收起点位")
            .accessibilityLabel("推至远焦")
            .accessibilityAction(named: Text("显示或隐藏跟焦点位")) { toggleRackDrawer() }
            .contextMenu {
                Button(focus.rackDrawerExpanded ? "隐藏跟焦点位" : "显示跟焦点位", action: toggleRackDrawer)
            }
        }
        .padding(.vertical, 7)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .cinemaGlass(shape)
    }

    private func toggleRackDrawer() {
        guard electronicAvailable else { return }
        dispatch(.focusSetRackDrawerExpanded(!focus.rackDrawerExpanded))
    }

    private var rackControls: some View {
        HStack(spacing: 6) {
            if focus.rackDrawerExpanded {
                ForEach(focus.visibleBookmarkSlots, id: \.self) { slot in
                    CinemaFocusBookmarkSlotView(controls: .init(slot: slot, focus: focus),
                        removable: focus.canRemoveLastBookmarkSlot && slot == focus.visibleBookmarkSlots.last,
                        dispatch: dispatch)
                        .transition(transition)
                }
                if focus.canAddBookmarkSlot {
                    Button { dispatch(.focusAddBookmarkSlot) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .cinemaGlass(Capsule(), shadow: false)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(CinemaButtonStyle())
                    .help("添加跟焦点位")
                    .accessibilityLabel("添加跟焦点位")
                    .transition(.opacity)
                }
                Circle().fill(.white.opacity(0.28)).frame(width: 3, height: 3)
                RackPresetSlider(mode: focus.rackMode) { dispatch(.focusSetRackMode($0)) }
                    .frame(width: min(180, max(144, viewportWidth - 250)))
            }
            if focus.isRacking {
                CinemaFocusProgress(focus: focus) { dispatch(.focusCancelRack) }
                    .transition(transition)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(.white)
        .cinemaGlass(Capsule())
        .disabled(!manualEnabled)
    }
}

private struct CinemaFocusBookmarkSlotView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let controls: CinemaFocusBookmarkControls
    let removable: Bool
    let dispatch: (GH7ControlAction) -> Void

    private var label: String { controls.slot.rawValue }

    var body: some View {
        Button { dispatch(controls.primaryAction) } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(controls.stored ? 1 : 0.70))
                .frame(width: 34, height: 30)
                .background {
                    if controls.stored {
                        Capsule().fill(.clear)
                            .cinemaGlass(Capsule(), tint: controls.active ? CinemaColor.cinemaBlue.opacity(0.47) : .clear,
                                         shadow: false)
                    } else {
                        Capsule().strokeBorder(.white.opacity(0.30), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CinemaButtonStyle())
        .disabled(!controls.stored && controls.focus.currentPosition == nil)
        .help(controls.stored ? "移焦到 \(label)" : "将当前焦点设为 \(label)")
        .accessibilityLabel(controls.stored ? "移焦到 \(label)" : "设定点位 \(label)")
        .accessibilityAddTraits(controls.active ? .isSelected : [])
        .contextMenu { bookmarkActions }
        .accessibilityActions { bookmarkActions }
        .overlay(alignment: .topTrailing) {
            if controls.showsDelete(hovered: hovered) {
                Button { dispatch(controls.clearAction) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(CinemaColor.red, in: Circle())
                }
                .buttonStyle(CinemaButtonStyle())
                .help("删除点位 \(label)")
                .accessibilityLabel("删除点位 \(label)")
                .transition(.opacity)
            }
        }
        .onHover { hovered = $0 }
        .animation(reduceMotion ? CinemaMotion.fade : focusPanelSpring, value: hovered)
        .animation(reduceMotion ? CinemaMotion.fade : focusPanelSpring, value: controls.stored)
        .animation(reduceMotion ? CinemaMotion.fade : focusPanelSpring, value: controls.active)
    }

    @ViewBuilder private var bookmarkActions: some View {
        if controls.stored {
            Button("更新至当前焦点") { dispatch(controls.overwriteAction) }
                .disabled(controls.focus.currentPosition == nil)
            Button("删除点位", role: .destructive) { dispatch(controls.clearAction) }
        }
        if removable {
            Button("移除扩展槽 \(label)") { dispatch(.focusRemoveLastBookmarkSlot) }
        }
    }
}

private struct CinemaFocusWheel: View {
    let focus: GH7CinemaFocusState
    let enabled: Bool
    let scrub: (Int32) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOrigin: Double?
    @State private var requested: Int32?
    @State private var previewRevision = 0
    @State private var lastKnownFraction = 0.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: focus.activeRack == nil || reduceMotion)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let estimated = reduceMotion ? nil : focus.activeRack?.sample(at: now).position
            let reported = (requested ?? focus.currentPosition).map(Double.init)
            let position = requested == nil ? (estimated ?? reported) : reported
            let fraction = position.map(GH7FocusEncoderScale.fraction(ofContinuousPosition:)) ?? lastKnownFraction
            surface(position: position, fraction: fraction)
        }
        .opacity(enabled ? 1 : 0.45)
        .onChange(of: enabled) { if !enabled { resetInput() } }
        .onChange(of: focus.isRacking) { if focus.isRacking { resetInput() } }
        .onChange(of: focus.currentPosition) { old, actual in
            if dragOrigin == nil, actual == requested { requested = nil }
            if actual == nil, let old { lastKnownFraction = GH7FocusEncoderScale.fraction(of: old) }
        }
        .onChange(of: focus.activeRack) { rack, latest in
            guard latest == nil, focus.currentPosition == nil, let rack else { return }
            let sample = rack.sample(at: ProcessInfo.processInfo.systemUptime)
            lastKnownFraction = GH7FocusEncoderScale.fraction(ofContinuousPosition: sample.position)
        }
        .task(id: previewRevision) {
            guard requested != nil, dragOrigin == nil else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            requested = nil
        }
    }

    private func surface(position: Double?, fraction: Double) -> some View {
        GeometryReader { geometry in
            let travelHeight = max(320, geometry.size.height * 1.55)
            wheelScale(fraction: fraction, travelHeight: travelHeight)
                .overlay {
                    FocusWheelScroll(enabled: enabled) { delta in
                        let origin = requested.map(GH7FocusEncoderScale.fraction(of:)) ?? fraction
                        request(origin + delta / travelHeight)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { event in
                        guard enabled else { return }
                        let origin = dragOrigin ?? fraction
                        dragOrigin = origin
                        request(origin - event.translation.height / travelHeight)
                    }
                    .onEnded { event in
                        guard let dragOrigin else { return }
                        self.dragOrigin = nil
                        if enabled { request(dragOrigin - event.translation.height / travelHeight) }
                    })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("电子跟焦刻度")
                .accessibilityValue(position == nil ? "未同步" : normalizedLabel(fraction))
                .accessibilityAdjustableAction { direction in
                    guard enabled else { return }
                    switch direction {
                    case .increment: request(fraction + 0.010)
                    case .decrement: request(fraction - 0.010)
                    @unknown default: break
                    }
                }
        }
        .overlay(alignment: .trailing) {
            if enabled {
                readout(position: position, fraction: fraction)
                    .offset(x: -(FocusRockerBar.width + 5))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func request(_ fraction: Double) {
        let target = GH7FocusEncoderScale.position(at: fraction)
        requested = target
        previewRevision += 1
        scrub(target)
    }

    private func resetInput() {
        dragOrigin = nil
        requested = nil
        previewRevision += 1
    }

    private func readout(position: Double?, fraction: Double) -> some View {
        Text(position == nil ? "—.——" : String(format: "%.2f", fraction))
            .font(.system(size: 14, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 27)
            .cinemaGlass(Capsule())
            .fixedSize()
    }

    private func wheelScale(fraction: Double, travelHeight: CGFloat) -> some View {
        ZStack {
            Canvas { context, size in
                let center = size.height / 2
                for tick in 0...100 {
                    let value = Double(tick) / 100
                    let y = center + (fraction - value) * travelHeight
                    guard y >= 0 && y <= size.height else { continue }
                    let major = tick.isMultiple(of: 10)
                    let medium = tick.isMultiple(of: 5)
                    let length: CGFloat = major ? 13 : medium ? 9 : 4
                    var line = Path()
                    line.move(to: CGPoint(x: size.width - 6 - length, y: y))
                    line.addLine(to: CGPoint(x: size.width - 6, y: y))
                    context.stroke(line, with: .color(.white.opacity(major ? 0.66 : medium ? 0.40 : 0.24)), lineWidth: 1)
                    if major, abs(y - center) > 9 {
                        let label = Text(normalizedLabel(value))
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(CinemaColor.ink.opacity(0.83))
                        context.draw(label, at: CGPoint(x: size.width - 23, y: y), anchor: .trailing)
                    }
                }
            }
            .overlay { bookmarkMarkers(fraction: fraction, travelHeight: travelHeight) }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                       .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            Path { path in
                let width = FocusRockerBar.width
                path.addLines([CGPoint(x: width, y: 0), CGPoint(x: width - 8, y: 5), CGPoint(x: width, y: 10)])
                path.closeSubpath()
            }
            .fill(CinemaColor.cinemaBlue)
            .frame(height: 10)
            .overlay(alignment: .trailing) {
                Rectangle().fill(CinemaColor.cinemaBlue).frame(width: FocusRockerBar.width - 20, height: 1)
            }
        }
    }

    private func bookmarkMarkers(fraction: Double, travelHeight: CGFloat) -> some View {
        GeometryReader { geometry in
            let center = geometry.size.height / 2
            let markers = positionedBookmarks(center: center, fraction: fraction, travelHeight: travelHeight)
            ForEach(markers, id: \.slot) { marker in
                let selected = CinemaFocusBookmarkControls(slot: marker.slot, focus: focus).active
                let tint = selected ? CinemaColor.cinemaBlue : .white.opacity(0.28)
                ZStack(alignment: .topLeading) {
                    if marker.y != marker.tick {
                        Path { line in
                            line.move(to: CGPoint(x: 17, y: marker.y))
                            line.addLine(to: CGPoint(x: 19, y: marker.tick))
                        }.stroke(tint.opacity(0.72), lineWidth: 1)
                    }
                    Text(marker.slot.rawValue)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 14)
                        .background(tint, in: RoundedRectangle(cornerRadius: 3))
                        .position(x: 10, y: marker.y)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.72, anchor: .leading).combined(with: .opacity))
            }
            .animation(reduceMotion ? CinemaMotion.fade : focusPanelSpring, value: focus.bookmarks)
        }
        .allowsHitTesting(false)
    }

    private func positionedBookmarks(center: CGFloat, fraction: Double, travelHeight: CGFloat)
        -> [(slot: GH7FocusBookmarkSlot, y: CGFloat, tick: CGFloat)] {
        let ordered = focus.visibleBookmarkSlots.compactMap { slot -> (GH7FocusBookmarkSlot, Int32)? in
            focus.bookmarks[slot].map { (slot, $0) }
        }.sorted {
            $0.1 == $1.1 ? $0.0.rawValue < $1.0.rawValue : $0.1 > $1.1
        }
        let top = center * 0.30
        let bottom = center * 1.70
        let spacing = min(16, (bottom - top) / CGFloat(max(1, ordered.count - 1)))
        var previous = top - spacing
        return ordered.enumerated().map { index, bookmark in
            let (slot, value) = bookmark
            let tick = min(bottom, max(top, center + (fraction - GH7FocusEncoderScale.fraction(of: value)) * travelHeight))
            let latest = bottom - spacing * CGFloat(ordered.count - index - 1)
            let y = min(latest, max(tick, previous + spacing))
            previous = y
            return (slot, y, tick)
        }
    }
}

private func normalizedLabel(_ value: Double) -> String {
    String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
}

private struct FocusWheelScroll: NSViewRepresentable {
    let enabled: Bool
    let scroll: (Double) -> Void

    func makeNSView(context: Context) -> ScopeView { ScopeView() }

    func updateNSView(_ view: ScopeView, context: Context) {
        view.enabled = enabled
        view.scroll = scroll
    }

    static func dismantleNSView(_ view: ScopeView, coordinator: Void) { view.stopMonitoring() }

    final class ScopeView: NSView {
        var enabled = false
        var scroll: (Double) -> Void = { _ in }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.enabled, let window = self.window, event.window === window, window.isKeyWindow,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return nil }
                let delta = event.scrollingDeltaY
                let points = event.hasPreciseScrollingDeltas ? min(18, max(-18, delta)) : (delta > 0 ? 5.0 : -5.0)
                self.scroll(points)
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct RackPresetSlider: View {
    let mode: GH7FocusRackMode
    let change: (GH7FocusRackMode) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var preview: Int?

    var body: some View {
        let presets = GH7FocusRackMode.presets
        let selected = preview ?? presets.firstIndex(of: mode) ?? 0
        GeometryReader { geometry in
            let slot = geometry.size.width / CGFloat(presets.count)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.07))
                Capsule().fill(CinemaColor.cinemaBlue.opacity(0.68))
                    .frame(width: max(0, slot - 4), height: 30)
                    .offset(x: slot * CGFloat(selected) + 2)
                    .animation(reduceMotion ? nil : focusPanelSpring, value: selected)
                HStack(spacing: 0) {
                    ForEach(presets.indices, id: \.self) { index in
                        Text(presets[index].title)
                            .font(.system(size: 13, weight: index == selected ? .semibold : .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(index == selected ? 1 : 0.68))
                            .frame(width: slot)
                    }
                }
            }
            .contentShape(Capsule())
            .animation(reduceMotion ? CinemaMotion.fade : focusPanelSpring, value: selected)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($preview) { value, index, _ in index = indexAt(value.location.x, slot: slot) }
                .onEnded { value in change(presets[indexAt(value.location.x, slot: slot)]) })
        }
        .frame(height: 30)
        .accessibilityRepresentation {
            HStack {
                ForEach(presets.indices, id: \.self) { index in
                    Button(presets[index].title) { change(presets[index]) }
                        .accessibilityAddTraits(presets[index] == mode ? .isSelected : [])
                }
            }
        }
    }

    private func indexAt(_ x: CGFloat, slot: CGFloat) -> Int {
        guard slot > 0 else { return 0 }
        return min(GH7FocusRackMode.presets.count - 1, max(0, Int(x / slot)))
    }
}

private struct CinemaFocusProgress: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let focus: GH7CinemaFocusState
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let rack = focus.activeRack {
                    TimelineView(.periodic(from: .now, by: reduceMotion ? 0.25 : 0.04)) { _ in
                        let now = ProcessInfo.processInfo.systemUptime
                        Text("\(focus.rackMode.title) · \(Int(rack.progress(at: now) * 100))%")
                    }
                } else {
                    Text("同步焦点")
                }
            }
            .font(.cinemaMono).foregroundStyle(CinemaColor.ink)
            Button(action: stop) {
                Text("停").font(.cinemaLabel).foregroundStyle(CinemaColor.red)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(CinemaColor.red.opacity(0.13), in: Capsule())
            }
            .buttonStyle(CinemaButtonStyle())
            .help("立即停止移焦")
            .accessibilityLabel("停止移焦")
        }
        .padding(.leading, 9).padding(.trailing, 3).padding(.vertical, 3)
    }
}
