import GH7MacControlKit
import SwiftUI

@MainActor struct AIAssistantOverlayView: View {
    @ObservedObject var assistant: AIAssistantController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGSize
    let canDiagnose: Bool
    let canUseReference: Bool
    var simulated = false
    let canChange: (GH7AIDiagnosisItem) -> Bool
    let diagnose: () -> Void
    let saveReference: () -> Void
    let change: (GH7AIDiagnosisItem) -> Void

    private var compact: Bool { size.width < 490 }
    private var spacing: CGFloat { compact ? 5 : 10 }
    private var motion: Animation { reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.85) }
    private var pop: AnyTransition { reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if assistant.previewPending || assistant.phase == .diagnosing {
                AIScanLine(size: size, reduceMotion: reduceMotion, fixedPosition: assistant.scanPosition)
                    .transition(.opacity)
            }
            if assistant.showsDiagnosis, let item = assistant.selection {
                if let box = item.region {
                    let rect = rect(for: box)
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(CinemaColor.cinemaBlue.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        .id("box-\(item.index)")
                        .transition(pop)
                }
                popover(item)
                    .id(item.index)
                    .transition(pop)
            }
            if assistant.showsDiagnosis {
                ForEach(assistant.result?.items ?? []) { item in
                    marker(item)
                        .position(markerPosition(item))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.72).combined(with: .opacity))
                }
            }
            VStack(spacing: 8) {
                if assistant.needsSettings {
                    VStack(spacing: 6) {
                        if let notice = assistant.notice {
                            Text(notice).font(.system(size: 12))
                        }
                        SettingsLink { Label("前往设置配置 AI 模型", systemImage: "gearshape") }
                            .buttonStyle(.plain)
                            .foregroundStyle(CinemaColor.cinemaBlue)
                    }
                    .padding(9)
                    .cinemaGlass(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .transition(pop)
                } else if let notice = assistant.notice {
                    Text(notice).font(.system(size: 12)).padding(9)
                        .cinemaGlass(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .transition(pop)
                } else if assistant.showsDiagnosis && assistant.result?.items.isEmpty == true && !assistant.pending {
                    Text("当前画面暂无明显问题").font(.system(size: 12)).padding(9)
                        .cinemaGlass(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .transition(pop)
                }
                capsule
            }
            .padding(.bottom, 10)
            .frame(width: size.width, height: size.height, alignment: .bottom)
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(.white)
        .animation(motion, value: assistant.phase)
        .animation(motion, value: assistant.selection?.id)
        .animation(motion, value: assistant.result)
        .animation(motion, value: assistant.receipts)
        .animation(motion, value: assistant.needsSettings)
        .animation(motion, value: assistant.notice)
        .animation(motion, value: assistant.ghostFrame.map(ObjectIdentifier.init))
    }

    private var capsule: some View {
        HStack(spacing: spacing) {
            unifiedControls
            Button { withAnimation(motion) { assistant.close() } } label: {
                Image(systemName: "xmark").foregroundStyle(.white.opacity(0.6)).frame(width: 20, height: 30)
            }
            .accessibilityLabel("关闭 AI 副导")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 12)
        .frame(height: 44)
        .cinemaGlass(Capsule())
    }

    private var unifiedControls: some View {
        HStack(spacing: spacing) {
            Menu {
                ForEach(GH7AIShootingPreset.allCases) { preset in
                    Button {
                        assistant.preset = preset
                    } label: {
                        if assistant.preset == preset { Label(preset.rawValue, systemImage: "checkmark") }
                        else { Text(preset.rawValue) }
                    }
                }
                Divider()
                Button("存为参考图", action: saveReference).disabled(!canUseReference)
                Button("清除参考图") { assistant.setReference(nil) }.disabled(assistant.reference == nil)
            } label: {
                Text(assistant.preset.rawValue).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(assistant.reference == nil ? "拍摄预设与参考图" : "已存为参考图")
            separator
            HStack(spacing: 4) {
                ForEach(1...3, id: \.self) { number in
                    let available = assistant.showsDiagnosis && assistant.result?.items.contains { $0.index == number } == true
                    Button { assistant.selected = number } label: {
                        Text(symbol(number))
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(available && assistant.selected == number ? CinemaColor.cinemaBlue : .white)
                            .frame(width: compact ? 18 : 22, height: 28)
                    }
                    .disabled(!available)
                    .opacity(available ? 1 : 0.30)
                    .accessibilityLabel("建议 \(number)")
                }
            }
            if assistant.previewPending || assistant.ghostFrame != nil {
                separator
                overlayControls.transition(pop)
            }
            separator
            Button(action: diagnose) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkle")
                    Text(refreshTitle)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                .foregroundStyle(CinemaColor.cinemaBlue)
            }
            .help(assistant.pending ? "取消本次请求并重新看一眼" : "再看一眼")
            .accessibilityLabel(assistant.phase == .comparingPreview ? "正在对照预演图整理布光点，轻点重新开始" : "再看一眼")
            .disabled(!canDiagnose || assistant.writing)
        }
    }

    private var refreshTitle: String {
        guard assistant.phase == .comparingPreview else { return "再看一眼" }
        return compact ? "整理布光点…" : "正在对照预演图整理布光点…"
    }

    private var overlayControls: some View {
        Group {
            if assistant.previewPending {
                Button(action: assistant.cancelPreview) {
                    Label("生成预演图中…", systemImage: "xmark.circle")
                        .lineLimit(1)
                        .fixedSize()
                }
                .help("取消本次叠图生成")
            } else {
                HStack(spacing: compact ? 3 : 7) {
                    Text("叠图").foregroundStyle(.white.opacity(0.8)).fixedSize()
                    Slider(value: Binding(get: { assistant.ghostOpacity }, set: assistant.setGhostOpacity), in: 0...1)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: compact ? 55 : 114)
                        .accessibilityLabel("叠图不透明度")
                        .accessibilityValue(assistant.ghostPercentage)
                    Text(assistant.ghostPercentage)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .monospacedDigit()
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
        }
    }

    private var separator: some View { Circle().fill(.white.opacity(0.25)).frame(width: 3, height: 3) }

    private func popover(_ item: GH7AIDiagnosisItem) -> some View {
        let anchor = markerPosition(item)
        let width = min(262, size.width - 20)
        let height: CGFloat = item.cameraAction == nil ? 106 : 136
        let left = anchor.x + width + 24 < size.width ? anchor.x + 18 : anchor.x - width - 18
        let x = min(max(left + width / 2, width / 2 + 8), size.width - width / 2 - 8)
        let y = min(max(anchor.y + height / 2 + 12, height / 2 + 8), size.height - height / 2 - 62)
        return VStack(alignment: .leading, spacing: 8) {
            Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            ScrollView {
                Text(item.advice).font(.system(size: 12)).foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize)
            if let adjustment = item.cameraAction {
                if assistant.receipts[item.index] != nil {
                    HStack {
                        Label(simulated ? "已应用于预览" : (adjustment.parameter == .peaking ? "已更新监看" : "已写入相机"), systemImage: "checkmark")
                            .foregroundStyle(CinemaColor.cinemaBlue)
                        Spacer()
                        Button("撤销") { change(item) }.disabled(assistant.writing || !canChange(item))
                            .foregroundStyle(CinemaColor.cinemaBlue)
                    }
                } else if canChange(item) {
                    Button("一键帮我调：\(adjustment.label)") { change(item) }
                        .disabled(assistant.writing)
                        .foregroundStyle(CinemaColor.cinemaBlue)
                }
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .padding(12)
        .frame(width: width, height: height)
        .cinemaGlass(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .position(x: x, y: y)
    }

    private func marker(_ item: GH7AIDiagnosisItem) -> some View {
        Button { assistant.selected = item.index } label: {
            Text("\(item.index)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .frame(width: 24, height: 24)
                .background(.black.opacity(0.78), in: Circle())
                .overlay {
                        let selected = assistant.selected == item.index
                        Circle().strokeBorder(selected ? CinemaColor.cinemaBlue : color(item.severity),
                                              lineWidth: selected ? 1.8 : 1)
                    }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("建议 \(item.index) · \(item.title)")
    }

    private func markerPosition(_ item: GH7AIDiagnosisItem) -> CGPoint {
        let box = item.region.map(rect)
        return CGPoint(x: min(max(box?.minX ?? (CGFloat(item.index) * 33), 15), size.width - 15),
                       y: min(max(box?.minY ?? 28, 15), size.height - 58))
    }

    private func rect(for box: GH7AINormalizedBox) -> CGRect {
        CGRect(x: size.width * box.x, y: size.height * box.y,
               width: size.width * box.width, height: size.height * box.height)
    }

    private func color(_ severity: GH7AISeverity) -> Color {
        switch severity {
        case .high: return CinemaColor.red
        case .medium: return CinemaColor.cinemaBlue
        case .low: return CinemaColor.ink.opacity(0.66)
        }
    }

    private func symbol(_ number: Int) -> String { ["①", "②", "③"][number - 1] }
}

struct AIGhostPreview: View {
    let frame: CGImage?
    let rect: CGRect
    let opacity: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let frame {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: rect.width, height: rect.height)
                    .background(.black)
                    .opacity(opacity)
                    .position(x: rect.midX, y: rect.midY)
                    .id(ObjectIdentifier(frame))
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.85),
                   value: frame.map(ObjectIdentifier.init))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct AIScanLine: View {
    let size: CGSize
    let reduceMotion: Bool
    let fixedPosition: CGFloat?
    @State private var travel = false

    var body: some View {
        let progress = fixedPosition ?? (reduceMotion ? 0.5 : (travel ? 0.98 : 0.02))
        return LinearGradient(colors: [.clear, .blue.opacity(0.24), .white.opacity(0.55), .blue.opacity(0.24), .clear],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: size.width, height: 1)
            .shadow(color: .blue.opacity(0.24), radius: 5)
            .position(x: size.width / 2, y: size.height * progress)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion, fixedPosition == nil else { return }
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: false)) { travel = true }
            }
    }
}
