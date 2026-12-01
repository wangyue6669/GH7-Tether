import SwiftUI
import UIKit

enum TemperaturePalette {
    static let ice = Color(red: 0.42, green: 0.72, blue: 1)
    static let white = Color(red: 0.97, green: 0.98, blue: 1)
    static let amber = Color(red: 1, green: 0.66, blue: 0.31)

    static func color(_ value: UInt32) -> Color {
        let t = MobileCinemaOptics.temperature(value)
        let middle = MobileCinemaOptics.whiteBalanceAnchor
        let low = t <= middle
        let p = low ? t / middle : (t - middle) / (1 - middle)
        let a = low ? [1, 0.66, 0.31] : [0.97, 0.98, 1]
        let b = low ? [0.97, 0.98, 1] : [0.42, 0.72, 1]
        return Color(red: a[0] + (b[0] - a[0]) * p,
                     green: a[1] + (b[1] - a[1]) * p,
                     blue: a[2] + (b[2] - a[2]) * p)
    }
}

struct OpticalGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let parameter: MobileCinemaParameter
    let key: GH7ControlParameter?
    let value: UInt32?
    let index: Int?
    let choices: [UInt32]
    let dimensions: MobileDialDimensions

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle().fill(RadialGradient(colors: [.white.opacity(0.10), .black.opacity(0.82)],
                                             center: .topLeading, startRadius: 1, endRadius: 66))
                Circle().strokeBorder(.white.opacity(0.21), lineWidth: 1)
                switch parameter {
                case .iris:
                    GaugeDiaphragm(ratio: MobileCinemaOptics.aperture(value: value, choices: choices), shutter: false)
                case .shutter:
                    GaugeDiaphragm(ratio: MobileCinemaOptics.shutter(angle: key == .shutterAngle ? value : nil,
                                                               speed: key == .shutterSpeed ? value : nil, choices: choices) / 360, shutter: true)
                case .whiteBalance:
                    TemperatureRing(value: value ?? 5600, kelvin: key == .colorTemperature)
                case .iso:
                    let ratio = 1 - MobileCinemaOptics.inverseRank(index: index, count: choices.count)
                    GainRing(ratio: ratio)
                }
            }
            .frame(width: dimensions.opticalGauge, height: dimensions.opticalGauge)
        }
        .frame(width: dimensions.opticalGauge)
        .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: value)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TemperatureRing: View {
    let value: UInt32
    let kelvin: Bool

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = size.width * 0.37
            for index in 0..<40 {
                var arc = Path()
                let angle = 135 + Double(index) / 40 * 270
                arc.addArc(center: center, radius: radius, startAngle: .degrees(angle),
                           endAngle: .degrees(angle + 7), clockwise: false)
                context.stroke(arc, with: .color(TemperaturePalette.color(2500 + UInt32(index) * 7500 / 39)),
                               lineWidth: 3)
            }
            if kelvin {
                let angle = (135 + MobileCinemaOptics.temperature(value) * 270) * .pi / 180
                let x = center.x + cos(angle) * radius, y = center.y + sin(angle) * radius
                let dot = Path(ellipseIn: CGRect(x: x - 2.7, y: y - 2.7, width: 5.4, height: 5.4))
                context.fill(dot, with: .color(.white))
                context.stroke(dot, with: .color(MobileDialStyle.shell), lineWidth: 0.9)
            }
        }
        .overlay { Text(kelvin ? "K" : "WB").font(.system(size: 11, weight: .semibold, design: .monospaced)) }
    }
}

private struct GainRing: View {
    let ratio: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let active = max(1, Int((ratio * 12).rounded()))
            for index in 0..<12 {
                var arc = Path()
                let angle = 140 + Double(index) * 23
                arc.addArc(center: center, radius: size.width * 0.37,
                           startAngle: .degrees(angle), endAngle: .degrees(angle + 15), clockwise: false)
                let tint = index < active ? (index >= 10 ? .red : MobileDialStyle.blue) : .white.opacity(0.14)
                context.stroke(arc, with: .color(tint), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }
        .overlay { Text("ISO").font(.system(size: 10, weight: .semibold, design: .monospaced)) }
    }
}

private struct GaugeDiaphragm: View, Animatable {
    var ratio: Double
    let shutter: Bool
    var animatableData: Double {
        get { ratio }
        set { ratio = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = size.width * 0.425
            let inner = size.width * (0.065 + 0.26 * ratio)
            func point(_ angle: Double, _ radius: CGFloat) -> CGPoint {
                CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            }
            if shutter {
                let start = -90.0
                var sector = Path()
                sector.move(to: center)
                sector.addArc(center: center, radius: outer, startAngle: .degrees(start),
                              endAngle: .degrees(start + ratio * 360), clockwise: false)
                sector.closeSubpath()
                ctx.fill(sector, with: .color(MobileDialStyle.blue.opacity(0.53)))
                ctx.stroke(sector, with: .color(MobileDialStyle.blue), lineWidth: 1.1)
                let hub = Path(ellipseIn: CGRect(x: center.x - 2.4, y: center.y - 2.4, width: 4.8, height: 4.8))
                ctx.fill(hub, with: .color(MobileDialStyle.shell))
                ctx.stroke(hub, with: .color(.white.opacity(0.45)), lineWidth: 0.8)
                return
            }
            let step = 2 * Double.pi / Double(MobileCinemaOptics.apertureBladeCount)
            var edge = Path()
            for blade in 0..<MobileCinemaOptics.apertureBladeCount {
                let a = Double(blade) * step
                let inside = point(a + 0.49, inner)
                let next = point(a + step + 0.49, inner)
                var bladePath = Path()
                bladePath.move(to: point(a - 0.16, outer))
                bladePath.addQuadCurve(to: point(a + step + 0.25, outer), control: point(a + step / 2, outer * 1.08))
                bladePath.addLine(to: next)
                bladePath.addLine(to: inside)
                bladePath.closeSubpath()
                ctx.fill(bladePath, with: .linearGradient(Gradient(colors: [.white.opacity(0.12 + Double(blade % 3) * 0.03),
                                                                           .black.opacity(0.97)]),
                                                          startPoint: point(a, outer), endPoint: inside))
                ctx.stroke(bladePath, with: .color(.white.opacity(0.16)), lineWidth: 0.65)
                if blade == 0 { edge.move(to: inside) }
                edge.addLine(to: next)
            }
            edge.closeSubpath()
            ctx.stroke(edge, with: .color(MobileDialStyle.blue.opacity(0.88)), lineWidth: 1.1)
        }
    }
}
private struct BarrelWheel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let key: GH7ControlParameter
    let dial: CinemaExposureDial
    let enabled: Bool
    let select: (UInt32) -> Void
    let preview: (UInt32?) -> Void
    let detent: () -> Void
    let dimensions: MobileDialDimensions
    @State private var readbackLease: GH7DialReadbackLease?
    @State private var confirmed: UInt32?
    @State private var motion: CinemaBarrelMotion
    @State private var dragOrigin: Double?
    @State private var glide: Glide?

    private struct Glide {
        let began: Double
        let position: Double
        let travel: Double
    }

    init(key: GH7ControlParameter, dial: CinemaExposureDial, enabled: Bool, dimensions: MobileDialDimensions,
         select: @escaping (UInt32) -> Void, preview: @escaping (UInt32?) -> Void,
         detent: @escaping () -> Void) {
        self.key = key
        self.dial = dial
        self.enabled = enabled
        self.dimensions = dimensions
        self.select = select
        self.preview = preview
        self.detent = detent
        _confirmed = State(initialValue: dial.selected)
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
                .frame(width: 24, height: 32)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                .frame(width: 44, height: dimensions.compact ? 44 : 54)
                .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .disabled(!enabled || !motion.hasReference)
        .accessibilityLabel(label)
    }

    private var wheelSurface: some View {
        Color.clear
            .overlay {
                TimelineView(.animation(paused: glide == nil)) { timeline in
                    if motion.hasReference {
                        BarrelFace(position: motion.position, key: key, choices: dial.choices, dimensions: dimensions)
                            .onChange(of: timeline.date) { _, _ in advanceGlide() }
                    } else {
                        Text("—").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
            }
            .frame(height: dimensions.track)
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(enabled)
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { drag in
                    guard motion.hasReference else { return }
                    if dragOrigin == nil {
                        glide = nil
                        dragOrigin = motion.position
                    }
                    move((dragOrigin ?? motion.position) - Double(drag.translation.width) / CinemaBarrelMotion.pointsPerStop)
                }
                .onEnded { drag in
                    guard let origin = dragOrigin else { return }
                    let projectedPoints = Double(drag.translation.width - drag.predictedEndTranslation.width)
                    let position = origin
                        - Double(drag.translation.width) / CinemaBarrelMotion.pointsPerStop
                    dragOrigin = nil
                    move(position)
                    if !reduceMotion, position >= 0, position <= Double(dial.choices.count - 1),
                       let travel = CinemaBarrelMotion.glideTravel(from: position, projectedPoints: projectedPoints) {
                        glide = Glide(began: ProcessInfo.processInfo.systemUptime, position: position, travel: travel)
                    } else {
                        settle()
                    }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(key.title)拨轮")
            .accessibilityValue(motion.detent(count: dial.choices.count).map { MobileCinemaReadout.value(key, dial.choices[$0]) } ?? "—")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(.next)
                case .decrement: step(.previous)
                @unknown default: break
                }
            }
            .onChange(of: dial.selected) { _, value in
                confirmed = value
                synchronize(acknowledge: true, at: now)
            }
            .onChange(of: dial.choices) { _, _ in
                dragOrigin = nil
                glide = nil
                readbackLease = nil
                motion.reset(index: dial.index(of: dial.selected), count: dial.choices.count)
                preview(nil)
            }
            .task(id: readbackLease?.deadline) {
                guard let deadline = readbackLease?.deadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline - now))) } catch { return }
                synchronize(acknowledge: false, at: max(now, deadline))
            }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func synchronize(acknowledge: Bool, at uptime: Double) {
        if let readbackLease {
            guard readbackLease.permits(confirmed: confirmed, at: uptime, acknowledge: acknowledge) else { return }
            self.readbackLease = nil
        }
        guard !motion.editing else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.94)) {
            motion.synchronize(index: dial.index(of: confirmed), count: dial.choices.count)
            preview(nil)
        }
    }

    private func advanceGlide() {
        guard let glide, enabled else {
            self.glide = nil
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - glide.began
        let proposed = CinemaBarrelMotion.glidePosition(start: glide.position, projectedTravel: glide.travel, elapsed: elapsed)
        move(proposed)
        let last = Double(dial.choices.count - 1)
        if elapsed >= 0.78 || proposed < -0.62 || proposed > last + 0.62 {
            settle()
        }
    }

    private func move(_ proposed: Double) {
        let before = motion.detent(count: dial.choices.count)
        motion.preview(proposed, count: dial.choices.count)
        if let after = motion.detent(count: dial.choices.count), before != after {
            preview(dial.choices[after])
            if let before {
                for _ in 0..<abs(after - before) { detent() }
            } else {
                detent()
            }
        }
    }

    private func settle() {
        let wasGliding = glide != nil
        glide = nil
        let mapped = motion.detent(count: dial.choices.count)
        var settled = motion
        let target = settled.detent(count: dial.choices.count)
        guard settled.editing else { return }
        _ = settled.snap(using: dial)
        let snap = wasGliding ? Animation.easeOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.79)
        withAnimation(reduceMotion ? nil : snap) {
            motion = settled
        }
        if let target {
            preview(dial.choices[target])
            if mapped != target { detent() }
        }
        if let target {
            let value = dial.choices[target]
            if value != (readbackLease?.value ?? confirmed) {
                readbackLease = GH7DialReadbackLease(value: value, at: now)
                select(value)
            } else if readbackLease == nil {
                preview(nil)
            }
        }
    }

    private func step(_ direction: CinemaDialStep) {
        guard dragOrigin == nil, let index = motion.detent(count: dial.choices.count),
              dial.choices.indices.contains(index + direction.rawValue) else { return }
        glide = nil
        move(Double(index + direction.rawValue))
        settle()
    }
}

private struct BarrelFace: View, Animatable {
    var position: Double
    let key: GH7ControlParameter
    let choices: [UInt32]
    let dimensions: MobileDialDimensions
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
            let needle = MobileDialStyle.blue
            let compression = min(1, max(0.60, (width - 44) / 289))

            ZStack {
                ForEach(Array(visible), id: \.self) { index in
                    let delta = Double(index) - position
                    let projection = CinemaBarrelMotion.projection(delta: delta)
                    Text(MobileCinemaReadout.value(key, choices[index]))
                        .font(.system(size: dimensions.labelType, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .foregroundStyle(temperature ? TemperaturePalette.color(choices[index]) : .white)
                        .frame(width: 84)
                        .scaleEffect(projection.scale)
                        .rotation3DEffect(.degrees(projection.rotation), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
                        .opacity(projection.opacity * GH7DialKinetics.barrelEdgeOpacity(delta: delta))
                        .position(x: center + projection.x * compression, y: dimensions.compact ? 15 : 21)
                }
                Canvas { context, size in
                    var baseline = Path()
                    baseline.move(to: CGPoint(x: 0, y: dimensions.baseline))
                    baseline.addLine(to: CGPoint(x: size.width, y: dimensions.baseline))
                    context.stroke(baseline, with: .color(.white.opacity(0.11)), lineWidth: 0.5)
                    if temperature {
                        var spectrum = Path()
                        spectrum.move(to: CGPoint(x: center - 127, y: dimensions.baseline - 5))
                        spectrum.addLine(to: CGPoint(x: center + 127, y: dimensions.baseline - 5))
                        let colors: [Color] = [.clear, TemperaturePalette.amber.opacity(0.72),
                                               TemperaturePalette.white, TemperaturePalette.ice.opacity(0.68), .clear]
                        context.stroke(spectrum, with: .linearGradient(Gradient(colors: colors),
                            startPoint: CGPoint(x: center - 127, y: dimensions.baseline - 5), endPoint: CGPoint(x: center + 127, y: dimensions.baseline - 5)),
                            lineWidth: 1)
                    }
                    let tickCenter = position * 5
                    for index in (Int(tickCenter) - 12)...(Int(tickCenter) + 12) where index >= 0 && index <= (choices.count - 1) * 5 {
                        let delta = (Double(index) - tickCenter) / 5
                        let projection = CinemaBarrelMotion.projection(delta: delta)
                        let x = center + projection.x * compression
                        let y = dimensions.baseline
                        let major = index.isMultiple(of: 5)
                        var tick = Path()
                        tick.move(to: CGPoint(x: x, y: y))
                        tick.addLine(to: CGPoint(x: x, y: y + (major ? 9 : 5)))
                        context.stroke(tick, with: .color(.white.opacity(max(0, 1 - abs(delta)/2.5) * (major ? 0.65 : 0.30))),
                                       lineWidth: major ? 1.15 : 0.7)
                    }
                }
                Capsule().fill(needle).frame(width: 2, height: dimensions.needle)
                    .shadow(color: needle.opacity(0.83), radius: 6)
                    .position(x: center, y: dimensions.baseline)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.17),
                                        .init(color: .black, location: 0.83), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


private enum MobileDialStyle {
    static let blue = Color(red: 45.0 / 255, green: 127.0 / 255, blue: 249.0 / 255)
    static let shell = Color(red: 9.0 / 255, green: 12.0 / 255, blue: 18.0 / 255)
}

@MainActor struct MobileCinemaParameterDial: View {
    let parameter: MobileCinemaParameter
    let snapshot: GH7MobileWirelessSnapshot?
    let enabled: Bool
    let haptics: Bool
    let compact: Bool
    private var dimensions: MobileDialDimensions { MobileDialDimensions(compact: compact) }
    let select: (GH7ControlParameter, UInt32) -> Void
    let refresh: () -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requestedWB: CinemaWhiteBalanceMode?
    @State private var previewValue: UInt32?
    @State private var feedback = UISelectionFeedbackGenerator()

    private var wb: CinemaWhiteBalanceMode {
        requestedWB ?? CinemaWhiteBalanceMode.resolved(
            current: snapshot?.parameters[GH7ControlParameter.whiteBalance.rawValue],
            kelvin: snapshot?.capabilities[GH7ControlParameter.colorTemperature.rawValue]?.choices.isEmpty == false,
            preset: snapshot?.capabilities[GH7ControlParameter.whiteBalance.rawValue]?.choices.isEmpty == false)
    }

    private var key: GH7ControlParameter {
        if parameter == .whiteBalance { return wb == .kelvin ? .colorTemperature : .whiteBalance }
        return parameter.key(snapshot)
    }

    private var title: String {
        switch parameter {
        case .iris: "IRIS · 光圈环"
        case .shutter: key == .shutterSpeed ? "SHUTTER · 快门速度" : "SHUTTER · 快门角度"
        case .iso: "ISO · 感光度"
        case .whiteBalance: wb == .kelvin ? "WB · 色温环" : "WB · 白平衡"
        }
    }

    var body: some View {
        let choices = snapshot?.capabilities[key.rawValue]?.choices ?? []
        let confirmed = snapshot?.parameters[key.rawValue]
        let shown = previewValue ?? confirmed
        VStack(alignment: .leading, spacing: 2) {
            header(value: shown)
            if choices.isEmpty {
                Text("相机当前未提供可调档位。")
                    .font(.system(size: 12))
                Button(action: refresh) {
                    Label("重新读取相机档位", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(minHeight: 44)
                        .foregroundStyle(MobileDialStyle.blue)
                }.buttonStyle(MobileCinemaButtonStyle()).disabled(!enabled)
            } else {
                HStack(spacing: 8) {
                    OpticalGauge(parameter: parameter, key: key, value: shown,
                                 index: shown.flatMap { choices.firstIndex(of: $0) },
                                 choices: choices, dimensions: dimensions)
                    Rectangle().fill(.white.opacity(0.09)).frame(width: 1, height: dimensions.divider)
                        .accessibilityHidden(true)
                    BarrelWheel(key: key, dial: CinemaExposureDial(choices: choices, selected: confirmed,
                                    domain: GH7DialValueDomain(parameterTag: key.rawValue)),
                                enabled: enabled, dimensions: dimensions, select: { select(key, $0) },
                                preview: { previewValue = $0 }, detent: tick)
                        .id(key)
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 14).padding(.vertical, 4)
        .frame(maxWidth: dimensions.maximumWidth)
        .background(MobileDialStyle.shell.opacity(0.94), in: RoundedRectangle(cornerRadius: 13))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .onChange(of: parameter) { _, _ in requestedWB = nil; previewValue = nil }
        .onChange(of: key) { _, _ in previewValue = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(parameter.label)拨轮")
    }

    private func header(value: UInt32?) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 10, weight: .semibold)).tracking(0.9)
                .foregroundStyle(MobileDialStyle.blue)
            if let value {
                Text(MobileCinemaReadout.value(key, value))
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
            }
            Spacer(minLength: 0)
            if parameter == .whiteBalance {
                HStack(spacing: 0) {
                    ForEach(CinemaWhiteBalanceMode.allCases, id: \.self) { option in
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.20)) { requestedWB = option }
                        } label: {
                            Text(option.rawValue)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(option == wb ? MobileDialStyle.blue : .white.opacity(0.58))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(option == wb ? MobileDialStyle.blue.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .frame(minWidth: 44, minHeight: compact ? 34 : 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(MobileCinemaButtonStyle())
                        .accessibilityAddTraits(option == wb ? .isSelected : [])
                    }
                }
            }
            Button(action: dismiss) {
                Text("完成").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8).frame(height: 25)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .frame(minWidth: 44, minHeight: compact ? 34 : 44)
                    .contentShape(Rectangle())
            }.buttonStyle(MobileCinemaButtonStyle()).accessibilityLabel("完成，收起拨轮")
        }
    }

    private func tick() {
        if haptics { feedback.selectionChanged(); feedback.prepare() }
    }
}
