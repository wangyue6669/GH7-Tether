import AppKit
import GH7MacControlKit
import GH7TetherCore
import SwiftUI

private struct DialKeyMonitor: NSViewRepresentable {
    let enabled: Bool
    let step: (CinemaDialStep) -> Void

    func makeNSView(context: Context) -> DialKeyView { DialKeyView(frame: .zero) }

    func updateNSView(_ view: DialKeyView, context: Context) {
        view.enabled = enabled
        view.step = step
    }

    final class DialKeyView: NSView {
        var enabled = false
        var step: (CinemaDialStep) -> Void = { _ in }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, enabled, let window, event.window === window, window.isKeyWindow,
                      event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty else {
                    return event
                }
                let characters = event.charactersIgnoringModifiers
                if let direction = CinemaDialStep(arrow: characters) {
                    if !event.isARepeat { step(direction) }
                    return nil
                }
                return event
            }
        }
    }
}

struct ParameterDialBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let parameter: CinemaParameter
    let control: ControlDisplay
    let keysEnabled: Bool
    let hapticsEnabled: Bool
    let select: (GH7ControlParameter, UInt32) -> Void
    let refresh: () -> Void
    let dismiss: () -> Void
    @State private var requestedWB: CinemaWhiteBalanceMode?
    @State private var preview: UInt32?
    @State private var previewPosition: Double?

    private var wb: CinemaWhiteBalanceMode {
        requestedWB ?? CinemaWhiteBalanceMode.resolved(current: control.parameters[.whiteBalance],
            kelvin: control.capabilities[.colorTemperature]?.choices.isEmpty == false,
            preset: control.capabilities[.whiteBalance]?.choices.isEmpty == false)
    }

    private var key: GH7ControlParameter? {
        if parameter == .whiteBalance { return wb == .kelvin ? .colorTemperature : .whiteBalance }
        return parameter.adjustableKeys(in: control.capabilities).first
    }

    private var title: String {
        switch parameter {
        case .iris: return "IRIS · 光圈环"
        case .shutter: return key == .shutterSpeed ? "SHUTTER · 快门速度" : "SHUTTER · 快门角度"
        case .iso: return "ISO · 感光度"
        case .whiteBalance: return wb == .kelvin ? "WB · 色温环" : "WB · 白平衡"
        }
    }

    var body: some View {
        let choices = key.flatMap { control.capabilities[$0]?.choices } ?? []
        let confirmed = key.flatMap { control.parameters[$0] }
        let gaugeValue = preview ?? confirmed
        VStack(alignment: .leading, spacing: 6) {
            header
            if let key, !choices.isEmpty {
                HStack(spacing: 12) {
                    OpticalGauge(parameter: parameter, key: key, value: gaugeValue,
                                 index: gaugeValue.flatMap { choices.firstIndex(of: $0) },
                                 choices: choices, previewPosition: previewPosition)
                    Rectangle().fill(.white.opacity(0.09)).frame(width: 1, height: 46)
                        .allowsHitTesting(false)
                    BarrelWheel(key: key, dial: CinemaExposureDial(choices: choices, selected: confirmed,
                                    domain: GH7DialValueDomain(parameterTag: key.rawValue)),
                                keysEnabled: keysEnabled && control.streaming,
                                select: { select(key, $0) }, preview: { preview = $0 },
                                previewPosition: { previewPosition = $0 }, detent: ratchet)
                        .id(key)
                }
            } else {
                lockedMessage
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
        .frame(width: 492)
        .onChange(of: parameter) { _, _ in
            requestedWB = nil
            preview = nil
            previewPosition = nil
        }
        .onChange(of: key) { _, _ in
            preview = nil
            previewPosition = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(parameter.title)拨轮")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 10, weight: .semibold)).tracking(1.05)
                .foregroundStyle(CinemaColor.cinemaBlue)
            if let key, let value = preview ?? control.parameters[key] {
                Text(CinemaReadout.value(key, value)).font(.system(size: 13, weight: .bold).monospacedDigit())
            }
            Spacer()
            if parameter == .whiteBalance {
                HStack(spacing: 0) {
                    ForEach(CinemaWhiteBalanceMode.allCases, id: \.self) { option in
                        Button {
                            withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panelMorph) {
                                requestedWB = option
                            }
                        } label: {
                            Text(option.rawValue).font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(option == wb ? CinemaColor.cinemaBlue : CinemaColor.muted)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(option == wb ? CinemaColor.cinemaBlueSurface : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(CinemaButtonStyle())
                        .accessibilityAddTraits(option == wb ? .isSelected : [])
                    }
                }
                .padding(2).background(.white.opacity(0.06), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.08)).allowsHitTesting(false) }
            }
            Button(action: dismiss) {
                Text("完成").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8).frame(height: 25)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(CinemaButtonStyle())
            .accessibilityLabel("完成，收起拨轮")
            .help("收起拨轮（Esc）")
        }
    }

    private var lockedMessage: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(parameter == .whiteBalance ?
                 (wb == .kelvin ? "相机未提供可调色温。可先在机身选择 K 色温模式。" : "相机未提供可切换的白平衡预设。") :
                 (parameter.lockNotice(in: control.capabilities) ?? "相机当前未提供可调档位。"))
                .font(.system(size: 12)).foregroundStyle(CinemaColor.ink)
            Button(action: refresh) {
                Label("重新读取相机档位", systemImage: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 11).frame(height: 29)
                    .foregroundStyle(CinemaColor.cinemaBlue)
                    .background(CinemaColor.cinemaBlue.opacity(0.12), in: Capsule())
            }.buttonStyle(CinemaButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ratchet() {
        if hapticsEnabled { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }
}

private struct BarrelWheel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let key: GH7ControlParameter
    let dial: CinemaExposureDial
    let keysEnabled: Bool
    let select: (UInt32) -> Void
    let preview: (UInt32?) -> Void
    let previewPosition: (Double?) -> Void
    let detent: () -> Void
    @State private var motion: CinemaBarrelMotion
    @State private var dragOrigin: Double?
    @State private var commits = CinemaDialCommit()
    @State private var confirmed: UInt32?
    @State private var idle: Task<Void, Never>?

    init(key: GH7ControlParameter, dial: CinemaExposureDial, keysEnabled: Bool,
         select: @escaping (UInt32) -> Void, preview: @escaping (UInt32?) -> Void,
         previewPosition: @escaping (Double?) -> Void, detent: @escaping () -> Void) {
        self.key = key
        self.dial = dial
        self.keysEnabled = keysEnabled
        self.select = select
        self.preview = preview
        self.previewPosition = previewPosition
        _confirmed = State(initialValue: dial.selected)
        self.detent = detent
        _motion = State(initialValue: CinemaBarrelMotion(index: dial.index(of: dial.selected)))
    }

    var body: some View {
        HStack(spacing: 5) {
            stepButton(.previous, icon: "chevron.left", label: "前一档")
            wheelSurface
            stepButton(.next, icon: "chevron.right", label: "后一档")
        }
    }

    private func stepButton(_ direction: CinemaDialStep, icon: String, label: String) -> some View {
        Button { step(direction) } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                .frame(width: 25, height: 25)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle())
        .disabled(!keysEnabled || !motion.hasReference)
        .accessibilityLabel(label)
    }

    private var wheelSurface: some View {
        Color.clear
            .overlay {
                if motion.hasReference { BarrelFace(position: motion.position, key: key, choices: dial.choices) }
                else { Text("—").foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            .frame(height: 74)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { drag in
                    guard keysEnabled, motion.hasReference else { return }
                    idle?.cancel()
                    if dragOrigin == nil { dragOrigin = motion.position }
                    move(CinemaBarrelMotion.draggedPosition(from: dragOrigin ?? motion.position,
                                                           translation: drag.translation.width))
                }
                .onEnded { drag in
                    guard let origin = dragOrigin else { return }
                    dragOrigin = nil
                    move(CinemaBarrelMotion.draggedPosition(from: origin, translation: drag.translation.width))
                    settle()
                })
            .overlay {
                BarrelScrollMonitor(enabled: keysEnabled && motion.hasReference, scroll: wheel)
                    .allowsHitTesting(false)
            }
            .background {
                DialKeyMonitor(enabled: keysEnabled, step: step)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(key.title)拨轮")
            .accessibilityValue(motion.detent(count: dial.choices.count).map { CinemaReadout.value(key, dial.choices[$0]) } ?? "—")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(.next)
                case .decrement: step(.previous)
                @unknown default: break
                }
            }
            .onChange(of: dial.selected) { _, value in
                confirmed = value
                synchronize(acknowledge: true)
            }
            .onChange(of: dial.choices) { _, _ in reset() }
            .onChange(of: keysEnabled) { _, enabled in if !enabled { reset() } }
            .task(id: commits.deadline) {
                guard let deadline = commits.deadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline - now))) } catch { return }
                flush(at: max(now, deadline))
            }
            .task(id: commits.pendingCommitUntil) {
                guard let deadline = commits.pendingCommitUntil else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline - now))) } catch { return }
                synchronize(at: max(now, deadline))
            }
            .onDisappear { idle?.cancel() }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func reset() {
        idle?.cancel()
        dragOrigin = nil
        commits = CinemaDialCommit()
        motion.reset(index: dial.index(of: confirmed), count: dial.choices.count)
        preview(nil)
        previewPosition(nil)
    }

    private func synchronize(acknowledge: Bool = false, at timestamp: Double? = nil) {
        guard commits.allowsSynchronization(confirmed: confirmed, at: timestamp ?? now,
                                             acceptsAcknowledgement: acknowledge), !motion.editing else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.94)) {
            motion.synchronize(index: dial.index(of: confirmed), count: dial.choices.count)
            preview(nil)
            previewPosition(nil)
        }
    }

    private func flush(final: Bool = false, at timestamp: Double? = nil) {
        guard keysEnabled else { return }
        if let value = commits.take(confirmed: confirmed, at: timestamp ?? now, final: final) { select(value) }
    }

    private func move(_ proposed: Double) {
        if !motion.editing { commits.beginGesture() }
        let before = motion.detent(count: dial.choices.count)
        motion.preview(proposed, count: dial.choices.count)
        previewPosition(motion.position)
        if let after = motion.detent(count: dial.choices.count), before != after {
            let value = dial.choices[after]
            preview(value)
            commits.offer(value, at: now)
            for _ in 0..<abs(after - (before ?? after)) { detent() }
        }
    }

    private func settle() {
        snap(motion, animation: .spring(response: 0.22, dampingFraction: 0.94))
    }

    private func snap(_ candidate: CinemaBarrelMotion, animation: Animation) {
        var snapped = candidate
        guard snapped.editing, let index = snapped.detent(count: dial.choices.count) else { return }
        _ = snapped.snap(using: dial)
        withAnimation(reduceMotion ? nil : animation) {
            motion = snapped
            previewPosition(snapped.position)
        }
        let value = dial.choices[index]
        preview(value)
        commits.offer(value, at: now)
        flush(final: true)
        synchronize()
    }

    private func wheel(_ effect: CinemaWheelDamper.Effect) {
        guard dragOrigin == nil else { return }
        switch effect {
        case .ignored:
            return
        case .notch(let direction):
            step(direction)
        case .settle:
            idle?.cancel()
            idle = nil
            settle()
        case let .move(delta, settleOnIdle):
            idle?.cancel()
            idle = nil
            move(motion.position + delta)
            // Phase-less precise events need an idle boundary to settle.
            if settleOnIdle {
                idle = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
                    idle = nil
                    settle()
                }
            }
        }
    }

    private func step(_ direction: CinemaDialStep) {
        guard keysEnabled, dragOrigin == nil, let index = motion.detent(count: dial.choices.count),
              dial.choices.indices.contains(index + direction.rawValue) else { return }
        idle?.cancel()
        if !motion.editing { commits.beginGesture() }
        var next = motion
        next.preview(Double(index + direction.rawValue), count: dial.choices.count)
        detent()
        snap(next, animation: .snappy(duration: 0.16, extraBounce: 0))
    }
}

private struct BarrelFace: View, Animatable {
    var position: Double
    let key: GH7ControlParameter
    let choices: [UInt32]
    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    private var temperature: Bool { key == .colorTemperature }

    var body: some View {
        GeometryReader { viewport in
            let width = viewport.size.width
            let center = width / 2
            let near = max(0, min(choices.count - 1, Int(position.rounded())))
            let visible = max(0, near - 3)...min(choices.count - 1, near + 3)
            let needle = CinemaColor.cinemaBlue

            ZStack {
                ForEach(Array(visible), id: \.self) { index in
                    let delta = Double(index) - position
                    let projection = CinemaBarrelMotion.projection(delta: delta)
                    Text(CinemaReadout.value(key, choices[index]))
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .foregroundStyle(temperature ? TemperaturePalette.color(choices[index]) : .white)
                        .frame(width: 84)
                        .scaleEffect(projection.scale)
                        .rotation3DEffect(.degrees(projection.rotation), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
                        .opacity(projection.opacity * GH7DialKinetics.barrelEdgeOpacity(delta: delta))
                        .position(x: center + projection.x, y: 21)
                }
                Canvas { context, size in
                    if temperature {
                        var spectrum = Path()
                        spectrum.move(to: CGPoint(x: center - 127, y: 53))
                        spectrum.addLine(to: CGPoint(x: center + 127, y: 53))
                        let colors: [Color] = [.clear, TemperaturePalette.amber.opacity(0.72),
                                               TemperaturePalette.white, TemperaturePalette.ice.opacity(0.68), .clear]
                        context.stroke(spectrum, with: .linearGradient(Gradient(colors: colors),
                            startPoint: CGPoint(x: center - 127, y: 53), endPoint: CGPoint(x: center + 127, y: 53)),
                            lineWidth: 1)
                    }
                    let tickCenter = position * 5
                    for index in (Int(tickCenter) - 12)...(Int(tickCenter) + 12) where index >= 0 && index <= (choices.count - 1) * 5 {
                        let delta = (Double(index) - tickCenter) / 5
                        let projection = CinemaBarrelMotion.projection(delta: delta)
                        let x = center + projection.x
                        let y: CGFloat = 58
                        let major = index.isMultiple(of: 5)
                        var tick = Path()
                        tick.move(to: CGPoint(x: x, y: y))
                        tick.addLine(to: CGPoint(x: x, y: y + (major ? 9 : 5)))
                        context.stroke(tick, with: .color(.white.opacity(max(0, 1 - abs(delta)/2.5) * (major ? 0.65 : 0.30))),
                                       lineWidth: major ? 1.15 : 0.7)
                    }
                }
                Capsule().fill(needle).frame(width: 2, height: 16)
                    .shadow(color: needle.opacity(0.83), radius: 6)
                    .position(x: center, y: 58)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.17),
                                        .init(color: .black, location: 0.83), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct BarrelScrollMonitor: NSViewRepresentable {
    let enabled: Bool
    let scroll: (CinemaWheelDamper.Effect) -> Void

    func makeNSView(context: Context) -> ScopeView { ScopeView() }

    func updateNSView(_ view: ScopeView, context: Context) {
        view.enabled = enabled
        view.scroll = scroll
    }

    static func dismantleNSView(_ view: ScopeView, coordinator: Void) {
        view.stopMonitoring()
    }

    final class ScopeView: NSView {
        var enabled = false {
            didSet {
                if oldValue && !enabled { damper = CinemaWheelDamper() }
            }
        }
        var scroll: (CinemaWheelDamper.Effect) -> Void = { _ in }
        private var monitor: Any?
        private var damper = CinemaWheelDamper()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            damper = CinemaWheelDamper()
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard enabled, let window, event.window === window, window.isKeyWindow else { return event }
            let phase: CinemaWheelDamper.Phase
            if event.phase.contains(.cancelled) { phase = .cancelled }
            else if event.phase.contains(.ended) { phase = .ended }
            else if event.phase.contains(.began) { phase = .began }
            else if !event.phase.isEmpty { phase = .changed }
            else { phase = .unphased }

            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            guard inside || (phase.isTerminal && damper.isTrackingPreciseGesture) else { return event }
            let effect = damper.receive(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                precise: event.hasPreciseScrollingDeltas, momentum: !event.momentumPhase.isEmpty,
                phase: phase, timestamp: event.timestamp)
            if effect != .ignored { scroll(effect) }
            return nil
        }
    }
}
