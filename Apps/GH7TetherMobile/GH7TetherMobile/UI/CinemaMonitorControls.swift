import SwiftUI
#if os(macOS)
import GH7TetherCore
#elseif os(iOS)
import UIKit
#endif

/// Shared mouse and touch interaction. The gesture owns both outcomes, so there is no
/// Button release action left over after a hold. Keyboard and VoiceOver use the same actions.
struct CinemaRailPressButton<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @GestureState private var tracking = false
    @State private var press = GH7RailPress()
    @State private var charge = 0.0
    @State private var showChargeRing = false
    @State private var pressID: UUID?
    @State private var movedAway = false

    let title: String
    let hint: String
    let panelTitle: String
    let selected: Bool
    var panelOpen = false
    let ringColor: Color
    var haptics = false
    let toggle: () -> Void
    let openPanel: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        let plate = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content()
            .background(selected || panelOpen ? ringColor.opacity(0.12) : .clear, in: plate)
            .overlay {
                plate.strokeBorder(ringColor.opacity(panelOpen ? 0.72 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                if press.isPressed && showChargeRing {
                    chargeFeedback.allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12)) { button in
                button.scaleEffect(press.isPressed && !reduceMotion ? 0.96 : 1)
            }
            .contentShape(Rectangle())
            .gesture(pressGesture)
            .focusable(interactions: .activate)
            .onKeyPress(.space) { activate(.toggle); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(selected || panelOpen ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(title)
            .accessibilityHint(hint)
            .accessibilityAction { activate(.toggle) }
            .accessibilityAction(named: Text(panelTitle)) { activate(.openPanel) }
            .help(hint)
            .onChange(of: tracking) { _, tracking in
                // Gesture state also resets for system cancellations, where onEnded is skipped.
                if !tracking { resetPress() }
            }
            .onChange(of: enabled) { _, enabled in
                if !enabled { resetPress() }
            }
            .onDisappear(perform: resetPress)
            .task(id: pressID) { await chargePress(pressID) }
    }

    @ViewBuilder private var chargeFeedback: some View {
        if reduceMotion {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .inset(by: 1).stroke(ringColor.opacity(0.15 + 0.75 * charge), lineWidth: 1.5)
        } else {
            CinemaChargeOutline()
                .trim(from: 0, to: charge)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .padding(1)
        }
    }

    @MainActor private func chargePress(_ id: UUID?) async {
        guard let id else { return }
        do {
            try await Task.sleep(for: .seconds(GH7RailPress.chargeDelay))
            guard pressID == id, enabled, press.isPressed, !movedAway else { return }
            showChargeRing = true
            withAnimation(.linear(duration: GH7RailPress.chargeDuration)) { charge = 1 }
            try await Task.sleep(for: .seconds(GH7RailPress.chargeDuration))
        } catch { return }
        guard pressID == id, enabled, !movedAway, let action = press.hold(at: uptime) else { return }
        activate(action, fromHold: true)
    }

    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($tracking) { _, tracking, _ in tracking = true }
            .onChanged { value in
                guard enabled, !movedAway else { return }
                if hypot(value.translation.width, value.translation.height) > 12 {
                    resetPress()
                    movedAway = true
                    return
                }
                guard !press.isPressed else { return }
                press.begin(at: uptime)
                pressID = UUID()
            }
            .onEnded { _ in
                let action = press.release(at: uptime)
                resetPress()
                if let action { activate(action, fromHold: action == .openPanel) }
            }
    }

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func resetPress() {
        press.cancel()
        pressID = nil
        movedAway = false
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showChargeRing = false
            charge = 0
        }
    }

    private func activate(_ action: GH7RailPress.Action, fromHold: Bool = false) {
        guard enabled else { return }
        switch action {
        case .toggle: toggle()
        case .openPanel:
            #if os(iOS)
            if fromHold && haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            #endif
            openPanel()
        }
    }
}

private struct CinemaChargeOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        let corners = [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY)]
        for index in corners.indices {
            path.addArc(tangent1End: corners[index], tangent2End: corners[(index + 1) % 4], radius: 7)
        }
        path.closeSubpath()
        return path
    }
}

struct CinemaPeakingSettingsPanel<Option: Identifiable & Equatable>: View {
    let enabled: Bool
    let selected: Option
    let options: [Option]
    let accent: Color
    let title: (Option) -> String
    let tint: (Option) -> Color
    let setEnabled: (Bool) -> Void
    let choose: (Option) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("峰值对焦设置", systemImage: "viewfinder")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 30, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭峰值对焦设置")
            }
            Toggle("峰值对焦", isOn: Binding(get: { enabled }, set: setEnabled))
                .toggleStyle(.switch)
                .font(.system(size: 12, weight: .medium))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                ForEach(options) { option in
                    Button { choose(option) } label: {
                        VStack(spacing: 5) {
                            Circle().fill(tint(option)).frame(width: 11, height: 11)
                            Text(title(option)).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.white.opacity(option == selected ? 0.10 : 0.04),
                                    in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(option == selected ? tint(option).opacity(0.78) : .white.opacity(0.10))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option == selected ? .isSelected : [])
                }
            }
        }
        .tint(accent)
        .padding(12)
        .foregroundStyle(.white)
        .background(Color(red: 0.043, green: 0.050, blue: 0.065),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)) }
        .frame(maxWidth: 344)
    }
}

struct CinemaPeakingMark: View {
    let active: Bool
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text("PK").font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.5).padding(.horizontal, 5).padding(.vertical, 3)
                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(active ? color : .white.opacity(0.8)) }
            Circle().fill(active ? color : .white.opacity(0.35)).frame(width: 5, height: 5)
        }
        .foregroundStyle(.white.opacity(0.9))
    }
}

private let cinemaWirelessSpring = Animation.spring(response: 0.30, dampingFraction: 0.72)

struct CinemaWirelessSignalDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tint: Color
    let active: Bool
    let transmitting: Bool
    let size: CGFloat
    let idleOpacity: Double

    var body: some View {
        ZStack {
            if transmitting && !reduceMotion {
                Circle().fill(tint).frame(width: size, height: size)
                    .phaseAnimator([false, true]) { halo, wide in
                        halo.scaleEffect(wide ? 1.9 : 1.25).opacity(wide ? 0.08 : 0.30)
                    } animation: { _ in .easeInOut(duration: 0.85) }
                    .transition(.opacity)
            }
            Circle()
                .fill(active ? tint : .white.opacity(idleOpacity))
                .frame(width: size, height: size)
                .shadow(color: tint.opacity(active ? 0.60 : 0), radius: 4)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : cinemaWirelessSpring, value: active)
        .animation(reduceMotion ? nil : cinemaWirelessSpring, value: transmitting)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CinemaWirelessTransmissionButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let transmitting: Bool
    let tint: Color
    let hitHeight: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                antenna
                CinemaWirelessSignalDot(tint: tint, active: transmitting, transmitting: transmitting,
                                        size: 5, idleOpacity: 0.24)
            }
            .foregroundStyle(transmitting ? tint : .white.opacity(0.65))
            .frame(width: 48, height: 28)
            .background(tint.opacity(transmitting ? 0.14 : 0), in: Capsule())
            .background(.white.opacity(0.06), in: Capsule())
            .overlay {
                Capsule().strokeBorder(transmitting ? tint.opacity(0.56) : .white.opacity(0.15))
                    .allowsHitTesting(false)
            }
            .shadow(color: tint.opacity(transmitting ? 0.25 : 0), radius: 6)
            .frame(minHeight: hitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaWirelessPressStyle())
        .animation(reduceMotion ? nil : cinemaWirelessSpring, value: transmitting)
        .accessibilityLabel("无线发射")
        .accessibilityValue(transmitting ? "已开启" : "已关闭")
        .help(transmitting ? "无线发射中 · 点击关闭" : "开启无线发射")
    }

    @ViewBuilder private var antenna: some View {
        let image = Image(systemName: "antenna.radiowaves.left.and.right")
            .font(.system(size: 13, weight: .medium))
        if reduceMotion {
            image
        } else {
            image
                .symbolEffect(.bounce, value: transmitting)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating,
                              isActive: transmitting && !reduceMotion)
        }
    }
}

private struct CinemaWirelessPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : cinemaWirelessSpring, value: configuration.isPressed)
    }
}
