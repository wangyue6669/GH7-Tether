import SwiftUI
#if os(macOS)
import GH7TetherCore
#endif

struct CinemaAudioMeterRows: View {
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
    let left: Double?
    let right: Double?
    let rowSpacing: CGFloat
    let rowHeight: CGFloat?
    let segmentSpacing: CGFloat
    let labelColor: Color

    private var showsSamples: Bool {
        #if os(iOS)
        scenePhase != .background
        #else
        true
        #endif
    }

    var body: some View {
        VStack(spacing: rowSpacing) {
            row("L", level: showsSamples ? left : nil)
            row("R", level: showsSamples ? right : nil)
        }
        .accessibilityHidden(true)
    }

    private func row(_ channel: String, level: Double?) -> some View {
        HStack(spacing: segmentSpacing) {
            Text(channel)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(labelColor)
                .frame(width: 18, height: rowHeight, alignment: .leading)
            if let level {
                CinemaAudioMeterChannel(sample: level, spacing: segmentSpacing)
            } else {
                CinemaAudioMeterSegments(level: 0, spacing: segmentSpacing)
            }
        }
    }
}

private struct CinemaAudioMeterChannel: View {
    let sample: Double
    let spacing: CGFloat
    @State private var ballistics: GH7AudioMeterBallistics
    @State private var level: Double

    init(sample: Double, spacing: CGFloat) {
        self.sample = sample
        self.spacing = spacing
        let initial = GH7AudioMeterBallistics(initialLevel: sample)
        _ballistics = State(initialValue: initial)
        _level = State(initialValue: initial.level(at: 0))
    }

    var body: some View {
        CinemaAudioMeterSegments(level: level, spacing: spacing)
            .onChange(of: sample) { _, sample in
                guard let transition = ballistics.receive(sample, at: ProcessInfo.processInfo.systemUptime) else { return }
                // SwiftUI performs just the finite opacity release. No timer or timeline is needed.
                withAnimation(transition.duration > 0 ? .linear(duration: transition.duration) : nil) {
                    level = transition.to
                }
            }
    }
}

private struct CinemaAudioMeterSegments: View {
    let level: Double
    let spacing: CGFloat

    var body: some View {
        Color.clear.frame(height: 4)
            .modifier(CinemaAudioMeterFill(level: level, spacing: spacing))
    }
}

private struct CinemaAudioMeterFill: ViewModifier, Animatable {
    var level: Double
    let spacing: CGFloat

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func body(content: Content) -> some View {
        content.overlay {
            Canvas { context, size in
                let count = GH7AudioMeterBallistics.segmentCount
                let width = (size.width - CGFloat(count - 1) * spacing) / CGFloat(count)
                guard width > 0 else { return }
                for index in 0..<count {
                    let fill = GH7AudioMeterBallistics.coverage(of: index, level: level)
                    let tint = index < 7 ? Color(red: 0.20, green: 0.82, blue: 0.41)
                        : index < 10 ? Color(red: 1, green: 0.72, blue: 0.24) : Color(red: 1, green: 0.27, blue: 0.27)
                    let rect = CGRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: size.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(tint.opacity(0.23 + 0.72 * fill)))
                }
            }
        }
    }
}
