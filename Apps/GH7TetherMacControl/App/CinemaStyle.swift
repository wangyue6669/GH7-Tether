import SwiftUI

enum CinemaColor {
    static let shell = Color(red: 2 / 255, green: 3 / 255, blue: 5 / 255)
    static let railInner = Color(red: 6 / 255, green: 9 / 255, blue: 15 / 255)
    static let railOuter = Color(red: 4 / 255, green: 6 / 255, blue: 10 / 255)
    static let cinemaBlue = Color(red: 52 / 255, green: 148 / 255, blue: 1)
    static let cinemaBlueSurface = Color(red: 12 / 255, green: 34 / 255, blue: 60 / 255)
    static let batteryRed = Color(red: 229 / 255, green: 57 / 255, blue: 53 / 255)
    static let recordIdle = Color(red: 158 / 255, green: 23 / 255, blue: 20 / 255)

    static func batterySurface(_ percent: Int?) -> Color {
        guard let percent else { return cinemaBlue }
        if percent <= 20 { return batteryRed }
        return cinemaBlue
    }
    static let panel = Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255)
    static let ink = Color(red: 245 / 255, green: 247 / 255, blue: 250 / 255)
    static let muted = Color(red: 142 / 255, green: 146 / 255, blue: 155 / 255)
    static let line = Color.white.opacity(0.08)
    static let red = Color(red: 1, green: 45 / 255, blue: 45 / 255)
}

enum CinemaMotion {
    static let fade = Animation.easeInOut(duration: 0.16)
    static let hud = Animation.spring(response: 0.34, dampingFraction: 0.80)
    static let menu = Animation.spring(response: 0.42, dampingFraction: 0.84)
    static let panelMorph = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let panel = Animation.spring(response: 0.38, dampingFraction: 0.82)
    static let monitor = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.68)
    static let record = Animation.spring(response: 0.34, dampingFraction: 0.70)
    static let stage = Animation.spring(response: 0.62, dampingFraction: 0.80)
    static let autofocus = Animation.spring(response: 0.28, dampingFraction: 0.70)
}

extension Font {
    static let cinemaLabel = Font.system(size: 9, weight: .medium)
    static let cinemaValue = Font.system(size: 19, weight: .semibold).monospacedDigit()
    static let cinemaMono = Font.system(size: 11, weight: .medium, design: .monospaced)
}

extension View {
    func cinemaGlass<S: InsettableShape>(_ shape: S, tint: Color = .clear, shadow: Bool = true) -> some View {
        background {
            shape.fill(.ultraThinMaterial)
                .overlay {
                    shape.fill(LinearGradient(colors: [.white.opacity(0.14), .black.opacity(0.24), .black.opacity(0.54)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .overlay { shape.fill(tint) }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.08), .white.opacity(0.16)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: shadow ? .black.opacity(0.35) : .clear, radius: 10, y: 4)
    }

    func cinemaNumeric<Value: Equatable>(_ value: Value) -> some View {
        modifier(CinemaNumericTransition(value: value))
    }

    func cinemaPanel(cornerRadius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return background(CinemaColor.panel.opacity(0.92), in: shape)
            .overlay { shape.strokeBorder(CinemaColor.line).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.44), radius: 18, y: 6)
    }
}

private struct CinemaNumericTransition<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(reduceMotion ? CinemaMotion.fade : .snappy(duration: 0.24), value: value)
    }
}

struct CinemaButtonStyle: ButtonStyle {
    var disabledOpacity = 0.36
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        return configuration.label
            .scaleEffect(pressed && !reduceMotion ? 0.93 : 1)
            .opacity(enabled ? (pressed ? (reduceMotion ? 0.84 : 0.92) : 1) : disabledOpacity)
            .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.press, value: pressed)
    }
}

struct CinemaIconButton: View {
    let icon: String
    let title: String
    var active = false
    var notice = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 38)
                .foregroundStyle(active ? CinemaColor.cinemaBlue : CinemaColor.ink)
                .background(.white.opacity(active ? 0.08 : 0.025), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if notice {
                        Circle().fill(CinemaColor.cinemaBlue).frame(width: 5, height: 5).padding(5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(CinemaButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }
}

enum StageHeroLayoutCapture: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var capturesStageHeroFrames: Bool {
        get { self[StageHeroLayoutCapture.self] }
        set { self[StageHeroLayoutCapture.self] = newValue }
    }
}

enum StageHeroFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func stageHeroAnchor(_ id: String, in namespace: Namespace.ID?) -> some View {
        modifier(StageHeroAnchor(id: id, namespace: namespace))
    }
}

private struct StageHeroAnchor: ViewModifier {
    @Environment(\.capturesStageHeroFrames) private var capture
    let id: String
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if capture {
            content
                .opacity(0)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: StageHeroFrames.self,
                                               value: [id: proxy.frame(in: .named("cinemaStage"))])
                    }
                    .allowsHitTesting(false)
                }
        } else if let namespace {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

struct StageHeroArc: GeometryEffect {
    var progress: Double
    var horizontalLift: Double = 0
    var verticalLift: Double = 72

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let lift = sin(min(1, max(0, progress)) * .pi)
        return ProjectionTransform(CGAffineTransform(translationX: -horizontalLift * lift, y: -verticalLift * lift))
    }
}
