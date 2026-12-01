import Foundation

enum CinemaBootMotion: Equatable {
    case cinematic, reduced

    var duration: TimeInterval { self == .cinematic ? 3.80 : 1.20 }
}

struct CinemaBootPlayback: Equatable {
    let motion: CinemaBootMotion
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

    func frame(at time: TimeInterval) -> CinemaBootFrame {
        let fade = skippedAt.map { 1 - CinemaBootFrame.ease(time, from: $0, to: endsAt) } ?? 1
        return CinemaBootFrame(progress: progress(at: time), motion: motion, skipOpacity: fade)
    }

    static func isSkipKey(_ characters: String, usesSystemModifier: Bool) -> Bool {
        !usesSystemModifier && [" ", "\r", "\n", "\u{1b}"].contains(characters)
    }
}

struct CinemaBootFrame {
    let progress: Double
    let motion: CinemaBootMotion
    let skipOpacity: Double

    init(progress: Double, motion: CinemaBootMotion = .cinematic, skipOpacity: Double = 1) {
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
    var dotGlowOpacity: Double { 0.55 * (0.35 + 0.8 * dotPulse) }
    var dotRadius: Double { motion == .cinematic ? 4.8 * (0.6 + 0.4 * dot) : 4.8 }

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
