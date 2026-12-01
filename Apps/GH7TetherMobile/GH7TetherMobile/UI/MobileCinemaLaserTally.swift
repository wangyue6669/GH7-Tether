import SwiftUI

struct MobileCinemaLaserTally: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let image: CGRect
    let active: Bool
    let showcaseProgress: Double?
    @State private var progress: Double
    @State private var spark: Double = 0
    @State private var traceID: UUID?

    init(image: CGRect, active: Bool, showcaseProgress: Double? = nil) {
        self.image = image
        self.active = active
        self.showcaseProgress = showcaseProgress
        _progress = State(initialValue: active ? 1 : 0)
    }

    var body: some View {
        let bounds = CGRect(origin: .zero, size: image.size)
        Group {
            if reduceMotion {
                Rectangle().strokeBorder(Color(red: 1, green: 45 / 255, blue: 45 / 255), lineWidth: 2.5).opacity(active ? 1 : 0)
                    .animation(.easeOut(duration: 0.18), value: active)
            } else {
                LaserTrace(progress: showcaseProgress ?? progress)
                    .overlay {
                        Circle().fill(Color(red: 1, green: 45 / 255, blue: 45 / 255)).frame(width: 6, height: 6)
                            .shadow(color: Color(red: 1, green: 45 / 255, blue: 45 / 255).opacity(0.8), radius: 8)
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
            guard showcaseProgress == nil, !reduceMotion, progress != (active ? 1 : 0) else { return }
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
            for vertices in MobileLaserGeometry.vertices(in: CGRect(origin: .zero, size: size)) {
                let path = Path { stroke in
                    stroke.move(to: vertices[0])
                    for vertex in vertices.dropFirst() { stroke.addLine(to: vertex) }
                }
                context.stroke(path.trimmedPath(from: 0, to: p), with: .color(Color(red: 1, green: 45 / 255, blue: 45 / 255)), style: style)
                if p < 0.997 {
                    context.stroke(path.trimmedPath(from: max(0, p - 0.14), to: p),
                                   with: .color(Color(red: 1, green: 0.63, blue: 0.60)), style: style)
                }
            }
        }
        .shadow(color: Color(red: 1, green: 45 / 255, blue: 45 / 255).opacity(0.56), radius: 4)
    }
}

struct MobileTallyLight: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pulse = false

    var body: some View {
        Circle().fill(Color(red: 1, green: 45 / 255, blue: 45 / 255))
            .frame(width: 5, height: 5)
            .scaleEffect(pulse && !reduced ? 1.20 : 1)
            .opacity(pulse && !reduced ? 0.55 : 1)
            .shadow(color: .red.opacity(0.55), radius: 3)
            .animation(reduced ? nil : .easeInOut(duration: 0.68).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = !reduced }
            .onChange(of: reduced) { _, value in pulse = !value }
            .accessibilityHidden(true)
    }
}
