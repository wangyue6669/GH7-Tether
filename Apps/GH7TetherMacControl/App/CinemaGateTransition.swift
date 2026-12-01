import CoreGraphics
import Foundation
import SwiftUI

struct CinemaGateFormat: Equatable {
    let aspectRatio: Double
    let title: String
    let primary: String
    let secondary: String
    let isProRes: Bool
}

struct CinemaGateShowcase: Equatable {
    let fromAspect: Double
    let to: CinemaGateFormat
    let elapsed: Double

    func frame(reduceMotion: Bool = false) -> CinemaGateFrame? {
        var transition = CinemaGateTransitionState()
        transition.begin(fromAspect: fromAspect, to: to, at: 0)
        return transition.sample(at: elapsed, reduceMotion: reduceMotion)
    }
}

enum CinemaGatePhase: Equatable {
    case anticipation, locking
}

struct CinemaGateFrame: Equatable {
    let format: CinemaGateFormat
    let phase: CinemaGatePhase
    let aspectRatio: Double
    let aspectVelocity: Double
    let blur: Double
    let scale: Double
    let brightness: Double
    let imageOpacity: Double
    let calibrationOpacity: Double
    let cornerTravel: Double
    let plaqueOpacity: Double
    let plaqueScale: Double

    func fittedRect(in size: CGSize) -> CGRect {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return .zero }
        let ratio = CGFloat(aspectRatio)
        let width = min(size.width, size.height * ratio)
        let height = min(size.height, width / ratio)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
}

/// Analytic damped oscillator with a unit mass. Retargeting retains both position and velocity.
private struct CinemaGateSpring: Equatable {
    private static let stiffness = 260.0
    private static let damping = 31.5
    var position: Double
    var velocity: Double = 0
    var target: Double

    init(_ value: Double) { position = value; target = value }

    func advanced(by interval: Double) -> Self {
        guard interval.isFinite, interval > 0 else { return self }
        let decay = Self.damping / 2
        let frequency = sqrt(Self.stiffness - decay * decay)
        let displacement = position - target
        let sine = (velocity + decay * displacement) / frequency
        let envelope = exp(-decay * interval)
        let angle = frequency * interval
        let motion = displacement * cos(angle) + sine * sin(angle)
        var result = self
        result.position = target + envelope * motion
        result.velocity = envelope * (frequency * (sine * cos(angle) - displacement * sin(angle)) - decay * motion)
        return result
    }

    var isSettled: Bool { abs(position - target) < 0.0005 && abs(velocity) < 0.006 }
}

struct CinemaGateTransitionState: Equatable {
    private struct Motion: Equatable {
        var aspect: CinemaGateSpring
        var blur = CinemaGateSpring(0)
        var scale = CinemaGateSpring(1)
        var plaque = CinemaGateSpring(0)
        var lastFrameAspect: Double

        init(aspect: Double) {
            self.aspect = CinemaGateSpring(aspect)
            lastFrameAspect = aspect
        }

        func advanced(by time: Double) -> Self {
            var next = self
            next.aspect = aspect.advanced(by: time)
            next.blur = blur.advanced(by: time)
            next.scale = scale.advanced(by: time)
            next.plaque = plaque.advanced(by: time)
            return next
        }

        var isSettled: Bool { aspect.isSettled && blur.isSettled && scale.isSettled && plaque.isSettled }
    }

    private var motion: Motion?
    private var format: CinemaGateFormat?
    private var beganAt = 0.0
    private(set) var awaitingFrame = false

    /// Deterministic compatibility path for previously exported Gate fixture modes.
    mutating func begin(fromAspect: Double, to format: CinemaGateFormat, at time: Double) {
        guard time.isFinite, format.aspectRatio.isFinite, format.aspectRatio > 0 else { clear(); return }
        anticipate(fromAspect: fromAspect, to: format, at: time - 0.16)
        confirm(format, at: time)
    }

    mutating func anticipate(fromAspect: Double, to format: CinemaGateFormat, at time: Double) {
        guard time.isFinite, format.aspectRatio.isFinite, format.aspectRatio > 0 else { return }
        let fallback = fromAspect.isFinite && fromAspect > 0 ? fromAspect : format.aspectRatio
        var current = motion?.advanced(by: time - beganAt) ?? Motion(aspect: fallback)
        current.aspect.target = current.lastFrameAspect
        current.blur.target = 7
        current.scale.target = 0.97
        current.plaque.target = 1
        motion = current
        self.format = format
        beganAt = time
        awaitingFrame = true
    }

    mutating func confirm(_ format: CinemaGateFormat, at time: Double) {
        guard time.isFinite, format.aspectRatio.isFinite, format.aspectRatio > 0 else { return }
        var current = motion?.advanced(by: time - beganAt) ?? Motion(aspect: format.aspectRatio)
        current.lastFrameAspect = format.aspectRatio
        current.aspect.target = format.aspectRatio
        current.blur.target = 0
        current.scale.target = 1
        current.plaque.target = 0
        motion = current
        self.format = format
        beganAt = time
        awaitingFrame = false
    }

    func needsFrames(at time: Double) -> Bool {
        motion.map { !$0.advanced(by: time - beganAt).isSettled } ?? false
    }

    mutating func clear() {
        motion = nil
        format = nil
        awaitingFrame = false
    }

    func sample(at time: Double, reduceMotion: Bool) -> CinemaGateFrame? {
        guard time.isFinite, let motion, let format else { return nil }
        let current = motion.advanced(by: time - beganAt)
        guard awaitingFrame || !current.isSettled else { return nil }
        let phase: CinemaGatePhase = awaitingFrame ? .anticipation : .locking
        let defocus = min(1, max(0, current.blur.position / 7))
        let plaque = min(1, max(0, current.plaque.position))
        if reduceMotion {
            return CinemaGateFrame(format: format, phase: phase, aspectRatio: current.lastFrameAspect,
                aspectVelocity: 0, blur: 0, scale: 1, brightness: 0, imageOpacity: 1 - 0.35 * defocus,
                calibrationOpacity: 0, cornerTravel: 0, plaqueOpacity: plaque, plaqueScale: 1)
        }
        let edgeLight = min(0.92, abs(current.aspect.velocity) * 0.25 + abs(current.blur.velocity) * 0.011
            + abs(current.scale.velocity) * 0.7)
        return CinemaGateFrame(format: format, phase: phase, aspectRatio: max(0.1, current.aspect.position),
            aspectVelocity: current.aspect.velocity, blur: max(0, current.blur.position),
            scale: current.scale.position, brightness: -0.08 * defocus, imageOpacity: 1,
            calibrationOpacity: edgeLight, cornerTravel: 4 * edgeLight,
            plaqueOpacity: max(plaque, edgeLight * 0.72), plaqueScale: 0.96 + 0.04 * plaque)
    }
}

/// Optics are sized to the fitted gate by the caller. The overlay never owns input.
struct CinemaGateTransition: View {
    let frame: CinemaGateFrame

    private var accent: Color {
        frame.format.isProRes
            ? Color(red: 251.0 / 255, green: 191.0 / 255, blue: 36.0 / 255)
            : Color(red: 45.0 / 255, green: 127.0 / 255, blue: 249.0 / 255)
    }

    var body: some View {
        GeometryReader { gate in
            if gate.size.width > 44, gate.size.height > 44 {
                ZStack {
                    if frame.calibrationOpacity > 0 {
                        calibration
                    }
                    if frame.plaqueOpacity > 0 {
                        plaque
                            .frame(maxWidth: min(340, gate.size.width - 28))
                            .scaleEffect(frame.plaqueScale)
                            .opacity(frame.plaqueOpacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var calibration: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let hairline = Path(bounds)
            context.stroke(hairline, with: .color(accent.opacity(0.62 * frame.calibrationOpacity)), lineWidth: 1)

            var brackets = Path()
            let inset = 8 - CGFloat(frame.cornerTravel)
            for left in [true, false] {
                for top in [true, false] {
                    let cornerX = left ? inset : size.width - inset
                    let cornerY = top ? inset : size.height - inset
                    brackets.move(to: CGPoint(x: cornerX + (left ? 18 : -18), y: cornerY))
                    brackets.addLine(to: CGPoint(x: cornerX, y: cornerY))
                    brackets.addLine(to: CGPoint(x: cornerX, y: cornerY + (top ? 18 : -18)))
                }
            }
            let bevel = StrokeStyle(lineWidth: 3.2, lineCap: .square, lineJoin: .miter)
            let polished = StrokeStyle(lineWidth: 1.75, lineCap: .square, lineJoin: .miter)
            context.stroke(brackets, with: .color(.black.opacity(0.68 * frame.calibrationOpacity)), style: bevel)
            context.stroke(brackets, with: .linearGradient(
                Gradient(colors: [accent.opacity(frame.calibrationOpacity), accent.opacity(0.26 * frame.calibrationOpacity),
                                  accent.opacity(frame.calibrationOpacity)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)), style: polished)
        }
    }

    private var plaque: some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return VStack(spacing: 4) {
            Text(frame.format.title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(1.75)
                .foregroundStyle(accent)
            Text(frame.format.primary)
                .font(.system(size: 21, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
            Text(frame.format.secondary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.68))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .background {
            shape.fill(.regularMaterial)
                .overlay { shape.fill(Color(red: 10.0 / 255, green: 14.0 / 255, blue: 22.0 / 255).opacity(0.81)) }
        }
        .overlay { shape.strokeBorder(.white.opacity(0.18)) }
        .shadow(color: .black.opacity(0.52), radius: 14, y: 8)
    }
}
