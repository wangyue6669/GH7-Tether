import GH7MacControlKit
import SwiftUI

enum TemperaturePalette {
    static let ice = Color(red: 0.42, green: 0.72, blue: 1)
    static let white = Color(red: 0.97, green: 0.98, blue: 1)
    static let amber = Color(red: 1, green: 0.66, blue: 0.31)

    static func color(_ value: UInt32) -> Color {
        let t = CinemaOptics.temperature(value)
        let middle = CinemaOptics.whiteBalanceAnchor
        let low = t <= middle
        let p = low ? t / middle : (t - middle) / (1 - middle)
        let a = low ? [1, 0.66, 0.31] : [0.97, 0.98, 1]
        let b = low ? [0.97, 0.98, 1] : [0.42, 0.72, 1]
        return Color(red: a[0] + (b[0] - a[0]) * p,
                     green: a[1] + (b[1] - a[1]) * p,
                     blue: a[2] + (b[2] - a[2]) * p)
    }
}

struct OpticalGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let parameter: CinemaParameter
    let key: GH7ControlParameter?
    let value: UInt32?
    let index: Int?
    let choices: [UInt32]
    let previewPosition: Double?

    private func diaphragm(_ ratio: (UInt32?) -> Double) -> Double {
        guard let previewPosition else { return ratio(value) }
        return CinemaBarrelMotion.interpolate(position: previewPosition, count: choices.count) {
            ratio(choices[$0])
        } ?? ratio(value)
    }

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle().fill(RadialGradient(colors: [.white.opacity(0.10), .black.opacity(0.82)],
                                             center: .topLeading, startRadius: 1, endRadius: 66))
                Circle().strokeBorder(.white.opacity(0.21), lineWidth: 1)
                switch parameter {
                case .iris:
                    GaugeDiaphragm(ratio: diaphragm { CinemaOptics.aperture(value: $0, choices: choices) }, shutter: false)
                case .shutter:
                    GaugeDiaphragm(ratio: diaphragm { CinemaOptics.shutter(angle: key == .shutterAngle ? $0 : nil,
                                                               speed: key == .shutterSpeed ? $0 : nil, choices: choices) / 360 }, shutter: true)
                case .whiteBalance:
                    TemperatureRing(value: value ?? 5600, kelvin: key == .colorTemperature)
                case .iso:
                    let ratio = 1 - CinemaOptics.inverseRank(index: index, count: choices.count)
                    GainRing(ratio: ratio)
                }
            }
            .frame(width: 54, height: 54)
        }
        .frame(width: 54)
        .animation(reduceMotion || previewPosition != nil ? nil : .snappy(duration: 0.20), value: value)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TemperatureRing: View {
    let value: UInt32
    let kelvin: Bool

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = size.width * 0.37
            for index in 0..<40 {
                var arc = Path()
                let angle = 135 + Double(index) / 40 * 270
                arc.addArc(center: center, radius: radius, startAngle: .degrees(angle),
                           endAngle: .degrees(angle + 7), clockwise: false)
                context.stroke(arc, with: .color(TemperaturePalette.color(2500 + UInt32(index) * 7500 / 39)),
                               lineWidth: 3)
            }
            if kelvin {
                let angle = (135 + CinemaOptics.temperature(value) * 270) * .pi / 180
                let x = center.x + cos(angle) * radius, y = center.y + sin(angle) * radius
                let dot = Path(ellipseIn: CGRect(x: x - 2.7, y: y - 2.7, width: 5.4, height: 5.4))
                context.fill(dot, with: .color(.white))
                context.stroke(dot, with: .color(CinemaColor.shell), lineWidth: 0.9)
            }
        }
        .overlay { Text(kelvin ? "K" : "WB").font(.system(size: 11, weight: .semibold, design: .monospaced)) }
    }
}

private struct GainRing: View {
    let ratio: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let active = max(1, Int((ratio * 12).rounded()))
            for index in 0..<12 {
                var arc = Path()
                let angle = 140 + Double(index) * 23
                arc.addArc(center: center, radius: size.width * 0.37,
                           startAngle: .degrees(angle), endAngle: .degrees(angle + 15), clockwise: false)
                let tint = index < active ? (index >= 10 ? CinemaColor.red : CinemaColor.cinemaBlue) : .white.opacity(0.14)
                context.stroke(arc, with: .color(tint), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }
        .overlay { Text("ISO").font(.system(size: 10, weight: .semibold, design: .monospaced)) }
    }
}

private struct GaugeDiaphragm: View, Animatable {
    var ratio: Double
    let shutter: Bool
    var animatableData: Double {
        get { ratio }
        set { ratio = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = size.width * 0.425
            let inner = size.width * (0.065 + 0.26 * ratio)
            func point(_ angle: Double, _ radius: CGFloat) -> CGPoint {
                CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            }
            if shutter {
                let start = -90.0
                var sector = Path()
                sector.move(to: center)
                sector.addArc(center: center, radius: outer, startAngle: .degrees(start),
                              endAngle: .degrees(start + ratio * 360), clockwise: false)
                sector.closeSubpath()
                ctx.fill(sector, with: .color(CinemaColor.cinemaBlue.opacity(0.53)))
                ctx.stroke(sector, with: .color(CinemaColor.cinemaBlue), lineWidth: 1.1)
                let hub = Path(ellipseIn: CGRect(x: center.x - 2.4, y: center.y - 2.4, width: 4.8, height: 4.8))
                ctx.fill(hub, with: .color(CinemaColor.railInner))
                ctx.stroke(hub, with: .color(.white.opacity(0.45)), lineWidth: 0.8)
                return
            }
            let step = 2 * Double.pi / Double(CinemaOptics.apertureBladeCount)
            var edge = Path()
            for blade in 0..<CinemaOptics.apertureBladeCount {
                let a = Double(blade) * step
                let inside = point(a + 0.49, inner)
                let next = point(a + step + 0.49, inner)
                var bladePath = Path()
                bladePath.move(to: point(a - 0.16, outer))
                bladePath.addQuadCurve(to: point(a + step + 0.25, outer), control: point(a + step / 2, outer * 1.08))
                bladePath.addLine(to: next)
                bladePath.addLine(to: inside)
                bladePath.closeSubpath()
                ctx.fill(bladePath, with: .linearGradient(Gradient(colors: [.white.opacity(0.12 + Double(blade % 3) * 0.03),
                                                                           .black.opacity(0.97)]),
                                                          startPoint: point(a, outer), endPoint: inside))
                ctx.stroke(bladePath, with: .color(.white.opacity(0.16)), lineWidth: 0.65)
                if blade == 0 { edge.move(to: inside) }
                edge.addLine(to: next)
            }
            edge.closeSubpath()
            ctx.stroke(edge, with: .color(CinemaColor.cinemaBlue.opacity(0.88)), lineWidth: 1.1)
        }
    }
}
