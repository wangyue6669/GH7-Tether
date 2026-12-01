import SwiftUI

enum TetherTheme {
    static let background = Color(red: 0.045, green: 0.055, blue: 0.060)
    static let panel = Color(red: 0.085, green: 0.10, blue: 0.11)
    static let elevated = Color(red: 0.13, green: 0.15, blue: 0.16)
    static let accent = Color(red: 0.73, green: 0.88, blue: 0.76)
    static let muted = Color(red: 0.58, green: 0.64, blue: 0.66)
    static let record = Color(red: 1.0, green: 0.34, blue: 0.27)
}

struct PanelCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer()
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(TetherTheme.muted) }
            }
            content()
        }
        .padding(18)
        .background(TetherTheme.panel, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.055)))
    }
}

struct StatusPill: View {
    let text: String
    var isDemo = false
    var isActive = false
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(isDemo ? Color.orange : (isActive ? TetherTheme.accent : TetherTheme.muted)).frame(width: 6, height: 6)
            Text(text).font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(TetherTheme.elevated, in: Capsule())
        .accessibilityLabel(text)
    }
}

struct TetherButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .frame(minHeight: 44).padding(.horizontal, 16)
            .foregroundStyle(prominent ? TetherTheme.background : .white)
            .background(prominent ? TetherTheme.accent : TetherTheme.elevated, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

/// Original procedural test signal. No Panasonic imagery or protected resources.
struct DemoSignalView: View {
    var moving = true
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !moving)) { timeline in
            Canvas { context, size in
                let t = moving ? timeline.date.timeIntervalSinceReferenceDate : 0
                let palette: [Color] = [.init(red: 0.82, green: 0.90, blue: 0.76), .init(red: 0.72, green: 0.81, blue: 0.61),
                    .init(red: 0.32, green: 0.61, blue: 0.59), .init(red: 0.20, green: 0.39, blue: 0.42),
                    .init(red: 0.14, green: 0.23, blue: 0.29), .init(red: 0.87, green: 0.51, blue: 0.38)]
                for (i, color) in palette.enumerated() {
                    let x = size.width * CGFloat(i) / CGFloat(palette.count)
                    context.fill(Path(CGRect(x: x, y: 0, width: size.width / 6 + 1, height: size.height)), with: .color(color))
                }
                let band = CGRect(x: 0, y: size.height * 0.74, width: size.width, height: size.height * 0.26)
                context.fill(Path(band), with: .color(.black.opacity(0.82)))
                let sweep = CGFloat((sin(t * 0.6) + 1) / 2) * size.width
                context.stroke(Path(CGRect(x: sweep, y: 0, width: 1, height: size.height * 0.74)), with: .color(.white.opacity(0.5)), lineWidth: 1)
                context.draw(Text("GH7 TETHER  /  TEST SIGNAL").font(.system(size: max(12, size.width / 40), weight: .medium, design: .monospaced)).foregroundStyle(.white),
                             at: CGPoint(x: size.width / 2, y: size.height * 0.83))
                context.draw(Text("模拟预览 · 非相机画面").font(.system(size: max(11, size.width / 55))).foregroundStyle(.white.opacity(0.6)),
                             at: CGPoint(x: size.width / 2, y: size.height * 0.91))
            }
        }
    }
}
