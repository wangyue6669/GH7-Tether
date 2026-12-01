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
        transition.anticipate(fromAspect: fromAspect, to: to, at: 0)
        if elapsed >= 0.09 { transition.begin(fromAspect: fromAspect, to: to, at: 0.09) }
        return transition.sample(at: elapsed, reduceMotion: reduceMotion)
    }
}

enum CinemaGatePhase: Equatable {
    case close, lock
}

struct CinemaGateFrame: Equatable {
    let format: CinemaGateFormat
    let phase: CinemaGatePhase
    let aspectRatio: Double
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

/// Unit-mass underdamped oscillator. Retargeting samples both displacement and velocity.
struct MobileFluidSpring: Equatable {
    let position: Double
    let velocity: Double
    let target: Double
    let started: Double

    init(position: Double, velocity: Double = 0, target: Double, started: Double) {
        self.position = position
        self.velocity = velocity
        self.target = target
        self.started = started
    }

    func sample(at now: Double) -> (position: Double, velocity: Double) {
        let time = now.isFinite ? max(0, now - started) : 0
        let decay = 31.5 / 2
        let frequency = sqrt(260 - decay * decay)
        let offset = position - target
        let b = (velocity + decay * offset) / frequency
        let phase = frequency * time
        let cosine = cos(phase)
        let sine = sin(phase)
        let oscillation = offset * cosine + b * sine
        let damping = exp(-decay * time)
        return (target + damping * oscillation,
                damping * (frequency * (-offset * sine + b * cosine) - decay * oscillation))
    }

    func retarget(_ next: Double, at now: Double) -> Self {
        let current = sample(at: now)
        return Self(position: current.position, velocity: current.velocity, target: next, started: now)
    }
}

struct CinemaGateTransitionState: Equatable {
    static let duration: Double = 0.82

    private struct Transition: Equatable {
        let format: CinemaGateFormat
        let awaitingFrame: Bool
        let changedAt: Double
        let aspect: MobileFluidSpring
        let blur: MobileFluidSpring
        let scale: MobileFluidSpring
        let plaque: MobileFluidSpring
    }

    private var transition: Transition?

    mutating func anticipate(fromAspect: Double, to format: CinemaGateFormat, at time: Double) {
        retarget(fromAspect: fromAspect, to: format, awaitingFrame: true, at: time)
    }

    mutating func begin(fromAspect: Double, to format: CinemaGateFormat, at time: Double) {
        retarget(fromAspect: fromAspect, to: format, awaitingFrame: false, at: time)
    }

    mutating func clear() { transition = nil }

    private mutating func retarget(fromAspect: Double, to format: CinemaGateFormat, awaitingFrame: Bool, at time: Double) {
        guard time.isFinite, format.aspectRatio.isFinite, format.aspectRatio > 0 else { return }
        let previous = transition
        let aspect = previous?.aspect ?? MobileFluidSpring(position: fromAspect, target: fromAspect, started: time)
        func channel(_ previous: MobileFluidSpring?, neutral: Double, target: Double) -> MobileFluidSpring {
            previous?.retarget(target, at: time) ?? MobileFluidSpring(position: neutral, target: target, started: time)
        }
        let aspectAtRetarget = aspect.sample(at: time).position
        transition = Transition(format: format, awaitingFrame: awaitingFrame, changedAt: time,
            aspect: aspect.retarget(awaitingFrame ? aspectAtRetarget : format.aspectRatio, at: time),
            blur: channel(previous?.blur, neutral: 0, target: awaitingFrame ? 6.25 : 0),
            scale: channel(previous?.scale, neutral: 1, target: awaitingFrame ? 0.97 : 1),
            plaque: channel(previous?.plaque, neutral: awaitingFrame ? 0 : 0.65, target: awaitingFrame ? 1 : 0))
    }

    func sample(at time: Double, reduceMotion: Bool) -> CinemaGateFrame? {
        guard let current = transition, time.isFinite else { return nil }
        let elapsed = max(0, time - current.changedAt)
        guard current.awaitingFrame || elapsed < (reduceMotion ? 0.25 : Self.duration) else { return nil }
        let aspect = current.aspect.sample(at: time)
        let blur = current.blur.sample(at: time)
        let zoom = current.scale.sample(at: time)
        let plaque = min(1, max(0, current.plaque.sample(at: time).position))
        let opticalSpeed = min(1, abs(aspect.velocity) * 0.36 + abs(blur.velocity) * 0.013 +
                               abs(zoom.velocity) * 1.8)
        let exposure = min(1, max(0, blur.position / 6.25))
        return CinemaGateFrame(format: current.format, phase: current.awaitingFrame ? .close : .lock,
            aspectRatio: reduceMotion ? current.aspect.target : max(0.1, aspect.position),
            blur: reduceMotion ? 0 : max(0, blur.position), scale: reduceMotion ? 1 : zoom.position,
            brightness: reduceMotion ? 0 : -0.08 * exposure,
            imageOpacity: reduceMotion ? 0.9 + 0.1 * (1 - plaque) : 1,
            calibrationOpacity: reduceMotion ? 0 : opticalSpeed,
            cornerTravel: reduceMotion ? 0 : 5 * opticalSpeed, plaqueOpacity: plaque,
            plaqueScale: reduceMotion ? 1 : 0.96 + 0.04 * plaque)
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
            context.stroke(hairline, with: .color(accent.opacity(0.15 * frame.calibrationOpacity)), lineWidth: 3.5)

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
                Gradient(colors: [accent.opacity(frame.calibrationOpacity), .white.opacity(0.82 * frame.calibrationOpacity),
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
