import SwiftUI

@MainActor
struct MobileAIAssistantView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var assistant: MobileAIController
    let imageRect: CGRect
    let canCapture: Bool
    let refresh: () -> Void
    let saveReference: () -> Void
    let openSettings: () -> Void
    let canChange: (GH7AIDiagnosisItem) -> Bool
    let change: (GH7AIDiagnosisItem) -> Void

    private var motion: Animation { reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring }
    private var items: [GH7AIDiagnosisItem] { assistant.showsDiagnosis ? assistant.result?.items ?? [] : [] }

    var body: some View {
        GeometryReader { layout in
            let viewport = layout.size
            ZStack(alignment: .topLeading) {
                if let ghost = assistant.ghostFrame {
                    Image(decorative: ghost, scale: 1)
                        .resizable()
                        .frame(width: imageRect.width, height: imageRect.height)
                        .opacity(assistant.ghostOpacity)
                        .position(x: imageRect.midX, y: imageRect.midY)
                        .id(ObjectIdentifier(ghost))
                        .transition(.opacity)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                if assistant.previewPending && !reduceMotion {
                    MobileAISweep()
                        .frame(width: imageRect.width, height: imageRect.height)
                        .position(x: imageRect.midX, y: imageRect.midY)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let box = assistant.selection?.region, assistant.showsDiagnosis {
                    let region = rect(box)
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(MobileCinemaGlass.blue.opacity(0.95), style: StrokeStyle(lineWidth: 1.3, dash: [5, 4]))
                        .frame(width: region.width, height: region.height)
                        .position(x: region.midX, y: region.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                ForEach(items) { item in
                    if let region = item.region {
                        let box = rect(region)
                        pin(item, onImage: true)
                            .position(x: min(max(22, box.minX), viewport.width - 22),
                                      y: min(max(22, box.minY), viewport.height - 76))
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    if let item = assistant.selection, assistant.showsDiagnosis {
                        advice(item, width: min(viewport.width - 24, viewport.width < 650 ? 255 : 290))
                            .id(item.index)
                            .transition(adviceTransition)
                    }
                    Spacer(minLength: 0)
                    if assistant.needsSettings {
                        Button(action: openSettings) {
                            Label("先配置 AI 副导", systemImage: "gearshape")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .mobileCinemaGlass(Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                    } else if let notice = assistant.notice {
                        Text(notice)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.87))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .mobileCinemaGlass(RoundedRectangle(cornerRadius: 10))
                            .frame(maxWidth: .infinity)
                            .allowsHitTesting(false)
                    }
                    ViewThatFits(in: .horizontal) {
                        capsule(compact: false)
                        capsule(compact: true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .animation(motion, value: assistant.phase)
            .animation(motion, value: assistant.selected)
            .animation(reduceMotion ? MobileCinemaGlass.fade : .easeInOut(duration: 0.28),
                       value: assistant.ghostFrame.map(ObjectIdentifier.init))
        }
    }

    private var adviceTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading))
    }

    private func rect(_ box: GH7AINormalizedBox) -> CGRect {
        CGRect(x: imageRect.minX + box.x * imageRect.width,
               y: imageRect.minY + box.y * imageRect.height,
               width: box.width * imageRect.width, height: box.height * imageRect.height)
    }

    private func pin(_ item: GH7AIDiagnosisItem, onImage: Bool) -> some View {
        Button {
            assistant.selected = assistant.selected == item.index ? nil : item.index
        } label: {
            Text("\(item.index)")
                .font(.system(size: onImage ? 15 : 12, weight: .semibold, design: .monospaced))
                .frame(width: onImage ? 32 : 23, height: onImage ? 32 : 23)
                .mobileCinemaGlass(Circle(), tint: assistant.selected == item.index ? MobileCinemaGlass.blue.opacity(0.62) : .clear,
                                   shadow: onImage)
                .frame(width: onImage ? 44 : 28, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("标点 \(item.index)，\(item.title)")
        .accessibilityAddTraits(assistant.selected == item.index ? .isSelected : [])
    }

    private func advice(_ item: GH7AIDiagnosisItem, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text("\(item.index)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(width: 18, height: 18)
                    .background(MobileCinemaGlass.blue, in: Circle())
                Text(item.title).font(.system(size: 13, weight: .semibold))
            }
            Text(item.advice)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if let action = item.cameraAction, canChange(item) {
                    Button { change(item) } label: {
                        Label(assistant.receipts[item.index] == nil ? "一键帮我调" : "撤销", systemImage:
                                assistant.receipts[item.index] == nil ? "slider.horizontal.3" : "arrow.uturn.backward")
                            .foregroundStyle(MobileCinemaGlass.blue)
                    }
                    .disabled(assistant.writing || assistant.pending)
                    .accessibilityHint(action.parameter.label(action.value))
                }
                Button(action: saveReference) {
                    Label(assistant.reference == nil ? "存为参考图" : "更新参考图", systemImage: "bookmark")
                }
                .disabled(!canCapture)
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(11)
        .frame(width: max(1, width), alignment: .leading)
        .mobileCinemaGlass(RoundedRectangle(cornerRadius: 15), tint: .black.opacity(0.40))
    }

    private func capsule(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 8) {
            Menu {
                Picker("拍摄场景", selection: $assistant.preset) {
                    ForEach(GH7AIShootingPreset.allCases) { preset in Text(preset.rawValue).tag(preset) }
                }
                Button(assistant.reference == nil ? "存为参考图" : "更新参考图",
                       systemImage: "bookmark", action: saveReference).disabled(!canCapture)
                Button("AI 副导设置", systemImage: "gearshape", action: openSettings)
            } label: {
                HStack(spacing: 4) {
                    if !compact { Text(assistant.preset.rawValue).lineLimit(1) }
                    else { Image(systemName: "camera.aperture") }
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .fixedSize()
                .frame(minWidth: 32, minHeight: 44)
            }
            .accessibilityLabel("拍摄场景，\(assistant.preset.rawValue)")
            if !items.isEmpty {
                separator
                HStack(spacing: 0) { ForEach(items) { pin($0, onImage: false) } }
            }
            if assistant.pending || assistant.ghostFrame != nil {
                separator
                if assistant.previewPending || assistant.phase == .diagnosing {
                    Button(action: assistant.cancelDiagnosis) {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(assistant.previewPending ? "生成预演图中…" : "整理布光点…").lineLimit(1)
                        }
                        .frame(height: 44)
                    }
                    .accessibilityHint("轻点取消")
                } else {
                    if !compact { Text("叠图").foregroundStyle(.white.opacity(0.67)) }
                    Slider(value: Binding(get: { assistant.ghostOpacity }, set: { assistant.setGhostOpacity($0) }), in: 0...1)
                        .tint(MobileCinemaGlass.blue)
                        .frame(width: compact ? 60 : 94)
                        .accessibilityLabel("叠图透明度")
                    Text(assistant.ghostPercentage)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
            separator
            if assistant.phase == .comparingPreview {
                Button(action: assistant.cancelDiagnosis) {
                    Label(compact ? "对照中…" : "正在对照预演图…", systemImage: "circle.dotted")
                        .lineLimit(1)
                        .frame(height: 44)
                }
                .accessibilityHint("轻点取消")
            } else {
                Button(action: refresh) {
                    if compact {
                        Image(systemName: "sparkles").frame(width: 30, height: 44)
                    } else {
                        Label("再看一眼", systemImage: "sparkles").lineLimit(1).frame(height: 44)
                    }
                }
                .accessibilityLabel("再看一眼")
                .disabled(!canCapture || assistant.pending || assistant.writing)
            }
            Button(action: assistant.close) {
                Image(systemName: "xmark").frame(width: 38, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("关闭 AI 副导")
        }
        .buttonStyle(.plain)
        .font(.system(size: compact ? 11 : 12, weight: .semibold))
        .padding(.leading, 10).padding(.trailing, 3)
        .frame(height: 44)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(.white)
        .mobileCinemaGlass(Capsule(), tint: .black.opacity(0.30))
        .accessibilityElement(children: .contain)
    }

    private var separator: some View {
        Circle().fill(.white.opacity(0.32)).frame(width: 3, height: 3).accessibilityHidden(true)
    }
}

private struct MobileAISweep: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            GeometryReader { area in
                let progress = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
                LinearGradient(colors: [.clear, MobileCinemaGlass.blue.opacity(0.28), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: area.size.width * 0.24)
                    .offset(x: area.size.width * CGFloat(1.24 * progress - 0.24))
            }
        }
        .clipped()
    }
}
