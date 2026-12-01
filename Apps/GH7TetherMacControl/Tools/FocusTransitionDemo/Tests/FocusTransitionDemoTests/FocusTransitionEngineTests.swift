import Foundation
@testable import FocusDemoCore
import Testing

@MainActor
struct FocusTransitionEngineTests {
    @Test(arguments: [true, false])
    func learnsBothLensPolarities(farIncreases: Bool) async {
        let lens = Lens(farIncreases: farIncreases)
        let engine = lens.engine()
        let result = await run(engine, lens, target: 240)
        #expect(result.outcome == .reached)
        #expect(result.stopConfirmed)
        #expect(lens.drives.first?.command == .farSlow)
        #expect(lens.drives.contains { $0.command == (farIncreases ? .farSlow : .nearSlow) })
        #expect(lens.events.last(where: { $0.drive != nil })?.drive == .stop)
        #expect(abs(result.error ?? 999) <= 3)
    }

    @Test func probesNearWhenFarStartsAtTheLimit() async {
        let lens = Lens(position: 100, upper: 100)
        let result = await run(lens.engine(), lens, target: 48)
        #expect(result.outcome == .reached)
        #expect(lens.drives.prefix(3).map(\.command) == [.farSlow, .stop, .nearSlow])
    }

    @Test func reversesIfLearnedPolarityNoLongerMatches() async {
        let lens = Lens()
        let engine = lens.engine()
        let first = await run(engine, lens, target: 250)
        #expect(first.outcome == .reached)
        lens.farIncreases = false
        lens.drives = []
        let result = await run(engine, lens, target: 280)
        #expect(result.outcome == .reached)
        #expect(lens.drives.prefix(3).map(\.command) == [.farSlow, .stop, .nearSlow])
    }

    @Test(arguments: FocusSpeed.allCases)
    func reachesToleranceAndStopsWithFramesDuringEachStrategy(speed: FocusSpeed) async {
        let lens = Lens()
        let result = await run(lens.engine(), lens, target: 421, speed: speed)
        #expect(result.outcome == .reached)
        #expect(abs(result.error ?? 999) <= 3)
        #expect(result.stopConfirmed)
        #expect(lens.drives.last?.command == .stop)
        #expect(lens.events.filter { $0 == .frame }.count > 3)
        #expect(lens.events.windowsContainFocusFrameFocus)
        if let firstArrival = lens.events.firstIndex(where: { event in
            if case .read(let value) = event { return abs(value - result.target) <= 3 }
            return false
        }) {
            #expect(lens.events.dropFirst(firstArrival + 1).first == .drive(.stop))
        }
        let driving = lens.drives.filter { $0.command != .stop }.map(\.command)
        switch speed {
        case .slow:
            #expect(driving.allSatisfy { !$0.isFast })
            #expect(lens.drives.filter { $0.command == .stop }.count > 4)
        case .medium:
            #expect(driving.allSatisfy { !$0.isFast })
            #expect(driving.count <= 4)
        case .fast:
            #expect(driving.contains(.farFast))
            #expect(driving.last == .farSlow)
        }
    }

    @Test func stopsAtLimitAfterSixIdenticalSamplesAnd350ms() async {
        let lens = Lens(upper: 145)
        let result = await run(lens.engine(), lens, target: 240)
        #expect(result.outcome == .stalled)
        #expect(result.stopConfirmed)
        #expect(result.landing == 145)
        guard let first = result.samples.first(where: { $0.focusBar == 145 }),
              let stop = lens.drives.last else {
            Issue.record("Expected limit samples and STOP")
            return
        }
        #expect(stop.command == .stop)
        #expect(stop.time - first.seconds >= 0.350)
        #expect(stop.time - first.seconds < 0.45)
        #expect(result.samples.filter { $0.focusBar == 145 && $0.seconds <= stop.time }.count >= 6)
    }

    @Test func stopsAtTwelveSecondsEvenWhileLensKeepsMoving() async {
        let lens = Lens(slowRate: 9)
        let result = await run(lens.engine(), lens, target: 9999)
        #expect(result.outcome == .timedOut)
        #expect(result.stopConfirmed)
        let stop = lens.drives.last
        #expect(stop?.command == .stop)
        #expect((stop?.time ?? 0) >= 12)
        #expect((stop?.time ?? 100) < 12.04)
        #expect(!lens.drives.contains { $0.time >= 12 && $0.command != .stop })
    }

    @Test func manualStopPreemptsNewCommandsAfterInFlightFrame() async {
        let lens = Lens()
        let engine = lens.engine()
        lens.onFrame = {
            if lens.time >= 0.20 { engine.requestStop() }
        }
        let result = await run(engine, lens, target: 800, speed: .fast)
        lens.onFrame = nil
        #expect(result.outcome == .stopped)
        #expect(result.stopConfirmed)
        #expect((lens.drives.last?.time ?? 2) < 0.24)
        #expect(lens.drives.last?.command == .stop)
        #expect(result.landing != nil)
    }

    @Test func rejectedStopIsVisibleEvenWhenPositionHasArrived() async {
        let lens = Lens()
        lens.rejectStop = true
        let result = await run(lens.engine(), lens, target: 100)
        #expect(result.outcome == .failed)
        #expect(!result.stopConfirmed)
        #expect(result.issue?.contains("STOP 未确认") == true)
        #expect(result.landing == nil)
    }

    @Test func repeatErrorStatisticsUsesSixConfirmedLandings() async {
        let lens = Lens(farIncreases: false)
        let engine = lens.engine()
        let setup = await run(engine, lens, target: 110)
        #expect(setup.outcome == .reached)
        var legs: [FocusResult] = []
        for target in [343, 110, 343, 110, 343, 110] {
            legs.append(await run(engine, lens, target: target))
        }
        let actual = legs.compactMap(\.error)
        let stats = RepeatStatistics(results: legs)
        #expect(legs.allSatisfy { $0.outcome == .reached && $0.stopConfirmed })
        #expect(stats?.count == 6)
        #expect(stats?.meanSignedError == Double(actual.reduce(0, +)) / 6)
        #expect(stats?.meanAbsoluteError == Double(actual.map(abs).reduce(0, +)) / 6)
        #expect(stats?.maximumAbsoluteError == actual.map(abs).max())

        let settings = FocusSettings(speed: .medium, pulseMilliseconds: 160, tolerance: 3)
        let samples = [9, -2, 3, 0, -1, 2].map { error in
            FocusResult(destination: "A", settings: settings, target: 100, landing: 100 + error,
                        seconds: 1, outcome: .reached, stopConfirmed: true, issue: nil, samples: [])
        }
        let stopped = FocusResult(destination: "B", settings: settings, target: 100, landing: 20,
                                  seconds: 1, outcome: .stopped, stopConfirmed: true, issue: nil, samples: [])
        #expect(RepeatStatistics(results: samples + [stopped])?.count == 6)
        #expect(RepeatStatistics(results: samples)?.meanSignedError == 11.0 / 6)
        #expect(RepeatStatistics(results: samples)?.meanAbsoluteError == 17.0 / 6)
        #expect(RepeatStatistics(results: samples)?.maximumAbsoluteError == 9)
        #expect(RepeatStatistics(results: [stopped]) == nil)
        let json = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(samples[0])) as? [String: Any]
        #expect(json?["errorTicks"] as? Int == 9)
    }

    private func run(_ engine: FocusTransitionEngine, _ lens: Lens, target: Int,
                     speed: FocusSpeed = .medium) async -> FocusResult {
        await engine.run(destination: "A", target: target,
                         settings: FocusSettings(speed: speed, pulseMilliseconds: 125, tolerance: 3), io: lens)
    }
}

@MainActor
private final class Lens: FocusIO {
    enum Event: Equatable {
        case drive(FocusDrive), frame, read(Int)

        var drive: FocusDrive? { if case .drive(let drive) = self { drive } else { nil } }
    }

    var time = 0.0
    var farIncreases: Bool
    var drives: [(time: Double, command: FocusDrive)] = []
    var events: [Event] = []
    var onFrame: (() -> Void)?
    var rejectStop = false

    private var position: Double
    private let upper: Double
    private let slowRate: Double
    private var current = FocusDrive.stop
    private var nextFrame = 0.0

    init(farIncreases: Bool = true, position: Double = 100, upper: Double = 10_000, slowRate: Double = 78) {
        self.position = position
        self.farIncreases = farIncreases
        self.upper = upper
        self.slowRate = slowRate
    }

    func engine() -> FocusTransitionEngine {
        FocusTransitionEngine(now: { self.time }, idle: { self.advance(0.008) })
    }

    func readFocus() async throws -> Int {
        advance(0.004)
        let value = Int(position.rounded())
        events.append(.read(value))
        return value
    }

    func drive(_ command: FocusDrive) async throws {
        drives.append((time, command))
        events.append(.drive(command))
        if command == .stop, rejectStop { throw CameraError.busy }
        current = command
        advance(0.004)
    }

    func pullFrameIfDue() async throws {
        guard time >= nextFrame else { return }
        nextFrame = time + 0.030
        events.append(.frame)
        advance(0.009)
        onFrame?()
    }

    private func advance(_ seconds: Double) {
        time += seconds
        if current != .stop {
            let sign = current.isFar == farIncreases ? 1.0 : -1.0
            position = min(upper, max(0, position + sign * slowRate * (current.isFast ? 5 : 1) * seconds))
        }
    }
}

private extension [Lens.Event] {
    var windowsContainFocusFrameFocus: Bool {
        let focusAndFrames = filter { $0.drive == nil }
        return focusAndFrames.drop(while: { $0 == .frame }).dropFirst()
            .drop(while: { $0 != .frame }).contains { if case .read = $0 { true } else { false } }
    }
}
