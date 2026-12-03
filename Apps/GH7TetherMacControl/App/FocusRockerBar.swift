import AppKit
import GH7MacControlKit
import SwiftUI

private let focusPanelSpring = Animation.spring(response: 0.34, dampingFraction: 0.88)

struct FocusRockerBar: View {
    static let width: CGFloat = 72
    private static let drawerWidths: [CGFloat] = [236, 288, 338, 384]
    private static let drawerInset = width + 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let focus: GH7CinemaFocusState
    let viewportWidth: CGFloat
    let electronicAvailable: Bool
    let autofocusEnabled: Bool
    let dispatch: (GH7ControlAction) -> Void

    private var drawerWidth: CGFloat {
        min(Self.drawerWidths[focus.visibleBookmarkCount - 2], max(0, viewportWidth / 2 - Self.drawerInset))
    }
    private var motion: Animation { reduceMotion ? CinemaMotion.fade : focusPanelSpring }
    private var slotTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.72, anchor: .trailing).combined(with: .opacity)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            rackControls
                .animation(motion, value: focus.visibleBookmarkCount)
                .frame(width: drawerWidth, alignment: .trailing)
                .animation(reduceMotion ? nil : focusPanelSpring, value: focus.visibleBookmarkCount)
                .padding(.trailing, Self.drawerInset)
                .padding(.bottom, 8)
            rail
        }
        .animation(motion, value: focus.rackDrawerExpanded)
        .animation(motion, value: focus.isRacking)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("电子跟焦")
    }

    private var rail: some View {
        VStack(spacing: 0) {
            Button { dispatch(.afOneshot) } label: {
                Text("AF-ON")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(maxWidth: .infinity).frame(height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CinemaButtonStyle())
            .disabled(!autofocusEnabled)
            .help("单次自动对焦（A）")
            .overlay(alignment: .trailing) {
                if !focus.isManualFocusMode {
                    Text("机背拨杆切至 MF 后可用电子跟焦")
                        .font(.cinemaLabel)
                        .foregroundStyle(CinemaColor.amber)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(.black.opacity(0.88), in: Capsule())
                        .fixedSize().offset(x: -(Self.width + 8))
                        .allowsHitTesting(false)
                }
            }
            Divider().overlay(CinemaColor.line)
            CinemaFocusWheel(focus: focus, enabled: electronicAvailable && focus.isManualFocusMode) {
                dispatch(.focusScrubPosition($0))
            }
            Divider().overlay(CinemaColor.line)
            Button { dispatch(.focusSetRackDrawerExpanded(!focus.rackDrawerExpanded)) } label: {
                RackFocusMark()
                    .stroke(focus.rackDrawerExpanded ? CinemaColor.amber : CinemaColor.muted,
                            style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                    .frame(width: 25, height: 17)
                    .frame(maxWidth: .infinity).frame(height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CinemaButtonStyle())
            .accessibilityLabel(focus.rackDrawerExpanded ? "收起移焦" : "展开移焦")
            .accessibilityAddTraits(focus.rackDrawerExpanded ? .isSelected : [])
            .help(focus.rackDrawerExpanded ? "收起前景与背景移焦" : "展开前景与背景移焦")
            .disabled(!electronicAvailable)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .background(.black.opacity(0.78))
        .overlay(alignment: .leading) {
            Rectangle().fill(.white.opacity(0.16)).frame(width: 1).allowsHitTesting(false)
        }
    }

    private var rackControls: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if focus.isRacking {
                CinemaFocusProgress(focus: focus) { dispatch(.focusCancelRack) }
                    .transition(slotTransition)
            }
            if focus.rackDrawerExpanded {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(focus.visibleBookmarkSlots, id: \.self) { slot in
                            bookmark(slot).transition(slotTransition)
                        }
                        if focus.canAddBookmarkSlot {
                            slotButton("plus", title: "添加焦点", action: .focusAddBookmarkSlot)
                                .transition(.opacity)
                        }
                        if focus.canRemoveLastBookmarkSlot, let last = focus.visibleBookmarkSlots.last {
                            slotButton("minus", title: "移除焦点 \(last.rawValue)", action: .focusRemoveLastBookmarkSlot)
                                .transition(.opacity)
                        }
                    }
                    RackPresetSlider(mode: focus.rackMode) { dispatch(.focusSetRackMode($0)) }
                }
                .padding(8)
                .cinemaPanel(cornerRadius: 11)
                .transition(slotTransition)
            }
        }
        .disabled(!electronicAvailable || !focus.isManualFocusMode)
    }

    private func slotButton(_ symbol: String, title: String, action: GH7ControlAction) -> some View {
        Button { dispatch(action) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(symbol == "plus" ? CinemaColor.ink : CinemaColor.muted)
                .frame(width: 23, height: 28)
                .background(.white.opacity(symbol == "plus" ? 0.09 : 0.045), in: Capsule())
                .overlay { Capsule().strokeBorder(CinemaColor.line).allowsHitTesting(false) }
                .contentShape(Capsule())
        }
        .buttonStyle(CinemaButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }

    private func bookmark(_ slot: GH7FocusBookmarkSlot) -> some View {
        let stored = focus.bookmarks[slot] != nil
        let active = focus.isRacking && focus.rackTargetSlot == slot
        let tint = focusBookmarkColor(slot)
        return HStack(spacing: 0) {
            bookmarkButton(stored ? slot.rawValue : "设 " + slot.rawValue, tint: tint,
                           action: stored ? .focusRack(slot) : .focusSetBookmark(slot))
                .help(stored ? "移焦到 \(slot.rawValue)" : "将当前焦点设为 \(slot.rawValue)")
                .accessibilityLabel(stored ? "移焦到 \(slot.rawValue)" : "设定焦点 \(slot.rawValue)")
                .disabled(!stored && focus.currentPosition == nil)
            if stored {
                Rectangle().fill(tint.opacity(0.23)).frame(width: 1, height: 13)
                    .transition(slotTransition)
                bookmarkButton("设", tint: tint, action: .focusSetBookmark(slot))
                    .help("将当前焦点设为 \(slot.rawValue)")
                    .accessibilityLabel("重新设定焦点 \(slot.rawValue)")
                    .disabled(focus.currentPosition == nil)
                    .transition(slotTransition)
            }
        }
        .frame(maxWidth: .infinity)
        .background(tint.opacity(active ? 0.24 : 0.10), in: Capsule())
        .overlay {
            Capsule().strokeBorder(tint.opacity(active ? 0.85 : 0.36)).allowsHitTesting(false)
        }
        .overlay {
            if active && !reduceMotion {
                Capsule().strokeBorder(tint, lineWidth: 1.6)
                    .phaseAnimator([false, true]) { border, bright in
                        border.opacity(bright ? 0.94 : 0.22)
                    } animation: { _ in .easeInOut(duration: 0.65) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(motion, value: stored)
        .animation(motion, value: active)
    }

    private func bookmarkButton(_ title: String, tint: Color, action: GH7ControlAction) -> some View {
        Button { dispatch(action) } label: {
            Text(title).font(.cinemaLabel).foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.75)
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity).frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle())
    }
}

private func focusBookmarkColor(_ slot: GH7FocusBookmarkSlot) -> Color {
    switch slot {
    case .a: return CinemaColor.amber
    case .b: return CinemaColor.cinemaBlue
    case .c: return Color(red: 0.20, green: 0.84, blue: 0.60)
    case .d: return Color(red: 0.68, green: 0.56, blue: 0.98)
    case .e: return Color(red: 0.98, green: 0.45, blue: 0.54)
    }
}

private struct RackFocusMark: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.addLines([CGPoint(x: 0.06 * w, y: 0.89 * h), CGPoint(x: 0.38 * w, y: 0.16 * h),
                       CGPoint(x: 0.69 * w, y: 0.89 * h), CGPoint(x: 0.06 * w, y: 0.89 * h)])
        path.addLines([CGPoint(x: 0.56 * w, y: 0.60 * h), CGPoint(x: 0.72 * w, y: 0.34 * h),
                       CGPoint(x: 0.94 * w, y: 0.89 * h), CGPoint(x: 0.69 * w, y: 0.89 * h)])
        return path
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
                    .offset(x: -(FocusRockerBar.width + 8))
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
        VStack(alignment: .trailing, spacing: 1) {
            Text(position == nil ? "—.———" : normalizedLabel(fraction))
                .font(.system(size: 19, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
            Text(verbatim: position.map { "ENC " + String(Int($0.rounded())) } ?? "ENC —")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(CinemaColor.muted)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(0.90), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(CinemaColor.line) }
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
                let tint = focusBookmarkColor(marker.slot)
                ZStack(alignment: .topLeading) {
                    if marker.y != marker.tick {
                        Path { line in
                            line.move(to: CGPoint(x: 17, y: marker.y))
                            line.addLine(to: CGPoint(x: 19, y: marker.tick))
                        }.stroke(tint.opacity(0.72), lineWidth: 1)
                    }
                    Text(marker.slot.rawValue)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.black)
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
        var previous = -CGFloat.infinity
        return ordered.map { slot, value in
            let tick = center + (fraction - GH7FocusEncoderScale.fraction(of: value)) * travelHeight
            let y = max(tick, previous + 16)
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
                Capsule().fill(CinemaColor.amber)
                    .frame(width: max(0, slot - 4), height: 23)
                    .offset(x: slot * CGFloat(selected) + 2)
                HStack(spacing: 0) {
                    ForEach(presets.indices, id: \.self) { index in
                        Text(presets[index].title)
                            .font(.cinemaLabel)
                            .foregroundStyle(index == selected ? .black : CinemaColor.ink)
                            .frame(width: slot)
                    }
                }
            }
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : focusPanelSpring, value: selected)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($preview) { value, index, _ in index = indexAt(value.location.x, slot: slot) }
                .onEnded { value in change(presets[indexAt(value.location.x, slot: slot)]) })
        }
        .frame(height: 27)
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
    let focus: GH7CinemaFocusState
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let rack = focus.activeRack {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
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
        .cinemaPanel(cornerRadius: 14)
    }
}
