import Foundation

public enum GH7FocusControlSpace: Equatable, Sendable {
    case encoder
}

public enum GH7FocusEncoderScale {
    public static let travel: ClosedRange<Int32> = 500...3_200

    public static func isValid(_ position: Int32) -> Bool { (-32_768...32_767).contains(position) }

    public static func position(at fraction: Double) -> Int32 {
        interpolate(from: travel.lowerBound, to: travel.upperBound, progress: fraction)
    }

    public static func fraction(of position: Int32) -> Double { fraction(ofContinuousPosition: Double(position)) }

    public static func fraction(ofContinuousPosition position: Double) -> Double {
        unit((position - Double(travel.lowerBound)) / Double(travel.upperBound - travel.lowerBound))
    }

    fileprivate static func interpolate(from start: Int32, to end: Int32, progress: Double) -> Int32 {
        Int32((Double(start) + (Double(end) - Double(start)) * unit(progress)).rounded())
    }

    fileprivate static func unit(_ value: Double) -> Double { value.isNaN ? 0 : min(1, max(0, value)) }
}

public enum GH7FocusBookmarkSlot: String, CaseIterable, Hashable, Sendable {
    case a = "A", b = "B", c = "C", d = "D", e = "E"
}

public enum GH7FocusRackDuration {
    public static let presets: [Double] = [3, 5, 8, 12]
}

public enum GH7FocusRackMode: Equatable, Sendable {
    case timed(Double)

    public static let defaultMode: Self = .timed(3)
    public static let presets: [Self] = GH7FocusRackDuration.presets.map(Self.timed)

    public var duration: Double {
        switch self {
        case .timed(let duration): return duration
        }
    }

    public var title: String { duration.formatted() + "s" }
}

public enum GH7AppleFluidFocusCurve {
    public struct Sample: Equatable, Sendable {
        public let progress: Double
        public let velocity: Double
    }

    // Horner coefficients for the time axis of cubic-bezier(0.28, 0, 0.10, 1).
    private static let x1 = 0.28
    private static let x2 = 0.10
    private static let a = 1 - 3 * x2 + 3 * x1
    private static let b = 3 * x2 - 6 * x1
    private static let c = 3 * x1

    public static func sample(at time: Double) -> Sample {
        let t = GH7FocusEncoderScale.unit(time)
        if t == 0 || t == 1 { return Sample(progress: t, velocity: 0) }

        var u = t
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<40 {
            let error = ((a * u + b) * u + c) * u - t
            if abs(error) <= 1e-12 { break }
            if error > 0 { upper = u }
            else { lower = u }
            let candidate = u - error / timeDerivative(at: u)
            u = candidate > lower && candidate < upper ? candidate : (lower + upper) / 2
        }

        return Sample(progress: u * u * (3 - 2 * u),
                      velocity: 6 * u * (1 - u) / timeDerivative(at: u))
    }

    private static func timeDerivative(at u: Double) -> Double { (3 * a * u + 2 * b) * u + c }
}

public struct GH7CinemaFocusPreferences {
    private static let modeKey = "gh7CinemaFocusRackMode"
    private static let drawerKey = "gh7CinemaFocusRackDrawerExpanded"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var rackMode: GH7FocusRackMode {
        get {
            guard defaults.object(forKey: Self.modeKey) != nil else { return .defaultMode }
            let duration = defaults.string(forKey: Self.modeKey).flatMap(Double.init)
            if let mode = GH7FocusRackMode.presets.first(where: { $0.duration == duration }) { return mode }
            // Retire the legacy "slow"/"servo" values and normalize invalid preferences.
            let fallback = GH7FocusRackMode.defaultMode
            defaults.set(String(fallback.duration), forKey: Self.modeKey)
            return fallback
        }
        nonmutating set {
            let mode = GH7FocusRackMode.presets.contains(newValue) ? newValue : .defaultMode
            defaults.set(String(mode.duration), forKey: Self.modeKey)
        }
    }

    public var rackDrawerExpanded: Bool {
        get { defaults.object(forKey: Self.drawerKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.drawerKey) }
    }
}

public struct GH7FocusPositionSync: Equatable, Sendable {
    public let target: Int32
    public let endsAt: Double

    fileprivate init(target: Int32, beganAt: Double) {
        self.target = target
        endsAt = beganAt + 0.5
    }
}

public struct GH7ActiveFocusRack: Equatable, Sendable {
    public let start: Int32
    public let target: Int32
    public let beganAt: Double
    public let duration: Double

    public func progress(at now: Double) -> Double {
        if now >= beganAt + duration { return 1 }
        return GH7FocusEncoderScale.unit((now - beganAt) / duration)
    }

    /// The wheel and the command scheduler sample the same path; only the wire target is quantized.
    public func sample(at now: Double) -> (position: Double, ticksPerSecond: Double) {
        let curve = GH7AppleFluidFocusCurve.sample(at: progress(at: now))
        let span = Double(target) - Double(start)
        return (Double(start) + span * curve.progress, abs(span) * curve.velocity / duration)
    }
}

public struct GH7CinemaFocusState: Equatable, Sendable {
    public let controlSpace: GH7FocusControlSpace = .encoder
    public internal(set) var currentPosition: Int32?
    public internal(set) var bookmarks: [GH7FocusBookmarkSlot: Int32]
    public internal(set) var visibleBookmarkCount: Int
    public internal(set) var rackTargetSlot: GH7FocusBookmarkSlot?
    public internal(set) var activeRack: GH7ActiveFocusRack?
    public internal(set) var positionSync: GH7FocusPositionSync?
    public internal(set) var rackMode: GH7FocusRackMode
    public internal(set) var rackDrawerExpanded: Bool
    public internal(set) var isManualFocusMode: Bool

    public var isRacking: Bool { activeRack != nil || positionSync != nil }

    public var visibleBookmarkSlots: [GH7FocusBookmarkSlot] {
        Array(GH7FocusBookmarkSlot.allCases.prefix(visibleBookmarkCount))
    }

    public var canAddBookmarkSlot: Bool { visibleBookmarkCount < GH7FocusBookmarkSlot.allCases.count }
    public var canRemoveLastBookmarkSlot: Bool { visibleBookmarkCount > 2 }

    public init(currentPosition: Int32? = nil, bookmarks: [GH7FocusBookmarkSlot: Int32] = [:],
                isManualFocusMode: Bool = false, rackMode: GH7FocusRackMode = .defaultMode,
                rackDrawerExpanded: Bool = true, visibleBookmarkCount: Int = 2) {
        self.currentPosition = currentPosition
        let count = min(GH7FocusBookmarkSlot.allCases.count, max(2, visibleBookmarkCount))
        self.visibleBookmarkCount = count
        let visible = GH7FocusBookmarkSlot.allCases.prefix(count)
        self.bookmarks = bookmarks.filter { visible.contains($0.key) }
        self.rackMode = GH7FocusRackMode.presets.contains(rackMode) ? rackMode : .defaultMode
        self.rackDrawerExpanded = rackDrawerExpanded
        self.isManualFocusMode = isManualFocusMode
    }
}

public struct GH7CinemaFocusScheduler: Sendable {
    public struct Command: Equatable, Sendable {
        public let target: Int32
        public let speed: UInt32
    }

    private enum Pending: Sendable {
        case scrub(Int32)
        case sync(Int32)
    }

    public static let minInterval = 0.016
    public private(set) var state: GH7CinemaFocusState
    public var currentPosition: Int32? { state.currentPosition }
    private var pending: Pending?
    private var lastSubmission = -Double.infinity
    private var nextSample = -Double.infinity
    private var filteredPosition: Double?
    private var lastFilterAt: Double?
    private var syncAccepted = false

    public init(rackMode: GH7FocusRackMode = .defaultMode, rackDrawerExpanded: Bool = true) {
        state = GH7CinemaFocusState(rackMode: rackMode, rackDrawerExpanded: rackDrawerExpanded)
    }

    public mutating func setManualFocusMode(_ manual: Bool) {
        guard state.isManualFocusMode != manual else { return }
        state.isManualFocusMode = manual
        if !manual { invalidatePosition() }
    }

    public mutating func confirm(_ position: Int32) {
        guard GH7FocusEncoderScale.travel.contains(position) else { return }
        if let sync = state.positionSync {
            if sync.target == position { syncAccepted = true }
            return
        }
        state.currentPosition = position
        if state.activeRack?.target == position {
            state.activeRack = nil
            state.rackTargetSlot = nil
        }
    }

    @discardableResult public mutating func advanceCompletion(at now: Double) -> Bool {
        guard syncAccepted, let sync = state.positionSync, now >= sync.endsAt else { return false }
        state.currentPosition = sync.target
        state.positionSync = nil
        state.rackTargetSlot = nil
        syncAccepted = false
        return true
    }

    public mutating func invalidatePosition() {
        cancelActiveMotion()
        state.currentPosition = nil
    }

    public mutating func setBookmark(_ slot: GH7FocusBookmarkSlot) {
        guard state.visibleBookmarkSlots.contains(slot), let currentPosition else { return }
        state.bookmarks[slot] = currentPosition
    }

    public mutating func clearBookmark(_ slot: GH7FocusBookmarkSlot) {
        guard state.visibleBookmarkSlots.contains(slot), state.bookmarks[slot] != nil else { return }
        if state.rackTargetSlot == slot { cancelActiveMotion() }
        state.bookmarks.removeValue(forKey: slot)
    }

    public mutating func addBookmarkSlot() {
        if state.canAddBookmarkSlot { state.visibleBookmarkCount += 1 }
    }

    public mutating func removeLastBookmarkSlot() {
        guard state.canRemoveLastBookmarkSlot, let slot = state.visibleBookmarkSlots.last else { return }
        clearBookmark(slot)
        state.visibleBookmarkCount -= 1
    }

    public mutating func setRackDrawerExpanded(_ expanded: Bool) { state.rackDrawerExpanded = expanded }

    public mutating func setRackMode(_ mode: GH7FocusRackMode) {
        guard GH7FocusRackMode.presets.contains(mode) else { return }
        state.rackMode = mode
    }

    public mutating func scheduleScrub(to position: Int32, at now: Double) {
        guard now.isFinite, GH7FocusEncoderScale.travel.contains(position), !state.isRacking else { return }
        state.rackTargetSlot = nil
        if case .scrub = pending {
            pending = .scrub(position)
        } else {
            pending = .scrub(position)
            nextSample = now
        }
    }

    public mutating func startRack(to target: Int32, at now: Double) {
        startRack(to: target, slot: nil, at: now)
    }

    public mutating func startRack(to slot: GH7FocusBookmarkSlot, at now: Double) {
        guard let target = state.bookmarks[slot] else { return }
        startRack(to: target, slot: slot, at: now)
    }

    private mutating func startRack(to target: Int32, slot: GH7FocusBookmarkSlot?, at now: Double) {
        guard now.isFinite, GH7FocusEncoderScale.travel.contains(target), !state.isRacking else { return }
        cancelActiveMotion()
        guard currentPosition != target else { return }
        state.rackTargetSlot = slot
        if let start = currentPosition {
            state.activeRack = GH7ActiveFocusRack(start: start, target: target, beganAt: now,
                                                 duration: state.rackMode.duration)
        } else {
            pending = .sync(target)
        }
        nextSample = now
    }

    /// A running rack may still be moving after its PTP write has returned.
    @discardableResult public mutating func cancelActiveMotion() -> Bool {
        let stopMotor = state.isRacking
        if stopMotor { state.currentPosition = nil }
        pending = nil
        state.activeRack = nil
        state.positionSync = nil
        state.rackTargetSlot = nil
        syncAccepted = false
        nextSample = -Double.infinity
        filteredPosition = nil
        lastFilterAt = nil
        return stopMotor
    }

    public func nextWakeup(at now: Double) -> Double? {
        if let sync = state.positionSync {
            return syncAccepted ? max(now, sync.endsAt) : nil
        }
        guard state.activeRack != nil || pending != nil else { return nil }
        let desired = state.activeRack.map { min(nextSample, $0.beganAt + $0.duration) } ?? nextSample
        return max(now, desired, lastSubmission + Self.minInterval)
    }

    public mutating func nextCommand(at now: Double) -> Command? {
        guard now.isFinite, state.positionSync == nil, let wake = nextWakeup(at: now), now >= wake else { return nil }
        let command: Command
        if let rack = state.activeRack {
            nextSample = now + Self.minInterval
            let time = rack.progress(at: now)
            let sample = rack.sample(at: now)
            let position = Int32(sample.position.rounded())
            guard position != currentPosition, time == 1 || position != rack.target else { return nil }
            command = Command(target: position, speed: Self.motorSpeed(ticksPerSecond: sample.ticksPerSecond))
        } else {
            switch pending {
            case .scrub(let target):
                let sample = sampleScrub(target: target, at: now)
                if sample == target {
                    pending = nil
                    filteredPosition = nil
                    lastFilterAt = nil
                }
                guard sample != currentPosition else { return nil }
                command = Command(target: sample, speed: 2)
            case .sync(let target):
                pending = nil
                state.positionSync = GH7FocusPositionSync(target: target, beganAt: now)
                command = Command(target: target, speed: 1)
            case nil: return nil
            }
        }
        lastSubmission = now
        return command
    }

    static func motorSpeed(ticksPerSecond: Double) -> UInt32 {
        switch ticksPerSecond {
        case ...850: return 1
        case ...1_500: return 2
        case ...2_400: return 3
        default: return 5
        }
    }

    private mutating func sampleScrub(target: Int32, at now: Double) -> Int32 {
        guard let currentPosition else { return target }
        let previous = filteredPosition ?? Double(currentPosition)
        let elapsed = lastFilterAt.map { now - $0 } ?? Self.minInterval
        let alpha = 1 - exp(-elapsed / 0.055)
        let next = previous + (Double(target) - previous) * alpha
        filteredPosition = next
        lastFilterAt = now
        nextSample = now + Self.minInterval
        let value = Int32(next.rounded())
        return abs(value - target) <= 1 ? target : value
    }
}
