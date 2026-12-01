import UIKit
import CoreText
import SwiftUI

private struct MobileCinemaBootSplashView: View {
    let frame: MobileCinemaBootFrame

    var body: some View {
        GeometryReader { viewport in
            let unit = min(viewport.size.width / 720, viewport.size.height / 370)
            let cx = viewport.size.width / 2
            let cy = viewport.size.height / 2
            let outline = BootWordmark(tracking: frame.tracking)
            let wordScale = unit * frame.wordmarkScale
            let wordWidth = outline.ink.width * wordScale

            ZStack {
                Color.black
                if frame.optics > 0 {
                    LensEngraving(radius: frame.opticalRadius * unit, rotation: frame.opticalRotation,
                                  unit: unit, center: CGPoint(x: cx, y: cy - 10 * unit))
                        .opacity(frame.optics)
                }
                wordmark(outline)
                    .frame(width: wordWidth, height: outline.ink.height * wordScale)
                    .position(x: cx, y: cy - 14 * unit)
                    .opacity(frame.wordmark)
                Rectangle()
                    .fill(LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: BootPalette.ring.opacity(0.55), location: 0.25),
                        .init(color: BootPalette.ring.opacity(0.55), location: 0.75),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 168 * frame.rule * unit, height: unit)
                    .position(x: cx, y: cy + 16 * unit)
                    .opacity(frame.motion == .reduced ? frame.wordmark : 1)

                Text(verbatim: "DC-GH7  ·  CINEMA TETHER")
                    .font(.system(size: 10.5 * unit, weight: .medium, design: .monospaced))
                    .tracking(2.75 * unit)
                    .foregroundStyle(BootPalette.caption)
                    .fixedSize()
                    .position(x: cx, y: cy + 33 * unit)
                    .opacity(frame.caption)
            }
            .compositingGroup()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func wordmark(_ outline: BootWordmark) -> some View {
        ZStack {
            outline.fill(LinearGradient(stops: [
                .init(color: .white, location: 0),
                .init(color: BootPalette.silver, location: 0.55),
                .init(color: BootPalette.steel, location: 1)
            ], startPoint: .top, endPoint: .bottom))

            if let progress = frame.sweepProgress {
                GeometryReader { band in
                    let width = band.size.width * 0.55
                    let padding = width / 2 + band.size.height / 3
                    Rectangle()
                        .fill(LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white.opacity(0.85), location: 0.42),
                            .init(color: .white, location: 0.50),
                            .init(color: BootPalette.ice.opacity(0.85), location: 0.58),
                            .init(color: .clear, location: 1)
                        ], startPoint: .leading, endPoint: .trailing))
                        .frame(width: width, height: band.size.height * 2)
                        .rotationEffect(.degrees(18))
                        .position(x: (band.size.width + 2 * padding) * progress - padding,
                                  y: band.size.height / 2)
                }
                .mask { outline }
                .blendMode(.screen)
            }
        }
        .compositingGroup()
    }
}

private enum BootPalette {
    static let ring = Color(red: 210 / 255, green: 216 / 255, blue: 226 / 255)
    static let tick = Color(red: 220 / 255, green: 226 / 255, blue: 236 / 255)
    static let blade = Color(red: 235 / 255, green: 240 / 255, blue: 248 / 255)
    static let scarlet = Color(red: 229 / 255, green: 26 / 255, blue: 34 / 255)
    static let silver = Color(red: 228 / 255, green: 231 / 255, blue: 236 / 255)
    static let steel = Color(red: 184 / 255, green: 190 / 255, blue: 200 / 255)
    static let ice = Color(red: 220 / 255, green: 235 / 255, blue: 255 / 255)
    static let caption = Color(red: 148 / 255, green: 154 / 255, blue: 165 / 255)
}

private struct BootWordmark: Shape {
    let outline: CGPath
    let ink: CGRect

    init(tracking: CGFloat) {
        let outline = CGMutablePath()
        for (index, glyph) in Self.glyphs.enumerated() {
            outline.addPath(glyph, transform: CGAffineTransform(translationX: CGFloat(index) * tracking, y: 0))
        }
        self.outline = outline
        ink = outline.boundingBoxOfPath
    }

    func path(in rect: CGRect) -> Path {
        guard ink.width > 0, ink.height > 0 else { return Path() }
        let x = rect.width / ink.width
        let y = rect.height / ink.height
        var transform = CGAffineTransform(a: x, b: 0, c: 0, d: y,
                                          tx: rect.minX - ink.minX * x, ty: rect.minY - ink.minY * y)
        return outline.copy(using: &transform).map(Path.init) ?? Path()
    }

    // Shape the system Heavy face once. The assembled outline's ink bounds exclude trailing tracking.
    static func inkWidth(tracking: CGFloat) -> CGFloat {
        let bounds = glyphBounds.enumerated().reduce(CGRect.null) { bounds, glyph in
            bounds.union(glyph.element.offsetBy(dx: CGFloat(glyph.offset) * tracking, dy: 0))
        }
        return bounds.isNull ? 0 : bounds.width
    }

    private static let glyphBounds = glyphs.map(\.boundingBoxOfPath)
    private static let glyphs: [CGPath] = {
        let font = UIFont.systemFont(ofSize: 39, weight: .heavy)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "LUMIX", attributes: [.font: font]))
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        return runs.flatMap { run -> [CGPath] in
            // Glyph numbers belong to this exact run font, including its system face and weight.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let fontValue = attributes[kCTFontAttributeName],
                  CFGetTypeID(fontValue as CFTypeRef) == CTFontGetTypeID() else { return [] }
            let vectorFont = fontValue as! CTFont
            let count = CTRunGetGlyphCount(run)
            let range = CFRange(location: 0, length: count)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, range, &glyphs)
            CTRunGetPositions(run, range, &positions)
            return zip(glyphs, positions).compactMap { glyph, position in
                var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: position.x, ty: -position.y)
                return CTFontCreatePathForGlyph(vectorFont, glyph, &transform)
            }
        }
    }()
}

private struct TallyJewel: View {
    @Environment(\.mobileHeroProgress) private var progress
    let radius: CGFloat
    let pulse: Double
    var stageHero: Namespace.ID?

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(
                colors: [BootPalette.scarlet.opacity(0.55 * (0.35 + 0.8 * pulse)), .clear],
                center: .center, startRadius: 0, endRadius: 4.5 * radius))
                .frame(width: 9 * radius, height: 9 * radius)
            if let stageHero {
                Circle().fill(BootPalette.scarlet)
                    .frame(width: 2 * radius, height: 2 * radius)
                    .matchedGeometryEffect(id: MobileCinemaHero.redOrb, in: stageHero)
                    .modifier(MobileHeroArc(progress: progress, lift: 58))
            } else {
                Circle().fill(BootPalette.scarlet)
                    .frame(width: 2 * radius, height: 2 * radius)
            }
            Circle().fill(.white.opacity(0.38))
                .frame(width: 0.56 * radius, height: 0.56 * radius)
                .offset(x: -0.28 * radius, y: -0.28 * radius)
        }
    }
}

private struct LensEngraving: View {
    let radius: CGFloat
    let rotation: Double
    let unit: CGFloat
    let center: CGPoint

    var body: some View {
        Canvas { context, _ in
            context.stroke(ring(radius), with: .color(BootPalette.ring.opacity(0.36)), lineWidth: unit)
            context.stroke(ring(radius * 0.72), with: .color(BootPalette.ring.opacity(0.22)), lineWidth: 0.9 * unit)

            for i in 0..<36 {
                let angle = Double(i) / 36 * 2 * .pi - .pi / 2
                let major = i.isMultiple(of: 9)
                let tick = segment(angle, radius * (major ? 0.90 : 0.94), angle, radius)
                let color = i == 0 ? BootPalette.scarlet.opacity(0.90) : BootPalette.tick.opacity(0.32)
                let width = i == 0 ? 1.4 : (major ? 1.2 : 0.75)
                context.stroke(tick, with: .color(color), lineWidth: width * unit)
            }

            for i in 0..<8 {
                let angle = Double(i) / 8 * 2 * .pi
                let blade = segment(angle, radius * 0.42, angle + 0.95, radius * 0.72)
                context.stroke(blade, with: .color(BootPalette.blade.opacity(0.26)), lineWidth: unit)
            }
        }
    }

    private func ring(_ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                               width: 2 * radius, height: 2 * radius))
    }

    private func segment(_ from: Double, _ inner: CGFloat, _ to: Double, _ outer: CGFloat) -> Path {
        Path {
            $0.move(to: polar(from, inner))
            $0.addLine(to: polar(to, outer))
        }
    }

    private func polar(_ angle: Double, _ radius: CGFloat) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle + rotation), y: center.y + radius * sin(angle + rotation))
    }
}


/// One standby surface for the animated opening, skip dissolve and settled wordmark.
struct MobileCinemaStandbyBootSurface: View {
    @Environment(\.mobileOpticalFlight) private var opticalFlight
    let playback: MobileCinemaBootPlayback?
    let pending: Bool
    let staticMidflight: Bool
    let expanded: Bool
    let hero: Namespace.ID?
    let connections: AnyView
    let closeConnections: () -> Void
    let skip: () -> Void

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1.0 / 120, paused: playback == nil || staticMidflight)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let preview = MobileCinemaBootFrame(progress: 0.48)
                let opening = playback != nil || pending
                ZStack {
                    MobileStandbyArtworkFade(flight: opticalFlight, content: artwork(at: now, preview: preview))
                    tally(in: proxy.size, orb: staticMidflight ? preview.orb : playback?.orb(at: now) ?? .standby)
                        .opacity(pending && playback == nil && !staticMidflight ? 0 : 1)
                    if !staticMidflight && !pending {
                        if !opening {
                            Color.clear.contentShape(Rectangle()).onTapGesture(perform: closeConnections)
                        }
                        controls(in: proxy.size)
                            .opacity(playback?.connectionOpacity(at: now) ?? 1)
                            .allowsHitTesting(!opening)
                            .accessibilityHidden(opening)
                    }
                    if playback != nil && !staticMidflight {
                        Button(action: skip) { Color.clear.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("跳过开机动画")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("mobile-cinema-standby")
    }

    @ViewBuilder private func artwork(at time: TimeInterval, preview: MobileCinemaBootFrame) -> some View {
        if staticMidflight {
            MobileCinemaBootSplashView(frame: preview)
        } else if let playback {
            let frame = playback.frame(at: time)
            if playback.skippedAt != nil { settledArtwork }
            MobileCinemaBootSplashView(frame: frame).opacity(frame.skipOpacity)
        } else if pending {
            Color.black
        } else {
            settledArtwork
        }
    }

    private var settledArtwork: MobileCinemaBootSplashView {
        MobileCinemaBootSplashView(frame: MobileCinemaBootFrame(progress: MobileCinemaBootPlayback.standbyProgress))
    }

    private func tally(in size: CGSize, orb: MobileCinemaBootOrb) -> some View {
        let unit = min(size.width / 720, size.height / 370)
        let halfWord = BootWordmark.inkWidth(tracking: orb.tracking) * unit * orb.scale / 2
        return TallyJewel(radius: orb.radius * unit, pulse: orb.pulse, stageHero: hero)
            .position(x: size.width / 2 + halfWord + 14 * unit, y: size.height / 2 - 24 * unit)
            .opacity(orb.opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func controls(in size: CGSize) -> some View {
        let unit = min(size.width / 720, size.height / 370)
        let desiredTop = size.height / 2 + 33 * unit + 29
        let reservedHeight: CGFloat = expanded ? 154 : 50
        let top = min(desiredTop, max(0, size.height - reservedHeight))
        return connections
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, top)
    }
}

/// Fade the backdrop alone while the matched red orb and controls fly in above it.
private struct MobileStandbyArtworkFade<Content: View>: View {
    let flight: CinemaOpticalRevealFlight?
    let content: Content
    @State private var opacity: Double

    init(flight: CinemaOpticalRevealFlight?, content: Content) {
        self.flight = flight
        self.content = content
        _opacity = State(initialValue: flight?.direction == .closing ? 0 : 1)
    }

    var body: some View {
        content.opacity(opacity)
            .onChange(of: flight, initial: true) { _, current in
                guard let current, current.direction == .closing else { opacity = 1; return }
                let remaining = max(0, current.deadline - ProcessInfo.processInfo.systemUptime)
                withAnimation(.easeInOut(duration: remaining)) { opacity = 1 }
            }
    }
}
