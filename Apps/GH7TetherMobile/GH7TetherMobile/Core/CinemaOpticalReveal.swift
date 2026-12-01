import Foundation

public enum CinemaOpticalRevealDirection: Equatable, Sendable {
    case opening
    case closing

    fileprivate var target: Double { self == .opening ? 1 : 0 }

    public func duration(reduceMotion: Bool) -> TimeInterval {
        if reduceMotion { return 0.25 }
        return self == .opening ? 0.95 : 0.72
    }
}

public struct CinemaOpticalRevealCurve: Equatable, Sendable {
    public let progress: Double
    public let reducedMotion: Bool

    public init(progress: Double, reduceMotion: Bool = false) {
        self.progress = Self.unit(progress)
        self.reducedMotion = reduceMotion
    }

    public var mediaScale: Double { reducedMotion ? 1 : 0.87 + 0.13 * Self.easeOutPower(progress, 4.6) }
    public var highlightLift: Double { Self.smoothstep(0.03, 0.72, progress) }
    public var shadowLift: Double { Self.smoothstep(0.18, 0.96, progress) }
    public var brightnessOffset: Double {
        reducedMotion ? 0 : -0.98 * (1 - Self.easeOutPower(Self.smoothstep(0.02, 0.88, progress), 2.1))
    }
    public var contrast: Double { reducedMotion ? 1 : 1 + 1.55 * (1 - shadowLift) }
    public var saturation: Double {
        reducedMotion ? 1 : 1 + 0.48 * sin(highlightLift * .pi * 0.85) * (1 - Self.smoothstep(0.65, 1, progress))
    }
    public var blurRadius: Double {
        reducedMotion ? 0 : 4.5 * pow(1 - Self.smoothstep(0, 0.68, progress), 2.2)
    }
    public var mediaOpacity: Double { Self.smoothstep(0, reducedMotion ? 1 : 0.14, progress) }
    public var hasIris: Bool { !reducedMotion && progress < 0.999 }
    public var coreStop: Double { 0.12 + 1.20 * Self.easeOutPower(Self.smoothstep(0.04, 0.95, progress), 3) }
    public var outerStop: Double { min(1.65, coreStop + 0.42) }
    public var coreAlpha: Double { reducedMotion ? 0 : 1 - Self.smoothstep(0.04, 0.56, progress) }
    public var edgeAlpha: Double { reducedMotion ? 0 : 1 - Self.smoothstep(0.24, 0.98, progress) }
    public var hudOpacity: Double {
        reducedMotion ? mediaOpacity : Self.easeOutPower(Self.smoothstep(0.42, 0.96, progress), 2.4)
    }
    public var hudScale: Double { reducedMotion ? 1 : 1 + 0.03 * (1 - hudOpacity) }

    fileprivate static func unit(_ value: Double) -> Double {
        value.isNaN ? 0 : min(1, max(0, value))
    }

    private static func easeOutPower(_ value: Double, _ exponent: Double) -> Double {
        1 - pow(1 - unit(value), exponent)
    }

    private static func smoothstep(_ from: Double, _ to: Double, _ value: Double) -> Double {
        let x = unit((value - from) / (to - from))
        return x * x * (3 - 2 * x)
    }
}

public struct CinemaOpticalRevealFlight: Equatable, Sendable {
    public let direction: CinemaOpticalRevealDirection
    public let reducedMotion: Bool
    public let startedAt: TimeInterval
    public let startProgress: Double
    fileprivate let sequence: UInt64

    public var duration: TimeInterval {
        direction.duration(reduceMotion: reducedMotion) * abs(direction.target - startProgress)
    }

    public var deadline: TimeInterval { startedAt + duration }

    public var standbyHeroHandoff: TimeInterval { startedAt + duration * (reducedMotion ? 0.55 : 0.31) }

    public func progress(at uptime: TimeInterval) -> Double {
        if uptime >= deadline { return direction.target }
        let fraction = CinemaOpticalRevealCurve.unit((uptime - startedAt) / duration)
        return startProgress + (direction.target - startProgress) * fraction
    }

    public func sample(at uptime: TimeInterval) -> CinemaOpticalRevealCurve {
        CinemaOpticalRevealCurve(progress: progress(at: uptime), reduceMotion: reducedMotion)
    }
}

public struct CinemaOpticalRevealState: Equatable, Sendable {
    public private(set) var flight: CinemaOpticalRevealFlight?
    public private(set) var isLit: Bool
    private var sequence: UInt64 = 0

    public init(initiallyLit: Bool = false) {
        isLit = initiallyLit
    }

    public mutating func start(_ direction: CinemaOpticalRevealDirection, at uptime: TimeInterval, reduceMotion: Bool) {
        guard uptime.isFinite, flight?.direction != direction else { return }
        let from = flight?.progress(at: uptime) ?? (isLit ? 1 : 0)
        if from == direction.target {
            flight = nil
            isLit = direction == .opening
            return
        }
        sequence &+= 1
        flight = CinemaOpticalRevealFlight(direction: direction, reducedMotion: reduceMotion, startedAt: uptime,
                                           startProgress: from, sequence: sequence)
    }

    @discardableResult public mutating func finish(_ expected: CinemaOpticalRevealFlight) -> Bool {
        guard flight == expected else { return false }
        isLit = expected.direction == .opening
        flight = nil
        return true
    }
}

/// Retains one frame without publishing at the camera's frame rate.
public final class CinemaOpticalFrameCache<Frame> {
    public private(set) var lastLiveFrame: Frame?

    public init() {}

    public func remember(_ frame: Frame?) {
        if let frame { lastLiveFrame = frame }
    }

    public func clear() { lastLiveFrame = nil }
}
