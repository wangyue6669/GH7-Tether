import CoreGraphics
import Foundation
import GH7MacControlKit
import XCTest
@testable import GH7ControlPresentation

@MainActor final class CinemaDemoTests: XCTestCase {
    func testLaunchFlagsAndDisconnectedMenuGate() {
        XCTAssertTrue(CinemaDemoLaunch.requested(arguments: ["app", "--demo"], environment: [:]))
        XCTAssertTrue(CinemaDemoLaunch.requested(arguments: ["app"], environment: ["GH7_CONTROL_DEMO": "1"]))
        XCTAssertFalse(CinemaDemoLaunch.requested(arguments: ["app", "--offline"], environment: ["GH7_CONTROL_DEMO": "0"]))
        XCTAssertFalse(CinemaDemoLaunch.requested(arguments: ["app", "--demo-preview"], environment: [:]))
        XCTAssertTrue(CinemaDemoLaunch.canToggle(phase: .disconnected, canExit: true, nearbyConnection: false))
        XCTAssertFalse(CinemaDemoLaunch.canToggle(phase: .disconnected, canExit: true, nearbyConnection: true))
        XCTAssertFalse(CinemaDemoLaunch.canToggle(phase: .disconnected, canExit: false, nearbyConnection: false))
        XCTAssertFalse(CinemaDemoLaunch.canToggle(phase: .streaming, canExit: false, nearbyConnection: false))
    }

    func testFixtureOffersMonitorCatalogMediaAndAIWithoutStartingRequests() async throws {
        let demo = try fixture()
        let control = demo.display
        XCTAssertTrue(control.streaming)
        XCTAssertEqual(control.model, "DC-GH7")
        XCTAssertEqual(control.frame?.width, 1280)
        XCTAssertEqual(control.frame?.height, 720)
        XCTAssertGreaterThan(control.body.batteryPercent ?? 0, 0)
        XCTAssertNotNil(demo.histogram)
        XCTAssertFalse(demo.objects.isEmpty)
        XCTAssertTrue(demo.objects.allSatisfy { $0.thumbnail != nil })
        XCTAssertEqual(control.recordingCatalog?.currentFormatCode, 3)
        XCTAssertEqual(control.recordingCatalog?.availableFormatCodes.sorted(), [2, 3, 6, 7])
        XCTAssertEqual(control.parameters[.shutterAngle], 18_000)
        XCTAssertEqual(control.parameters[.aperture], 28)
        XCTAssertEqual(control.parameters[.iso], 320)
        XCTAssertEqual(control.parameters[.colorTemperature], 5600)
        for key in GH7ControlParameter.allCases { XCTAssertGreaterThan(control.capabilities[key]?.choices.count ?? 0, 1) }
        XCTAssertNotNil(control.workflow?.cameraClock)
        XCTAssertEqual(demo.ai.result.items.map(\.index), [1, 2, 3])
        XCTAssertNotNil(demo.ai.ghostFrame)

        let assistant = AIAssistantController(showcase: demo.ai, diagnoseFrame: { _, _, _, _ in
            XCTFail("opening a cached demo must not send a diagnosis")
            return .init(items: [])
        }, renderPreview: { _, _ in
            XCTFail("opening a cached demo must not render")
            throw GH7AIError.unavailable
        }, canRenderPreview: { true })
        XCTAssertFalse(assistant.enabled)
        assistant.toggle(frame: demo.frame) { .init() }
        XCTAssertTrue(assistant.enabled)
        XCTAssertFalse(assistant.pending)
        assistant.selected = 3
        assistant.setGhostOpacity(1)
        XCTAssertEqual(assistant.selection?.index, 3)
        XCTAssertEqual(assistant.ghostPercentage, "100%")
        assistant.close()
        assistant.toggle(frame: demo.frame) { .init() }
        XCTAssertEqual(assistant.selection?.index, 3)
        XCTAssertEqual(assistant.ghostPercentage, "100%")
        XCTAssertEqual(GH7AIAudit.snapshot.requests, 0)
        XCTAssertEqual(GH7AIAudit.snapshot.keychainAccesses, 0)
    }

    func testDemoEditsAreLocalAndOfflineSessionFailsClosed() async throws {
        var demo = try fixture()
        let session = GH7MacControlSession.demoSession()
        let hardware = GH7MacControlSession.offlineCounters
        let network = GH7WirelessHub.offlineCounters
        demo.apply(.write(.iso, 400))
        XCTAssertEqual(demo.display.parameters[.iso], 400)
        demo.apply(.write(.iso, 400_000))
        XCTAssertEqual(demo.display.parameters[.iso], 400)
        demo.apply(.setRecordingFormat(6))
        XCTAssertEqual(demo.display.recordingCatalog?.currentFormatCode, 6)
        let choice = try XCTUnwrap(demo.display.recordingCatalog?.entries.last?.id)
        demo.apply(.setRecordingQuality(choice))
        XCTAssertEqual(demo.display.recordingCatalog?.currentQualityID, choice)
        demo.apply(.focusScrubPosition(1200))
        XCTAssertEqual(demo.display.cinemaFocus.currentPosition, 1200)
        demo.apply(.focusRack(.b), uptime: 20)
        XCTAssertNotNil(demo.display.cinemaFocus.activeRack)
        demo.finishRack(startedAt: 20)
        XCTAssertEqual(demo.display.cinemaFocus.currentPosition, 2_600)
        let now = Date(timeIntervalSince1970: 100)
        demo.apply(.record(true), now: now)
        demo.apply(.record(false), now: now.addingTimeInterval(4))
        XCTAssertEqual(demo.takes.first?.duration, 4)
        demo.apply(.opticalMagnifyStart(x: 500, y: 500))
        XCTAssertEqual(demo.display.frame?.width, 320)
        demo.apply(.opticalMagnifyEnd)
        XCTAssertEqual(demo.display.frame?.width, 1280)

        session.connect()
        let deadline = ContinuousClock.now + .seconds(2)
        while !session.canExit, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(session.canExit)
        XCTAssertNil(session.frame)
        XCTAssertNil(session.logURL)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.transportInstances, hardware.transportInstances)
        XCTAssertEqual(GH7MacControlSession.offlineCounters.hardwareRequests, hardware.hardwareRequests)
        let after = GH7WirelessHub.offlineCounters
        XCTAssertEqual(after.listenerStarts, network.listenerStarts)
        XCTAssertEqual(after.browserStarts, network.browserStarts)
        XCTAssertEqual(after.connectionStarts, network.connectionStarts)
    }

    private func fixture() throws -> CinemaDemo {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let formats = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: root.appendingPathComponent("App/RecordingFormatFixtures/gh7-15ar-wire.json")))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let frame = try XCTUnwrap(context.makeImage())
        return try CinemaDemo(sample: .empty, frame: frame, menuFrame: nil, ghost: frame, formats: formats)
    }
}
