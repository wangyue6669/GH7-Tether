import SwiftUI
import CoreImage
#if os(macOS)
import AppKit
import GH7MacControlKit
#endif

extension GH7WorkflowDrawer {
    var title: String {
        switch self {
        case .lut: return "照片格调"
        case .lens: return "镜头"
        case .tint: return "白平衡色调"
        case .guides: return "构图参考线与水平仪"
        case .body: return "机身快捷"
        }
    }
}

struct GH7LUTBadge: View {
    let workflow: GH7WorkflowSnapshot?
    let restored: Bool
    let action: () -> Void

    var body: some View {
        let active = workflow?.value(.photoStyle) == 49 || restored
        Button(action: action) {
            Text("LUT")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5).padding(.vertical, 3)
                .foregroundStyle(.white)
                .background(active ? Color(red: 0.78, green: 0.15, blue: 0.15) : .clear,
                            in: RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(active ? 0 : 0.38)) }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("LUT 与照片格调")
        .accessibilityValue(workflow?.value(.photoStyle).map(GH7WorkflowParameter.photoStyle.label) ?? "未知")
    }
}

struct GH7WorkflowReadout: View {
    let title: String
    let value: String
    let badge: String?
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                HStack(spacing: 3) {
                    Text(title).font(.system(size: compact ? 8 : 10)).foregroundStyle(.white.opacity(0.60))
                    if let badge {
                        Text(badge).font(.system(size: 8, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 3).background(.blue.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                Text(value).font(.system(size: compact ? 12 : 16, weight: .semibold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.7).monospacedDigit()
            }
            .foregroundStyle(.white).fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: compact ? 26 : 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(value)")
    }
}

struct GH7WorkflowPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let drawer: GH7WorkflowDrawer
    let state: GH7WorkflowSnapshot?
    let editable: Bool
    let clockButtonTitle: String
    @Binding var restoreLUT: Bool
    @Binding var showLevel: Bool
    @Binding var swapAxes: Bool
    @Binding var flipRoll: Bool
    @Binding var flipPitch: Bool
    let guides: [String]
    let selectedGuide: Int
    let chooseGuide: (Int) -> Void
    let perform: (GH7WorkflowAction) -> Void
    let dismiss: () -> Void

    @ViewBuilder var body: some View {
        #if os(macOS)
        content
        #else
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .background(Color(red: 0.045, green: 0.054, blue: 0.07).opacity(0.96), in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5).allowsHitTesting(false) }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(drawer.title).font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .frame(width: 30, height: 28)
                }.buttonStyle(.plain).accessibilityLabel("关闭\(drawer.title)")
            }
            if drawer == .lut { GH7PhotoStyleGrid(state: state, editable: editable, restoreLUT: $restoreLUT, perform: perform) }
            else { options }
            if let feedback = state?.feedback, drawer != .guides,
               !(drawer == .body && feedback.contains("背屏")) {
                Text(GH7UserNotice.plain(feedback)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.73))
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .padding(12)
        .foregroundStyle(.white)
        .animation(workflowMotion, value: state?.values)
        .animation(workflowMotion, value: state?.feedback)
        .animation(workflowMotion, value: showLevel)
    }

    private var workflowMotion: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.86)
    }

    @ViewBuilder private var options: some View {
        switch drawer {
        case .lens:
            Text(state?.focalLengthMm.flatMap { $0 > 0 ? "\($0) mm" : nil } ?? "--mm")
                .font(.system(size: 20, weight: .semibold, design: .monospaced))
            let tele = state?.tele
            let enabledValue: UInt32 = tele == .movieTele ? 4097 : 2
            let offValue: UInt32 = tele == .movieTele ? 4096 : 0
            let target = state?.exTeleEnabled == true ? offValue : enabledValue
            GH7WorkflowPill(title: "1.4× 扩展长焦", selected: state?.exTeleEnabled == true,
                            enabled: editable && tele.flatMap { state?.choice($0)?.permits(target) } == true) {
                if let tele { perform(.set(tele, target)) }
            }
            if tele == nil { note("相机当前模式未提供扩展长焦档位。") }
        case .tint:
            axis("G–M", parameter: .wbGM)
            axis("A–B", parameter: .wbAB)
            let axes = [GH7WorkflowParameter.wbGM, .wbAB]
            let resettable = axes.filter { axis in
                state?.value(axis).flatMap(GH7WorkflowCodec.wbOffset).map { $0 != 0 } == true
                    || state?.wbOffsets(for: axis).contains(0) == true
            }
            HStack {
                GH7WorkflowPill(title: "一键归零", selected: false, enabled: editable && !resettable.isEmpty) {
                    for axis in resettable { perform(.set(axis, 0)) }
                }
                GH7WorkflowPill(title: state?.isCustomWBSlot == true ? "白卡校准 · 中央采样" : "切至自定义白平衡 1 并校准",
                                selected: false, enabled: editable && state?.canCalibrateWB == true) {
                    perform(.calibrateWB(x: 500, y: 500))
                }
            }
            if state?.canCalibrateWB != true { note("相机当前未提供可用于白卡校准的自定义槽。") }
        case .guides:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                ForEach(guides.indices, id: \.self) { index in
                    GH7WorkflowPill(title: guides[index], selected: selectedGuide == index) { chooseGuide(index) }
                }
            }
            Toggle("电子水平仪", isOn: $showLevel).toggleStyle(.switch)
            if showLevel {
                HStack {
                    Toggle("交换双轴", isOn: $swapAxes)
                    Toggle("翻转横滚", isOn: $flipRoll)
                    Toggle("翻转俯仰", isOn: $flipPitch)
                }
            }
        case .body:
            GH7WorkflowPill(title: clockButtonTitle, selected: false,
                            enabled: editable && state?.cameraClock != nil) { perform(.syncClock(GH7CameraClock())) }
            if let clock = state?.cameraClock {
                note(String(format: "机身时间 %04d-%02d-%02d %02d:%02d",
                            Int(clock.year), Int(clock.month), Int(clock.day), Int(clock.hour), Int(clock.minute)))
            } else {
                note("尚未收到可同步的机身时间记录。")
            }
        case .lut: EmptyView()
        }
    }

    private func axis(_ title: String, parameter: GH7WorkflowParameter) -> GH7WBTintScale {
        GH7WBTintScale(title: title, parameter: parameter, current: state?.value(parameter),
                       offsets: state?.wbOffsets(for: parameter) ?? [], editable: editable) {
            perform(.set(parameter, $0))
        }
    }

    private func note(_ title: String) -> some View {
        Text(title).font(.system(size: 10)).foregroundStyle(.white.opacity(0.62))
    }
}

private struct GH7PhotoStyleGrid: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: GH7WorkflowSnapshot?
    let editable: Bool
    @Binding var restoreLUT: Bool
    let perform: (GH7WorkflowAction) -> Void

    private var style: UInt32? { state?.value(.photoStyle) }
    private var lutAvailable: Bool { style == 40 || style == 51 }
    private var isoIsWritable: Bool { (state?.choice(.dualISO)?.choices.count ?? 0) > 1 }
    private let accents: [(GH7WorkflowParameter, String)] = [
        (.lut1, "LUT 1"), (.lut2, "LUT 2"), (.lutOpacity, "不透明度")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 11) { styleLabel; Spacer(minLength: 3); controls }
                VStack(alignment: .leading, spacing: 6) { styleLabel; controls }
            }
            if let choices = state?.choice(.photoStyle)?.choices, !choices.isEmpty {
                ScrollView {
                    #if os(macOS)
                    grid(choices, columns: 5)
                    #else
                    ViewThatFits(in: .horizontal) {
                        grid(choices, columns: 4).frame(minWidth: 350)
                        grid(choices, columns: 3)
                    }
                    #endif
                }.frame(maxHeight: 146)
            }
            HStack(spacing: 8) {
                ForEach(accents, id: \.0) { key, title in
                    if let value = state?.value(key) {
                        let label = "\(title) \(key.label(value))"
                        if editable, let choice = state?.choice(key), choice.choices.count > 1 {
                            Menu(label) {
                                ForEach(choice.choices, id: \.self) { raw in
                                    Button(key.label(raw)) { perform(.set(key, raw)) }.disabled(!choice.permits(raw))
                                }
                            }.menuStyle(.borderlessButton)
                        } else { Text(label) }
                    }
                }
            }.font(.system(size: 10)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
        }
    }

    private var styleLabel: some View {
        Text(style.map(GH7WorkflowParameter.photoStyle.label) ?? "未上报格调")
            .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
    }

    private var controls: some View {
        HStack(spacing: 9) {
            GH7WorkflowPill(title: "Rec.709 监看还原", selected: lutAvailable && restoreLUT,
                            enabled: lutAvailable) { restoreLUT.toggle() }
            VStack(alignment: .leading, spacing: 2) {
                Text("双原生 ISO" + (isoIsWritable ? "" : " · 只读"))
                    .font(.system(size: 8, weight: .medium)).foregroundStyle(.white.opacity(0.61))
                HStack(spacing: 1) {
                    ForEach(Array(zip([UInt32(0), 1, 2], ["自动", "LO", "HI"])), id: \.0) { raw, label in
                        GH7WorkflowPill(title: label, selected: state?.value(.dualISO) == raw,
                                        enabled: editable && state?.choice(.dualISO)?.permits(raw) == true) {
                            perform(.set(.dualISO, raw))
                        }
                    }
                }
            }
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func grid(_ choices: [UInt32], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(choices, id: \.self) { raw in
                let label = GH7WorkflowParameter.photoStyle.label(raw)
                let selected = style == raw
                Button {
                    perform(.set(.photoStyle, raw))
                } label: {
                    Text(label)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.33).allowsTightening(true)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(selected ? Color(red: 0.17, green: 0.39, blue: 0.75) : .white.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .animation(reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.86),
                           value: selected)
                .disabled(state?.choice(.photoStyle)?.permits(raw) != true || !editable)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct GH7WBTintScale: View {
    let title: String
    let parameter: GH7WorkflowParameter
    let current: UInt32?
    let offsets: [Int]
    let editable: Bool
    let select: (UInt32) -> Void
    @GestureState private var dragged: Int?

    private let blue = Color(red: 0.20, green: 0.53, blue: 1)
    private var confirmed: Int? { current.flatMap(GH7WorkflowCodec.wbOffset) }
    private var lower: Int? { offsets.last { $0 < (confirmed ?? 0) } }
    private var upper: Int? { offsets.first { $0 > (confirmed ?? 0) } }

    var body: some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 11, weight: .semibold, design: .monospaced)).frame(width: 35, alignment: .leading)
            step("−", target: lower)
            ruler
            step("+", target: upper)
            Text((dragged.flatMap(GH7WorkflowCodec.wbRaw) ?? current).map(parameter.label) ?? "—")
                .font(.system(size: 13, weight: .semibold, design: .monospaced)).frame(width: 46)
                .accessibilityHidden(true)
        }
    }

    private func step(_ symbol: String, target: Int?) -> some View {
        GH7WorkflowPill(title: symbol, selected: false, enabled: editable && target != nil) {
            if let target { submit(target) }
        }.accessibilityLabel("\(title) \(symbol == "−" ? "减一档" : "加一档")")
    }

    private var ruler: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let range = domain
                for value in range {
                    let off = x(for: value, width: size.width)
                    let tall = value == 0 || value == range.lowerBound || value == range.upperBound
                    let height: CGFloat = tall ? 11 : 6
                    let mark = CGRect(x: off - 0.5, y: (size.height - height) / 2, width: 1, height: height)
                    context.fill(Path(mark), with: .color(.white.opacity(offsets.contains(value) ? 0.50 : 0.14)))
                }
                if let displayed = dragged ?? confirmed {
                    let off = x(for: displayed, width: size.width)
                    let dot = CGRect(x: off - 3, y: (size.height - 18) / 2, width: 6, height: 18)
                    context.fill(Path(roundedRect: dot, cornerRadius: 3), with: .color(blue))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragged) { gesture, preview, _ in
                    if editable { preview = nearest(at: gesture.location.x, width: geometry.size.width) }
                }
                .onEnded { gesture in
                    if editable, let target = nearest(at: gesture.location.x, width: geometry.size.width) { submit(target) }
                })
        }
        .frame(minWidth: 60, minHeight: 32)
        .accessibilityLabel("\(title) 色偏")
        .accessibilityValue(current.map(parameter.label) ?? "未上报")
        .accessibilityAdjustableAction { direction in
            guard editable else { return }
            if let target = direction == .increment ? upper : lower { submit(target) }
        }
    }

    private var domain: ClosedRange<Int> { min(-1, offsets.first ?? -9)...max(1, offsets.last ?? 9) }

    private func x(for value: Int, width: CGFloat) -> CGFloat {
        let range = domain
        let fraction = CGFloat(value - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
        return 4 + min(1, max(0, fraction)) * max(1, width - 8)
    }

    private func nearest(at position: CGFloat, width: CGFloat) -> Int? {
        offsets.min { abs(x(for: $0, width: width) - position) < abs(x(for: $1, width: width) - position) }
    }

    private func submit(_ offset: Int) {
        if offset != confirmed, let raw = GH7WorkflowCodec.wbRaw(offset) { select(raw) }
    }
}

struct GH7WorkflowPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let selected: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 8)
                .frame(minHeight: 31)
                .foregroundStyle(.white.opacity(enabled ? 0.94 : 0.48))
                .background(selected ? Color.blue.opacity(0.72) : .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.86),
                   value: selected)
    }
}

struct GH7WorkflowFocusControls: View {
    let state: GH7WorkflowSnapshot?
    let editable: Bool
    let send: (GH7WorkflowAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                focus("AF-C", value: 5)
                focus("AF-S", value: 4)
                focus("MF", value: 3)
                Spacer(minLength: 1)
                subject("人眼", raw: 4)
                subject("动物", raw: 5)
                GH7WorkflowPill(title: "单点", selected: state?.value(.focusArea) == 0 && state?.value(.recognition) != 1,
                                enabled: canSet(.focusArea, 0)) {
                    if canSet(.recognition, 0) { send(.set(.recognition, 0)) }
                    send(.set(.focusArea, 0))
                }
                GH7WorkflowPill(title: "绿框", selected: state?.focusBoxesEnabled == true,
                                enabled: editable && state != nil) { send(.focusBoxes(state?.focusBoxesEnabled != true)) }
            }
            if let feedback = state?.feedback { Text(GH7UserNotice.plain(feedback)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.7)) }
        }
    }

    private func canSet(_ parameter: GH7WorkflowParameter, _ raw: UInt32) -> Bool {
        editable && state?.choice(parameter)?.permits(raw) == true
    }

    private func focus(_ title: String, value: UInt32) -> some View {
        let useFineMode = canSet(.focusMode, value)
        let fallbackMF = value == 3 && canSet(.afMF, 1)
        return GH7WorkflowPill(title: title,
            selected: state?.value(.focusMode) == value || (value == 3 && state?.value(.afMF) == 1),
            enabled: useFineMode || fallbackMF) {
            if useFineMode { send(.set(.focusMode, value)) }
            else if fallbackMF { send(.set(.afMF, 1)) }
        }
    }

    private func subject(_ label: String, raw: UInt32) -> some View {
        let parameter: GH7WorkflowParameter = canSet(.subject, raw) ? .subject : raw == 5 ? .animal : .focusArea
        let value = parameter == .subject ? raw : 1
        return GH7WorkflowPill(title: label,
            selected: state?.value(parameter) == value && state?.value(.recognition) != 0,
            enabled: canSet(parameter, value)) {
            if canSet(.recognition, 1) { send(.set(.recognition, 1)) }
            send(.set(parameter, value))
            let part: UInt32 = raw == 4 ? 1 : 3
            if parameter == .subject && canSet(.subjectPart, part) { send(.set(.subjectPart, part)) }
        }
    }
}

struct GH7WorkflowOverlay: View {
    let state: GH7WorkflowSnapshot?
    let image: CGRect
    let levelEnabled: Bool
    let swap: Bool
    let flipRoll: Bool
    let flipPitch: Bool

    var body: some View {
        ZStack {
            if state?.focusBoxesEnabled == true, let boxes = state?.focusBoxes {
                Canvas { context, _ in
                    for box in boxes where box.isValid {
                        let rect = box.rect(in: image)
                        guard !rect.isNull else { continue }
                        let color: Color = switch box.tint {
                        case .green: Color(red: 0.16, green: 0.80, blue: 0.25)
                        case .red: .red
                        case .white: .white
                        }
                        context.stroke(Path(roundedRect: rect, cornerRadius: 1), with: .color(.black.opacity(0.75)), lineWidth: 2.5)
                        context.stroke(Path(roundedRect: rect, cornerRadius: 1), with: .color(color), lineWidth: 1.2)
                    }
                }
            }
            if levelEnabled, let level = state?.level {
                let roll = Double(swap ? level.pitchTenths : level.rollTenths) * (flipRoll ? -0.1 : 0.1)
                let pitch = Double(swap ? level.rollTenths : level.pitchTenths) * (flipPitch ? -0.1 : 0.1)
                GH7ElectronicLevel(roll: roll, pitch: pitch).position(x: image.midX, y: image.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GH7ElectronicLevel: View {
    let roll: Double
    let pitch: Double

    var body: some View {
        let color: Color = abs(roll) <= 0.5 && abs(pitch) <= 0.5 ? .green : .white
        ZStack {
            HStack(spacing: 24) {
                tick(44, color: color)
                tick(44, color: color)
            }.rotationEffect(.degrees(roll))
            Rectangle().strokeBorder(.white.opacity(0.6), lineWidth: 0.7).frame(width: 10, height: 28)
            tick(12, color: color).offset(y: -min(12, max(-12, pitch * 3)))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text(String(format: "%+.1f° / %+.1f°", roll, pitch))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.66), in: Capsule())
            }.frame(height: 56)
        }.foregroundStyle(color).shadow(color: .black, radius: 1)
    }

    private func tick(_ width: CGFloat, color: Color) -> some View {
        Rectangle().fill(color).frame(width: width, height: 1.5)
    }
}

struct GH7WorkflowStatusSummary: View {
    let state: GH7WorkflowSnapshot?
    let horizontal: Bool

    var body: some View {
        if let state {
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
            layout {
                if let heading = state.focusSummary { Text(heading).lineLimit(1) }
                if let exposure = state.exposureSummary { Text(exposure).lineLimit(1) }
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.65))
        }
    }
}

enum GH7MonitorLog: Equatable, Sendable {
    case vLog, logC3

    init?(photoStyle: UInt32?) {
        switch photoStyle {
        case 40: self = .vLog
        case 51: self = .logC3
        default: return nil
        }
    }

    private func linear(_ code: Float) -> Float {
        switch self {
        case .vLog:
            return code < 0.181 ? (code - 0.125) / 5.6 : pow(10, (code - 0.598206) / 0.241514) - 0.00873
        case .logC3:
            return code < 0.149658 ? (code - 0.092809) / 5.367655
                : (pow(10, (code - 0.385537) / 0.247190) - 0.052272) / 5.555556
        }
    }

    private func rec709(_ linear: Float) -> Float {
        let value = min(1, max(0, linear))
        return value < 0.018 ? 4.5 * value : 1.099 * pow(value, 0.45) - 0.099
    }

    func cube() -> Data {
        var cube: [Float] = []
        cube.reserveCapacity(33 * 33 * 33 * 4)
        let matrix: [SIMD3<Float>] = self == .vLog
            ? [SIMD3(1.806, -0.695, -0.111), SIMD3(-0.170, 1.305, -0.135), SIMD3(-0.025, -0.154, 1.179)]
            : [SIMD3(1.618, -0.537, -0.081), SIMD3(-0.071, 1.335, -0.264), SIMD3(-0.021, -0.227, 1.248)]
        let scale = (0...32).map { linear(Float($0) / 32) }
        for b in scale {
            for g in scale {
                for r in scale {
                    for row in matrix { cube.append(rec709(row.x * r + row.y * g + row.z * b)) }
                    cube.append(1)
                }
            }
        }
        return cube.withUnsafeBytes { Data($0) }
    }
}

private actor GH7MonitorLUTRenderer {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private var lastCube: (mode: GH7MonitorLog, data: Data)?

    func render(_ image: CGImage, mode: GH7MonitorLog) -> CGImage? {
        if lastCube?.mode != mode { lastCube = (mode, mode.cube()) }
        guard let data = lastCube?.data, let filter = CIFilter(name: "CIColorCube") else { return nil }
        let input = CIImage(cgImage: image)
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(33, forKey: "inputCubeDimension")
        filter.setValue(data, forKey: "inputCubeData")
        guard let output = filter.outputImage else { return nil }
        return context.createCGImage(output, from: input.extent)
    }
}

@MainActor final class GH7MonitorLUT: ObservableObject {
    @Published private(set) var image: CGImage?
    private var pending: CGImage?
    private var mode: GH7MonitorLog?
    private var work: Task<Void, Never>?
    private let renderer = GH7MonitorLUTRenderer()

    func submit(_ frame: CGImage?, mode next: GH7MonitorLog?) {
        if next != mode || frame == nil {
            mode = next
            image = nil
            pending = nil
        }
        guard let frame, next != nil else { return }
        pending = frame
        guard work == nil else { return }
        work = Task { [weak self] in
            while let self, let frame = self.pending, let mode = self.mode {
                self.pending = nil
                let rendered = await self.renderer.render(frame, mode: mode)
                if self.mode == mode { self.image = rendered }
            }
            self?.work = nil
        }
    }
}

struct GH7OpticalFocusHint: View {
    let compact: Bool
    let focus: GH7OpticalFocusState

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(red: 0.18, green: 0.55, blue: 1)).frame(width: 6, height: 6)
            Text(focus.assist == .pictureInPicture
                 ? "原生画中画 · 实时全景 · 拖拽微移"
                 : "传感器 \(focus.label) · 拖拽微移 · 点小地图跳区")
                .font(.system(size: compact ? 10 : 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, compact ? 9 : 11)
        .padding(.vertical, compact ? 5 : 6)
        .background(.black.opacity(0.76), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.14)) }
        .allowsHitTesting(false)
    }
}

struct GH7OpticalFocusMinimap: View {
    let backdrop: CGImage?
    let point: GH7OpticalPoint
    let zoomFactor: CGFloat
    let compact: Bool
    let enabled: Bool
    let onJump: (GH7OpticalPoint, Bool) -> Void

    private var mapSize: CGSize {
        let width: CGFloat = compact ? 116 : 152
        let aspect: CGFloat
        if let backdrop, backdrop.width > 0, backdrop.height > 0 {
            aspect = max(1.15, min(2.4, CGFloat(backdrop.width) / CGFloat(backdrop.height)))
        } else {
            aspect = 16.0 / 9.0
        }
        return CGSize(width: width, height: (width / aspect).rounded())
    }

    var body: some View {
        let size = mapSize
        let viewport = point.minimapRect(in: size, zoomFactor: zoomFactor)
        ZStack(alignment: .topLeading) {
            Color(red: 0.04, green: 0.05, blue: 0.07)
            if let backdrop {
                Image(decorative: backdrop, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .opacity(0.84)
            } else {
                Path { path in
                    path.move(to: CGPoint(x: size.width / 3, y: 0))
                    path.addLine(to: CGPoint(x: size.width / 3, y: size.height))
                    path.move(to: CGPoint(x: size.width * 2 / 3, y: 0))
                    path.addLine(to: CGPoint(x: size.width * 2 / 3, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height / 3))
                    path.addLine(to: CGPoint(x: size.width, y: size.height / 3))
                    path.move(to: CGPoint(x: 0, y: size.height * 2 / 3))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * 2 / 3))
                }
                .stroke(.white.opacity(0.14), lineWidth: 0.5)
            }
            Color.black.opacity(0.22).allowsHitTesting(false)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(red: 0.18, green: 0.55, blue: 1).opacity(0.22))
                .overlay {
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(.white, lineWidth: 1.5)
                        .shadow(color: .black.opacity(0.85), radius: 1)
                }
                .overlay {
                    Circle().fill(Color(red: 0.18, green: 0.55, blue: 1)).frame(width: 4, height: 4)
                }
                .frame(width: viewport.width, height: viewport.height)
                .position(x: viewport.midX, y: viewport.midY)
                .allowsHitTesting(false)
            Text(backdrop == nil ? "全景导航" : "全景冻结")
                .font(.system(size: compact ? 8 : 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 4).padding(.vertical, 1.5)
                .background(.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 3))
                .padding(4)
                .allowsHitTesting(false)
            Text("\(point.x),\(point.y)")
                .font(.system(size: compact ? 8 : 9, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 4).padding(.vertical, 1.5)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 3))
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.32), lineWidth: 1) }
        .shadow(color: .black.opacity(0.65), radius: 10, y: 4)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                guard enabled else { return }
                let rect = CGRect(origin: .zero, size: size)
                if let target = GH7OpticalPoint(location: gesture.location, in: rect)?.clamped(zoomFactor: zoomFactor) {
                    onJump(target, false)
                }
            }
            .onEnded { gesture in
                guard enabled else { return }
                let rect = CGRect(origin: .zero, size: size)
                if let target = GH7OpticalPoint(location: gesture.location, in: rect)?.clamped(zoomFactor: zoomFactor) {
                    onJump(target, true)
                }
            })
        .accessibilityLabel("全景小地图，点击或拖动跳转放大区域")
    }
}

struct GH7OpticalFocusToolbar: View {
    let compact: Bool
    let enabled: Bool
    let peaking: Bool
    let focus: GH7OpticalFocusState?
    let selectAssist: (GH7OpticalMagnificationCommands.Assist) -> Void
    let stepRatio: (GH7OpticalMagnificationCommands.RatioDirection) -> Void
    let center: () -> Void
    let togglePeaking: () -> Void
    let exit: () -> Void

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            HStack(spacing: 3) {
                assist("全屏", mode: .zoom)
                assist("画中画", mode: .pictureInPicture)
            }
            HStack(spacing: 2) {
                ratioStep("−", direction: .decrease)
                Text(focus?.label ?? "≈4×").font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit().foregroundStyle(.white)
                    .accessibilityLabel("检焦倍率 \(focus?.label ?? "约 4 倍")")
                ratioStep("+", direction: .increase)
            }
            Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 14)
            Button(action: center) {
                Text("居中")
                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, compact ? 8 : 10).padding(.vertical, compact ? 4 : 5)
                    .background(.white.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            Button(action: togglePeaking) {
                Text("PK 峰值")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .foregroundStyle(peaking ? .white : .white.opacity(0.86))
                    .padding(.horizontal, compact ? 8 : 10).padding(.vertical, compact ? 4 : 5)
                    .background(peaking ? Color(red: 0.05, green: 0.65, blue: 0.91) : .white.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain)
            Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 14)
            Button(action: exit) {
                Text("退出")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, compact ? 9 : 11).padding(.vertical, compact ? 4 : 5)
                    .background(.white.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 5 : 6)
        .background(.black.opacity(0.84), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1) }
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
    }

    private func assist(_ title: String, mode: GH7OpticalMagnificationCommands.Assist) -> some View {
        GH7WorkflowPill(title: title, selected: (focus?.assist ?? .zoom) == mode,
                        enabled: enabled && focus != nil && focus?.assist != mode) { selectAssist(mode) }
    }

    private func ratioStep(_ title: String, direction: GH7OpticalMagnificationCommands.RatioDirection) -> some View {
        GH7WorkflowPill(title: title, selected: false, enabled: enabled && focus?.estimate(direction) != nil) {
            stepRatio(direction)
        }.accessibilityLabel(direction == .increase ? "放大一档" : "缩小一档")
    }
}


#if os(macOS)
/// Uses the monitor's actual frame for wheel hit testing without intercepting clicks.
struct GH7OpticalScrollRegion: NSViewRepresentable {
    let step: (GH7OpticalMagnificationCommands.RatioDirection) -> Void

    func makeNSView(context: Context) -> ScrollView {
        let view = ScrollView()
        view.step = step
        return view
    }

    func updateNSView(_ view: ScrollView, context: Context) { view.step = step }

    final class ScrollView: NSView {
        var step: ((GH7OpticalMagnificationCommands.RatioDirection) -> Void)?
        private var monitor: Any?
        private var accumulated: CGFloat = 0
        private var lastStep = -Double.infinity

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, window === event.window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return event }
                guard !event.momentumPhase.contains(.changed) else { return nil }
                self.accumulated += event.scrollingDeltaY
                let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 16 : 1
                if abs(self.accumulated) >= threshold, event.timestamp - self.lastStep >= 0.13 {
                    self.step?(self.accumulated > 0 ? .increase : .decrease)
                    self.accumulated = 0
                    self.lastStep = event.timestamp
                }
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) { self.accumulated = 0 }
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
#endif
