import GH7MacControlKit
import SwiftUI

struct CinemaHUD: View {
    @Namespace private var hudNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var formatBadgePulse = 0
    let control: ControlDisplay
    let state: CinemaInteraction
    let cameraMenuOpen: Bool
    let cameraMenuAvailable: Bool
    let toggleCameraMenu: () -> Void
    let togglePanel: (CinemaPanel) -> Void
    var stageHero: Namespace.ID?
    var cameraHero: Namespace.ID? = nil
    let batteryPercent: Int?
    let cameraWorkspace: Bool
    var compact = false
    var restoredLUT = false
    var peaking = false
    var canWriteParameters = true

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                HStack(spacing: compact ? 7 : 13) {
                    HStack(spacing: 0) {
                        cameraIcon
                        cameraModelBadge
                    }
                    GH7WorkflowReadout(title: "镜头",
                        value: control.workflow?.focalLengthMm.flatMap { $0 > 0 ? "\($0)mm" : nil } ?? "--mm",
                        compact: compact)
                    recordingFormatButton(label: "拍摄帧率 \(control.shootingFPSLabel)") {
                        readout("帧率", value: control.shootingFPSLabel, active: state.panel == .recordingFormat)
                    }
                    parameter(.shutter)
                    parameter(.iris)
                }
                Spacer(minLength: 16)
                HStack(spacing: compact ? 6 : 11) {
                    parameter(.iso)
                    parameter(.whiteBalance)
                    Button { togglePanel(.workflow(.tint)) } label: {
                        GH7WorkflowReadout(title: "色调",
                            value: control.workflow?.value(.wbGM).map(GH7WorkflowParameter.wbGM.label) ?? "—",
                            compact: compact)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    HStack(spacing: 6) {
                        GH7LUTBadge(workflow: control.workflow, restored: restoredLUT) { togglePanel(.workflow(.lut)) }
                        recordingChips
                        recordingFormatButton(label: "录像规格 \(control.recordingFormat?.resolutionBadge ?? "—")") {
                            formatBadge
                        }
                    }
                    CinemaBatteryCapsule(percent: batteryPercent, stageHero: stageHero)
                }
            }
            timecode
                .allowsHitTesting(false)
        }
        .padding(.horizontal, compact ? 10 : 16)
        .frame(height: 56)
        .background(LinearGradient(colors: [.black, CinemaColor.shell], startPoint: .top, endPoint: .bottom))
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: state.panel)
    }

    private var cameraIcon: some View {
        Button(action: toggleCameraMenu) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if cameraHero == nil { GH7CameraGlyph() }
                    else { Color.clear }
                }
                .frame(width: 36, height: 28)
                .stageHeroAnchor(CinemaConnectionHero.cameraGlyph.rawValue, in: cameraHero)
                Circle().fill(control.streaming ? CinemaColor.cinemaBlue : CinemaColor.muted)
                    .frame(width: 5, height: 5).padding(.top, 1)
            }
            .frame(width: 44, height: 40)
            .background(cameraMenuOpen ? .white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle(disabledOpacity: 0.85))
        .disabled(!cameraMenuAvailable)
        .accessibilityLabel(cameraMenuOpen ? "收起相机菜单" : "打开相机菜单")
        .help([control.detectedModel ?? "LUMIX", control.firmware.map { "FW \($0)" }, control.usbMode?.label].compactMap { $0 }.joined(separator: " · "))
    }

    private var cameraModelBadge: some View {
        Group {
            if let model = control.detectedModel {
                Text(verbatim: model)
                    .font(.system(size: compact ? 9 : 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(CinemaColor.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 4))
                    .help(model)
                    .stageHeroAnchor(CinemaConnectionHero.camera.rawValue, in: cameraHero)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -3)))
            }
        }
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: control.detectedModel)
    }

    private func parameter(_ parameter: CinemaParameter) -> some View {
        let active = state.panel == .dial(parameter)
        let value = parameter.readout(control.parameters, capabilities: control.capabilities)
        let formatted = parameter == .iris && value.value.hasPrefix("F")
            ? "f/" + String(value.value.dropFirst())
            : parameter == .iso && value.value.hasPrefix("ISO ") ? String(value.value.dropFirst(4)) : value.value
        return Button { togglePanel(.dial(parameter)) } label: {
            readout(parameter.title, value: formatted, active: active,
                    badge: parameter == .shutter && control.videoShutterMode ? "角" : nil)
                .background {
                    if active {
                        let highlight = RoundedRectangle(cornerRadius: 6).fill(CinemaColor.cinemaBlueSurface)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(CinemaColor.cinemaBlue).frame(height: 2).padding(.horizontal, 4)
                            }
                        if reduceMotion { highlight } else {
                            highlight.matchedGeometryEffect(id: "cinemaHUDSelection", in: hudNamespace)
                        }
                    }
                }
        }
        .buttonStyle(CinemaButtonStyle(disabledOpacity: 0.7))
        .disabled(!control.streaming || !cameraWorkspace || control.switchingQuality || !canWriteParameters)
        .accessibilityLabel("\(parameter.title) \(formatted)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func readout(_ title: String, value: String, active: Bool = false, badge: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 10, weight: .medium))
                if let badge {
                    Text(badge).font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white).frame(width: 13, height: 12)
                        .background(CinemaColor.cinemaBlue, in: RoundedRectangle(cornerRadius: 2))
                }
            }.foregroundStyle(active ? CinemaColor.cinemaBlue : CinemaColor.muted)
            Text(value).font(.system(size: 17, weight: .medium).monospacedDigit())
                .foregroundStyle(CinemaColor.ink).lineLimit(1).cinemaNumeric(value)
        }
        .padding(.horizontal, 6)
        .frame(minWidth: 48, minHeight: 42, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func recordingFormatButton<Label: View>(label: String,
                                                     @ViewBuilder content: () -> Label) -> some View {
        let active = state.panel == .recordingFormat
        return Button { togglePanel(.recordingFormat) } label: {
            content()
                .padding(3)
                .background(active ? CinemaColor.cinemaBlueSurface : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if active { RoundedRectangle(cornerRadius: 6).strokeBorder(CinemaColor.cinemaBlue.opacity(0.7)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle(disabledOpacity: 1))
        .disabled(!control.streaming || !cameraWorkspace)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("打开录像规格选择器")
    }

    private var formatBadge: some View {
        VStack(spacing: 0) {
            Text(control.recordingFormat?.resolutionBadge ?? "—")
                .font(.system(size: 11, weight: .bold))
                .frame(maxWidth: .infinity).frame(height: 15)
                .foregroundStyle(.black).background(.white)
            Text(control.recordingFormat?.aspectBadge ?? "—")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .frame(maxWidth: .infinity).frame(height: 13)
                .foregroundStyle(.white).background(CinemaColor.railInner)
        }
        .frame(width: 46)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.3)) }
        .keyframeAnimator(initialValue: 0.0, trigger: formatBadgePulse) { badge, value in
            let pulse = reduceMotion ? 0 : min(1, max(0, value))
            badge.overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(CinemaColor.cinemaBlue.opacity(pulse * 0.85))
                    .allowsHitTesting(false)
            }
            .shadow(color: CinemaColor.cinemaBlue.opacity(pulse * 0.72), radius: 9)
            .scaleEffect(1 + pulse * 0.10)
        } keyframes: { _ in
            KeyframeTrack(\.self) {
                CubicKeyframe(1.0, duration: 0.15)
                CubicKeyframe(0.0, duration: 0.29)
            }
        }
        .onChange(of: formatSignature) { previous, current in
            guard !reduceMotion, previous != nil, current != nil else { return }
            formatBadgePulse &+= 1
        }
        .accessibilityElement(children: .combine)
        .help(control.recordingFormat?.summary ?? "相机未返回录像规格")
    }

    @ViewBuilder private var recordingChips: some View {
        let entry = control.recordingCatalog?.current
        let raw = entry.map { $0.compressionBits == 0x2220 || $0.compressionBits == 0x2230 }
            ?? (control.recordingFormat?.summary.contains("ProRes RAW") == true)
        let hlg = entry?.hlg ?? (control.recordingFormat?.isHLG == true)

        if raw || hlg || peaking {
            HStack(spacing: 4) {
                if raw {
                    recordingChip("RAW", label: "ProRes RAW",
                                  tint: Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255))
                } else if hlg {
                    recordingChip("HLG", label: "HLG",
                                  tint: Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255))
                }
                if peaking {
                    recordingChip("PK", label: "峰值对焦已开启", tint: CinemaColor.cinemaBlue)
                }
            }
            .fixedSize()
        }
    }

    private func recordingChip(_ title: String, label: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.65)) }
            .accessibilityLabel(label)
    }

    private struct FormatSignature: Equatable {
        let width: Int
        let height: Int
        let aspect: String
        let bitrate: Int?
        let codec: String?
    }

    private var formatSignature: FormatSignature? {
        guard let format = control.recordingFormat else { return nil }
        let codec = control.recordingCatalog?.current?.codecLabel
            ?? format.summary.components(separatedBy: " · ").dropFirst(2).first
        return FormatSignature(width: format.width, height: format.height,
                               aspect: format.aspectBadge, bitrate: format.bitrateMbps, codec: codec)
    }

    private var timecode: some View {
        let recording = control.recordingStart != nil
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !recording || control.fixedTime != nil)) { tick in
            let elapsed = control.recordingStart.map { (control.fixedTime ?? tick.date).timeIntervalSince($0) } ?? 0
            HStack(spacing: 8) {
                TallyLight(animated: recording && control.fixedTime == nil).opacity(recording ? 1 : 0)
                Text(CinemaReadout.shootingTimecode(elapsed: elapsed, fpsLabel: control.recordingFormat?.fpsLabel))
                    .font(.system(size: compact ? 21 : 26, weight: .medium, design: .monospaced))
                    .foregroundStyle(recording ? CinemaColor.red : .white)
                    .lineLimit(1)
            }
            .fixedSize()
            .accessibilityLabel("录像时间码")
        }
    }
}

struct GH7CameraGlyph: View {
    var body: some View {
        Canvas { context, size in
            var drawing = context
            drawing.scaleBy(x: size.width / 36, y: size.height / 28)
            func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double, _ shade: Color) {
                drawing.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius), with: .color(shade))
            }
            func circle(_ center: CGPoint, _ radius: Double) -> Path {
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            }
            rect(4, 5.5, 5.5, 2, 0.8, Color(white: 0.46))
            rect(27, 6, 4.5, 1.6, 0.7, Color(white: 0.46))
            var evf = Path()
            evf.addLines([CGPoint(x: 12.2, y: 8), CGPoint(x: 14.7, y: 1.4),
                          CGPoint(x: 21.3, y: 1.4), CGPoint(x: 23.8, y: 8)])
            evf.closeSubpath()
            drawing.fill(evf, with: .color(Color(red: 0.56, green: 0.59, blue: 0.64)))
            rect(16.2, 2.8, 3.6, 1, 0.5, CinemaColor.railInner)
            rect(2.5, 7, 31, 18.5, 3.2, Color(red: 0.51, green: 0.54, blue: 0.59))
            rect(28, 7, 5.5, 18.5, 2.7, Color(red: 0.43, green: 0.46, blue: 0.51))
            let lens = CGPoint(x: 18, y: 16.4)
            drawing.fill(circle(lens, 6.4), with: .color(CinemaColor.railInner))
            drawing.stroke(circle(lens, 4.6), with: .color(Color(white: 0.66)), lineWidth: 0.9)
            drawing.fill(circle(lens, 2.1), with: .color(.black))
            drawing.fill(circle(CGPoint(x: 16.7, y: 15.1), 0.7), with: .color(.white.opacity(0.54)))
        }.accessibilityHidden(true)
    }
}

struct CinemaQualityChoices: View {
    let choices: [GH7LiveViewQuality]
    let current: GH7LiveViewQuality?
    let select: (GH7LiveViewQuality) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("USB 图传档位")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CinemaColor.muted)
                .padding(.horizontal, 10).padding(.vertical, 4)
            ForEach(choices) { quality in
                let selected = quality == current
                Button { select(quality) } label: {
                    HStack(spacing: 15) {
                        Text(quality.shortLabel).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 8)
                        Text(quality.detailLabel)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CinemaColor.muted)
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .opacity(selected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10).frame(minHeight: 36)
                    .contentShape(Rectangle())
                    .foregroundStyle(selected ? CinemaColor.cinemaBlue : CinemaColor.ink)
                    .background(selected ? CinemaColor.cinemaBlue.opacity(0.11) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(CinemaButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(8)
        .frame(width: 313)
        .cinemaPanel(cornerRadius: 12)
    }
}

private struct TallyLight: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var animated: Bool
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(CinemaColor.red)
            .frame(width: 5, height: 5)
            .shadow(color: CinemaColor.red.opacity(0.7), radius: 4)
            .opacity(dimmed ? 0.46 : 1)
            .animation(animated && !reduceMotion ? .easeInOut(duration: 0.85).repeatForever() : nil, value: dimmed)
            .onAppear { if animated && !reduceMotion { dimmed = true } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}


private struct CinemaBatteryCapsule: View {
    let percent: Int?
    let stageHero: Namespace.ID?

    var body: some View {
        let artwork = CinemaConnectCapsuleArtwork(progress: 1, prompt: .connect, percent: percent)
        Group {
            if stageHero == nil { artwork }
            else { Color.clear }
        }
        .frame(width: 48, height: 25)
        .stageHeroAnchor("heroConnectBattery", in: stageHero)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(percent.map { "相机电量 \($0)%" } ?? "AC，电池百分比不可用")
        .allowsHitTesting(false)
    }
}

struct CinemaConnectCapsuleArtwork: View, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var progress: Double
    let prompt: CinemaCapsulePrompt
    let percent: Int?

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let state = CinemaConnectCapsuleFlight(progress: progress, reducedMotion: reduceMotion)
        let shape = RoundedRectangle(cornerRadius: 22 - 17 * min(1, max(0, progress)))
        shape.fill(.white.opacity(state.backgroundOpacity))
            .background { shape.fill(CinemaColor.batterySurface(percent).opacity(state.batteryOpacity)) }
            .overlay {
                ZStack {
                    if prompt != .devices {
                        CinemaConnectPrompt(prompt: prompt)
                        .scaleEffect(state.connectScale)
                        .offset(x: state.connectX)
                        .blur(radius: state.connectBlur)
                        .opacity(state.connectOpacity)
                    }
                    CinemaBatteryReadout(percent: percent, fill: state.fill, arrived: progress >= 0.998)
                        .scaleEffect(state.batteryScale)
                        .offset(x: state.batteryX)
                        .blur(radius: state.batteryBlur)
                        .opacity(state.batteryOpacity)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(state.outlineOpacity)).allowsHitTesting(false) }
            .allowsHitTesting(false)
    }
}

private struct CinemaConnectPrompt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let prompt: CinemaCapsulePrompt

    var body: some View {
        HStack(spacing: 9) {
            if prompt.isConnecting {
                if !reduceMotion { ProgressView().controlSize(.small).tint(CinemaColor.ink) }
                else { Circle().fill(CinemaColor.ink.opacity(0.7)).frame(width: 5, height: 5) }
            } else if prompt == .recover {
                Image(systemName: prompt.glyph).font(.system(size: 12, weight: .semibold))
            }
            Text(prompt.title)
                .font(.system(size: prompt.isConnecting ? 11 : 13, weight: .semibold)).tracking(0.45)
                .contentTransition(.opacity)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(CinemaColor.ink)
        .padding(.horizontal, prompt.isConnecting ? 8 : 0)
    }
}

private struct CinemaBatteryReadout: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let percent: Int?
    let fill: Double
    let arrived: Bool
    @State private var dimmed = false

    private var shouldPulse: Bool { (percent ?? 100) <= 10 && !reduceMotion && arrived }

    var body: some View {
        Text(percent.map { "\($0)%" } ?? "AC")
            .font(.system(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .cinemaNumeric(percent)
            .scaleEffect(fill < 1 && !reduceMotion ? 0.91 + 0.09 * fill : 1)
            .opacity(shouldPulse && dimmed ? 0.68 : 1)
            .animation(shouldPulse ? .easeInOut(duration: 0.8).repeatForever() : nil, value: dimmed)
            .onChange(of: shouldPulse, initial: true) { _, pulse in dimmed = pulse }
    }
}

struct CinemaCameraActions: View {
    let canRefresh: Bool
    let canDisconnect: Bool
    let refresh: () -> Void
    let disconnect: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            Button(action: refresh) {
                row("刷新机身参数", icon: "arrow.clockwise", tint: CinemaColor.ink)
            }
            .disabled(!canRefresh)
            Button(role: .destructive, action: disconnect) {
                row("断开连接", icon: "power", tint: CinemaColor.red)
            }
            .disabled(!canDisconnect)
        }
        .buttonStyle(CinemaButtonStyle())
        .padding(5)
        .frame(width: 190)
        .cinemaPanel(cornerRadius: 10)
    }

    private func row(_ title: String, icon: String, tint: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 32)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
    }
}
