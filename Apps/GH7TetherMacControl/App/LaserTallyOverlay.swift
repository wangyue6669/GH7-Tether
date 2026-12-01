import SwiftUI

struct LaserTallyOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let image: CGRect
    let active: Bool
    @State private var progress: Double
    @State private var spark: Double = 0
    @State private var traceID: UUID?

    init(image: CGRect, active: Bool) {
        self.image = image
        self.active = active
        _progress = State(initialValue: active ? 1 : 0)
    }

    var body: some View {
        let bounds = CGRect(origin: .zero, size: image.size)
        Group {
            if reduceMotion {
                Rectangle().strokeBorder(CinemaColor.red, lineWidth: 2.5).opacity(active ? 1 : 0)
                    .animation(CinemaMotion.fade, value: active)
            } else {
                LaserTrace(progress: progress)
                    .overlay {
                        Circle().fill(CinemaColor.red).frame(width: 6, height: 6)
                            .shadow(color: CinemaColor.red.opacity(0.8), radius: 8)
                            .position(x: 2, y: bounds.midY)
                            .opacity(spark)
                    }
            }
        }
        .frame(width: image.width, height: image.height)
        .position(x: image.midX, y: image.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: active) {
            let trace = UUID()
            traceID = trace
            guard !reduceMotion, progress != (active ? 1 : 0) else { return }
            spark = 0
            if active {
                let sweep = Animation.interpolatingSpring(mass: 1, stiffness: 132, damping: 23, initialVelocity: 3.2)
                withAnimation(sweep, completionCriteria: .logicallyComplete) {
                    progress = 1
                } completion: {
                    guard traceID == trace else { return }
                    spark = 0.92
                    withAnimation(.easeOut(duration: 0.18)) { spark = 0 }
                }
            } else {
                withAnimation(.timingCurve(0.64, 0, 0.82, 0.55, duration: 0.43)) { progress = 0 }
            }
        }
    }
}

private struct LaserTrace: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let p = max(0, min(1, progress))
            guard p > 0 else { return }
            let style = StrokeStyle(lineWidth: 2.5, lineCap: .square, lineJoin: .miter)
            for vertices in CinemaOptics.laserVertices(in: CGRect(origin: .zero, size: size)) {
                let path = Path { stroke in
                    stroke.move(to: vertices[0])
                    for vertex in vertices.dropFirst() { stroke.addLine(to: vertex) }
                }
                context.stroke(path.trimmedPath(from: 0, to: p), with: .color(CinemaColor.red), style: style)
                if p < 0.997 {
                    context.stroke(path.trimmedPath(from: max(0, p - 0.14), to: p),
                                   with: .color(Color(red: 1, green: 0.63, blue: 0.60)), style: style)
                }
            }
        }
        .shadow(color: CinemaColor.red.opacity(0.56), radius: 4)
    }
}
