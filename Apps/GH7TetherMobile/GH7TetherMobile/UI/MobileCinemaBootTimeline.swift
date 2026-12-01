import Foundation

enum MobileCinemaBootMotion: Equatable {
    case cinematic, reduced

    var duration: TimeInterval { self == .cinematic ? 3.80 : 1.20 }
}

struct MobileCinemaBootPlayback: Equatable {
    let motion: MobileCinemaBootMotion
    let startedAt: TimeInterval
    private(set) var skippedAt: TimeInterval?

    var endsAt: TimeInterval {
        let naturalEnd = startedAt + motion.duration
        guard let skippedAt else { return naturalEnd }
        return min(naturalEnd, skippedAt + 0.18)
    }

    func progress(at time: TimeInterval) -> Double {
        min(1, max(0, (min(time, skippedAt ?? time) - startedAt) / motion.duration))
    }

    func isFinished(at time: TimeInterval) -> Bool { time >= endsAt }

    @discardableResult mutating func skip(at time: TimeInterval) -> Bool {
        guard skippedAt == nil, !isFinished(at: time) else { return false }
        skippedAt = max(time, startedAt)
        return true
    }

    func frame(at time: TimeInterval) -> MobileCinemaBootFrame {
        let fade = skippedAt.map { 1 - MobileCinemaBootFrame.ease(time, from: $0, to: endsAt) } ?? 1
        return MobileCinemaBootFrame(progress: progress(at: time), motion: motion, skipOpacity: fade)
    }

    func connectionOpacity(at time: TimeInterval) -> Double {
        let current = frame(at: time)
        if skippedAt != nil { return 1 - current.skipOpacity }
        return 1 - current.curtain
    }

    func orb(at time: TimeInterval) -> MobileCinemaBootOrb {
        let current = frame(at: time)
        guard skippedAt != nil else { return current.orb }
        return current.orb.blended(toward: .standby, fraction: 1 - current.skipOpacity)
    }

    static let standbyProgress = 0.74

    static func shouldAutoplay(arguments: [String]) -> Bool {
        !arguments.contains("--offline-app-audit") && !arguments.contains("--offline-ui-showcase")
    }
}

struct MobileCinemaBootOrb: Equatable {
    let tracking: Double
    let scale: Double
    let radius: Double
    let pulse: Double
    let opacity: Double

    static var standby: Self { MobileCinemaBootFrame(progress: MobileCinemaBootPlayback.standbyProgress).orb }

    func blended(toward target: Self, fraction: Double) -> Self {
        if fraction <= 0 { return self }
        if fraction >= 1 { return target }
        func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * fraction }
        return Self(tracking: mix(tracking, target.tracking), scale: mix(scale, target.scale),
                    radius: mix(radius, target.radius), pulse: mix(pulse, target.pulse),
                    opacity: mix(opacity, target.opacity))
    }
}

struct MobileCinemaBootFrame {
    let progress: Double
    let motion: MobileCinemaBootMotion
    let skipOpacity: Double

    init(progress: Double, motion: MobileCinemaBootMotion = .cinematic, skipOpacity: Double = 1) {
        self.progress = min(1, max(0, progress))
        self.motion = motion
        self.skipOpacity = skipOpacity
    }

    var curtain: Double { skipOpacity * (1 - ease(motion == .cinematic ? 0.82 : 0.72, 1)) }
    var optics: Double {
        guard motion == .cinematic else { return 0 }
        return ease(0, 0.20) * (1 - ease(0.36, 0.62)) * 0.90
    }
    var opticalRadius: Double { 68 + 16 * easeOutCubic(ease(0, 0.48)) }
    var opticalRotation: Double { -0.32 + 0.32 * easeOutCubic(ease(0, 0.42)) }

    var wordmark: Double { motion == .cinematic ? easeOutCubic(ease(0.16, 0.46)) : ease(0.10, 0.40) }
    var wordmarkScale: Double { motion == .cinematic ? 1 + 0.045 * (1 - wordmark) : 1 }
    var tracking: Double { motion == .cinematic ? 16 - 5 * easeOutCubic(ease(0.16, 0.52)) : 11 }

    var sweepProgress: Double? {
        guard motion == .cinematic, (0.32...0.70).contains(progress) else { return nil }
        return (progress - 0.32) / 0.38
    }

    var dot: Double { motion == .cinematic ? easeOutCubic(ease(0.38, 0.56)) : wordmark }
    var dotPulse: Double {
        guard motion == .cinematic, progress > 0.40, progress < 0.74 else { return 0 }
        return sin((progress - 0.40) / 0.34 * .pi)
    }
    var dotRadius: Double { motion == .cinematic ? 4.8 * (0.6 + 0.4 * dot) : 4.8 }
    var orb: MobileCinemaBootOrb {
        MobileCinemaBootOrb(tracking: tracking, scale: wordmarkScale, radius: dotRadius, pulse: dotPulse, opacity: dot)
    }

    var rule: Double {
        guard motion == .cinematic else { return 1 }
        let t = ease(0.42, 0.68)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(2 - 2 * t, 3) / 2
    }
    var caption: Double { motion == .cinematic ? ease(0.50, 0.72) : wordmark }

    private func easeOutCubic(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

    private func ease(_ from: Double, _ to: Double) -> Double { Self.ease(progress, from: from, to: to) }

    static func ease(_ value: Double, from: Double, to: Double) -> Double {
        guard from < to else { return value >= to ? 1 : 0 }
        let t = min(1, max(0, (value - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }
}
