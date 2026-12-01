import Foundation

public enum FocusDrive: UInt16, Sendable, CaseIterable {
    case stop = 0, farFast, farSlow, nearSlow, nearFast

    var isFar: Bool { self == .farSlow || self == .farFast }
    var isFast: Bool { self == .nearFast || self == .farFast }
}

public enum FocusSpeed: String, CaseIterable, Codable, Sendable {
    case slow, medium, fast

    public var label: String {
        switch self {
        case .slow: "慢速（脉冲缓推）"
        case .medium: "中速（慢档连续）"
        case .fast: "快速（快逼近+慢刹车）"
        }
    }
}

public struct FocusSettings: Sendable {
    public let speed: FocusSpeed
    public let pulseInterval: Double
    public let tolerance: Int

    public init(speed: FocusSpeed, pulseMilliseconds: Int, tolerance: Int) {
        self.speed = speed
        pulseInterval = Double(min(500, max(90, pulseMilliseconds))) / 1000
        self.tolerance = min(25, max(1, tolerance))
    }
}

public enum FocusOutcome: String, Codable, Sendable {
    case reached, stalled, timedOut, stopped, failed

    public var label: String {
        switch self {
        case .reached: "到点"
        case .stalled: "限位／停滞"
        case .timedOut: "12 秒超时"
        case .stopped: "手动停止"
        case .failed: "通信或读数异常"
        }
    }
}

public struct FocusSample: Codable, Sendable {
    public let seconds: Double
    public let focusBar: Int
}

public struct FocusResult: Codable, Sendable {
    public let timestamp: Date
    public let destination: String
    public let speed: FocusSpeed
    public let pulseMilliseconds: Int
    public let tolerance: Int
    public let target: Int
    public let start: Int?
    public let landing: Int?
    public var error: Int? { landing.map { $0 - target } }
    public let seconds: Double
    public let outcome: FocusOutcome
    public let stopConfirmed: Bool
    public let issue: String?
    public let samples: [FocusSample]

    // Signed positioning error is persisted together with the measured position.
    private let errorTicks: Int?

    init(timestamp: Date = Date(), destination: String, settings: FocusSettings, target: Int,
         landing: Int?, seconds: Double, outcome: FocusOutcome, stopConfirmed: Bool,
         issue: String?, samples: [FocusSample]) {
        self.timestamp = timestamp
        self.destination = destination
        speed = settings.speed
        pulseMilliseconds = Int((settings.pulseInterval * 1000).rounded())
        tolerance = settings.tolerance
        self.target = target
        start = samples.first?.focusBar
        self.landing = landing
        self.seconds = seconds
        self.outcome = outcome
        self.stopConfirmed = stopConfirmed
        self.issue = issue
        self.samples = samples
        errorTicks = landing.map { $0 - target }
    }
}

public struct RepeatStatistics: Equatable, Sendable {
    public let count: Int
    public let meanSignedError: Double
    public let meanAbsoluteError: Double
    public let maximumAbsoluteError: Int

    public init?(results: [FocusResult]) {
        let errors = results.filter { $0.outcome == .reached && $0.stopConfirmed }.compactMap(\.error)
        guard !errors.isEmpty else { return nil }
        let absolute = errors.map(abs)
        count = errors.count
        meanSignedError = Double(errors.reduce(0, +)) / Double(count)
        meanAbsoluteError = Double(absolute.reduce(0, +)) / Double(count)
        maximumAbsoluteError = absolute.max() ?? 0
    }
}

/// The session worker owns this I/O lane for the entire operation.
@MainActor public protocol FocusIO: AnyObject {
    func readFocus() async throws -> Int
    func drive(_ command: FocusDrive) async throws
    func pullFrameIfDue() async throws
}

@MainActor public final class FocusTransitionEngine {
    private let now: () -> Double
    private let idle: () async -> Void
    private var farIncreases: Bool?
    private var stopRequested = false

    public init(
        now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        idle: @escaping () async -> Void = { try? await Task.sleep(for: .milliseconds(8)) }
    ) {
        self.now = now
        self.idle = idle
    }

    public func reset() {
        farIncreases = nil
        stopRequested = false
    }

    public func prepareTransition() { stopRequested = false }

    public func requestStop() { stopRequested = true }

    private enum Interruption: Error { case stopped, timedOut, stalled }

    private struct StallWatch {
        var value: Int?
        var since = 0.0
        var count = 0

        mutating func observe(_ sample: Int, at time: Double) -> Bool {
            if value != sample {
                value = sample
                since = time
                count = 1
            } else {
                count += 1
            }
            return count >= 6 && time - since >= 0.350
        }
    }

    public func run(destination: String, target: Int, settings: FocusSettings, io: FocusIO) async -> FocusResult {
        let timestamp = Date()
        let began = now()
        let deadline = began + 12
        var samples: [FocusSample] = []
        var outcome = FocusOutcome.failed
        var issue: String?
        var landing: Int?
        var confirmed = false
        var command = FocusDrive.stop
        var activeSample: Int?
        var nextSample = began
        var nextPulse = began
        var pulseEnds = Double.infinity
        var probeEnds = Double.infinity
        var probingNear = false
        var settleUntil: Double?
        var stall = StallWatch()
        var fineCorrection = false
        var fastBrakeDistance = max(20, settings.tolerance * 3)
        var braking = false

        func checkInterruption() throws {
            if stopRequested || Task.isCancelled { throw Interruption.stopped }
            if now() >= deadline { throw Interruption.timedOut }
        }

        func drive(_ next: FocusDrive) async throws {
            if next != .stop { try checkInterruption() }
            confirmed = false
            try await io.drive(next)
            command = next
            confirmed = next == .stop
        }

        func sample() async throws -> Int {
            try checkInterruption()
            let value = try await io.readFocus()
            let time = now()
            samples.append(FocusSample(seconds: time - began, focusBar: value))
            nextSample = time + 0.055
            try checkInterruption()
            return value
        }

        do {
            var position = try await sample()
            loop: while true {
                try checkInterruption()
                let time = now()
                let distance = target - position

                if let settledAt = settleUntil, time >= settledAt {
                    position = try await sample()
                    if abs(target - position) <= settings.tolerance {
                        outcome = .reached
                        landing = position
                        break loop
                    }
                    fineCorrection = true
                    stall = StallWatch()
                    settleUntil = nil
                    nextPulse = now()
                    continue
                }

                if settleUntil == nil {
                    if abs(distance) <= settings.tolerance {
                        if !confirmed { try await drive(.stop) }
                        settleUntil = now() + 0.140
                    } else if farIncreases == nil, command == .stop {
                        try await drive(probingNear ? .nearSlow : .farSlow)
                        activeSample = position
                        probeEnds = now() + (probingNear ? 0.550 : 0.260)
                        nextSample = now()
                    } else if farIncreases == nil, time >= probeEnds {
                        try await drive(.stop)
                        if probingNear { throw Interruption.stalled }
                        probingNear = true
                        position = try await sample()
                        activeSample = nil
                        stall = StallWatch()
                        continue
                    } else if farIncreases != nil, command != .stop, time >= pulseEnds {
                        try await drive(.stop)
                        pulseEnds = .infinity
                        activeSample = nil
                    } else if let increasing = farIncreases {
                        let pulsating = settings.speed == .slow || fineCorrection
                        let wantsFar = (distance > 0) == increasing
                        let useFast = settings.speed == .fast && !braking && !pulsating && abs(distance) > fastBrakeDistance
                        if settings.speed == .fast && !useFast { braking = true }
                        let desired: FocusDrive = wantsFar ? (useFast ? .farFast : .farSlow) : (useFast ? .nearFast : .nearSlow)
                        if command != .stop, command.isFar != wantsFar {
                            try await drive(.stop)
                            activeSample = nil
                            fineCorrection = true
                            nextPulse = now()
                            continue
                        }
                        if command != desired, !pulsating || time >= nextPulse {
                            let startedAt = now()
                            try await drive(desired)
                            activeSample = position
                            nextSample = now()
                            if pulsating {
                                pulseEnds = startedAt + (fineCorrection ? 0.055 : 0.080)
                                nextPulse = startedAt + settings.pulseInterval
                            }
                        }
                    }
                }

                if now() >= nextSample, settleUntil == nil {
                    position = try await sample()
                    // Stop is the very next exchange on arrival, before any new preview request.
                    if abs(target - position) <= settings.tolerance { continue }
                    if stall.observe(position, at: now()) { throw Interruption.stalled }
                    if let previous = activeSample, position != previous, command != .stop {
                        let measuredPolarity = (position > previous) == command.isFar
                        if farIncreases != measuredPolarity {
                            farIncreases = measuredPolarity
                            try await drive(.stop)
                            pulseEnds = .infinity
                            nextPulse = now()
                            activeSample = nil
                        } else {
                            if command.isFast {
                                fastBrakeDistance = max(fastBrakeDistance, abs(position - previous) * 3 + settings.tolerance)
                            }
                            activeSample = position
                        }
                        // Recompute the direction and braking from the fresh sample.
                        continue
                    }
                }
                try checkInterruption()
                try await io.pullFrameIfDue()
                try checkInterruption()
                await idle()
            }
        } catch Interruption.stopped {
            outcome = .stopped
        } catch Interruption.timedOut {
            outcome = .timedOut
        } catch Interruption.stalled {
            outcome = .stalled
        } catch {
            outcome = .failed
            issue = error.localizedDescription
        }

        if outcome != .reached {
            do {
                try await io.drive(.stop)
                confirmed = true
            } catch {
                confirmed = false
                issue = [issue, "STOP 未确认：\(error.localizedDescription)"].compactMap { $0 }.joined(separator: "；")
            }
        }
        if landing == nil, confirmed {
            // Read a post-STOP value so a failed final read cannot masquerade as a landing.
            let settle = now() + 0.140
            do {
                while now() < settle {
                    try await io.pullFrameIfDue()
                    await idle()
                }
                landing = try await io.readFocus()
                if let landing { samples.append(FocusSample(seconds: now() - began, focusBar: landing)) }
            } catch {
                issue = [issue, "落位读数不可用：\(error.localizedDescription)"].compactMap { $0 }.joined(separator: "；")
            }
        }

        return FocusResult(timestamp: timestamp, destination: destination, settings: settings, target: target,
                           landing: landing, seconds: now() - began, outcome: outcome, stopConfirmed: confirmed,
                           issue: issue, samples: samples)
    }
}
