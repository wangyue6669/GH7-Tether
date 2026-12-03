import CoreGraphics
import Foundation
import GH7MacControlKit
import ImageIO
import XCTest
@testable import GH7ControlPresentation
@testable import GH7MenuRendering

final class CinemaStageTests: XCTestCase {
    func testStandbyEntranceStopsOnFullLockupAndSkipRemovesItImmediately() throws {
        var stage = CinemaStandbyState()
        stage.replay(at: 20, motion: .cinematic)
        let entrance = try XCTUnwrap(stage.entrance)
        XCTAssertEqual(entrance.deadline, 22.6, accuracy: 0.0001)
        XCTAssertEqual(entrance.progress(at: 21.3), 0.37, accuracy: 0.0001)
        XCTAssertEqual(entrance.progress(at: 30), 0.74)
        stage.finish()
        XCTAssertNil(stage.entrance)
        XCTAssertFalse(stage.monitorVisible)
        stage.replay(at: 30, motion: .reduced)
        XCTAssertEqual(stage.entrance?.duration, 1.2)
        stage.finish(entrance)
        XCTAssertNotNil(stage.entrance, "An old deadline must not skip replay")
    }

    func testMonitorRequiresFirstFrameAndStaysVisibleUntilDisconnectCompletes() {
        var stage = CinemaStandbyState()
        stage.observe(phase: .streaming, hasFrame: false)
        XCTAssertFalse(stage.monitorVisible)
        stage.observe(phase: .streaming, hasFrame: true)
        XCTAssertTrue(stage.monitorVisible)
        stage.observe(phase: .startingOrStopping, hasFrame: false)
        XCTAssertTrue(stage.monitorVisible)
        stage.observe(phase: .disconnected, hasFrame: false)
        XCTAssertFalse(stage.monitorVisible)
    }

    func testOpeningAndRestUseOneStandbyOrbWithTheSameTerminalAppearance() throws {
        for motion in [CinemaBootMotion.cinematic, .reduced] {
            var stage = CinemaStandbyState()
            stage.replay(at: 20, motion: motion)
            let entrance = try XCTUnwrap(stage.entrance)
            XCTAssertFalse(stage.usesSharedOrb(heroAvailable: true, flightActive: false))
            let final = stage.standbyArtwork(at: entrance.deadline)
            stage.finish(entrance)
            let idle = stage.standbyArtwork(at: entrance.deadline)

            XCTAssertFalse(stage.usesSharedOrb(heroAvailable: true, flightActive: false))
            XCTAssertEqual(final.dot, idle.dot)
            XCTAssertEqual(final.dotRadius, idle.dotRadius)
            XCTAssertEqual(final.dotPulse, 0)
            XCTAssertEqual(final.dotGlowOpacity, idle.dotGlowOpacity)
            XCTAssertEqual(final.wordmarkScale, idle.wordmarkScale)
            XCTAssertEqual(final.tracking, idle.tracking)
        }
    }

    func testSharedOrbOwnsOnlyConnectionFlightsAndTheMonitoringEndpoint() {
        var stage = CinemaStandbyState()
        XCTAssertFalse(stage.usesSharedOrb(heroAvailable: true, flightActive: false))
        XCTAssertTrue(stage.usesSharedOrb(heroAvailable: true, flightActive: true))
        stage.observe(phase: .streaming, hasFrame: true)
        XCTAssertTrue(stage.usesSharedOrb(heroAvailable: true, flightActive: false))
        XCTAssertFalse(stage.usesSharedOrb(heroAvailable: false, flightActive: true))
        stage.observe(phase: .disconnected, hasFrame: false)
        XCTAssertTrue(stage.usesSharedOrb(heroAvailable: true, flightActive: true))
        XCTAssertFalse(stage.usesSharedOrb(heroAvailable: true, flightActive: false))
    }

    func testPanelDismissalPathsRemoveConditionalPanel() {
        var interaction = CinemaInteraction(panel: .dial(.iso))
        XCTAssertTrue(interaction.apply(.escape))
        XCTAssertNil(interaction.panel)
        interaction.toggle(.dial(.iso))
        interaction.toggle(.dial(.iso))
        XCTAssertNil(interaction.panel)
        interaction.toggle(.dial(.iso))
        let tap = CinemaPreviewTap.route(streaming: true, menuIsOpen: false, panel: interaction.panel, point: nil)
        XCTAssertEqual(tap, .dismissDial)
        XCTAssertNil(tap.controlAction)
        interaction.panel = nil
        XCTAssertNil(interaction.panel)
    }

    func testGenieSkipsShaderAtRestAndUnderReduceMotion() {
        XCTAssertFalse(CinemaGenie.usesShader(progress: 0, reducedMotion: false))
        XCTAssertFalse(CinemaGenie.usesShader(progress: 0.001, reducedMotion: false))
        XCTAssertFalse(CinemaGenie.usesShader(progress: 0.999, reducedMotion: false))
        XCTAssertFalse(CinemaGenie.usesShader(progress: 1, reducedMotion: false))
        XCTAssertFalse(CinemaGenie.usesShader(progress: CinemaGenie.midframe, reducedMotion: true))
        XCTAssertTrue(CinemaGenie.usesShader(progress: CinemaGenie.midframe, reducedMotion: false))
        XCTAssertEqual(CinemaGenie.duration(opening: true), 0.48)
        XCTAssertEqual(CinemaGenie.duration(opening: false), 0.42)
    }

    func testStandbyRowsReflectUSBDuringDiscoveryAndPrioritizeWiredCamera() {
        let peer = GH7WirelessPeer(name: "iPad Pro", kind: .ipad, cameraModel: "DC-GH7")
        XCTAssertTrue(CinemaStandbyConnection.rows(usbPresent: false, peers: []).isEmpty)
        let withWired = CinemaStandbyConnection.rows(usbPresent: true, peers: [peer])
        XCTAssertEqual(withWired.map(\.transport), [.usb, .wifi])
        XCTAssertEqual(withWired.map(\.name), ["相机", "DC-GH7"])
        let wirelessOnly = CinemaStandbyConnection.rows(usbPresent: false, peers: [peer])
        XCTAssertEqual(wirelessOnly.map(\.transport), [.wifi])
        XCTAssertEqual(wirelessOnly.first?.peerID, peer.id)
    }

    func testIdleBrandingHasNoModelAndConnectionPromptWaitsForIdentity() {
        let idle = ControlDisplay.empty
        XCTAssertNil(idle.detectedModel)
        XCTAssertNil(CinemaCameraIdentity.modelLabel("  "))
        XCTAssertEqual(CinemaCapsulePrompt.connect.title, "连接")
        XCTAssertEqual(CinemaCapsulePrompt.connecting(model: nil).title, "正在连接相机…")
        XCTAssertEqual(CinemaCapsulePrompt.connecting(model: " ").title, "正在连接相机…")
        XCTAssertEqual(CinemaStandbyLayout.connectOffset(unit: 2), 50)

        let peer = GH7WirelessPeer(name: "MacBook")
        XCTAssertEqual(CinemaStandbyConnection.rows(usbPresent: false, peers: [peer]).first?.name, "相机")
    }

    func testUSBCapsuleUsesCameraModelAndFallsBackWhenUnknown() {
        XCTAssertEqual(CinemaStandbyConnection.rows(usbPresent: true, usbProductName: "Panasonic LUMIX DC-GH7",
                                                    peers: []).map(\.name), ["DC-GH7"])
        XCTAssertEqual(CinemaStandbyConnection.rows(usbPresent: true, usbProductName: "LUMIX",
                                                    peers: []).map(\.name), ["相机"])
        XCTAssertEqual(CinemaStandbyConnection.rows(usbPresent: true, peers: []).map(\.name), ["相机"])
        XCTAssertTrue(CinemaStandbyConnection.rows(usbPresent: false, usbProductName: "DC-GH7", peers: []).isEmpty)
    }

    func testDetectedModelsPassThroughToTheHUDAndConnectingLabel() {
        for model in ["DC-GH7", "DC-G9M2", "DC-S5M2"] {
            var display = ControlDisplay.empty
            display.model = model
            XCTAssertEqual(display.detectedModel, model)
            XCTAssertEqual(CinemaCapsulePrompt.connecting(model: display.detectedModel).title, "正在连接 \(model)…")
            let peer = GH7WirelessPeer(name: "MacBook", cameraModel: model)
            XCTAssertEqual(CinemaStandbyConnection.rows(usbPresent: false, peers: [peer]).first?.name, model)
        }
    }

    func testWirelessReceiverHostDisplayDoesNotExposeDisconnect() {
        XCTAssertEqual(CinemaWirelessPeerAction(transmitter: false, state: .discovered), .connect)
        XCTAssertEqual(CinemaWirelessPeerAction(transmitter: false, state: .connecting), .displayOnly)
        XCTAssertEqual(CinemaWirelessPeerAction(transmitter: false, state: .connected), .displayOnly)
        XCTAssertEqual(CinemaWirelessPeerAction(transmitter: true, state: .connected), .disconnectFromMenu)
        XCTAssertEqual(CinemaWirelessPeerAction(transmitter: true, state: .discovered), .displayOnly)
    }

    func testRetinaPipelineEnhancesAndReusesContentFromRealMenuFixture() async throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let url = root.appendingPathComponent(
            "Docs/GH7_TETHER_M4_CONTROL_2026-11-27/evidence/57895864-7807-4E1A-9071-8849E4F4635D/request-8-declared-image.jpg"
        )
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let raw = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let secondSource = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let duplicate = try XCTUnwrap(CGImageSourceCreateImageAtIndex(secondSource, 0, nil))
        XCTAssertFalse(raw === duplicate)
        XCTAssertEqual(raw.width, 960)
        XCTAssertEqual(raw.height, 640)

        let enhancer = MenuRetinaEnhancer()
        let first = await enhancer.enhance(raw)
        let rendered = try XCTUnwrap(first)
        XCTAssertEqual(rendered.width, 1920)
        XCTAssertEqual(rendered.height, 1280)
        XCTAssertGreaterThan(rendered.dataProvider?.data.map(CFDataGetLength) ?? 0, 0)
        let identical = await enhancer.enhance(raw)
        let samePixels = await enhancer.enhance(duplicate)
        XCTAssertTrue(identical === rendered)
        XCTAssertTrue(samePixels === rendered)
        let cacheHits = await enhancer.cacheHits
        let renders = await enhancer.renders
        XCTAssertEqual(cacheHits, 2)
        XCTAssertEqual(renders, 1)
    }
}
