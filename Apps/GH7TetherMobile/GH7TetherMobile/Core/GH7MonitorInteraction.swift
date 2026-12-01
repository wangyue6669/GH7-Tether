import Foundation

/// A hold consumes the press even when release arrives before the deadline task runs.
public struct GH7RailPress: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case toggle, openPanel }
    public static let chargeDelay: TimeInterval = 0.18
    public static let holdDuration: TimeInterval = 0.58
    public static var chargeDuration: TimeInterval { holdDuration - chargeDelay }
    private var started: TimeInterval?
    private var opened = false

    public init() {}
    public var isPressed: Bool { started != nil }

    public mutating func begin(at time: TimeInterval) {
        guard started == nil else { return }
        started = time
    }

    public func chargeProgress(at time: TimeInterval) -> Double {
        guard let started, time >= started + Self.chargeDelay else { return 0 }
        if time >= started + Self.holdDuration { return 1 }
        return (time - (started + Self.chargeDelay)) / Self.chargeDuration
    }

    public mutating func hold(at time: TimeInterval) -> Action? {
        guard let started, !opened, time >= started + Self.holdDuration else { return nil }
        opened = true
        return .openPanel
    }

    public mutating func release(at time: TimeInterval) -> Action? {
        guard let started else { return nil }
        defer { cancel() }
        guard !opened else { return nil }
        return time >= started + Self.holdDuration ? .openPanel : .toggle
    }

    public mutating func cancel() { self = Self() }
}

/// The meter follows rises immediately and falls at a fixed rate until it meets the input.
public struct GH7AudioMeterBallistics: Sendable {
    public static let segmentCount = 12
    public static let releaseRate = 1.2

    public struct Transition: Equatable, Sendable {
        public let from: Double
        public let to: Double
        public var duration: TimeInterval { (from - to) / GH7AudioMeterBallistics.releaseRate }
    }

    private var transition: Transition
    private var began: TimeInterval = 0

    public init(initialLevel: Double = 0) {
        let level = initialLevel.isFinite ? min(1, max(0, initialLevel)) : 0
        transition = Transition(from: level, to: level)
    }

    public func level(at time: TimeInterval) -> Double {
        max(transition.to, transition.from - max(0, time - began) * Self.releaseRate)
    }

    public mutating func receive(_ normalized: Double, at time: TimeInterval) -> Transition? {
        guard normalized.isFinite else { return nil }
        let input = min(1, max(0, normalized))
        guard input != transition.to else { return nil }
        transition = Transition(from: max(input, level(at: time)), to: input)
        began = time
        return transition
    }

    public static func normalized(level: Int, peak: Int, db: Int?, scale: Int) -> Double {
        let count = Double(max(1, scale))
        let dbLevel = validDecibels(level: level, peak: peak, db: db).map { max(0, (Double($0) + 48) / 48) } ?? 0
        return min(1, max(0, Double(level) / count, Double(peak) / count, dbLevel))
    }

    public static func validDecibels(level: Int, peak: Int, db: Int?) -> Int? {
        guard let db, (-96...0).contains(db), db != 0 || level != 0 || peak != 0 else { return nil }
        return db
    }

    public static func coverage(of segment: Int, level: Double) -> Double {
        min(1, max(0, level * Double(segmentCount) - Double(segment)))
    }
}

public enum GH7MonitorFeedback {
    public enum Notice {
        case quick, warning

        public var duration: TimeInterval {
            switch self {
            case .quick: return 1.5
            case .warning: return 3
            }
        }
    }

    public enum EscapeLayer: Equatable {
        case cameraMenu, magnification, bottomPanel, wireless

        public static func top(menu: Bool, magnified: Bool, panel: Bool, wireless: Bool) -> Self? {
            if menu { return .cameraMenu }
            if magnified { return .magnification }
            if panel { return .bottomPanel }
            return wireless ? .wireless : nil
        }
    }

    public static let manualFocusRequired = "无法电动拉焦：请先将机身对焦拨杆切至 MF"

    public static func toggledPanel<Panel: Equatable>(_ target: Panel, current: Panel?) -> Panel? {
        current == target ? nil : target
    }
}

/// Physical domains used to anchor a dial to a camera-reported value between legal settings.
public enum GH7DialValueDomain: Equatable, Sendable {
    case aperture, shutterSpeed, shutterAngle, iso, colorTemperature, exposureCompensation, discrete

    public init(parameterTag: UInt32) {
        switch parameterTag {
        case 0x02000041: self = .aperture
        case 0x02000031: self = .shutterSpeed
        case 0x02000034: self = .shutterAngle
        case 0x02000021: self = .iso
        case 0x02000052: self = .colorTemperature
        default: self = .discrete
        }
    }

    public func nearestIndex(to value: UInt32?, in choices: [UInt32]) -> Int? {
        guard let value else { return nil }
        if let exact = choices.firstIndex(of: value) { return exact }
        guard let target = physicalValue(value) else { return nil }
        var best: (index: Int, distance: Double)?
        for (index, raw) in choices.enumerated() {
            guard let physical = physicalValue(raw) else { continue }
            let distance = abs(physical - target)
            if let best, distance > best.distance ||
                (distance == best.distance && (self != .aperture || raw >= choices[best.index])) { continue }
            best = (index, distance)
        }
        return best?.index
    }

    public static func apertureOpening(value: UInt32?, choices: [UInt32]) -> Double {
        guard let value, (1..<0xfffe).contains(value) else { return 1 }
        var count = 0
        var below = 0
        var lower: UInt32?
        var upper: UInt32?
        for step in choices where (1..<0xfffe).contains(step) {
            count += 1
            if step < value {
                below += 1
                lower = max(lower ?? step, step)
            } else {
                upper = min(upper ?? step, step)
            }
        }
        guard count > 1, let lower else { return 1 }
        guard let upper else { return 0 }
        let fraction = Double(value - lower) / Double(upper - lower)
        return 1 - (Double(below - 1) + fraction) / Double(count - 1)
    }

    private func physicalValue(_ raw: UInt32) -> Double? {
        switch self {
        case .aperture: return (1..<0xfffe).contains(raw) ? Double(raw) : nil
        case .shutterSpeed:
            guard raw > 0, raw < UInt32.max - 1 else { return nil }
            let seconds = raw & 0x8000_0000 != 0 ? Double(raw & 0x7fff_ffff) / 1_000 : 1_000 / Double(raw)
            return seconds > 0 ? log(seconds) : nil
        case .shutterAngle: return (1...36_000).contains(raw) ? Double(raw) : nil
        case .iso: return (1..<(UInt32.max - 1)).contains(raw) ? Double(raw) : nil
        case .colorTemperature: return (2_500...10_000).contains(raw) ? Double(raw) : nil
        case .exposureCompensation:
            // EV values may arrive as sign-extended dwords or zero-extended words.
            if raw <= UInt16.max { return Double(Int16(bitPattern: UInt16(raw))) }
            return Double(Int32(bitPattern: raw))
        case .discrete: return nil
        }
    }
}

public struct GH7DialReadbackLease: Equatable, Sendable {
    public static let duration = 0.450
    public let value: UInt32
    public let deadline: Double

    public init(value: UInt32, at uptime: Double) {
        self.value = value
        self.deadline = uptime + Self.duration
    }

    public func permits(confirmed: UInt32?, at uptime: Double, acknowledge: Bool) -> Bool {
        uptime >= deadline || (acknowledge && confirmed == value)
    }
}

public enum GH7DialKinetics {
    public static func barrelFocus(delta: Double) -> (scale: Double, opacity: Double) {
        let focus = exp(-delta * delta * 2.6)
        return (0.70 + 0.30 * focus, max(0.16, 0.28 + 0.72 * focus))
    }

    public static func barrelEdgeOpacity(delta: Double) -> Double {
        let t = min(1, max(0, (abs(delta) - 2.4) / 0.6))
        return 1 - t * t * (3 - 2 * t)
    }

    /// Keep both the animated coast and the final detent within the allowed travel.
    public static func coastTravel(from origin: Double, projectedPoints: Double, pointsPerStop: Double,
                                  maximumStops: Double) -> Double? {
        let stops = projectedPoints / pointsPerStop
        guard origin.isFinite, stops.isFinite, abs(stops) >= 0.5 else { return nil }
        let desired = (origin + min(maximumStops, max(-maximumStops, stops))).rounded()
        let detent = min(floor(origin + maximumStops), max(ceil(origin - maximumStops), desired))
        return detent == origin ? nil : detent - origin
    }
}
