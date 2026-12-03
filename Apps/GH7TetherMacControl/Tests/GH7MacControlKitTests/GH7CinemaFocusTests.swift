import GH7TetherCore
import XCTest
@testable import GH7MacControlKit

final class GH7CinemaFocusTests: XCTestCase {
    func testFocusWireFixturesValidateLittleEndianAndBoundaries() throws {
        let absolute = try GH7ControlCommandBuilder.focusDirectPosition(600)
        XCTAssertEqual(absolute.opcode, 0x9416)
        XCTAssertEqual(absolute.parameters, [0x03010031])
        XCTAssertEqual(absolute.outData, Data([0x31, 0, 1, 3, 4, 0, 0, 0, 0x58, 2, 0, 0]))
        XCTAssertThrowsError(try GH7ControlCommandBuilder.focusDirectPosition(0))
        XCTAssertThrowsError(try GH7ControlCommandBuilder.focusDirectPosition(65_536))
        XCTAssertNoThrow(try GH7ControlCommandBuilder.focusDirectPosition(65_535))
        let cases: [(Int32, UInt32, [UInt8])] = [
            (0, 1, [0, 0, 0, 0]),
            (-15, 2, [0xf1, 0xff, 0xff, 0xff]),
            (1_850, 5, [0x3a, 0x07, 0, 0]),
            (2_450, 20, [0x92, 0x09, 0, 0])
        ]
        for (position, speed, bytes) in cases {
            let recipe = try GH7ControlCommandBuilder.focusEncoderPosition(position, speed: speed)
            XCTAssertEqual(recipe.opcode, 0x9416)
            XCTAssertEqual(recipe.parameters, [0x03010032])
            XCTAssertEqual(recipe.outData, Data([0x32, 0, 1, 3, 8, 0, 0, 0] + bytes + [UInt8(speed), 0, 0, 0]))
        }
        XCTAssertNoThrow(try GH7ControlCommandBuilder.focusEncoderPosition(-32_768, speed: 0))
        XCTAssertNoThrow(try GH7ControlCommandBuilder.focusEncoderPosition(32_767, speed: 300))
        XCTAssertThrowsError(try GH7ControlCommandBuilder.focusEncoderPosition(-32_769))
        XCTAssertThrowsError(try GH7ControlCommandBuilder.focusEncoderPosition(32_768))
        XCTAssertThrowsError(try GH7ControlCommandBuilder.focusEncoderPosition(0, speed: 301))
    }

    func testFixedEncoderScaleRoundTripsAndClampsEndpoints() {
        XCTAssertEqual(GH7FocusEncoderScale.travel, 500...3_200)
        XCTAssertEqual(GH7FocusEncoderScale.position(at: -1), 500)
        XCTAssertEqual(GH7FocusEncoderScale.position(at: 0.5), 1_850)
        XCTAssertEqual(GH7FocusEncoderScale.position(at: 2), 3_200)
        XCTAssertEqual(GH7FocusEncoderScale.fraction(of: 1_420), 0.341, accuracy: 0.0005)
        for position in GH7FocusEncoderScale.travel {
            XCTAssertEqual(GH7FocusEncoderScale.position(at: GH7FocusEncoderScale.fraction(of: position)), position)
        }
    }

    func testScrubCoalescesAndConvergesAtSpeedTwoWithoutInventingAPosition() {
        var focus = GH7CinemaFocusScheduler()
        XCTAssertEqual(GH7CinemaFocusScheduler.minInterval, 0.016)
        focus.scheduleScrub(to: 400, at: 0)
        XCTAssertNil(focus.nextCommand(at: 0))
        for index in 0..<100 { focus.scheduleScrub(to: Int32(500 + index), at: Double(index) / 1_000) }
        XCTAssertNil(focus.currentPosition)
        XCTAssertEqual(focus.nextCommand(at: 0.1), .init(target: 599, speed: 2))
        XCTAssertNil(focus.currentPosition)
        focus.confirm(599)
        focus.scheduleScrub(to: 800, at: 0.103)
        focus.scheduleScrub(to: 1_100, at: 0.105)
        XCTAssertNil(focus.nextCommand(at: 0.115))
        var samples: [Int32] = []
        for index in 0...100 {
            if let command = focus.nextCommand(at: 0.116 + 0.017 * Double(index)) {
                XCTAssertEqual(command.speed, 2)
                samples.append(command.target)
                focus.confirm(command.target)
            }
        }
        let first = Int32((599 + 501 * (1 - exp(-0.016 / 0.055))).rounded())
        XCTAssertEqual(samples.first, first)
        XCTAssertGreaterThan(samples.count, 5)
        XCTAssertEqual(samples, samples.sorted())
        XCTAssertEqual(samples.last, 1_100)
        XCTAssertNil(focus.nextWakeup(at: 2))
    }

    func testAppleFluidCurveMatchesBezierParameterizationAndSlope() {
        for i in 0...1_000 {
            let u = Double(i) / 1_000
            let k = 1 - u
            let time = 3 * k * k * u * 0.28 + 3 * k * u * u * 0.10 + u * u * u
            let progress = 3 * k * u * u + u * u * u
            let dx = 3 * (k * k * 0.28 + 2 * k * u * (0.10 - 0.28) + u * u * (1 - 0.10))
            let sample = GH7AppleFluidFocusCurve.sample(at: time)
            XCTAssertEqual(sample.progress, progress, accuracy: 1e-9)
            XCTAssertEqual(sample.velocity, 6 * k * u / dx, accuracy: 1e-9)
        }
    }

    func testAppleFluidCurveIsStrictlyMonotoneAndSettlesWithoutOvershoot() throws {
        let samples = (0...1_000).map { GH7AppleFluidFocusCurve.sample(at: Double($0) / 1_000) }
        XCTAssertEqual(samples.first, .init(progress: 0, velocity: 0))
        XCTAssertEqual(samples.last, .init(progress: 1, velocity: 0))
        XCTAssertGreaterThan(samples[350].progress, 0.50)
        for (before, after) in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThan(after.progress, before.progress)
            XCTAssertLessThanOrEqual(after.progress, 1)
            XCTAssertGreaterThanOrEqual(after.velocity, 0)
        }
        for i in 350..<1_000 {
            XCTAssertGreaterThan(samples[i].velocity, samples[i + 1].velocity)
        }
        let peak = try XCTUnwrap(samples.indices.max(by: { samples[$0].velocity < samples[$1].velocity }))
        XCTAssertEqual(Double(peak) / 1_000, 0.195, accuracy: 0.002)
    }

    func testMotorSpeedThresholdsUseInclusiveUpperBounds() {
        let thresholds: [(Double, UInt32)] = [(0, 1), (850, 1), (850.01, 2), (1_500, 2),
                                              (1_500.01, 3), (2_400, 3), (2_400.01, 5)]
        for (ticksPerSecond, speed) in thresholds {
            XCTAssertEqual(GH7CinemaFocusScheduler.motorSpeed(ticksPerSecond: ticksPerSecond), speed)
        }
    }

    func testUnknownPositionSendsOneSyncCommandAndRequiresAcknowledgement() throws {
        var focus = GH7CinemaFocusScheduler(rackMode: .timed(12))
        focus.startRack(to: 500, at: 0)
        XCTAssertEqual(focus.nextCommand(at: 0), .init(target: 500, speed: 1))
        let sync = try XCTUnwrap(focus.state.positionSync)
        XCTAssertFalse(focus.advanceCompletion(at: sync.endsAt))
        XCTAssertNil(focus.currentPosition)
        focus.confirm(500)
        XCTAssertFalse(focus.advanceCompletion(at: sync.endsAt - 0.001))
        XCTAssertNil(focus.nextCommand(at: sync.endsAt))
        XCTAssertTrue(focus.advanceCompletion(at: sync.endsAt))
        XCTAssertEqual(focus.currentPosition, 500)
        XCTAssertFalse(focus.state.isRacking)
        XCTAssertNil(focus.nextCommand(at: 1))
        XCTAssertEqual(focus.state.rackMode, .timed(12))
    }

    func testTimedRackAndPositionSyncInvalidatePositionOnStop() {
        for start: Int32? in [nil, 600] {
            var focus = GH7CinemaFocusScheduler()
            if let start {
                focus.confirm(start)
                focus.setBookmark(.a)
            }
            focus.startRack(to: 2_500, at: 0)
            XCTAssertNotNil(focus.nextCommand(at: 0.1))
            XCTAssertTrue(focus.cancelActiveMotion())
            XCTAssertFalse(focus.state.isRacking)
            XCTAssertNil(focus.currentPosition)
            XCTAssertNil(focus.nextCommand(at: 4))
            XCTAssertEqual(focus.state.bookmarks[.a], start)
        }
    }

    func testTimedPresetsAdaptMotorSpeedAndLandExactlyInBothDirections() throws {
        XCTAssertEqual(GH7FocusRackMode.presets, [.timed(3), .timed(5), .timed(8), .timed(12)])
        let speedSets: [Double: Set<UInt32>] = [3: [1, 2, 3, 5], 5: [1, 2, 3], 8: [1, 2], 12: [1]]
        for duration in GH7FocusRackDuration.presets {
            for (start, target) in [(Int32(500), Int32(3_200)), (3_200, 500)] {
                let sent = try rackCommands(from: start, to: target, duration: duration)
                XCTAssertEqual(Set(sent.map { $0.command.speed }), speedSets[duration])
                XCTAssertEqual(sent.first?.command.speed, 1)
                XCTAssertEqual(sent.last?.command, .init(target: target, speed: 1))
                XCTAssertTrue(sent.filter { $0.time >= duration / 2 }.allSatisfy { $0.command.speed == 1 })
                XCTAssertGreaterThan(sent.count, Int(duration * 36))
            }
        }
    }

    func testEightAndTwelveSecondRacksAt1900TicksStayAtSpeedOne() throws {
        for duration in [8.0, 12] {
            let sent = try rackCommands(from: 600, to: 2_500, duration: duration)
            XCTAssertEqual(Set(sent.map { $0.command.speed }), [1])
            XCTAssertEqual(sent.last?.command.target, 2_500)
        }
    }

    private func rackCommands(from start: Int32, to target: Int32, duration: Double) throws
        -> [(time: Double, command: GH7CinemaFocusScheduler.Command)] {
        var focus = GH7CinemaFocusScheduler(rackMode: .timed(duration))
        focus.confirm(start)
        focus.startRack(to: target, at: 0)
        var sent: [(time: Double, command: GH7CinemaFocusScheduler.Command)] = []
        for i in 0...Int(duration * 60) {
            let time = Double(i) / 60
            guard let command = focus.nextCommand(at: time) else { continue }
            if let previous = sent.last {
                XCTAssertGreaterThanOrEqual(time - previous.time, 0.016 - 1e-9)
                if start < target { XCTAssertGreaterThan(command.target, previous.command.target) }
                else { XCTAssertLessThan(command.target, previous.command.target) }
            }
            let progress = GH7AppleFluidFocusCurve.sample(at: time / duration).progress
            XCTAssertEqual(command.target, Int32((Double(start) + Double(target - start) * progress).rounded()))
            if command.target == target {
                XCTAssertEqual(time, duration)
                XCTAssertNotNil(focus.state.activeRack)
                XCTAssertNotEqual(focus.currentPosition, target)
            }
            sent.append((time, command))
            focus.confirm(command.target)
        }
        XCTAssertEqual(focus.currentPosition, target)
        XCTAssertFalse(focus.state.isRacking)
        XCTAssertNil(focus.nextCommand(at: duration + 0.1))
        return sent
    }

    func testBookmarkSlotsExpandFromABToFiveAndRejectHiddenWrites() {
        var focus = GH7CinemaFocusScheduler()
        let slots = GH7FocusBookmarkSlot.allCases
        XCTAssertEqual(focus.state.visibleBookmarkCount, 2)
        XCTAssertEqual(focus.state.visibleBookmarkSlots, [.a, .b])
        XCTAssertTrue(focus.state.canAddBookmarkSlot)
        XCTAssertFalse(focus.state.canRemoveLastBookmarkSlot)

        focus.confirm(1_250)
        focus.setBookmark(.c)
        XCTAssertNil(focus.state.bookmarks[.c])
        for count in 3...5 {
            focus.addBookmarkSlot()
            XCTAssertEqual(focus.state.visibleBookmarkCount, count)
            XCTAssertEqual(focus.state.visibleBookmarkSlots, Array(slots.prefix(count)))
        }
        focus.addBookmarkSlot()
        XCTAssertEqual(focus.state.visibleBookmarkCount, 5)
        XCTAssertFalse(focus.state.canAddBookmarkSlot)

        XCTAssertEqual(GH7CinemaFocusState(visibleBookmarkCount: -1).visibleBookmarkCount, 2)
        let outOfBounds = GH7CinemaFocusState(bookmarks: [.e: 1_500], visibleBookmarkCount: 8)
        XCTAssertEqual(outOfBounds.visibleBookmarkCount, 5)
        XCTAssertEqual(outOfBounds.bookmarks[.e], 1_500)
        XCTAssertTrue(GH7CinemaFocusState(bookmarks: [.e: 1_500]).bookmarks.isEmpty)
    }

    func testAllFiveBookmarksRackBetweenEveryPairOnTheSharedFluidCurve() throws {
        var focus = GH7CinemaFocusScheduler()
        for _ in 0..<3 { focus.addBookmarkSlot() }
        let slots = GH7FocusBookmarkSlot.allCases
        let points: [GH7FocusBookmarkSlot: Int32] = [.a: 600, .b: 890, .c: 1_400, .d: 2_500, .e: 3_200]
        for slot in slots {
            focus.confirm(try XCTUnwrap(points[slot]))
            focus.setBookmark(slot)
        }
        XCTAssertEqual(focus.state.bookmarks, points)

        var startTime = 0.0
        for preset in GH7FocusRackMode.presets {
            focus.setRackMode(preset)
            for source in slots {
                for target in slots where target != source {
                    let from = try XCTUnwrap(points[source])
                    let to = try XCTUnwrap(points[target])
                    focus.confirm(from)
                    focus.startRack(to: target, at: startTime)
                    let rack = try XCTUnwrap(focus.state.activeRack)
                    XCTAssertEqual(focus.state.rackTargetSlot, target)
                    XCTAssertEqual(rack.start, from)
                    XCTAssertEqual(rack.target, to)
                    XCTAssertEqual(rack.duration, preset.duration)
                    XCTAssertEqual(rack.sample(at: startTime).position, Double(from))
                    XCTAssertEqual(rack.sample(at: startTime + rack.duration).position, Double(to))
                    let earlyTime = startTime + rack.duration * 0.35
                    let earlyFraction = (rack.sample(at: earlyTime).position - Double(from)) / Double(to - from)
                    XCTAssertGreaterThan(earlyFraction, 0.5)

                    var last: GH7CinemaFocusScheduler.Command?
                    for frame in 0...Int(rack.duration * 60) {
                        let time = startTime + Double(frame) / 60
                        guard let command = focus.nextCommand(at: time) else { continue }
                        let sampled = rack.sample(at: time)
                        XCTAssertEqual(command.target, Int32(sampled.position.rounded()))
                        XCTAssertEqual(command.speed, GH7CinemaFocusScheduler.motorSpeed(ticksPerSecond: sampled.ticksPerSecond))
                        focus.confirm(command.target)
                        last = command
                    }
                    XCTAssertEqual(last, .init(target: to, speed: 1))
                    XCTAssertEqual(focus.currentPosition, to)
                    XCTAssertFalse(focus.state.isRacking)
                    XCTAssertNil(focus.state.rackTargetSlot)
                    startTime += rack.duration + 1
                }
            }
        }
    }

    func testRemovingExtensionsClearsTheirBookmarksAndKeepsAB() {
        var focus = GH7CinemaFocusScheduler()
        for _ in 0..<3 { focus.addBookmarkSlot() }
        for (index, slot) in GH7FocusBookmarkSlot.allCases.enumerated() {
            focus.confirm(Int32(1_000 + index * 250))
            focus.setBookmark(slot)
        }
        focus.startRack(to: .b, at: 0)
        focus.removeLastBookmarkSlot()
        XCTAssertNil(focus.state.bookmarks[.e])
        XCTAssertEqual(focus.state.rackTargetSlot, .b)
        XCTAssertTrue(focus.state.isRacking)
        focus.cancelActiveMotion()

        for slot: GH7FocusBookmarkSlot in [.d, .c] {
            focus.removeLastBookmarkSlot()
            XCTAssertNil(focus.state.bookmarks[slot])
        }
        focus.removeLastBookmarkSlot()
        XCTAssertEqual(focus.state.visibleBookmarkCount, 2)
        XCTAssertEqual(focus.state.bookmarks, [.a: 1_000, .b: 1_250])
        focus.addBookmarkSlot()
        XCTAssertNil(focus.state.bookmarks[.c])
    }

    func testRemovalOfCurrentTargetCancelsTimedRackAndQueuedSync() {
        for knownStart in [true, false] {
            var focus = GH7CinemaFocusScheduler()
            focus.addBookmarkSlot()
            focus.confirm(2_700)
            focus.setBookmark(.c)
            if knownStart { focus.confirm(1_500) }
            else { focus.invalidatePosition() }

            focus.startRack(to: .c, at: 0)
            if knownStart { XCTAssertNotNil(focus.nextCommand(at: 0.1)) }
            XCTAssertEqual(focus.state.rackTargetSlot, .c)
            focus.removeLastBookmarkSlot()
            XCTAssertNil(focus.state.rackTargetSlot)
            XCTAssertNil(focus.currentPosition)
            XCTAssertNil(focus.state.bookmarks[.c])
            XCTAssertFalse(focus.state.isRacking)
            XCTAssertNil(focus.nextCommand(at: 4))
        }
    }

    func testPreferencesRoundTripAndMigrateLegacyModesToThreeSeconds() throws {
        let suite = "GH7CinemaFocusTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = GH7CinemaFocusPreferences(defaults: defaults)
        XCTAssertEqual(preferences.rackMode, .timed(3))
        XCTAssertTrue(preferences.rackDrawerExpanded)
        for (i, mode) in GH7FocusRackMode.presets.enumerated() {
            preferences.rackMode = mode
            preferences.rackDrawerExpanded = i.isMultiple(of: 2)
            let reader = GH7CinemaFocusPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            XCTAssertEqual(reader.rackMode, mode)
            XCTAssertEqual(reader.rackDrawerExpanded, i.isMultiple(of: 2))
        }
        let modeKey = "gh7CinemaFocusRackMode"
        for invalid in ["slow", "servo", "0", "1.5", "fast", "nan"] {
            defaults.set(invalid, forKey: modeKey)
            XCTAssertEqual(preferences.rackMode, .timed(3))
            XCTAssertEqual(defaults.string(forKey: modeKey), "3.0")
        }
        preferences.rackMode = .timed(20)
        XCTAssertEqual(preferences.rackMode, .timed(3))
        defaults.set("not a bool", forKey: "gh7CinemaFocusRackDrawerExpanded")
        XCTAssertTrue(preferences.rackDrawerExpanded)
    }
}
