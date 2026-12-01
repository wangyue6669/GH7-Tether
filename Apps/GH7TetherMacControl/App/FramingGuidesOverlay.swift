import SwiftUI

struct FramingGuidesOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let guide: CinemaGuide
    let image: CGRect

    var body: some View {
        let frame = CGRect(origin: .zero, size: image.size)
        ZStack {
            if guide == .scope {
                curtains(in: frame)
            }
            if guide != .off {
                let active = guide
                Canvas { context, _ in
                    let lines = guideLines(active, in: frame)
                    context.stroke(lines, with: .color(.black.opacity(0.42)), lineWidth: 2)
                    context.stroke(lines, with: .color(.white.opacity(0.52)), lineWidth: 0.75)
                }
                .id(active)
                .transition(.opacity)
            }
        }
        .frame(width: image.width, height: image.height)
        .clipped()
        .position(x: image.midX, y: image.midY)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.monitor, value: guide)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func curtains(in frame: CGRect) -> some View {
        let scope = CinemaGuide.scope.area(in: frame)
        let height = scope.minY
        let width = scope.minX
        if height > 0 {
            curtain(width: frame.width, height: height, x: frame.midX, y: height / 2, travelY: -height)
            curtain(width: frame.width, height: height, x: frame.midX, y: frame.maxY - height / 2, travelY: height)
        }
        if width > 0 {
            curtain(width: width, height: frame.height, x: width / 2, y: frame.midY, travelX: -width)
            curtain(width: width, height: frame.height, x: frame.maxX - width / 2, y: frame.midY, travelX: width)
        }
    }

    private func curtain(width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat,
                         travelX: CGFloat = 0, travelY: CGFloat = 0) -> some View {
        Rectangle().fill(.black.opacity(0.62))
            .frame(width: width, height: height)
            .position(x: x, y: y)
            .transition(reduceMotion ? .opacity : .offset(x: travelX, y: travelY).combined(with: .opacity))
    }

    private func guideLines(_ guide: CinemaGuide, in frame: CGRect) -> Path {
        Path { lines in
            switch guide {
            case .off: break
            case .thirds:
                for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
                    let x = frame.width * fraction
                    let y = frame.height * fraction
                    lines.move(to: CGPoint(x: x, y: 0))
                    lines.addLine(to: CGPoint(x: x, y: frame.maxY))
                    lines.move(to: CGPoint(x: 0, y: y))
                    lines.addLine(to: CGPoint(x: frame.maxX, y: y))
                }
            case .scope, .safe, .cross, .video:
                let area = guide.area(in: frame)
                if guide != .cross { lines.addRect(area) }
                lines.move(to: CGPoint(x: area.midX - 10, y: area.midY))
                lines.addLine(to: CGPoint(x: area.midX + 10, y: area.midY))
                lines.move(to: CGPoint(x: area.midX, y: area.midY - 10))
                lines.addLine(to: CGPoint(x: area.midX, y: area.midY + 10))
            }
        }
    }
}
