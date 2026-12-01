import AppKit
import FocusDemoCore
import SwiftUI

struct DemoView: View {
    @ObservedObject var session: DemoSession
    @State private var speed = FocusSpeed.medium
    @State private var pulse = 160.0
    @State private var tolerance = 3.0

    private let accent = Color(red: 0.36, green: 0.83, blue: 0.78)
    private var settings: FocusSettings {
        FocusSettings(speed: speed, pulseMilliseconds: Int(pulse), tolerance: Int(tolerance))
    }

    var body: some View {
        HStack(spacing: 0) {
            monitor
                .frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    scale
                    controls
                    Divider()
                    strategy
                    Divider()
                    results
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 422)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 833, minHeight: 610)
        .preferredColorScheme(.dark)
        .tint(accent)
    }

    private var monitor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(session.previewStatus == "实时取景" ? accent : .secondary.opacity(0.65))
                    .frame(width: 7, height: 7)
                Text("LiveView").font(.headline)
                Spacer()
                Text(session.previewStatus).foregroundStyle(.secondary).font(.caption)
                    .lineLimit(2).multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 20)
            .frame(height: 50)
            Divider()
            ZStack {
                Color(red: 0.035, green: 0.041, blue: 0.045)
                if let image = session.image {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.high).scaledToFit()
                } else {
                    VStack(spacing: 11) {
                        Image(systemName: "viewfinder").font(.system(size: 36, weight: .thin))
                        Text(session.phase == .disconnected ? "连接 GH7 后显示实时取景" : session.previewStatus)
                            .font(.callout)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .background(.black.opacity(0.28))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("软件对焦变换实验 Demo · 非原厂 POS")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("GH7 对焦实验").font(.system(size: 25, weight: .semibold))
                Spacer(minLength: 8)
                Button(connectLabel) { connectOrDisconnect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.phase == .closing)
            }
            Text(session.mode?.label ?? "USB 未连接")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(session.status)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var connectLabel: String {
        switch session.phase {
        case .disconnected: "连接 GH7"
        case .connecting: "取消连接"
        case .ready: "断开"
        case .closing: "正在断开"
        case .cleanupFailed: "重试断开"
        }
    }

    private func connectOrDisconnect() {
        if session.phase == .disconnected { session.connect() }
        else { session.disconnect() }
    }

    private var scale: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("focusBar").font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Text(session.focusBar.map(String.init) ?? "—")
                    .font(.system(size: 36, weight: .medium, design: .monospaced))
                    .foregroundStyle(accent)
                    .accessibilityLabel("focusBar \(session.focusBar.map(String.init) ?? "无读数")")
            }
            FocusScale(position: session.focusBar, presets: session.presets,
                       observedRange: session.observedRange, accent: accent)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Button("« 快近") { session.jog(.nearFast) }.disabled(!session.readyForAction)
                Button("‹ 微近") { session.jog(.nearSlow) }.disabled(!session.readyForAction)
                Button("› 微远") { session.jog(.farSlow) }.disabled(!session.readyForAction)
                Button("» 快远") { session.jog(.farFast) }.disabled(!session.readyForAction)
                Spacer(minLength: 1)
                Button("STOP") { session.stop() }.disabled(!session.canStop)
            }
            .controlSize(.small)
            HStack(spacing: 7) {
                ForEach(Preset.allCases) { preset in
                    presetCard(preset)
                }
            }
            Button(role: .destructive) { session.stop() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill")
                    Text("急停 STOP").fontWeight(.semibold)
                    Spacer()
                    Text("空格 / Esc").font(.caption)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 3)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!session.canStop)
        }
    }

    private func presetCard(_ preset: Preset) -> some View {
        let value = session.presets[preset]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(preset.rawValue).foregroundStyle(preset.color).fontWeight(.semibold)
                Spacer()
                Text(value.map(String.init) ?? "—").foregroundStyle(.secondary)
                    .font(.system(.caption, design: .monospaced))
            }
            HStack(spacing: 5) {
                Button("设 \(preset.rawValue)") { session.save(preset) }.disabled(!session.canSet)
                Button("→ \(preset.rawValue)") { session.go(preset, settings: settings) }
                    .disabled(!session.readyForAction || value == nil)
                Button("清") { session.clear(preset) }
                    .disabled(!session.readyForAction || value == nil)
                    .accessibilityLabel("清除 \(preset.rawValue)")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(8)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }

    private var strategy: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("拉焦策略", selection: $speed) {
                ForEach(FocusSpeed.allCases, id: \.self) { speed in
                    Text(speed.label).tag(speed)
                }
            }
            settingSlider("慢速脉冲间隔（ms）", value: $pulse, range: 90...500, step: 10)
            settingSlider("到点容差（刻度）", value: $tolerance, range: 1...25, step: 1)
        }
        .disabled(session.active)
    }

    private func settingSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                               step: Double) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(Int(value.wrappedValue).formatted()).monospacedDigit()
            }
            .font(.caption)
            Slider(value: value, in: range, step: step) { Text(title) }
                .labelsHidden()
                .controlSize(.small)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button("A ↔ B 往返 3 次测试") { session.repeatAB(settings: settings) }
                    .disabled(!session.readyForAction || session.presets[.a] == nil || session.presets[.b] == nil
                              || session.presets[.a] == session.presets[.b])
                Spacer(minLength: 0)
                Button("查看日志") { NSWorkspace.shared.activateFileViewerSelecting([DemoSession.logURL]) }
                    .buttonStyle(.link)
                    .disabled(!session.logAvailable)
            }
            if let issue = session.logIssue { Text("日志写入失败 · \(issue)").foregroundStyle(.orange) }
            if let stats = session.statistics {
                Text(String(format: "有效 %d/6 · 平均偏差 %+.2f · 平均绝对 %.2f · 最大绝对 %d",
                            stats.count, stats.meanSignedError, stats.meanAbsoluteError, stats.maximumAbsoluteError))
                    .font(.caption).monospacedDigit()
            }
            if !session.rows.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 5) {
                    GridRow {
                        Text("段"); Text("目标"); Text("落位"); Text("偏差"); Text("耗时"); Text("状态")
                    }
                    .foregroundStyle(.secondary)
                    ForEach(session.rows.reversed()) { row in
                        let result = row.result
                        GridRow {
                            Text(row.leg.map(String.init) ?? result.destination)
                            Text(String(result.target))
                            Text(result.landing.map(String.init) ?? "—")
                            Text(result.error.map { String(format: "%+d", $0) } ?? "—")
                            Text(String(format: "%.2f s", result.seconds))
                            Text(result.stopConfirmed ? result.outcome.label : "STOP 未确认")
                                .foregroundStyle(result.outcome == .reached ? accent : .orange)
                        }
                        .help(row.result.issue ?? "→ \(result.destination)")
                    }
                }
                .font(.caption).monospacedDigit()
            }
        }
    }
}

private struct FocusScale: View {
    let position: Int?
    let presets: [Preset: Int]
    let observedRange: ClosedRange<Int>?
    let accent: Color

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let range = observedRange ?? 0...1
            let x: (Int) -> CGFloat = { value in
                11 + (width - 22) * CGFloat(value - range.lowerBound) / CGFloat(max(1, range.upperBound - range.lowerBound))
            }
            Canvas { context, size in
                let tickColor = Color.white.opacity(0.30)
                let ticks = Path { path in
                    for index in 0...20 {
                        let tick = 11 + (size.width - 22) * CGFloat(index) / 20
                        path.move(to: CGPoint(x: tick, y: 30))
                        path.addLine(to: CGPoint(x: tick, y: index.isMultiple(of: 5) ? 40 : 35))
                    }
                }
                context.stroke(ticks, with: .color(tickColor), lineWidth: 1)
            }
            ForEach(Array(Preset.allCases.enumerated()), id: \.element) { index, preset in
                if let value = presets[preset] {
                    let y = CGFloat(4 + index * 7)
                    Rectangle().fill(preset.color).frame(width: 1, height: 30 - y)
                        .position(x: x(value), y: (30 + y) / 2)
                    Text(preset.rawValue).font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(preset.color).background(.black)
                        .position(x: x(value), y: y)
                }
            }
            if let position {
                let marker = Path { path in
                    path.move(to: CGPoint(x: 0, y: 0))
                    path.addLine(to: CGPoint(x: 10, y: 0))
                    path.addLine(to: CGPoint(x: 5, y: 9))
                    path.closeSubpath()
                }
                marker.fill(accent).frame(width: 10, height: 9).position(x: x(position), y: 28)
            }
        }
        .frame(height: 41)
        .accessibilityHidden(true)
        HStack {
            Text(observedRange.map { String($0.lowerBound) } ?? "—")
            Spacer()
            Text("已观测范围")
            Spacer()
            Text(observedRange.map { String($0.upperBound) } ?? "—")
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}
