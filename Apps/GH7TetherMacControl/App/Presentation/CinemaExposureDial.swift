import Foundation
import GH7TetherCore

enum CinemaDialStep: Int {
    case previous = -1
    case next = 1

    init?(arrow: String?) {
        switch arrow {
        case "\u{F702}", "\u{F701}": self = .previous  // Left, Down
        case "\u{F703}", "\u{F700}": self = .next      // Right, Up
        default: return nil
        }
    }
}

struct CinemaExposureDial {
    let choices: [UInt32]
    let selected: UInt32?

    let domain: GH7DialValueDomain

    init(choices: [UInt32], selected: UInt32?, domain: GH7DialValueDomain = .discrete) {
        self.choices = choices
        self.selected = selected
        self.domain = domain
    }

    func index(of value: UInt32?) -> Int? {
        domain.nearestIndex(to: value, in: choices)
    }

    func value(at fraction: Double) -> UInt32? {
        guard fraction.isFinite, !choices.isEmpty else { return nil }
        let position = min(1, max(0, fraction)) * Double(choices.count - 1)
        return choices[Int(position.rounded())]
    }

    func commit(_ value: UInt32?) -> UInt32? {
        guard let value, value != selected, choices.contains(value) else { return nil }
        return value
    }

    func slider(at fraction: Double, released: Bool) -> (preview: UInt32?, write: UInt32?) {
        let target = value(at: fraction)
        return released ? (nil, commit(target)) : (target, nil)
    }

    func step(_ direction: CinemaDialStep) -> UInt32? {
        guard let index = index(of: selected) else {
            guard domain == .discrete else { return nil }
            return direction == .next ? choices.first : choices.last
        }
        let next = index + direction.rawValue
        return choices.indices.contains(next) ? choices[next] : nil
    }
}

struct CinemaWheelDamper {
    enum Phase: Equatable {
        case unphased, began, changed, ended, cancelled

        var isTerminal: Bool { self == .ended || self == .cancelled }
    }

    enum Effect: Equatable {
        case ignored
        case move(Double, settleOnIdle: Bool)
        case notch(CinemaDialStep)
        case settle
    }

    private var lastTimestamp: Double?
    private var lastNotchAt: Double?
    private var gestureTravel = 0.0

    var isTrackingPreciseGesture: Bool { lastTimestamp != nil }

    mutating func receive(x: Double, y: Double, precise: Bool, momentum: Bool,
                          phase: Phase, timestamp: Double) -> Effect {
        guard !momentum else { return .ignored }
        if phase.isTerminal && (precise || isTrackingPreciseGesture) {
            lastTimestamp = nil
            gestureTravel = 0
            return .settle
        }
        guard timestamp.isFinite, x.isFinite, y.isFinite else { return .ignored }
        let delta = abs(x) >= abs(y) ? x : y
        if !precise {
            guard delta != 0, lastNotchAt.map({ timestamp >= $0 + 0.115 }) ?? true else { return .ignored }
            lastNotchAt = timestamp
            return .notch(delta > 0 ? .previous : .next)
        }

        let elapsed = lastTimestamp.map { timestamp - $0 }
        if phase == .began || lastTimestamp == nil || (phase == .unphased && (elapsed ?? 0) > 0.15) {
            lastTimestamp = nil
            gestureTravel = 0
        }
        if let lastTimestamp, timestamp < lastTimestamp { return .ignored }
        let dt = lastTimestamp.map { timestamp - $0 }.map {
            $0 > 0.15 ? 1.0 / 60.0 : min(0.05, $0)
        } ?? 1.0 / 60.0
        lastTimestamp = timestamp

        let compressed = (delta >= 0 ? 1.0 : -1.0) * 20.0 * log1p(abs(delta) / 20.0)
        let maximumStep = 3.6 * dt
        let bounded = min(maximumStep, max(-maximumStep, -compressed / 340.0))
        let movingOutward = gestureTravel * bounded > 0
        let linear = movingOutward ? min(abs(bounded), max(0, 2 - abs(gestureTravel))) : abs(bounded)
        let gain = 1 / (1 + max(0, abs(gestureTravel) - 2) * 0.85)
        let proposed = gestureTravel + (bounded < 0 ? -1 : 1) * (linear + (abs(bounded) - linear) * gain)
        // Keep the endpoint short of the half-detent tie so the snap cannot add a fifth step.
        let maximumTravel = 4.5 - 1e-6
        let next = min(maximumTravel, max(-maximumTravel, proposed))
        let movement = next - gestureTravel
        gestureTravel = next
        return movement == 0 ? .ignored : .move(movement, settleOnIdle: phase == .unphased)
    }
}

enum CinemaWhiteBalanceMode: String, CaseIterable {
    case kelvin = "色温 K"
    case preset = "预设"

    static func resolved(current: UInt32?, kelvin: Bool, preset: Bool) -> Self {
        let effectiveKelvin = current.map { (0x8010...0x8013).contains($0) } ?? false
        if kelvin && (effectiveKelvin || !preset) { return .kelvin }
        return .preset
    }
}

struct CinemaBarrelMotion {
    static let pointsPerStop = 116.0
    private(set) var position: Double
    private(set) var editing = false

    private(set) var hasReference: Bool

    init(index: Int?) {
        position = Double(index ?? 0)
        hasReference = index != nil
    }

    func detent(count: Int) -> Int? {
        guard hasReference, count > 0 else { return nil }
        return Int(max(0, min(Double(count - 1), position.rounded())))
    }

    mutating func preview(_ proposed: Double, count: Int) {
        guard hasReference, count > 0, proposed.isFinite else { return }
        let maximum = Double(count - 1)
        position = proposed < 0 ? -Self.rubberBand(-proposed)
            : proposed > maximum ? maximum + Self.rubberBand(proposed - maximum) : proposed
        editing = true
    }

    // More input travels into progressively stronger resistance at the end stops.
    static func rubberBand(_ distance: Double) -> Double {
        0.8 * (1 - 1 / (1 + max(0, distance) * 0.55))
    }

    static func draggedPosition(from origin: Double, translation: Double) -> Double {
        origin - translation / pointsPerStop
    }

    static func interpolate(position: Double, count: Int, value: (Int) -> Double) -> Double? {
        guard count > 0, position.isFinite else { return nil }
        let clamped = min(Double(count - 1), max(0, position))
        let left = Int(clamped)
        let right = min(left + 1, count - 1)
        let base = value(left)
        return base + (value(right) - base) * (clamped - Double(left))
    }

    mutating func snap(using dial: CinemaExposureDial) -> UInt32? {
        guard editing, let index = detent(count: dial.choices.count) else { return nil }
        editing = false
        position = Double(index)
        return dial.commit(dial.choices[index])
    }

    mutating func synchronize(index: Int?, count: Int = .max) {
        guard !editing, count > 0 else { return }
        if let index {
            position = Double(index)
            hasReference = true
        }
        position = min(Double(count - 1), max(0, position))
    }

    mutating func reset(index: Int?, count: Int) {
        editing = false
        synchronize(index: index, count: count)
    }

    static func projection(delta: Double) -> (x: Double, y: Double, rotation: Double, scale: Double, opacity: Double) {
        let angle = max(-68, min(68, delta * 24))
        let focus = GH7DialKinetics.barrelFocus(delta: delta)
        return (sin(angle * .pi / 180) * 168, 0, angle, focus.scale, focus.opacity)
    }
}

/// One trailing submission slot plus a short lease for the latest camera write.
struct CinemaDialCommit {
    private(set) var deadline: Double?
    private(set) var pendingCommitValue: UInt32?
    private(set) var pendingCommitUntil: Double?
    private var latest: UInt32?
    private var lastGestureWrite: UInt32?

    mutating func beginGesture() { lastGestureWrite = nil }

    mutating func offer(_ value: UInt32, at now: Double) {
        latest = value
        if deadline == nil { deadline = now + 0.120 }
    }

    mutating func take(confirmed: UInt32?, at now: Double, final: Bool = false) -> UInt32? {
        guard let latest, let deadline, final || now >= deadline else { return nil }
        self.latest = nil
        self.deadline = nil
        _ = allowsSynchronization(confirmed: confirmed, at: now, acceptsAcknowledgement: false)
        guard latest != lastGestureWrite, latest != (pendingCommitValue ?? confirmed) else { return nil }
        lastGestureWrite = latest
        pendingCommitValue = latest
        pendingCommitUntil = now + GH7DialReadbackLease.duration
        return latest
    }

    mutating func allowsSynchronization(confirmed: UInt32?, at now: Double,
                                        acceptsAcknowledgement: Bool = true) -> Bool {
        guard let pendingCommitValue, let pendingCommitUntil else { return true }
        guard (acceptsAcknowledgement && confirmed == pendingCommitValue) || now >= pendingCommitUntil else { return false }
        self.pendingCommitValue = nil
        self.pendingCommitUntil = nil
        return true
    }
}
