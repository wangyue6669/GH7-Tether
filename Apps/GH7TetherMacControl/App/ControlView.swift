import AppKit
import Combine
import GH7MacControlKit
import GH7TetherCore
import SwiftUI

struct OpticalShowcase {
    let histogram: CinemaHistogram?
    var histogramExpanded = false
    var islandProgress: Double?
    var islandFrame: CinemaIslandFrame?
    var peakedFrame: CGImage?
    var loupePoint: CGPoint?
}

@MainActor struct ControlView: View {
    @ObservedObject var session: GH7MacControlSession
    let offline: Bool
    var showcase: ControlDisplay?
    @State private var demo: CinemaDemo?
    private var isDemo: Bool { demo != nil }
    let bootReplay: AnyPublisher<Void, Never>?
    let menuShowcase: CinemaMenuShowcase?
    let opticalShowcase: OpticalShowcase?
    let wirelessShowcase: WirelessCapsuleShowcase?
    let standbyUSBShowcase: Bool?
    let standbyUSBModelShowcase: String?
    @StateObject private var standbyUSBProbe: MacStandbyUSBProbe
    @StateObject private var wirelessTransmitter: GH7WirelessTransmitter
    @StateObject private var wirelessReceiver: GH7WirelessReceiver
    @StateObject private var aiAssistant: AIAssistantController
    private let hasAIShowcase: Bool
    @StateObject private var wirelessPreview = WirelessPreview()
    @State private var wirelessExpanded = false
    @State private var mediaSource: GH7FlowMediaPolicy.Source?
    @State private var wirelessJoinNotice: UUID?
    @State private var monitorNotice: (id: UUID, text: String, duration: TimeInterval)?
    @State private var standbySelection: CinemaStandbyConnection?
    @State private var departureRows: [CinemaStandbyConnection]?
    @State private var lastLinkTransport = CinemaLinkTransport.usb
    @State private var linkTelemetryVisible: Bool
    @State private var hudCameraMenuOpen: Bool
    @State private var wirelessSnapshot: WirelessCameraSnapshot?
    @State private var lastWirelessSnapshotAt = -Double.infinity
    @Namespace private var stageTransition
    @AppStorage("preferredLiveViewQuality") private var preferredLiveViewQuality = Data()


    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gh7MonitorWindowVisible) private var monitorWindowVisible
    @Environment(\.capturesStageHeroFrames) private var capturesStageHeroFrames
    @FocusState private var keyboardFocused: Bool
    @State private var state: CinemaInteraction
    @State private var stage: CinemaStandbyState
    @State private var opticalReveal = CinemaOpticalRevealState()
    @State private var revealFrames = CinemaOpticalFrameCache<CGImage>()
    @State private var lastLiveDockVisible = false
    @State private var disconnectingPreview = false
    @State private var menuOutlet: CGPoint?
    @State private var railAnchors: [CinemaRailPanelAnchor: CGFloat] = [:]
    @State private var stageFlightID: UUID?
    @State private var lastConnection: CinemaStandbyConnection?
    @State private var departurePrompt: CinemaCapsulePrompt = .connect
    @State private var lastStageBattery: Int?
    @State private var hudArrived = false
    @State private var tapFeedback: TapFeedback?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var errorDismissed = false
    @State private var playedOpening = false
    @State private var bootPlayback: CinemaBootPlayback?
    @State private var menuTransition = CinemaMenuTransition()
    @State private var menuBackdrop: CGImage?
    @State private var viewportSettlesAt: TimeInterval = 0
    @State private var cleanTransitionID: UUID?
    @StateObject private var histogramFeed = LiveHistogramFeed()
    @State private var histogramExpanded = false
    @State private var peakingEnabled = false
    @State private var peakColor: PeakingColor = .green
    @State private var loupeEnabled = false
    @State private var hoverPoint: CGPoint?
    @State private var pressOrigin: CGPoint?
    @State private var magnifyDrag = GH7OpticalMoveThrottle()
    @State private var magnifyPoint: GH7OpticalPoint = .center
    @State private var magnifyPanOrigin: GH7OpticalPoint?
    @State private var magnifyBackdrop: CGImage?
    @State private var lastMagnifyTapAt: TimeInterval = 0
    @AppStorage("gh7ElectronicLevel") private var levelEnabled = true
    @AppStorage("gh7LevelSwapAxes") private var swapLevelAxes = false
    @AppStorage("gh7LevelFlipRoll") private var flipLevelRoll = false
    @AppStorage("gh7LevelFlipPitch") private var flipLevelPitch = false
    @AppStorage("gh7Rec709Preview") private var restoreLUT = false
    @StateObject private var monitorLUT = GH7MonitorLUT()
    @State private var workflowCardSlot = 1
    @State private var pressLoupePoint: CGPoint?
    @State private var pressTask: Task<Void, Never>?
    @State private var film = PreviewFilmRoll()
    @StateObject private var proxyRecorder: CinemaProxyRecorder
    @StateObject private var displayWakeLock: CinemaDisplayWakeLock
    @AppStorage(CinemaProxyRecorder.autoClearPreferenceKey) private var autoClearProxyOnExit = true
    @StateObject private var screeningPlayer = CinemaScreeningPlayer()
    @State private var navigation: CinemaNavigationState
    @State private var remainingReference: UInt32 = 0
    let mediaShowcaseTakes: [CinemaProxyTake]
    let mediaShowcaseObjects: [GH7CardMediaObject]
    let initialRecordingSelection: CinemaRecordingSelection
    let gateShowcase: CinemaGateShowcase?
    @State private var gateTransition = CinemaGateTransitionState()
    @State private var gateID: UUID?
    @State private var gateClockRunning = false
    @State private var gateArrival: CinemaGateFormat?
    @State private var gateFrameAnchor: ObjectIdentifier?
    @State private var menuQueuedTarget: Bool?
    @State private var selectedTake: UUID?
    @State private var selectedCard: UInt32?
    @State private var cardFilter = GH7CardMediaFilter.all
    @State private var captureBegan: TimeInterval?
    @State private var recordIntent: RecordIntent?
    @State private var absorptionID: UUID?

    private struct RecordIntent: Identifiable {
        let id = UUID()
        let active: Bool
    }

    private var standbyListVisible: Bool { wirelessShowcase?.expanded ?? (wirelessExpanded || standbySelection != nil) }
    private var standbyRows: [CinemaStandbyConnection] {
        let rows = departureRows ?? CinemaStandbyConnection.rows(
            usbPresent: standbyUSBShowcase ?? (wirelessShowcase == nil && standbyUSBProbe.cameraPresent),
            usbProductName: standbyUSBModelShowcase ?? standbyUSBProbe.productName,
            peers: wirelessShowcase?.peers ?? wirelessReceiver.peers
        )
        guard standbySelection?.transport == .usb, let model = CinemaCameraIdentity.modelLabel(session.device?.model) else {
            return rows
        }
        return rows.map { $0.transport == .usb ? CinemaStandbyConnection(name: model) : $0 }
    }
    private var routeHero: Namespace.ID? {
        standbySelection != nil || (opticalClosing && lastConnection != nil) ? hero : nil
    }
    private var linkTransport: CinemaLinkTransport {
        receivingWirelessly || (showcase != nil && wirelessShowcase?.transmitter == false) ? .wifi : .usb
    }

    private var menuTransitioningTo: Bool? { menuTransition.menuTransitioningTo }

    private var bootActive: Bool { bootPlayback != nil || stage.entrance != nil || (bootReplay != nil && !playedOpening) }
    private var hero: Namespace.ID? {
        reduceMotion || (stage.monitorVisible && state.clean) ||
            (!stage.monitorVisible && navigation.workspace != .camera) ? nil : stageTransition
    }
    private var usesSharedOrb: Bool {
        stage.usesSharedOrb(heroAvailable: hero != nil && !capturesStageHeroFrames,
                            flightActive: stageFlightID != nil)
    }
    private var opticalRevealAllowed: Bool { wirelessAllowed && !capturesStageHeroFrames }
    private var returningHero: Bool { !stage.monitorVisible && stageFlightID != nil }
    private var opticalClosing: Bool { opticalReveal.flight?.direction == .closing }
    private var lastFullLiveFrame: CGImage? { revealFrames.lastLiveFrame }

    private var wirelessAllowed: Bool { !offline && showcase == nil && wirelessShowcase == nil }
    private var receivingWirelessly: Bool { wirelessReceiver.connectedPeer?.state == .connected }
    private var mediaPolicy: GH7FlowMediaPolicy {
        let flow = receivingWirelessly ? wirelessSnapshot?.usbMode == .flow : session.usbMode == .flow || session.flowStateActive
        return GH7FlowMediaPolicy(isFlowMode: wirelessAllowed && flow)
    }
    private var canControlPreview: Bool {
        !receivingWirelessly || wirelessReceiver.connectedPeer?.permission == .master
    }
    private var canConnect: Bool {
        wirelessAllowed && session.canExit && !wirelessReceiver.peers.contains { $0.state != .discovered }
    }
    private var canDisconnect: Bool {
        wirelessAllowed && (receivingWirelessly ||
            (session.phase != .disconnected && session.phase != .disconnecting))
    }
    private var panelMotion: Animation? { reduceMotion ? nil : CinemaMotion.panel }
    private var fadeTransition: AnyTransition { .opacity.animation(CinemaMotion.fade) }

    private func showsMenu(_ control: ControlDisplay) -> Bool {
        menuQueuedTarget ?? menuTransition.presentationTarget ?? control.menu
    }

    private struct TapFeedback: Identifiable {
        let id = UUID()
        let location: CGPoint
        let coordinate: GH7TouchPoint
        let autofocus: Bool
    }

    init(session: GH7MacControlSession, offline: Bool, showcase: ControlDisplay? = nil,
         initialState: CinemaInteraction = CinemaInteraction(), bootReplay: AnyPublisher<Void, Never>? = nil,
         menuShowcase: CinemaMenuShowcase? = nil, opticalShowcase: OpticalShowcase? = nil,
         initialWorkspace: CinemaWorkspace = .camera, mediaShowcaseTakes: [CinemaProxyTake] = [],
         mediaShowcaseObjects: [GH7CardMediaObject] = [],
         initialRecordingSelection: CinemaRecordingSelection = .init(),
         gateShowcase: CinemaGateShowcase? = nil,
         wirelessShowcase: WirelessCapsuleShowcase? = nil,
         showHUDCameraMenu: Bool = false, initialLinkMode: Bool = true,
         standbyUSBShowcase: Bool? = nil, standbyUSBModelShowcase: String? = nil, proxyRecorder: CinemaProxyRecorder? = nil,
         displayWakeLock: CinemaDisplayWakeLock? = nil, aiShowcase: AIShowcase? = nil, demo: CinemaDemo? = nil) {
        self.session = session
        self.offline = offline || demo != nil
        self.showcase = demo?.display ?? showcase
        _demo = State(initialValue: demo)
        _mediaSource = State(initialValue: demo == nil ? nil : .card)
        self.bootReplay = bootReplay
        self.menuShowcase = menuShowcase
        self.opticalShowcase = demo.map { OpticalShowcase(histogram: $0.histogram) } ?? opticalShowcase
        self.wirelessShowcase = wirelessShowcase
        self.standbyUSBShowcase = standbyUSBShowcase
        self.standbyUSBModelShowcase = standbyUSBModelShowcase
        hasAIShowcase = aiShowcase != nil || demo != nil
        if demo != nil, let fixture = aiShowcase ?? demo?.ai, let ghost = fixture.ghostFrame {
            _aiAssistant = StateObject(wrappedValue: AIAssistantController(showcase: fixture,
                diagnoseFrame: { _, _, _, _ in
                    try await Task.sleep(for: .milliseconds(220))
                    return fixture.result
                }, renderPreview: { _, _ in
                    try await Task.sleep(for: .milliseconds(350))
                    return ghost
                }, canRenderPreview: { true }))
        } else {
            _aiAssistant = StateObject(wrappedValue: AIAssistantController(showcase: aiShowcase))
        }
        _linkTelemetryVisible = State(initialValue: initialLinkMode)
        _hudCameraMenuOpen = State(initialValue: offline && showcase?.streaming == true && showHUDCameraMenu)
        let noNetwork = offline || demo != nil || showcase != nil || wirelessShowcase != nil
        _proxyRecorder = StateObject(wrappedValue: proxyRecorder ?? CinemaProxyRecorder(automaticCleanup: !noNetwork))
        _displayWakeLock = StateObject(wrappedValue: displayWakeLock ?? CinemaDisplayWakeLock())
        _standbyUSBProbe = StateObject(wrappedValue: MacStandbyUSBProbe(enabled: !noNetwork && standbyUSBShowcase == nil))
        _wirelessTransmitter = StateObject(wrappedValue: GH7WirelessTransmitter(offline: noNetwork))
        _wirelessReceiver = StateObject(wrappedValue: GH7WirelessReceiver(offline: noNetwork))
        self.mediaShowcaseTakes = mediaShowcaseTakes
        self.mediaShowcaseObjects = demo?.objects ?? mediaShowcaseObjects
        self.initialRecordingSelection = initialRecordingSelection
        self.gateShowcase = gateShowcase
        _navigation = State(initialValue: CinemaNavigationState(workspace: initialWorkspace))
        _state = State(initialValue: initialState)
        _stage = State(initialValue: CinemaStandbyState(monitorVisible: demo != nil || showcase?.streaming == true))
    }

    private var displayedControl: ControlDisplay {
        if let demo { return demo.display }
        if let showcase { return showcase }
        if let peer = wirelessReceiver.connectedPeer, peer.state == .connected {
            if let wirelessSnapshot { return wirelessSnapshot.display(frame: wirelessPreview.frame, peer: peer) }
            var waiting = ControlDisplay.empty
            waiting.phase = .streaming
            waiting.model = session.device?.model
            waiting.frame = wirelessPreview.frame
            waiting.previewRTTMilliseconds = peer.rttMilliseconds
            return waiting
        }
        return ControlDisplay(session: session)
    }

    var body: some View {
        let control = displayedControl
        connectWirelessLifecycle(to: cinema(control))
            .focusedSceneValue(\.canToggleCinemaDemo, isDemo ||
                CinemaDemoLaunch.canToggle(phase: session.phase, canExit: session.canExit,
                    nearbyConnection: wirelessReceiver.connectedPeer != nil || standbySelection != nil))
            .task(id: demo?.display.cinemaFocus.activeRack?.beganAt) {
                guard let rack = demo?.display.cinemaFocus.activeRack else { return }
                do { try await Task.sleep(for: .seconds(rack.duration)) } catch { return }
                demo?.finishRack(startedAt: rack.beganAt)
            }
            .focusedSceneValue(\.cinemaFocusCommands, CinemaFocusCommandContext(
                rackNumbers: Set((1...GH7FocusBookmarkSlot.allCases.count).filter { focusShortcuts.rackSlot(for: $0) != nil }),
                canStop: canStopFocusShortcut, rack: rackFocusShortcut, stop: stopFocusShortcut))
            .background(CinemaEscapeKeyMonitor(handle: handlePriorityEscape))
            .onChange(of: control.phase) { _, phase in
                if phase == .disconnected { aiAssistant.resetSession() }
            }
            .onChange(of: receivingWirelessly) { _, receiving in
                if !receiving { aiAssistant.resetSession() }
            }
            .onChange(of: canShowAI(control)) { _, visible in
                if !visible { aiAssistant.close() }
            }
    }

    private func cinema(_ control: ControlDisplay) -> some View {
        ZStack {
            if stage.monitorVisible || opticalClosing || navigation.workspace != .camera {
                monitorScene(control)
                    .allowsHitTesting(!opticalClosing)
                    .accessibilityHidden(opticalClosing)
                    .transition(opticalRevealAllowed ? .identity : .opacity)
            }
            if !stage.monitorVisible && navigation.workspace == .camera {
                standbyScene(control)
                    .transition(opticalRevealAllowed || reduceMotion ? .opacity : .scale(scale: 0.975).combined(with: .opacity))
            }
        }
        .overlay {
            if let hero, !capturesStageHeroFrames {
                ZStack {
                    heroOrb(control, in: hero)
                    if stage.entrance == nil {
                        heroConnectBattery(control, in: hero)
                        if let selection = standbySelection ?? (opticalClosing || returningHero ? lastConnection : nil) {
                            heroConnectionAccessories(selection, in: hero)
                        }
                    }
                }
            }
        }
        .coordinateSpace(name: "cinemaStage")
        .frame(minWidth: CinemaMonitorWidth.minimumWindow, minHeight: 590)
        .background(CinemaColor.shell)
        .foregroundStyle(CinemaColor.ink)
        .preferredColorScheme(.dark)
        .tint(CinemaColor.cinemaBlue)
        .allowsHitTesting(!bootActive && (stageFlightID == nil || returningHero))
        .accessibilityHidden(bootActive)
        .overlay {
            if !offline && showcase == nil && control.streaming && !opticalClosing {
                GH7FlowPlaybackLayer(playback: session.flowPlayback, enabled: session.canStartFlowPlayback,
                                     play: session.beginFlowPlayback)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if opticalClosing && stage.monitorVisible && (canConnect || standbySelection != nil) {
                standbyConnectionControl(control).padding(16)
            }
        }
        .overlay { bootCurtain }
        .focusable()
        .focusEffectDisabled()
        .focused($keyboardFocused)
        .defaultFocus($keyboardFocused, true)
        .onKeyPress(phases: .down) { key in
            let systemModifier = !key.modifiers.intersection([.command, .option, .control]).isEmpty
            let characters: String
            switch key.key {
            case .escape: characters = "\u{1b}"
            case .return: characters = "\r"
            case .space: characters = " "
            default: characters = key.characters
            }
            if bootActive {
                if CinemaBootPlayback.isSkipKey(characters, usesSystemModifier: systemModifier) {
                    skipBoot()
                    return .handled
                }
                return systemModifier ? .ignored : .handled
            }
            if stageFlightID != nil || opticalClosing { return systemModifier ? .ignored : .handled }
            if !systemModifier {
                if session.flowPlayback.isEngaged {
                    if key.key == .escape { session.flowPlayback.close(); return .handled }
                    if key.key == .space { session.flowPlayback.togglePlay(); return .handled }
                    return .handled
                }
                if key.key == .escape, dismissTopLayer(control) { return .handled }
                if characters.lowercased() == "v" {
                    selectWorkspace(navigation.workspace == .media ? .camera : .media)
                    return .handled
                }
                if navigation.workspace != .camera {
                    if key.key == .escape {
                        if selectedTake != nil || selectedCard != nil { closeMediaPlayback() }
                        else { selectWorkspace(.camera) }
                        return .handled
                    }
                    if navigation.workspace == .media {
                        if key.key == .space {
                            screeningPlayer.togglePlayback()
                            return .handled
                        }
                        if selectedCard != nil, key.key == .leftArrow || key.key == .rightArrow {
                            moveCardSelection(key.key == .leftArrow ? -1 : 1)
                            return .handled
                        }
                    }
                    if characters.lowercased() == "h" {
                        toggleCleanMonitor()
                        return .handled
                    }
                    return .ignored
                }
            }
            guard let shortcut = CinemaShortcut(characters: characters, shift: key.modifiers.contains(.shift),
                                                 usesSystemModifier: systemModifier) else { return .ignored }
            return handle(shortcut, control: control) ? .handled : .ignored
        }
        .onPreferenceChange(CinemaRailAnchorPreference.self) { railAnchors = $0 }
        .onPreferenceChange(MenuOutletPreference.self) { value in
            if let value { menuOutlet = value }
        }
        .onChange(of: control.menu) { _, open in
            menuTransition.observe(menuIsOpen: open, frameIsMenu: control.previewIsMenu, authoritative: true)
            if open && menuBackdrop == nil { menuBackdrop = lastFullLiveFrame }
        }
        .onChange(of: showsMenu(control)) { _, _ in
            viewportSettlesAt = ProcessInfo.processInfo.systemUptime + (reduceMotion ? 0.07 : 0.58)
            if !showsMenu(control) && control.previewIsMenu != true { menuBackdrop = nil }
        }
        .onChange(of: state.clean) { _, clean in
            if clean {
                closeWirelessCapsule()
                hudCameraMenuOpen = false
            }
            if !reduceMotion && cleanTransitionID == nil {
                viewportSettlesAt = ProcessInfo.processInfo.systemUptime + 0.58
            }
        }
        .onChange(of: control.logs.last?.id) { _, _ in
            guard let opens = menuTransition.presentationTarget, let log = control.latestMenuLog(opens: opens),
                  log.error != nil || log.responseCode.map({ $0 != "0x2001" }) == true else { return }
            menuTransition.reject(opens: opens, logID: log.id)
        }
        .onChange(of: menuTransition.request?.id) { previous, current in
            guard previous != nil, current == nil, let desired = menuQueuedTarget else { return }
            menuQueuedTarget = nil
            if desired != control.menu && control.streaming && canControlPreview {
                requestMenu(desired, control)
            }
        }
        .task(id: menuTransition.request?.id) {
            guard let request = menuTransition.request else { return }
            let remaining = max(0, request.deadline - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            menuTransition.expire(id: request.id, at: ProcessInfo.processInfo.systemUptime)
        }
        .onChange(of: CinemaDisplayWakeLock.shouldHold(live: wirelessAllowed, streaming: control.streaming,
            recording: control.recordingStart != nil, transmitting: wirelessTransmitter.isTransmitting,
            closing: control.phase == .disconnecting || control.phase == .waitingForDrain || control.phase == .disconnected),
            initial: true) { _, needed in
            displayWakeLock.update(needed)
        }
        .onChange(of: control.frame.map(ObjectIdentifier.init), initial: true) { _, _ in
            rememberLiveFrame(control)
            if !stage.monitorVisible || opticalClosing { updateStage(control) }
        }
        .onReceive(monitorLUT.$image) { image in
            guard let image, let current = validLiveFrame(control), !opticalClosing,
                  localMonitorLog(control) != nil, image.width == current.width, image.height == current.height else { return }
            revealFrames.remember(image)
        }
        .onChange(of: opticsAvailable(control), initial: true) { _, visible in
            if control.streaming && !opticalClosing { lastLiveDockVisible = visible }
        }
        .onChange(of: control.body.batteryPercent, initial: true) { _, percent in
            if control.streaming { lastStageBattery = percent }
        }
        .onChange(of: control.phase) { previous, phase in
            if phase != .streaming {
                disconnectingPreview = false
                if selectedCard != nil || selectedTake != nil { closeMediaPlayback() }
            }
            updateStage(control, previous: previous)
            if phase == .disconnected || phase == .disconnecting { hudCameraMenuOpen = false }
            if phase == .waitingForDrain || phase == .disconnected {
                standbySelection = nil
                departureRows = nil
                closeWirelessCapsule()
            }
            if phase != .streaming {
                menuTransition.reset()
                menuQueuedTarget = nil
                menuBackdrop = nil
                viewportSettlesAt = 0
            }
            if phase == .disconnected && !opticalClosing {
                resetDisconnectedWorkspace()
            }
        }
        .onAppear {
            if bootReplay != nil && !playedOpening {
                playedOpening = true
                playBoot()
            }
        }
        .onReceive(bootReplay ?? Empty().eraseToAnyPublisher()) { playBoot() }
        .onReceive(session.$recordingStartedAt.removeDuplicates()) { started in
            guard !offline, showcase == nil else { return }
            if mediaPolicy.allowsProxy { proxyRecorder.observeRecording(started) }
            if started != nil { bootPlayback = nil }
        }
        .onReceive(session.$frame) { frame in
            guard !offline, showcase == nil, mediaPolicy.allowsProxy, !session.menuIsOpen, let frame,
                  frame.width != 960 || frame.height != 640 else { return }
            proxyRecorder.append(frame)
        }
        .onChange(of: mediaPolicy.allowsProxy) { _, allowed in
            guard !allowed else { return }
            proxyRecorder.observeRecording(nil)
            if selectedTake != nil { closeMediaPlayback() }
            if mediaSource == .proxy { mediaSource = nil }
        }
        .onReceive(proxyRecorder.$takes) { takes in
            navigation.observeNewestTake(takes.first?.id)
        }
        .onChange(of: control.body.remainingRaw, initial: true) { _, value in
            if let value, value < UInt32.max - 1 { remainingReference = max(remainingReference, value) }
        }
        .task(id: bootPlayback?.endsAt) {
            guard let playback = bootPlayback else { return }
            let remaining = max(0, playback.endsAt - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            if bootPlayback == playback { bootPlayback = nil }
        }
        .task(id: stageFlightID) {
            guard let flight = stageFlightID else { return }
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            finishStageFlight(flight)
        }
        .task(id: opticalReveal.flight) {
            guard let flight = opticalReveal.flight else { return }
            if flight.direction == .closing {
                let handoff = flight.standbyHeroHandoff
                do { try await Task.sleep(for: .seconds(max(0, handoff - ProcessInfo.processInfo.systemUptime))) }
                catch { return }
                guard opticalReveal.flight == flight else { return }
                returnStandbyHero(duration: max(0.08, flight.deadline - handoff))
            }
            let remaining = max(0, flight.deadline - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            finishOpticalReveal(flight)
        }
        .task(id: stage.entrance) {
            guard let entrance = stage.entrance else { return }
            let remaining = max(0, entrance.deadline - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            finishStandbyEntrance(entrance)
        }
        .onReceive(session.$lastError) { error in
            errorDismissed = false
            if let error, session.phase == .streaming { showMonitorNotice(error, kind: .warning) }
        }
        .onChange(of: control.error) { _, error in
            if let error, receivingWirelessly, control.streaming { showMonitorNotice(error, kind: .warning) }
        }
        .onChange(of: state.panel) { _, panel in
            if panel != nil { closeWirelessCapsule() }
        }
        .onDisappear {
            aiAssistant.cancelAll()
            closeMediaPlayback()
            if session.cardBrowsePhase != .idle { session.exitCardBrowse() }
            displayWakeLock.update(false)
            resetPreviewPress()
            feedbackTask?.cancel()
            menuTransition.reset()
            menuQueuedTarget = nil
            menuBackdrop = nil
            cleanTransitionID = nil
            stageFlightID = nil
            viewportSettlesAt = 0
            if let flight = opticalReveal.flight { finishOpticalReveal(flight) }
            revealFrames.clear()
        }
    }

    @ViewBuilder private var bootCurtain: some View {
        if let bootPlayback {
            Button(action: skipBoot) {
                TimelineView(.animation(minimumInterval: 1.0 / 120)) { _ in
                    CinemaBootSplashView(frame: bootPlayback.frame(at: ProcessInfo.processInfo.systemUptime))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("跳过开机动画")
        } else if stage.entrance != nil {
            Button(action: skipBoot) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("跳过入场动画")
        } else if bootActive {
            Color.black.allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func playBoot() {
        guard session.recordingStartedAt == nil else { return }
        closeWirelessCapsule()
        let motion: CinemaBootMotion = reduceMotion ? .reduced : .cinematic
        let now = ProcessInfo.processInfo.systemUptime
        if stage.monitorVisible {
            bootPlayback = CinemaBootPlayback(motion: motion, startedAt: now)
        } else {
            stage.replay(at: now, motion: motion)
        }
        keyboardFocused = true
    }

    private func skipBoot() {
        if stage.entrance != nil { finishStandbyEntrance() }
        else { bootPlayback?.skip(at: ProcessInfo.processInfo.systemUptime) }
        keyboardFocused = true
    }

    private func finishStandbyEntrance(_ expected: CinemaStandbyEntrance? = nil) {
        withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage) {
            stage.finish(expected)
        }
    }

    private func validLiveFrame(_ control: ControlDisplay) -> CGImage? {
        guard control.streaming, !control.menu, !showsMenu(control), control.previewIsMenu != true,
              !control.opticalMagnifyActive else { return nil }
        return control.frame
    }

    private func rememberLiveFrame(_ control: ControlDisplay) {
        guard let raw = validLiveFrame(control), !opticalClosing, !disconnectingPreview else { return }
        let tuned = localMonitorLog(control) != nil ? monitorLUT.image : nil
        if let tuned, tuned.width == raw.width, tuned.height == raw.height { revealFrames.remember(tuned) }
        else { revealFrames.remember(raw) }
    }

    private func displayedSourceFrame(_ control: ControlDisplay) -> CGImage? {
        if opticalClosing { return revealFrames.lastLiveFrame }
        guard !(opticalRevealAllowed && !stage.monitorVisible && !control.streaming) else { return nil }
        return control.frame ?? (opticalRevealAllowed && stage.monitorVisible ? revealFrames.lastLiveFrame : nil)
    }

    private func startOpticalClose() {
        guard opticalRevealAllowed, stage.monitorVisible, !opticalClosing,
              navigation.workspace == .camera else { return }
        opticalReveal.start(.closing, at: ProcessInfo.processInfo.systemUptime, reduceMotion: reduceMotion)
        if opticalReveal.flight == nil { settleOpticalStandby() }
        clearGate()
        monitorLUT.submit(nil, mode: nil)
        menuBackdrop = nil
        magnifyBackdrop = nil
        resetPreviewPress()
    }

    private func finishOpticalReveal(_ flight: CinemaOpticalRevealFlight) {
        guard opticalReveal.finish(flight), flight.direction == .closing else { return }
        settleOpticalStandby()
    }

    private func returnStandbyHero(duration: Double) {
        guard stage.monitorVisible else { return }
        var standby = stage
        standby.observe(phase: .disconnected, hasFrame: false)
        let flightID = UUID()
        stageFlightID = flightID
        let animation: Animation = reduceMotion ? .easeOut(duration: duration) : .spring(duration: duration, bounce: 0.12)
        withAnimation(animation, completionCriteria: .removed) {
            stage = standby
        } completion: {
            finishStageFlight(flightID)
        }
    }

    private func settleOpticalStandby() {
        revealFrames.clear()
        lastLiveDockVisible = false
        var standby = stage
        standby.observe(phase: .disconnected, hasFrame: false)
        withAnimation(CinemaMotion.fade) {
            stage = standby
            hudArrived = false
            resetDisconnectedWorkspace()
        }
    }

    private func resetDisconnectedWorkspace() {
        navigation.select(.camera)
        closeMediaPlayback()
        cardFilter = .all
        mediaSource = nil
        remainingReference = 0
        state.disconnect()
        state.clean = false
        clearOpticsSession()
        feedbackTask?.cancel()
        tapFeedback = nil
    }

    private func updateStage(_ control: ControlDisplay, previous: GH7ControlPhase? = nil) {
        if opticalRevealAllowed {
            if control.streaming && !disconnectingPreview {
                guard validLiveFrame(control) != nil else { return }
                if opticalClosing || !stage.monitorVisible {
                    opticalReveal.start(.opening, at: ProcessInfo.processInfo.systemUptime, reduceMotion: reduceMotion)
                    rememberLiveFrame(control)
                }
            } else if opticalClosing {
                return
            } else if stage.monitorVisible, navigation.workspace == .camera {
                startOpticalClose()
                return
            } else if !control.streaming {
                opticalReveal = CinemaOpticalRevealState()
                revealFrames.clear()
            }
        }
        let phase: StandbyPhase
        switch control.phase {
        case .disconnected: phase = .disconnected
        case .streaming: phase = .streaming
        default: phase = .startingOrStopping
        }
        var updated = stage
        updated.observe(phase: phase, hasFrame: control.frame != nil)
        guard updated.monitorVisible != stage.monitorVisible else { return }
        if updated.monitorVisible {
            departurePrompt = standbySelection == nil ? capsulePrompt(for: previous ?? .connecting) : .devices
            lastLinkTransport = linkTransport
            lastConnection = standbySelection
            wirelessExpanded = false
            standbyUSBProbe.stop()
            wirelessReceiver.stopDiscovery()
            lastStageBattery = control.body.batteryPercent
        }
        let flight = UUID()
        stageFlightID = flight
        withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, completionCriteria: .removed) {
            if !updated.monitorVisible { hudArrived = false }
            stage = updated
        } completion: {
            finishStageFlight(flight)
        }
    }

    private func finishStageFlight(_ flight: UUID) {
        guard stageFlightID == flight else { return }
        stageFlightID = nil
        standbySelection = nil
        departureRows = nil
    }

    @ViewBuilder private func heroConnectionAccessories(_ selection: CinemaStandbyConnection,
                                                         in namespace: Namespace.ID) -> some View {
        let progress = stage.monitorVisible ? 1.0 : 0.0
        GH7CameraGlyph()
            .matchedGeometryEffect(id: CinemaConnectionHero.cameraGlyph.rawValue, in: namespace, isSource: false)
            .frame(width: 0, height: 0)
            .modifier(StageHeroArc(progress: progress, verticalLift: 54))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        Image(systemName: selection.transport.rawValue)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(CinemaColor.ink)
            .matchedGeometryEffect(id: CinemaConnectionHero.transport.rawValue, in: namespace, isSource: false)
            .frame(width: 0, height: 0)
            .modifier(StageHeroArc(progress: progress, horizontalLift: -20, verticalLift: 42))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func heroOrb(_ control: ControlDisplay, in namespace: Namespace.ID) -> some View {
        let recording = control.recordingStart != nil
        let drawsRecord = usesSharedOrb && stage.monitorVisible
        return RoundedRectangle(cornerRadius: stage.monitorVisible && recording ? 5 : 36)
            .fill(drawsRecord ? (recording ? CinemaColor.red : CinemaColor.recordIdle) : .clear)
            .shadow(color: drawsRecord ? CinemaColor.red.opacity(recording ? 0.48 : 0.23) : .clear, radius: 8)
            .overlay {
                if usesSharedOrb && !stage.monitorVisible {
                    GeometryReader { orb in
                        TallyJewelArtwork(radius: min(orb.size.width, orb.size.height) / 2,
                                          glowOpacity: CinemaBootFrame(progress: CinemaStandbyEntrance.hold).dotGlowOpacity)
                            .position(x: orb.size.width / 2, y: orb.size.height / 2)
                    }
                    .transition(.opacity)
                }
            }
            .matchedGeometryEffect(id: CinemaConnectionHero.record.rawValue, in: namespace, isSource: false)
            .frame(width: 0, height: 0)
            .modifier(StageHeroArc(progress: stage.monitorVisible ? 1 : 0))
            .animation(CinemaMotion.record, value: recording)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func capsulePrompt(for phase: GH7ControlPhase) -> CinemaCapsulePrompt {
        if phase == .connecting { return .connecting(model: displayedControl.detectedModel) }
        if phase == .waitingForDrain { return .recover }
        return .connect
    }

    private func heroConnectBattery(_ control: ControlDisplay, in namespace: Namespace.ID) -> some View {
        let progress = stage.monitorVisible ? 1.0 : 0.0
        let prompt: CinemaCapsulePrompt = stage.monitorVisible ? departurePrompt :
            (standbyListVisible && control.phase != .waitingForDrain ? .devices : capsulePrompt(for: control.phase))
        let percent = control.streaming ? control.body.batteryPercent : lastStageBattery
        return CinemaConnectCapsuleArtwork(progress: progress, prompt: prompt, percent: percent)
            .matchedGeometryEffect(id: "heroConnectBattery", in: namespace, isSource: false)
            .frame(width: 0, height: 0)
            .modifier(StageHeroArc(progress: progress, horizontalLift: 18, verticalLift: 26))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func monitorScene(_ control: ControlDisplay) -> some View {
        GeometryReader { viewport in
            let contentWidth = CinemaMonitorWidth.content(in: viewport.size.width, clean: state.clean)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !state.clean {
                        CinemaOpticalRevealHUD(flight: opticalReveal.flight) {
                            CinemaHUD(control: control, state: state, cameraMenuOpen: hudCameraMenuOpen,
                                  cameraMenuAvailable: control.streaming || canDisconnect,
                                  toggleCameraMenu: { hudCameraMenuOpen.toggle() }, togglePanel: toggle,
                                  stageHero: stage.monitorVisible ? hero : nil, cameraHero: stage.monitorVisible ? routeHero : nil, batteryPercent: control.streaming ? control.body.batteryPercent : lastStageBattery,
                                  cameraWorkspace: navigation.workspace == .camera, compact: contentWidth < 1000,
                                  restoredLUT: localMonitorLog(control) != nil,
                                  peaking: peakingEnabled || opticalShowcase?.peakedFrame != nil,
                                  canWriteParameters: canControlPreview)
                            .offset(y: hudArrived || reduceMotion || showcase != nil ? 0 : -32)
                            .opacity(hudArrived || showcase != nil ? 1 : 0)
                            .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: hudArrived)
                        }
                        .transition(reduceMotion ? fadeTransition : .move(edge: .top).combined(with: .opacity))
                    }
                    workspaceContent(control, width: contentWidth)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(width: contentWidth, height: viewport.size.height)
                .clipped()
                if !state.clean {
                    CinemaOpticalRevealHUD(flight: opticalReveal.flight) {
                        HStack(spacing: 0) {
                            CinemaActionRail(control: control, state: state, cameraWorkspace: navigation.workspace == .camera,
                                menuTransitioningTo: menuQueuedTarget ?? menuTransitioningTo,
                                menuRequestPending: menuTransition.request != nil,
                                peaking: peakingEnabled || opticalShowcase?.peakedFrame != nil,
                                shortcut: { _ = handle($0, control: control) },
                                openGuides: { openRailPanel(.workflow(.guides)) }, openPeaking: { openRailPanel(.peaking) },
                                openFocus: { openRailPanel(.focus) },
                                dispatch: dispatch, stageHero: stage.monitorVisible ? hero : nil,
                                animateEntrance: showcase == nil, absorbed: absorptionID != nil,
                                canControlCamera: canControlPreview, canToggleMenu: canControlPreview,
                                canMagnify: canMagnify(control), aiEnabled: aiAssistant.enabled,
                                canToggleAI: canShowAI(control), toggleAI: toggleAI)
                            CinemaNavigationRail(navigation: navigation, select: selectWorkspace,
                                showsProxyBadge: mediaPolicy.allowsProxy,
                                flowPlayback: !mediaPolicy.allowsProxy && !receivingWirelessly ? session.flowPlayback : nil)
                        }
                    }
                    .transition(reduceMotion ? fadeTransition : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.monitor, value: state.clean)
        }
        .clipped()
        .overlay(alignment: .topLeading) { hudCameraMenu(control) }
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: hudCameraMenuOpen)
        .coordinateSpace(name: "cinemaMonitorRow")
        .task {
            guard showcase == nil else { return }
            do { try await Task.sleep(for: .milliseconds(18)) } catch { return }
            hudArrived = true
        }
        .onChange(of: control.recordingStart) { before, now in
            recordIntent = nil
            if before != nil, now == nil, control.streaming {
                absorptionID = UUID()
            } else if now != nil {
                absorptionID = nil
            }
        }
        .task(id: absorptionID) {
            guard let id = absorptionID else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            if absorptionID == id { absorptionID = nil }
        }
        .onChange(of: control.error) { _, error in
            if error != nil { recordIntent = nil }
        }
        .task(id: recordIntent?.id) {
            guard let intent = recordIntent else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if recordIntent?.id == intent.id { recordIntent = nil }
        }
    }

    private var workspaceTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985))
    }

    private func workspaceContent(_ control: ControlDisplay, width: CGFloat) -> some View {
        let screening = selectedTake != nil || selectedCard != nil
        let motion = reduceMotion ? CinemaMotion.fade : CinemaMotion.panel
        return ZStack {
            switch navigation.workspace {
            case .camera, .body:
                monitor(control, width: width)
                    .transition(workspaceTransition)
            case .media:
                if screening {
                    screeningRoom(control).transition(workspaceTransition)
                } else {
                    mediaSources().transition(workspaceTransition)
                }
            case .settings:
                CinemaSettingsStage(control: control, clean: state.clean, canDisconnect: canDisconnect,
                    toggleClean: toggleCleanMonitor, refresh: { dispatch(.refresh) }, disconnect: disconnect,
                    chooseQuality: chooseQuality, autoClearProxyOnExit: $autoClearProxyOnExit,
                    proxyBytes: visibleProxyBytes, clearProxy: clearAllProxyClips)
                    .transition(workspaceTransition)
            }
        }
        .animation(motion, value: navigation.workspace)
        .animation(motion, value: screening)
    }

    private func mediaSources() -> some View {
        let policy = mediaPolicy
        let source = currentMediaSource
        return VStack(alignment: .leading, spacing: 0) {
            if wirelessAllowed || isDemo {
                HStack(spacing: 8) {
                    ForEach(isDemo ? [.card, .proxy] : policy.sources, id: \.self) { item in
                        Button(mediaSourceTitle(item)) { selectMediaSource(item) }
                            .tint(source == item ? CinemaColor.cinemaBlue : .secondary)
                            .accessibilityAddTraits(source == item ? .isSelected : [])
                    }
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16).padding(.top, 8)
            }
            ZStack {
                if source == .flow {
                    GH7FlowClipLibrary(playback: session.flowPlayback, flowMode: !policy.allowsProxy,
                                      enabled: session.canStartFlowPlayback, play: session.beginFlowPlayback)
                        .onAppear { session.flowPlayback.markClipsRead() }
                        .transition(workspaceTransition)
                } else {
                    CinemaMediaLibrary(channel: source == .card ? .card : .takes, takes: visibleTakes, objects: visibleCardMedia,
                        loading: session.cardLoading, error: session.cardError, hasMore: session.cardHasMore,
                        storages: session.cardStorages, selectedStorage: session.selectedCardStorage,
                        selectChannel: selectScreeningChannel, selectTake: { selectedTake = $0 },
                        selectPhoto: selectPhoto, selectStorage: session.selectCardStorage,
                        loadMore: session.loadMoreCardObjects, toggleStar: toggleTakeStar,
                        proxyBytes: visibleProxyBytes, clearProxy: clearAllProxyClips,
                        showsChannelTabs: !wirelessAllowed && !isDemo,
                        noExposedVideoNotice: policy.noExposedVideoNotice,
                        noExposedVideoAction: policy.noExposedVideoAction,
                        openVideoFallback: { selectMediaSource(policy.defaultSource) }, filter: $cardFilter)
                        .id(source)
                        .transition(workspaceTransition)
                }
            }
        }
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel, value: source)
    }

    private func mediaSourceTitle(_ source: GH7FlowMediaPolicy.Source) -> String {
        switch source {
        case .proxy: "场记代理"
        case .card: "相机卡"
        case .flow: "Flow 带声回放"
        }
    }

    private var currentMediaSource: GH7FlowMediaPolicy.Source {
        mediaPolicy.resolve(mediaSource ?? (isDemo ? .card : mediaPolicy.defaultSource))
    }

    private var visibleProxyBytes: Int64 {
        if let demo { return Int64(demo.takes.count) * 3_600_000 }
        return proxyRecorder.totalBytes
    }

    private func clearAllProxyClips() {
        if isDemo {
            if selectedTake != nil { closeMediaPlayback() }
            demo?.clearTakes()
            return
        }
        guard wirelessAllowed else { return }
        if selectedTake != nil { closeMediaPlayback() }
        proxyRecorder.clearAllClips()
    }

    private func toggleTakeStar(_ id: UUID) {
        if isDemo { demo?.toggleStar(id) }
        else if wirelessAllowed { proxyRecorder.toggleStar(id) }
    }

    private var visibleTakes: [CinemaProxyTake] {
        if let demo { return demo.takes }
        return showcase == nil ? proxyRecorder.takes : mediaShowcaseTakes
    }
    private var visibleCardMedia: [GH7CardMediaObject] {
        (showcase == nil ? session.cardObjects : mediaShowcaseObjects).filter { GH7CardMediaFilter.all.includes($0.kind) }
    }

    private func selectWorkspace(_ destination: CinemaWorkspace) {
        hudCameraMenuOpen = false
        guard destination != navigation.workspace else { return }
        closeWirelessCapsule()
        aiAssistant.close()
        if navigation.workspace == .camera && receivingWirelessly && displayedControl.opticalMagnifySupported {
            dispatch(.opticalMagnifyEnd)
        }
        if isDemo {
            if destination != .camera { demo?.apply(.opticalMagnifyEnd); demo?.apply(.menu(false)) }
        } else {
            session.setOpticalMagnifyAvailable(destination == .camera)
            session.setRecordingPlaybackActive(destination == .media)
        }
        if navigation.workspace == .media {
            session.exitCardBrowse()
            closeMediaPlayback()
            mediaSource = nil
        }
        dismissPanel()
        tapFeedback = nil
        resetPreviewPress()
        hoverPoint = nil
        if destination != .camera { histogramFeed.suspend() }
        withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel) { navigation.select(destination) }
        keyboardFocused = true
    }

    private func closeMediaPlayback() {
        if selectedCard != nil {
            session.cancelCardMedia()
            session.cancelCardDownload()
        }
        selectedTake = nil
        selectedCard = nil
        screeningPlayer.load(nil)
    }

    private func selectScreeningChannel(_ channel: CinemaScreeningChannel) {
        selectMediaSource(channel == .card ? .card : .proxy)
    }

    private func selectMediaSource(_ requested: GH7FlowMediaPolicy.Source) {
        closeMediaPlayback()
        let source = mediaPolicy.resolve(requested)
        if source == .card {
            if !offline && showcase == nil { _ = session.enterCardBrowse() }
        } else { session.exitCardBrowse() }
        mediaSource = source
    }

    private func selectPhoto(_ handle: UInt32) {
        guard isDemo || session.cardBrowseActive, selectedCard != handle,
              let object = visibleCardMedia.first(where: { $0.id == handle }) else { return }
        closeMediaPlayback()
        selectedCard = handle
        if isDemo { keyboardFocused = true; return }
        if object.kind == .movie {
            if let stream = session.makeCardStreamingAsset(for: object) {
                screeningPlayer.load(asset: stream.asset, loader: stream.loader, identifier: String(handle))
            }
        } else {
            session.loadCardPreview(handle: handle)
        }
        keyboardFocused = true
    }

    private func moveCardSelection(_ step: Int) {
        let items = visibleCardMedia.filter { cardFilter.includes($0.kind) }
        guard let index = items.firstIndex(where: { $0.handle == selectedCard }) else { return }
        let next = index + step
        if items.indices.contains(next) { selectPhoto(items[next].handle) }
        else if step > 0 && cardFilter == .all { session.loadMoreCardObjects() }
    }

    private func selectCardFilter(_ filter: GH7CardMediaFilter) {
        cardFilter = filter
        if let selectedCard, visibleCardMedia.contains(where: { $0.handle == selectedCard && filter.includes($0.kind) }) {
            return
        }
        if let next = visibleCardMedia.first(where: { filter.includes($0.kind) }) { selectPhoto(next.handle) }
        else { closeMediaPlayback() }
    }

    private func screeningRoom(_ control: ControlDisplay) -> some View {
        let policy = mediaPolicy
        let card = currentMediaSource == .card
        let preview: CinemaScreeningPreview
        if let demo {
            let item = demo.objects.first { $0.handle == selectedCard }
            let take = demo.takes.first { $0.id == selectedTake }
            preview = CinemaScreeningPreview(image: item?.thumbnail ?? take?.thumbnail, title: take?.title,
                duration: item?.kind == .movie ? 12 : take?.duration, interactive: true)
        } else { preview = .init() }
        return CinemaScreeningRoom(channel: .constant(card ? .card : .takes), connected: control.streaming,
            cardPhase: isDemo ? .reading : session.cardBrowsePhase, takes: visibleTakes, objects: visibleCardMedia,
            cached: session.cachedCardFiles, progress: card ? session.cardProgress : nil, loading: card && session.cardLoading,
            hasMore: session.cardHasMore, storages: session.cardStorages, selectedStorage: session.selectedCardStorage,
            error: card ? session.cardError ?? session.cardMediaError ?? control.error : proxyRecorder.error,
            takeID: selectedTake, objectID: selectedCard, playback: screeningPlayer, preview: preview, still: film.latest,
            cardFilter: Binding(get: { cardFilter }, set: { selectCardFilter($0) }), cardPhoto: session.cardPreviewImage,
            cardPhotoLoading: card && session.cardPreviewLoading, returnToCamera: { selectWorkspace(.camera) },
            back: closeMediaPlayback, selectChannel: selectScreeningChannel, selectTake: { selectedTake = $0 },
            selectObject: selectPhoto, selectStorage: { id in
                closeMediaPlayback()
                session.selectCardStorage(id)
            }, loadMore: session.loadMoreCardObjects, cancel: session.cancelCardDownload,
            download: isDemo ? { _ in } : session.downloadCardObject, toggleStar: toggleTakeStar,
            showsChannelTabs: policy.allowsProxy)
    }

    @ViewBuilder private func hudCameraMenu(_ control: ControlDisplay) -> some View {
        if !state.clean && hudCameraMenuOpen {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { hudCameraMenuOpen = false }
                    .padding(.top, 56)
                    .accessibilityHidden(true)
                CinemaCameraActions(canRefresh: control.streaming && !receivingWirelessly,
                                    canDisconnect: canDisconnect || (offline && showcase?.streaming == true),
                                    refresh: {
                                        hudCameraMenuOpen = false
                                        dispatch(.refresh)
                                    }, disconnect: {
                                        hudCameraMenuOpen = false
                                        disconnect()
                                    })
                    .padding(.leading, 16)
                    .padding(.top, 52)
            }
            .transition(reduceMotion ? fadeTransition : .scale(scale: 0.94, anchor: .topLeading).combined(with: .opacity))
        }
    }

    private func standbyScene(_ control: ControlDisplay) -> some View {
        GeometryReader { proxy in
            let unit = min(proxy.size.width / 720, proxy.size.height / 370)
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 120, paused: stage.entrance == nil)) { _ in
                    CinemaBootSplashView(frame: stage.standbyArtwork(at: ProcessInfo.processInfo.systemUptime),
                                         stageHero: hero, holdsOnStage: true, showsJewel: !usesSharedOrb)
                }
                if wirelessExpanded && standbySelection == nil {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture(perform: closeWirelessCapsule)
                        .accessibilityHidden(true)
                }
                if stage.entrance == nil {
                    VStack(spacing: 12) {
                        standbyConnectionControl(control)
                            .zIndex(1)
                        if let error = control.error ?? wirelessReceiver.lastError, !errorDismissed {
                            errorPill(error)
                                .transition(reduceMotion ? fadeTransition : .offset(y: -4).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, proxy.size.height / 2 + CinemaStandbyLayout.connectOffset(unit: unit))
                    .transition(reduceMotion ? fadeTransition : .offset(y: 9).combined(with: .scale(scale: 0.97))
                        .combined(with: .opacity))
                    .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: control.error)
                    .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: errorDismissed)
                }
            }
        }
    }

    @ViewBuilder private func wirelessCapsule() -> some View {
        if !state.clean && !bootActive && (wirelessAllowed || wirelessShowcase != nil) {
            let host = wirelessShowcase?.transmitter ?? (session.phase == .streaming)
            let transmitting = host && (wirelessShowcase?.transmitting ?? wirelessTransmitter.isTransmitting)
            WirelessCapsuleView(expanded: wirelessShowcase?.expanded ?? wirelessExpanded, transmitter: host,
                active: transmitting || receivingWirelessly, transmitting: transmitting,
                peers: wirelessShowcase?.peers ?? (host ? wirelessTransmitter.peers : wirelessReceiver.peers),
                error: host ? wirelessTransmitter.lastError : wirelessReceiver.lastError,
                toggle: toggleWirelessCapsule, toggleTransmission: toggleWirelessTransmission,
                connect: connectNearbyPeer, disconnect: disconnectNearbyPeer, changePermission: { peer in
                    wirelessTransmitter.setPermission(peer.permission == .master ? .monitor : .master, for: peer.id)
                })
                .zIndex(20)
        }
    }

    private func toggleWirelessCapsule() {
        guard wirelessAllowed else { return }
        if wirelessExpanded {
            closeWirelessCapsule()
        } else if session.phase == .streaming || session.canExit {
            if state.panel != nil { dismissPanel() }
            withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel) { wirelessExpanded = true }
            if session.canExit && (!stage.monitorVisible || opticalClosing) {
                standbyUSBProbe.start()
                wirelessReceiver.startDiscovery()
            }
        }
    }

    private func closeWirelessCapsule() {
        guard wirelessExpanded, standbySelection == nil else { return }
        withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel) { wirelessExpanded = false }
        standbyUSBProbe.stop()
        wirelessReceiver.stopDiscovery()
    }

    private func toggleWirelessTransmission() {
        guard wirelessAllowed, session.phase == .streaming else { return }
        if wirelessTransmitter.isTransmitting { wirelessTransmitter.stop() }
        else {
            wirelessTransmitter.start(name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                                      cameraModel: session.device?.model,
                                      format: session.recordingFormat?.summary)
        }
    }

    private func connectNearbyPeer(_ peer: GH7WirelessPeer) {
        guard canConnect, peer.state == .discovered else { return }
        standbyUSBProbe.stop()
        wirelessReceiver.connect(peer.id)
    }

    private func disconnectNearbyPeer(_ peer: GH7WirelessPeer) {
        guard wirelessAllowed, session.phase == .streaming, peer.state == .connected else { return }
        wirelessTransmitter.disconnect(peer.id)
    }

    private func connectWirelessLifecycle<Content: View>(to content: Content) -> some View {
        content
            .onAppear {
                guard wirelessAllowed else { return }
                wirelessTransmitter.onCommand = { [weak session] action in
                    guard let session else { return }
                    session.enqueueWirelessAction(action)
                }
            }
            .onChange(of: session.phase) { _, phase in
                if phase != .streaming {
                    wirelessTransmitter.stop()
                    wirelessJoinNotice = nil
                }
                if phase != .connecting { closeWirelessCapsule() }
            }
            .onChange(of: wirelessTransmitter.peers.filter { $0.state == .connected }.map(\.id)) { previous, connected in
                if connected.contains(where: { !previous.contains($0) }) { wirelessJoinNotice = UUID() }
            }
            .task(id: monitorNotice?.id) {
                guard let notice = monitorNotice else { return }
                do { try await Task.sleep(for: .seconds(notice.duration)) } catch { return }
                if monitorNotice?.id == notice.id { withAnimation(CinemaMotion.fade) { monitorNotice = nil } }
            }
            .task(id: wirelessJoinNotice) {
                guard let notice = wirelessJoinNotice else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if wirelessJoinNotice == notice { wirelessJoinNotice = nil }
            }
            .onChange(of: wirelessReceiver.peers) { _, peers in
                guard !stage.monitorVisible, let id = standbySelection?.peerID,
                      !peers.contains(where: { $0.id == id && $0.state != .discovered }) else { return }
                standbySelection = nil
                departureRows = nil
                if wirelessExpanded && canConnect { standbyUSBProbe.start() }
            }
            .onChange(of: wirelessReceiver.lastError) { _, _ in errorDismissed = false }
            .onChange(of: session.recordingFormat?.summary) { _, format in
                wirelessTransmitter.updateFormat(format)
            }
            .onReceive(session.previewJPEGs) { jpeg in
                guard wirelessTransmitter.isTransmitting,
                      wirelessTransmitter.peers.contains(where: { $0.state == .connected }) else { return }
                wirelessTransmitter.publishJPEG(jpeg)
                let now = ProcessInfo.processInfo.systemUptime
                guard now - lastWirelessSnapshotAt >= 0.12 else { return }
                lastWirelessSnapshotAt = now
                let snapshot = WirelessCameraSnapshot(ControlDisplay(session: session))
                if let data = try? JSONEncoder().encode(snapshot) { wirelessTransmitter.publishSnapshot(data) }
            }
            .onReceive(wirelessReceiver.$snapshot) { data in
                if let data {
                    if let snapshot = WirelessCameraSnapshot.decode(data) { wirelessSnapshot = snapshot }
                } else { wirelessSnapshot = nil }
            }
            .onReceive(wirelessReceiver.$jpegFrame) { jpeg in
                if let jpeg { wirelessPreview.receive(jpeg) }
                else { wirelessPreview.reset() }
            }
            .onChange(of: wirelessReceiver.connectedPeer?.id) { _, peerID in
                if peerID == nil && !wirelessExpanded { wirelessReceiver.stopDiscovery() }
            }
            .onDisappear {
                standbyUSBProbe.stop()
                wirelessReceiver.stop()
                wirelessTransmitter.stop()
                wirelessPreview.reset()
            }
    }

    private func standbyConnectionControl(_ control: ControlDisplay) -> some View {
        let recovering = control.phase == .waitingForDrain
        let expanded = standbyListVisible && !recovering
        let rows = standbyRows
        let prompt = expanded ? CinemaCapsulePrompt.devices : capsulePrompt(for: control.phase)
        let width: CGFloat = expanded ? 256 : recovering ? 146 : prompt.isConnecting ? 192 : 112
        let height: CGFloat = expanded ? CGFloat(max(1, min(rows.count, 4))) * 46 + 10 : 44

        return ZStack {
            if hero == nil || (opticalClosing && stage.monitorVisible) {
                CinemaConnectCapsuleArtwork(progress: 0, prompt: prompt, percent: nil)
            } else {
                Color.clear
            }
            if expanded && rows.isEmpty {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("正在查找相机").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(CinemaColor.muted)
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            } else if expanded {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            standbyConnectionRow(row)
                            if row.id != rows.last?.id {
                                Rectangle().fill(.white.opacity(0.07)).frame(height: 1)
                                    .padding(.horizontal, 12)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .padding(5)
                .transition(.opacity)
            } else {
                CinemaStandbyCapsuleButton(label: Color.clear) {
                    if recovering { disconnect() }
                    else { toggleWirelessCapsule() }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(prompt.title)
                .disabled(recovering ? !canDisconnect : !canConnect)
            }
        }
        .frame(width: width, height: height)
        .background {
            if expanded { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.ultraThinMaterial) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if returningHero && lastConnection != nil {
                HStack {
                    Color.clear.frame(width: 26, height: 22)
                        .stageHeroAnchor(CinemaConnectionHero.cameraGlyph.rawValue, in: hero)
                    Spacer()
                    Color.clear.frame(width: 20, height: 20)
                        .stageHeroAnchor(CinemaConnectionHero.transport.rawValue, in: hero)
                }
                .padding(.horizontal, 10)
                .allowsHitTesting(false)
            }
        }
        .stageHeroAnchor(CinemaConnectionHero.battery.rawValue, in: opticalClosing && stage.monitorVisible ? nil : hero)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel, value: expanded)
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.stage, value: prompt)
    }

    private func standbyConnectionRow(_ row: CinemaStandbyConnection) -> some View {
        let anchor = standbySelection?.id == row.id ? routeHero : nil
        return Button { chooseStandbyConnection(row) } label: {
            HStack(spacing: 10) {
                Group {
                    if anchor == nil { GH7CameraGlyph() }
                    else { Color.clear }
                }
                .frame(width: 28, height: 22)
                .stageHeroAnchor(CinemaConnectionHero.cameraGlyph.rawValue, in: anchor)
                Text(row.name).font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                    .tracking(0.4).lineLimit(1)
                    .stageHeroAnchor(CinemaConnectionHero.camera.rawValue, in: anchor)
                Spacer(minLength: 8)
                CinemaLinkGlyph(transport: row.transport, stageHero: anchor)
            }
            .padding(.horizontal, 12)
            .frame(height: 45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.name)
        .accessibilityHint(row.transport == .usb ? "USB" : "Wi-Fi")
        .disabled(!canConnect || standbySelection != nil)
    }

    private func chooseStandbyConnection(_ row: CinemaStandbyConnection) {
        guard canConnect, standbySelection == nil, standbyRows.contains(row) else { return }
        departureRows = standbyRows
        let usbProductID = standbyUSBProbe.productID
        standbyUSBProbe.stop()
        standbySelection = row
        if let peerID = row.peerID {
            wirelessReceiver.connect(peerID)
            if !wirelessReceiver.peers.contains(where: { $0.id == peerID && $0.state != .discovered }) {
                standbySelection = nil
                departureRows = nil
                if wirelessExpanded && canConnect { standbyUSBProbe.start() }
            }
        } else {
            wirelessReceiver.stop()
            session.connect(preferredLiveViewQuality: preferredLiveViewQuality, usbProductID: usbProductID)
        }
    }

    private func monitor(_ control: ControlDisplay, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !state.clean {
                    Color.black
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(.white.opacity(0.09))
                                .frame(width: 0.5)
                        }
                        .frame(width: WirelessCapsuleView.railWidth)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                }
                TimelineView(.animation(paused: !gateClockRunning || gateShowcase != nil)) { _ in
                    let now = ProcessInfo.processInfo.systemUptime
                    monitorStage(control, gate: sampledGate(control, at: now))
                        .onChange(of: gateTransition.needsFrames(at: now)) { _, moving in
                            guard !moving else { return }
                            gateClockRunning = false
                            if !gateTransition.awaitingFrame { clearGate() }
                        }
                }
            }
            .overlay(alignment: .leading) {
                CinemaOpticalRevealHUD(flight: opticalReveal.flight) { wirelessCapsule() }
            }
            if opticalClosing ? lastLiveDockVisible : opticsAvailable(control) {
                CinemaOpticalRevealHUD(flight: opticalReveal.flight) {
                    bottomTelemetryDock(control, width: width)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel,
                   value: opticalClosing ? lastLiveDockVisible : opticsAvailable(control))
        .onChange(of: Self.recordingGateFormat(for: control)) { previous, next in
            guard gateShowcase == nil, opticsAvailable(control), let next,
                  let previous, previous != next else { return }
            if !gateTransition.awaitingFrame { primeGate(from: previous, to: next) }
            gateArrival = next
            gateFrameAnchor = control.frame.map(ObjectIdentifier.init)
        }
        .onChange(of: control.switchingRecordingFormat) { _, switching in
            guard !switching, gateTransition.awaitingFrame, gateArrival == nil else { return }
            gateArrival = Self.recordingGateFormat(for: control)
            gateFrameAnchor = control.frame.map(ObjectIdentifier.init)
        }
        .onChange(of: control.frame.map(ObjectIdentifier.init), initial: true) { _, frame in
            monitorLUT.submit(control.frame, mode: localMonitorLog(control))
            guard let frame, frame != gateFrameAnchor, let confirmed = gateArrival else { return }
            confirmGate(confirmed)
        }
        .onChange(of: control.opticalMagnifyActive) { _, active in
            if active {
                if magnifyBackdrop == nil { magnifyBackdrop = lastFullLiveFrame ?? control.frame }
                magnifyPanOrigin = nil
            } else {
                magnifyPanOrigin = nil
                magnifyBackdrop = nil
                magnifyPoint = .center
                lastMagnifyTapAt = 0
            }
        }
        .onChange(of: localMonitorLog(control)) { _, mode in
            monitorLUT.submit(control.frame, mode: mode)
        }
        .onChange(of: opticsAvailable(control)) { _, available in
            if !available { clearGate() }
        }
        .onDisappear { clearGate() }
        .task(id: gateID) {
            guard let id = gateID else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard gateID == id, gateTransition.awaitingFrame else { return }
            if let current = Self.recordingGateFormat(for: displayedControl) { confirmGate(current) }
            else { clearGate() }
        }
    }

    private func primeGate(from previous: CinemaGateFormat, to next: CinemaGateFormat) {
        resetPreviewPress()
        hoverPoint = nil
        tapFeedback = nil
        gateTransition.anticipate(fromAspect: previous.aspectRatio, to: next,
                                  at: ProcessInfo.processInfo.systemUptime)
        gateArrival = nil
        gateFrameAnchor = nil
        gateClockRunning = true
        gateID = UUID()
    }

    private func confirmGate(_ format: CinemaGateFormat) {
        gateTransition.confirm(format, at: ProcessInfo.processInfo.systemUptime)
        gateArrival = nil
        gateFrameAnchor = nil
        gateClockRunning = true
    }

    private func clearGate() {
        gateTransition.clear()
        gateID = nil
        gateArrival = nil
        gateFrameAnchor = nil
        gateClockRunning = false
    }

    static func recordingGateFormat(for control: ControlDisplay, qualityID: UInt16? = nil,
                                    containerCode: UInt16? = nil) -> CinemaGateFormat? {
        let current = qualityID.flatMap { id in control.recordingCatalog?.entries.first { $0.id == id } }
            ?? control.recordingCatalog?.current
        guard let recording = qualityID == nil ? control.recordingFormat : current?.recordingFormat,
              recording.width > 0, recording.height > 0 else { return nil }
        let codec = current?.codecLabel ?? recording.summary.components(separatedBy: " · ").dropFirst(2).first
        let formatCode = containerCode ?? control.recordingCatalog?.currentFormatCode
        let container = formatCode.map(GH7RecordingFormatCatalog.shortLabel(for:)) ?? "VIDEO"
        let isProRes = formatCode == 6 || codec?.contains("ProRes") == true
        let isRAW = current.map { $0.compressionBits == 0x2220 || $0.compressionBits == 0x2230 }
            ?? (codec?.contains("ProRes RAW") == true)
        let title: String
        if isRAW { title = "APPLE PRORES RAW" }
        else if isProRes { title = "APPLE PRORES" }
        else if recording.aspectBadge == "4:3" && recording.height >= 4000 { title = "OPEN GATE · " + container }
        else { title = container }
        let rate = current?.frameRateLabel ?? recording.fpsLabel + "p"
        let bitrate = recording.bitrateMbps.map { "\($0.formatted()) Mbps" }
        return CinemaGateFormat(aspectRatio: Double(recording.width) / Double(recording.height),
            title: title, primary: [recording.resolutionBadge, recording.aspectBadge, rate].joined(separator: " · "),
            secondary: [codec, bitrate].compactMap { $0 }.joined(separator: " · "), isProRes: isProRes)
    }

    private func sampledGate(_ control: ControlDisplay, at time: Double) -> CinemaGateFrame? {
        guard opticsAvailable(control) else { return nil }
        if let gateShowcase { return gateShowcase.frame() }
        guard gateID != nil else { return nil }
        return gateTransition.sample(at: time, reduceMotion: reduceMotion)
    }

    private func monitorStage(_ control: ControlDisplay, gate: CinemaGateFrame?) -> some View {
        GeometryReader { viewport in
            let imageSize = displayedSourceFrame(control).map { CGSize(width: $0.width, height: $0.height) }
            let originalImage = imageSize.flatMap { GH7TouchCoordinates.imageRect(in: viewport.size, image: $0) }
            let gateRect = gate.map { $0.fittedRect(in: viewport.size) }
            let image = gateRect ?? originalImage
            let menuVisible = showsMenu(control)
            let origin = viewport.frame(in: .named("cinemaMonitorRow")).origin
            let localOutlet = menuOutlet.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
            ZStack {
                if opticalClosing {
                    Color.black
                    if let cached = revealFrames.lastLiveFrame, let originalImage {
                        CinemaOpticalRevealVideo(flight: opticalReveal.flight) {
                            Image(decorative: cached, scale: 1).resizable().interpolation(.high).scaledToFit()
                                .frame(width: originalImage.width, height: originalImage.height)
                        }
                        .position(x: originalImage.midX, y: originalImage.midY)
                    }
                } else {
                    monitorSurface(control, viewport: viewport.size, imageSize: imageSize, menuVisible: menuVisible,
                                   outlet: localOutlet, gate: gate, gateRect: gateRect)
                }
                if let originalImage {
                    AIGhostPreview(frame: aiAssistant.enabled && canShowAI(control) && !opticalClosing
                        ? aiAssistant.ghostFrame : nil, rect: originalImage, opacity: aiAssistant.ghostOpacity)
                }
                if !opticalClosing, let image {
                    if !menuVisible && control.previewIsMenu != true && !state.clean && !control.opticalMagnifyActive {
                        GH7WorkflowOverlay(state: control.workflow, image: image, levelEnabled: levelEnabled,
                                           swap: swapLevelAxes, flipRoll: flipLevelRoll, flipPitch: flipLevelPitch)
                    }
                    let guide = state.clean || menuVisible || control.previewIsMenu == true || control.opticalMagnifyActive
                        ? CinemaGuide.off : state.guide
                    FramingGuidesOverlay(guide: guide, image: image)
                    let recording = recordIntent?.active ?? (control.recordingStart != nil)
                    if !state.clean && !recording && !menuVisible && control.previewIsMenu != true {
                        Rectangle()
                            .strokeBorder(.white.opacity(0.11), lineWidth: 0.5)
                            // Keep the same fine contrast on both light and dark video.
                            .blendMode(.difference)
                            .frame(width: image.width, height: image.height)
                            .position(x: image.midX, y: image.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    LaserTallyOverlay(image: image, active: recording)
                }
                ZStack {
                    if aiAssistant.enabled, canShowAI(control), !opticalClosing, let image = originalImage,
                       image.width >= 360, image.height >= 225 {
                        aiOverlay(control, image: image)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.98).combined(with: .opacity))
                            .zIndex(25)
                    }
                }
                .animation(reduceMotion ? CinemaMotion.fade : .spring(response: 0.30, dampingFraction: 0.86),
                           value: aiAssistant.enabled)
                .animation(reduceMotion ? CinemaMotion.fade : .spring(response: 0.30, dampingFraction: 0.86),
                           value: canShowAI(control))
                if let gate, let gateRect {
                    CinemaGateTransition(frame: gate)
                        .frame(width: gateRect.width, height: gateRect.height)
                        .position(x: gateRect.midX, y: gateRect.midY)
                        .allowsHitTesting(false)
                }
                if let tapFeedback, !state.clean, gate == nil {
                    Group {
                        if tapFeedback.autofocus {
                            AutofocusReticle(animate: !reduceMotion)
                                .position(tapFeedback.location)
                        } else {
                            TouchRipple(feedback: tapFeedback, animate: !reduceMotion)
                        }
                    }
                    .id(tapFeedback.id)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                if state.clean {
                    RestoreHUD { _ = handle(.clean, control: control) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                } else {
                    if control.opticalMagnifyActive && !menuVisible {
                        let focus = control.opticalFocus ?? GH7OpticalFocusState()
                        GH7OpticalFocusHint(compact: false, focus: focus)
                            .padding(.top, 12).padding(.leading, 14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        if focus.assist == .zoom {
                            GH7OpticalFocusMinimap(backdrop: magnifyBackdrop ?? lastFullLiveFrame,
                                point: magnifyPoint, zoomFactor: focus.zoomFactor, compact: false,
                                enabled: canControlPreview) { target, final in jumpMagnification(target, final: final) }
                                .padding(.trailing, 14).padding(.bottom, 14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        }
                        GH7OpticalFocusToolbar(compact: false, enabled: canControlPreview,
                                               peaking: peakingEnabled, focus: control.opticalFocus,
                                               selectAssist: { assist in
                                                   dispatch(.opticalMagnifyAssist(assist, x: magnifyPoint.x, y: magnifyPoint.y))
                                               },
                                               stepRatio: { dispatch(.opticalMagnifyRatio($0)) },
                                               center: { jumpMagnification(.center, final: true) },
                                               togglePeaking: { peakingEnabled.toggle() },
                                               exit: { dispatch(.opticalMagnifyEnd) })
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    if let monitorNotice {
                        Label(monitorNotice.text, systemImage: "info.circle")
                            .font(.system(size: 12, weight: .medium))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.black.opacity(0.86), in: Capsule())
                            .padding(.top, control.menu || control.opticalMagnifyActive ? 53 : 12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    } else if !control.streaming, let error = control.error, !errorDismissed {
                        errorPill(error)
                            .padding(.top, control.menu || control.opticalMagnifyActive ? 53 : 12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    if wirelessJoinNotice != nil {
                        Label("设备已连入 · 点左侧圆点可切换主控", systemImage: "wifi")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CinemaColor.ink)
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .background(.black.opacity(0.82), in: Capsule())
                            .padding(.leading, 13).padding(.bottom, 12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                    if let image = originalImage, opticsAvailable(control), gate == nil {
                        opticalOverlays(control, image: image, viewport: viewport.size)
                    }
                    if state.panel == .recordingFormat {
                        RecordingFormatSheet(control: control, chooseContainer: { _ = dispatchRecordingChoice(.setRecordingFormat($0)) },
                            chooseQuality: chooseRecordingQuality,
                            chooseRate: { _ = dispatchRecordingChoice(.setRecordingFrameRateFilter($0)) },
                            dismiss: dismissPanel, initialSelection: initialRecordingSelection,
                            availableHeight: max(320, viewport.size.height - 98))
                            .frame(width: min(724, viewport.size.width - 44))
                            .frame(maxHeight: max(320, viewport.size.height - 98))
                            .padding(.top, 34)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -10)))
                            .zIndex(11)
                    } else {
                        panel(control, size: viewport.size, monitorOriginY: origin.y)
                    }
                }
            }
            .clipped()
        }
        .onChange(of: control.frame.map(ObjectIdentifier.init), initial: true) { _, _ in
            if opticsAvailable(control), opticalShowcase == nil, let frame = control.frame { histogramFeed.submit(frame) }
        }
        .onChange(of: opticsAvailable(control)) { _, available in
            if available, opticalShowcase == nil, let frame = control.frame {
                histogramFeed.submit(frame)
            } else if !available {
                histogramFeed.suspend()
                resetPreviewPress()
                hoverPoint = nil
            }
        }
        .task(id: captureBegan) {
            guard let began = captureBegan else { return }
            do { try await Task.sleep(for: .seconds(ShutterCaptureOverlay.duration)) } catch { return }
            if captureBegan == began { captureBegan = nil }
        }
    }

    private func toggleAI() {
        let control = displayedControl
        guard canShowAI(control) else { return }
        if !aiAssistant.enabled { dismissPanel() }
        withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel) {
            aiAssistant.toggle(frame: offline && !isDemo ? nil : control.frame) { aiContext(control) }
        }
    }

    private func canShowAI(_ control: ControlDisplay) -> Bool {
        (hasAIShowcase || (!offline && showcase == nil)) && control.streaming &&
            navigation.workspace == .camera && !state.clean && !showsMenu(control) &&
            !control.opticalMagnifyActive && !control.switchingQuality && !control.switchingRecordingFormat
    }

    private func aiOverlay(_ control: ControlDisplay, image: CGRect) -> some View {
        AIAssistantOverlayView(assistant: aiAssistant, size: image.size,
            canDiagnose: (!offline || isDemo) && control.frame != nil, canUseReference: (!offline || isDemo) && control.frame != nil,
            simulated: isDemo,
            canChange: { isDemo ? aiCanChange($0) : (hasAIShowcase || aiCanChange($0)) },
            diagnose: {
                let current = displayedControl
                guard !offline || isDemo, canShowAI(current), let frame = current.frame else { return }
                aiAssistant.diagnose(frame, context: aiContext(current))
            }, saveReference: {
                guard !offline || isDemo, canShowAI(displayedControl) else { return }
                aiAssistant.setReference(displayedControl.frame)
            }, change: { item in
                guard !offline || isDemo, aiCanChange(item), let parameter = item.cameraAction?.parameter,
                      let original = aiCurrentValue(parameter) else { return }
                aiAssistant.change(item, original: original, write: writeAIAdjustment)
            })
            .position(x: image.midX, y: image.midY)
            .transition(reduceMotion ? .opacity :
                .opacity
                .combined(with: .scale(scale: 0.95, anchor: .bottom))
                .combined(with: .offset(y: 12)))
    }

    private func aiCanChange(_ item: GH7AIDiagnosisItem) -> Bool {
        guard !offline || isDemo, canShowAI(displayedControl), let action = item.cameraAction,
              let current = aiCurrentValue(action.parameter) else { return false }
        let values = aiChoices(action.parameter)
        if let receipt = aiAssistant.receipts[item.index] {
            return current == receipt.adjustment.value && values.contains(receipt.originalValue)
        }
        return current != action.value && values.contains(action.value)
    }

    private func aiCurrentValue(_ parameter: GH7AIParameter) -> UInt32? {
        if parameter == .peaking { return peakingEnabled ? 1 : 0 }
        return parameter.cameraParameter.flatMap { displayedControl.parameters[$0] }
    }

    private func aiChoices(_ parameter: GH7AIParameter) -> [UInt32] {
        if parameter == .peaking { return [0, 1] }
        if let demo, let key = parameter.cameraParameter { return demo.display.capabilities[key]?.choices ?? [] }
        return receivingWirelessly ? [] : session.aiChoices(for: parameter)
    }

    private func writeAIAdjustment(_ parameter: GH7AIParameter, expected: UInt32, value: UInt32) async throws {
        guard !offline || isDemo, canShowAI(displayedControl), aiCurrentValue(parameter) == expected,
              aiChoices(parameter).contains(value) else { throw GH7AIError.staleAdjustment }
        if parameter == .peaking { setPeaking(value == 1) }
        else if isDemo, let key = parameter.cameraParameter { dispatch(.write(key, value)) }
        else { try await session.writeAIParameter(parameter, expected: expected, value: value) }
    }

    private func aiContext(_ control: ControlDisplay) -> GH7AISceneContext {
        var metadata: [String: String] = [:]
        metadata["机型"] = control.detectedModel
        if let focal = control.workflow?.focalLengthMm { metadata["镜头焦段"] = "\(focal) mm" }
        let workflowFields: [(GH7WorkflowParameter, String)] = [
            (.photoStyle, "照片格调"), (.lut1, "LUT 1"), (.lut2, "LUT 2"), (.focusMode, "对焦模式")
        ]
        for (key, name) in workflowFields {
            if let value = control.workflow?.value(key) { metadata[name] = key.label(value) }
        }
        var allowed: [GH7AIParameter: [UInt32]] = [:]
        for parameter in GH7AIParameter.allCases {
            if let camera = parameter.cameraParameter, let value = control.parameters[camera] {
                metadata[camera.title] = parameter.label(value)
            }
            allowed[parameter] = aiChoices(parameter)
        }
        return GH7AISceneContext(metadata: metadata, allowedValues: allowed)
    }

    private func opticsAvailable(_ control: ControlDisplay) -> Bool {
        control.streaming && CinemaOptics.allowsMonitoring(
            menu: control.menu || showsMenu(control) || control.previewIsMenu == true, clean: state.clean
        )
    }

    @ViewBuilder private func opticalOverlays(_ control: ControlDisplay, image: CGRect, viewport: CGSize) -> some View {
        let point = opticalShowcase?.loupePoint ?? pressLoupePoint ?? (loupeEnabled ? hoverPoint : nil)
        let frame = opticalShowcase?.peakedFrame ?? control.frame
        let visible = !control.opticalMagnifyActive && point.map { image.contains($0) } == true && frame != nil
        ZStack {
            if visible, let point, let frame {
                let anchor = UnitPoint(x: point.x / max(1, viewport.width), y: point.y / max(1, viewport.height))
                OpticalLoupeOverlay(frame: frame, image: image, point: point,
                    peaking: peakingEnabled && opticalShowcase?.peakedFrame == nil ? peakColor : nil)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.82, anchor: anchor).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.hud, value: visible)
        .allowsHitTesting(false)
        if let captureBegan, let frame = film.latest {
            ShutterCaptureOverlay(frame: frame, image: image, began: captureBegan, showDestination: false)
        }
    }

    private func bottomTelemetryDock(_ control: ControlDisplay, width: CGFloat) -> some View {
        let showSummary = CinemaMonitorWidth.showsDockSummary(in: width)
        return HStack(alignment: .bottom, spacing: CinemaMonitorWidth.dockSpacing) {
            let showcaseFrame = opticalShowcase?.islandFrame ?? opticalShowcase?.islandProgress.map {
                CinemaIslandFrame(widthProgress: $0, heightProgress: $0, raisedProgress: 0)
            }
            // The expanded scope grows the dock without covering the viewfinder.
            LiveHistogramView(histogram: opticalShowcase?.histogram ?? histogramFeed.histogram,
                              expanded: opticalShowcase?.histogramExpanded ?? histogramExpanded,
                              raised: false, showcaseFrame: showcaseFrame,
                              maximumWidth: CinemaMonitorWidth.maximumScope(in: width, summary: showSummary)) {
                histogramExpanded.toggle()
            }
            Spacer(minLength: 0)
            let storage = GH7WorkflowStorageSelection(cards: control.workflow?.slots, index: workflowCardSlot)
            Button {
                guard storage.canSwitch else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.82)) {
                    workflowCardSlot = workflowCardSlot == 1 ? 2 : 1
                }
            } label: {
                CinemaStorageTelemetry(raw: storage.seconds(fallback: control.body.remainingRaw), reference: remainingReference,
                    recording: control.recordingStart != nil, bitrate: control.recordingFormat?.bitrateMbps,
                    title: storage.title, icon: storage.icon, note: storage.note, remainingShots: storage.slot?.remainingShots)
            }.buttonStyle(.plain).disabled(!storage.canSwitch)
                .accessibilityHint("仅查看指定卡槽的余量")
            Spacer(minLength: 0)
            let transport = control.streaming ? linkTransport : lastLinkTransport
            let decodedFPS = receivingWirelessly ? wirelessPreview.fps : control.fps
            if showSummary {
                ViewThatFits(in: .horizontal) {
                    GH7WorkflowStatusSummary(state: control.workflow, horizontal: true)
                    GH7WorkflowStatusSummary(state: control.workflow, horizontal: false)
                    EmptyView()
                }
                .frame(maxWidth: 166, alignment: .leading)
            }
            CinemaLinkCard(transport: transport, pixelHeight: control.frame?.height,
                latency: control.previewRTTMilliseconds, framesPerSecond: decodedFPS,
                audio: control.streaming && monitorWindowVisible ? control.audioLevel : nil,
                stageHero: stage.monitorVisible ? routeHero : nil, linkVisible: $linkTelemetryVisible)
        }
        .padding(.horizontal, CinemaMonitorWidth.dockInset)
        .padding(.vertical, 7)
        .frame(width: width)
        .frame(minHeight: 74)
        .background(.black)
        .overlay(alignment: .top) {
            Rectangle().fill(CinemaColor.line).frame(height: 1).allowsHitTesting(false)
        }
        .clipped()
    }

    private func clearOpticsSession() {
        monitorNotice = nil
        histogramFeed.suspend()
        resetPreviewPress()
        hoverPoint = nil
        film.reset()
        captureBegan = nil
        recordIntent = nil
        absorptionID = nil
    }

    private func monitorSurface(_ control: ControlDisplay, viewport: CGSize, imageSize: CGSize?,
                                menuVisible: Bool, outlet: CGPoint?, gate: CinemaGateFrame?, gateRect: CGRect?) -> some View {
        let menuFrame = control.previewIsMenu == true
        let source = displayedSourceFrame(control)
        let tuned = localMonitorLog(control) != nil ? monitorLUT.image ?? source : source
        let backgroundFrame = menuShowcase?.backdrop ??
            (menuVisible || control.menu || menuFrame ? menuBackdrop ?? lastFullLiveFrame : tuned)
        let retreating = menuVisible
        let menuImage = menuShowcase?.image ?? ((control.menu || menuFrame) && menuVisible ? control.frame : nil)
        let menuRect = menuImage.flatMap {
            GH7MenuGeometry.rect(viewport: viewport, image: CGSize(width: $0.width, height: $0.height), compact: viewport.height < 380)
        }
        return ZStack {
            Color.black
            Group {
                if let gate, let rect = gateRect, let frame = opticalShowcase?.peakedFrame ?? tuned {
                    let factor = max(rect.width / CGFloat(frame.width), rect.height / CGFloat(frame.height))
                    Image(decorative: frame, scale: 1).resizable().interpolation(.high).scaledToFill()
                        .frame(width: rect.width, height: rect.height)
                        .cinemaPeaking(peakingEnabled && opticalShowcase?.peakedFrame == nil ? peakColor : nil,
                                       texel: CGSize(width: factor, height: factor))
                        .scaleEffect(gate.scale)
                        .blur(radius: gate.blur)
                        .brightness(gate.brightness)
                        .opacity(gate.imageOpacity)
                        .clipped()
                        .position(x: rect.midX, y: rect.midY)
                } else if opticsAvailable(control), let frame = opticalShowcase?.peakedFrame ?? tuned,
                   let imageSize, let rect = GH7TouchCoordinates.imageRect(in: viewport, image: imageSize) {
                    let texel = CGSize(width: rect.width / imageSize.width, height: rect.height / imageSize.height)
                    CinemaOpticalRevealVideo(flight: opticalReveal.flight) {
                        Image(decorative: frame, scale: 1).resizable().interpolation(.high).scaledToFit()
                            .frame(width: rect.width, height: rect.height)
                            .cinemaPeaking(peakingEnabled && opticalShowcase?.peakedFrame == nil ? peakColor : nil, texel: texel)
                    }
                    .position(x: rect.midX, y: rect.midY)
                } else if let backgroundFrame {
                    let fitted = GH7TouchCoordinates.imageRect(in: viewport,
                        image: CGSize(width: backgroundFrame.width, height: backgroundFrame.height))
                    CinemaOpticalRevealVideo(flight: opticalReveal.flight) {
                        Image(decorative: backgroundFrame, scale: 1).resizable().interpolation(.high).scaledToFit()
                            .frame(width: fitted?.width ?? viewport.width, height: fitted?.height ?? viewport.height)
                    }
                }
            }
                .frame(width: viewport.width, height: viewport.height)
                .blur(radius: retreating ? 18 : 0)
                .brightness(retreating ? -0.13 : 0)
                .overlay { if retreating { GH7MenuBackdropShade() } }
                .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.menu, value: retreating)
            CinemaMenuLayer(visible: menuVisible, source: menuImage, viewport: viewport,
                            outlet: outlet, showcase: menuShowcase)
            if menuVisible, let menuRect, menuShowcase?.bakedWidth == nil {
                GH7MenuHint(compact: viewport.height < 380)
                    .position(x: menuRect.midX, y: max(10, menuRect.minY - 13))
            }
        }
        .background {
            if control.opticalMagnifyActive && control.opticalFocus != nil && canMagnify(control),
               state.panel == nil, !wirelessExpanded, gate == nil,
               let imageSize, let rect = GH7TouchCoordinates.imageRect(in: viewport, image: imageSize) {
                GH7OpticalScrollRegion { dispatch(.opticalMagnifyRatio($0)) }
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
        .overlay {
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard gate == nil else { return }
                        if control.opticalMagnifyActive && !menuVisible {
                            if !CinemaPreviewPress.isTapMovement(gesture.translation) {
                                panMagnification(translation: gesture.translation, startedAt: gesture.startLocation,
                                                 viewport: viewport, imageSize: imageSize, final: false)
                            }
                            return
                        }
                        if pressOrigin == nil {
                            let start = gesture.startLocation
                            pressOrigin = start
                            if opticsAvailable(control), let imageSize,
                               GH7TouchCoordinates.imageRect(in: viewport, image: imageSize)?.contains(start) == true {
                                pressTask = Task { @MainActor in
                                    do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
                                    if pressOrigin == start { pressLoupePoint = start }
                                }
                            }
                        }
                        if pressLoupePoint != nil { pressLoupePoint = gesture.location }
                        else if !CinemaPreviewPress.isTapMovement(gesture.translation) { pressTask?.cancel() }
                    }
                    .onEnded { gesture in
                        if control.opticalMagnifyActive && !menuVisible && gate == nil {
                            resetPreviewPress()
                            if CinemaPreviewPress.isTapMovement(gesture.translation) {
                                magnifyPanOrigin = nil
                                let now = ProcessInfo.processInfo.systemUptime
                                if now - lastMagnifyTapAt <= 0.34, canControlPreview {
                                    lastMagnifyTapAt = 0
                                    dispatch(.opticalMagnifyEnd)
                                } else {
                                    lastMagnifyTapAt = now
                                }
                            } else {
                                panMagnification(translation: gesture.translation, startedAt: gesture.startLocation,
                                                 viewport: viewport, imageSize: imageSize, final: true)
                                magnifyPanOrigin = nil
                            }
                            return
                        }
                        let tap = pressOrigin != nil && pressLoupePoint == nil &&
                            CinemaPreviewPress.isTapMovement(gesture.translation)
                        resetPreviewPress()
                        if tap, gate == nil { routeTap(gesture.location, control: control, viewport: viewport, imageSize: imageSize) }
                    })
                .onContinuousHover { phase in
                    guard opticsAvailable(control), loupeEnabled else { return }
                    switch phase {
                    case .active(let point): hoverPoint = point
                    case .ended: hoverPoint = nil
                    }
                }
                .accessibilityLabel("相机实时画面")
        }
    }

    private func resetPreviewPress() {
        pressTask?.cancel()
        pressTask = nil
        pressOrigin = nil
        pressLoupePoint = nil
    }

    private func routeTap(_ location: CGPoint, control: ControlDisplay, viewport: CGSize, imageSize: CGSize?) {
        if aiAssistant.enabled { aiAssistant.selected = nil }
        // Map only the sharp frame in its fitted viewport, never a departing or provisional image.
        if wirelessExpanded {
            closeWirelessCapsule()
            return
        }
        if control.menu || showsMenu(control) {
            guard control.menu, control.cameraMenuSupported, canControlPreview else { return }
            guard let frame = menuShowcase?.image ?? control.frame,
                  let rect = GH7MenuGeometry.rect(viewport: viewport,
                    image: CGSize(width: frame.width, height: frame.height), compact: viewport.height < 380) else { return }
            if let point = GH7MenuGeometry.menuPoint(location, in: rect) {
                let touch = GH7TouchPoint(menuPoint: point)
                dispatch(.touch(touch))
                showTap(at: location, point: touch, autofocus: false)
            } else { toggleMenu(control) }
            return
        }
        let moving = cleanTransitionID != nil ||
            (!reduceMotion && ProcessInfo.processInfo.systemUptime < viewportSettlesAt)
        let ready = menuTransition.canSendPreviewTap(menuIsOpen: control.menu, frameIsMenu: control.previewIsMenu,
                                                     viewportMoving: moving)
        let coordinate = ready ? imageSize.flatMap {
            GH7TouchCoordinates.map(location, view: viewport, image: $0)
        } : nil
        let route = CinemaPreviewTap.route(streaming: control.streaming, menuIsOpen: control.menu,
                                           panel: state.panel, point: coordinate)
        if let action = route.controlAction {
            guard canControlPreview else { return }
            dispatch(action)
        }
        switch route {
        case .none: break
        case .dismissDial: dismissPanel()
        case let .menu(point): showTap(at: location, point: point, autofocus: false)
        case let .autofocus(point): showTap(at: location, point: point, autofocus: true)
        }
    }

    private func showTap(at location: CGPoint, point: GH7TouchPoint, autofocus: Bool) {
        feedbackTask?.cancel()
        tapFeedback = TapFeedback(location: location, coordinate: point, autofocus: autofocus)
        feedbackTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(autofocus ? 900 : 600)) } catch { return }
            tapFeedback = nil
        }
    }

    private func errorPill(_ text: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(CinemaColor.cinemaBlue)
                .accessibilityHidden(true)
            Text(text).font(.system(size: 12)).lineLimit(3)
            CinemaIconButton(icon: "xmark", title: "关闭错误提示") { errorDismissed = true }
        }
        .foregroundStyle(CinemaColor.ink)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .background(Color(red: 0.20, green: 0.11, blue: 0.06).opacity(0.95), in: Capsule())
        .overlay { Capsule().strokeBorder(CinemaColor.cinemaBlue.opacity(0.23)).allowsHitTesting(false) }
        .padding(.horizontal, 18)
        .frame(maxWidth: 640)
    }

    private func localMonitorLog(_ control: ControlDisplay) -> GH7MonitorLog? {
        guard restoreLUT, !showsMenu(control), control.previewIsMenu != true else { return nil }
        return GH7MonitorLog(photoStyle: control.workflow?.value(.photoStyle))
    }

    private func workflowPanel(_ kind: GH7WorkflowDrawer, control: ControlDisplay) -> GH7WorkflowPanel {
        GH7WorkflowPanel(drawer: kind, state: control.workflow,
            editable: control.streaming && canControlPreview && !control.menu && control.recordingStart == nil,
            clockButtonTitle: "同步相机时间", restoreLUT: $restoreLUT, showLevel: $levelEnabled,
            swapAxes: $swapLevelAxes, flipRoll: $flipLevelRoll, flipPitch: $flipLevelPitch,
            guides: CinemaGuide.allCases.map(\.label), selectedGuide: state.guide.rawValue,
            chooseGuide: { if let guide = CinemaGuide(rawValue: $0) { state.guide = guide } },
            perform: { dispatch(.workflow($0)) }, dismiss: {
                if navigation.workspace == .body { selectWorkspace(.camera) }
                else { dismissPanel() }
            })
    }

    private func panel(_ control: ControlDisplay, size: CGSize, monitorOriginY: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if let active = navigation.workspace == .body ? CinemaPanel.workflow(.body) : state.panel {
                if active == .focus {
                    focusWheel(control, viewportWidth: size.width)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(railPanelTransition)
                        .zIndex(10)
                } else if let anchor = active.railAnchor {
                    let y = railAnchors[anchor].map { $0 - monitorOriginY }
                    sidePanel(active, control: control)
                        .frame(width: min(268, size.width * 0.42))
                        .padding(.trailing, 6)
                        .padding(.top, anchor.alignsTop ? max(8, (y ?? 20) - 20) : 0)
                        .padding(.bottom, anchor.alignsTop ? 0 : max(8, size.height - (y ?? size.height) - 20))
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: anchor.alignsTop ? .topTrailing : .bottomTrailing)
                        .transition(railPanelTransition)
                        .zIndex(10)
                } else {
                    panelBody(active, control: control)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .id(active == .workflow(.body))
                        .transition(active == .workflow(.body) ? workspaceTransition : panelTransition)
                        .zIndex(10)
                }
            }
        }
        .animation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel, value: state.panel)
    }

    private func focusWheel(_ control: ControlDisplay, viewportWidth: CGFloat) -> some View {
        FocusRockerBar(focus: control.cinemaFocus, viewportWidth: viewportWidth,
            electronicAvailable: control.streaming && !receivingWirelessly && !showsMenu(control) &&
                menuTransition.request == nil && control.cardBrowsePhase == .idle &&
                !control.switchingQuality && !control.switchingRecordingFormat && !session.flowPlayback.isEngaged,
            autofocusEnabled: control.streaming && !control.menu && menuTransition.request == nil && canControlPreview,
            dispatch: dispatch)
    }

    @ViewBuilder private func sidePanel(_ active: CinemaPanel, control: ControlDisplay) -> some View {
        switch active {
        case .peaking:
            CinemaPeakingSettingsPanel(enabled: peakingEnabled, selected: peakColor,
                options: PeakingColor.allCases, accent: CinemaColor.cinemaBlue,
                title: { $0.rawValue }, tint: { $0.color }, setEnabled: setPeaking,
                choose: { color in peakColor = color; setPeaking(true) }, dismiss: dismissPanel)
        case .workflow(.guides):
            workflowPanel(.guides, control: control).cinemaPanel(cornerRadius: 14)
        default:
            EmptyView()
        }
    }

    private func panelBody(_ active: CinemaPanel, control: ControlDisplay) -> some View {
        ZStack(alignment: .bottom) {
            switch active {
            case let .dial(parameter):
                ParameterDialBar(parameter: parameter, control: control, keysEnabled: !bootActive,
                                 hapticsEnabled: !offline && showcase == nil,
                                 select: { key, value in
                                     guard state.panel == .dial(parameter) else { return }
                                     dispatch(.write(key, value))
                                 }, refresh: { dispatch(.refresh) }, dismiss: dismissPanel)
            case let .workflow(kind):
                workflowPanel(kind, control: control).frame(maxWidth: 510)
                    .transition(panelContentTransition)
            default:
                EmptyView()
            }
        }
        .cinemaPanel(cornerRadius: 22)
        .animation(reduceMotion ? nil : CinemaMotion.panelMorph, value: active)
    }

    private var railPanelTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)
    }

    private var panelContentTransition: AnyTransition {
        reduceMotion ? fadeTransition : .offset(y: 5).combined(with: .opacity)
    }

    private var panelTransition: AnyTransition {
        reduceMotion ? fadeTransition : .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .opacity),
            removal: .move(edge: .bottom).combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .opacity))
    }

    private func chooseQuality(_ quality: GH7LiveViewQuality) {
        if isDemo { dispatch(.setLiveViewQuality(quality)); return }
        guard !offline, showcase == nil, menuTransition.request == nil, recordIntent == nil,
              ControlDisplay(session: session).canChooseLiveViewQuality,
              session.liveViewQualities.contains(quality) else { return }
        preferredLiveViewQuality = quality.rawEntry
        if quality != session.currentLiveViewQuality { session.enqueue(.setLiveViewQuality(quality)) }
    }
    private func disconnect() {
        guard canDisconnect else { return }
        if navigation.workspace == .media { closeMediaPlayback() }
        if opticalRevealAllowed && stage.monitorVisible && navigation.workspace == .camera {
            rememberLiveFrame(displayedControl)
            disconnectingPreview = true
            startOpticalClose()
        }
        if receivingWirelessly { wirelessReceiver.disconnect() }
        else { session.disconnect() }
    }

    private func dispatch(_ action: GH7ControlAction) {
        if isDemo {
            if case .capturePhoto = action, let frame = displayedControl.frame {
                film.capture(frame)
                captureBegan = ProcessInfo.processInfo.systemUptime
            }
            demo?.apply(action)
            return
        }
        guard wirelessAllowed, !session.switchingQuality else { return }
        if wirelessReceiver.connectedPeer != nil {
            if receivingWirelessly, canControlPreview, let command = GH7WirelessCommand(action) { wirelessReceiver.send(command) }
            return
        }
        switch action {
        case .capturePhoto:
            if session.phase == .streaming, !session.videoShutterMode, !session.menuIsOpen, let frame = session.frame,
               frame.width != 960 || frame.height != 640 {
                film.capture(frame)
                captureBegan = ProcessInfo.processInfo.systemUptime
            }
        case .record(let active):
            guard recordIntent == nil else { return }
            recordIntent = RecordIntent(active: active)
        default: break
        }
        session.enqueue(action)
    }

    private func chooseRecordingQuality(_ id: UInt16) {
        let catalog = displayedControl.recordingCatalog
        guard catalog?.allowedQualityIDs.contains(id) == true, catalog?.currentQualityID != id,
              dispatchRecordingChoice(.setRecordingQuality(id)) else { return }
        dismissPanel()
    }

    @discardableResult
    private func dispatchRecordingChoice(_ action: GH7ControlAction) -> Bool {
        guard isDemo || (!offline && showcase == nil), navigation.workspace == .camera, state.panel == .recordingFormat,
              menuTransition.request == nil, recordIntent == nil, displayedControl.canChangeRecordingFormat,
              !receivingWirelessly || GH7WirelessCommand(action) != nil else { return false }
        let control = displayedControl
        if opticsAvailable(control), let previous = Self.recordingGateFormat(for: control) {
            let target: CinemaGateFormat?
            switch action {
            case let .setRecordingQuality(id): target = Self.recordingGateFormat(for: control, qualityID: id)
            case let .setRecordingFormat(code):
                target = Self.recordingGateFormat(for: control, containerCode: code)
            case .setRecordingFrameRateFilter: target = previous
            default: target = nil
            }
            if let target { primeGate(from: previous, to: target) }
        }
        dispatch(action)
        return true
    }

    private func toggle(_ panel: CinemaPanel) {
        withAnimation(reduceMotion ? CinemaMotion.fade : panelMotion) {
            if panel == .focus && state.panel != .focus { aiAssistant.close() }
            state.toggle(panel)
        }
    }

    private func openRailPanel(_ panel: CinemaPanel) { toggle(panel) }

    private func showMonitorNotice(_ text: String, kind: GH7MonitorFeedback.Notice = .quick) {
        withAnimation(CinemaMotion.fade) { monitorNotice = (UUID(), text, kind.duration) }
    }

    private var focusShortcuts: CinemaFocusShortcutPolicy {
        let ready = (isDemo || (wirelessAllowed && wirelessReceiver.connectedPeer == nil && session.cinemaFocusReady)) &&
            navigation.workspace == .camera && !bootActive && stageFlightID == nil && !opticalClosing &&
            menuTransition.request == nil && !showsMenu(displayedControl)
        return CinemaFocusShortcutPolicy(focus: displayedControl.cinemaFocus, usbControllable: ready, aiExpanded: aiAssistant.enabled)
    }

    private var canStopFocusShortcut: Bool {
        (isDemo || (wirelessAllowed && wirelessReceiver.connectedPeer == nil)) && displayedControl.cinemaFocus.isRacking
    }

    private func rackFocusShortcut(_ number: Int) {
        guard CinemaEscapeKeyMonitor.acceptsShortcuts, let slot = focusShortcuts.rackSlot(for: number) else { return }
        dispatch(.focusRack(slot))
    }

    private func stopFocusShortcut() {
        guard CinemaEscapeKeyMonitor.acceptsShortcuts, canStopFocusShortcut else { return }
        dispatch(.focusCancelRack)
    }

    private func handlePriorityEscape() -> Bool {
        switch focusShortcuts.escapeAction {
        case .stopRack:
            guard canStopFocusShortcut else { return false }
            stopFocusShortcut()
        case .closeAI:
            withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel) {
                aiAssistant.close()
            }
        case nil: return false
        }
        return true
    }

    private func dismissTopLayer(_ control: ControlDisplay) -> Bool {
        switch GH7MonitorFeedback.EscapeLayer.top(menu: control.menu || menuTransition.request != nil,
                magnified: control.opticalMagnifyActive, panel: state.panel != nil, wireless: wirelessExpanded) {
        case .cameraMenu:
            guard canControlPreview, control.cameraMenuSupported else {
                showMonitorNotice(control.cameraMenuSupported ? "仅监看，无法关闭机身菜单" : GH7MacControlSession.flowMenuNotice,
                                  kind: .warning)
                return true
            }
            if let pending = menuTransition.request {
                if pending.opens { menuQueuedTarget = false }
            } else { requestMenu(false, control) }
        case .magnification:
            if canControlPreview { dispatch(.opticalMagnifyEnd) }
            else { showMonitorNotice("仅监看，无法退出机身放大", kind: .warning) }
        case .bottomPanel: dismissPanel()
        case .wireless: closeWirelessCapsule()
        case nil:
            guard hudCameraMenuOpen else { return false }
            hudCameraMenuOpen = false
        }
        return true
    }

    private func setPeaking(_ enabled: Bool) {
        peakingEnabled = enabled
        showMonitorNotice("峰值对焦\(enabled ? "已开启" : "已关闭") · \(peakColor.rawValue)")
    }

    private func dismissPanel() {
        withAnimation(panelMotion) { state.panel = nil }
    }

    private func handle(_ command: CinemaShortcut, control: ControlDisplay) -> Bool {
        switch command {
        case .menu:
            guard control.streaming && canControlPreview else { return false }
        case .focus:
            guard control.streaming else { return false }
        case .afOneshot, .farSlow, .nearSlow, .farFast, .nearFast:
            guard control.streaming && canControlPreview else { return false }
        default: break
        }
        switch command {
        case .menu: toggleMenu(control)
        case .focus: toggle(.focus)
        case .clean: toggleCleanMonitor()
        case .guides:
            guard control.streaming else { return false }
            withAnimation(panelMotion) { _ = state.apply(command) }
            showMonitorNotice(state.guide == .off ? "参考线已关闭" : state.guide.label)
        case .peaking:
            guard opticsAvailable(control) else { return false }
            setPeaking(!peakingEnabled)
        case .loupe:
            if canMagnify(control) {
                if control.opticalMagnifyActive { dispatch(.opticalMagnifyEnd) }
                else {
                    resetPreviewPress()
                    magnifyBackdrop = control.frame ?? lastFullLiveFrame
                    magnifyPoint = .center
                    magnifyPanOrigin = nil
                    dispatch(.opticalMagnifyStart(x: 500, y: 500))
                }
            } else {
                guard !control.opticalMagnifyActive, opticsAvailable(control) else { return false }
                toggleLocalLoupe()
            }
        case .escape: return dismissTopLayer(control)
        case .afOneshot:
            guard !control.menu, menuTransition.request == nil else { return false }
            dispatch(.afOneshot)
        case .farSlow: dispatch(.focus(.farSlow))
        case .nearSlow: dispatch(.focus(.nearSlow))
        case .farFast: dispatch(.focus(.farFast))
        case .nearFast: dispatch(.focus(.nearFast))
        default: return withAnimation(panelMotion) { state.apply(command) }
        }
        return true
    }

    private func canMagnify(_ control: ControlDisplay) -> Bool {
        (isDemo || (!offline && showcase == nil)) && canControlPreview && navigation.workspace == .camera &&
            control.streaming && control.frame != nil && control.opticalMagnifySupported &&
            !showsMenu(control) && control.previewIsMenu != true && menuTransition.request == nil &&
            !control.switchingQuality && !control.switchingRecordingFormat && control.cardBrowsePhase == .idle
    }

    private func toggleLocalLoupe() {
        loupeEnabled.toggle()
        if !loupeEnabled { hoverPoint = nil }
    }

    private func panMagnification(translation: CGSize, startedAt: CGPoint, viewport: CGSize,
                                  imageSize: CGSize?, final: Bool) {
        guard canControlPreview, !wirelessExpanded, cleanTransitionID == nil,
              reduceMotion || ProcessInfo.processInfo.systemUptime >= viewportSettlesAt, let imageSize,
              let rect = GH7TouchCoordinates.imageRect(in: viewport, image: imageSize),
              rect.contains(startedAt) else { return }
        let origin = magnifyPanOrigin ?? magnifyPoint
        if magnifyPanOrigin == nil { magnifyPanOrigin = origin }
        let point = origin.panned(by: translation, in: rect, zoomFactor: displayedControl.opticalFocus?.zoomFactor ?? 4)
        magnifyPoint = point
        magnifyDrag.offer(point)
        let due = magnifyDrag.take(at: ProcessInfo.processInfo.systemUptime)
        if let target = final ? point : due {
            dispatch(.opticalMagnifyMove(x: target.x, y: target.y))
        }
    }

    private func jumpMagnification(_ point: GH7OpticalPoint, final: Bool) {
        guard canControlPreview, !wirelessExpanded, cleanTransitionID == nil else { return }
        let clamped = point.clamped(zoomFactor: displayedControl.opticalFocus?.zoomFactor ?? 4)
        magnifyPoint = clamped
        magnifyPanOrigin = nil
        magnifyDrag.offer(clamped)
        let due = magnifyDrag.take(at: ProcessInfo.processInfo.systemUptime)
        if let target = final ? clamped : due {
            dispatch(.opticalMagnifyMove(x: target.x, y: target.y))
        }
    }

    private func toggleMenu(_ control: ControlDisplay) {
        guard isDemo || (!offline && showcase == nil), canControlPreview, control.streaming else { return }
        guard control.cameraMenuSupported else {
            showMonitorNotice(GH7MacControlSession.flowMenuNotice, kind: .warning)
            return
        }
        if let pending = menuTransition.request {
            let target = !(menuQueuedTarget ?? pending.opens)
            menuQueuedTarget = target == pending.opens ? nil : target
            return
        }
        requestMenu(!control.menu, control)
    }

    private func requestMenu(_ opens: Bool, _ control: ControlDisplay) {
        guard control.cameraMenuSupported else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if opens, !control.menu { menuBackdrop = lastFullLiveFrame ?? control.frame }
        if !reduceMotion { viewportSettlesAt = now + 0.58 }
        menuTransition.begin(opens: opens, at: now, previousLogID: control.latestMenuLog(opens: opens)?.id)
        dispatch(.menu(opens))
    }

    private func toggleCleanMonitor() {
        if navigation.workspace != .camera { selectWorkspace(.camera) }
        let id = UUID()
        cleanTransitionID = id
        let motion = reduceMotion ? CinemaMotion.fade : CinemaMotion.monitor
        withAnimation(motion, completionCriteria: .removed) {
            _ = state.apply(.clean)
        } completion: {
            if cleanTransitionID == id { cleanTransitionID = nil }
        }
    }

    private struct AutofocusReticle: View {
        let animate: Bool
        @State private var settled = false
        @State private var fading = false

        var body: some View {
            Canvas { context, size in
                var corners = Path()
                let inset: CGFloat = 1
                let length: CGFloat = 13
                for x in [inset, size.width - inset] {
                    for y in [inset, size.height - inset] {
                        corners.move(to: CGPoint(x: x, y: y == inset ? y + length : y - length))
                        corners.addLine(to: CGPoint(x: x, y: y))
                        corners.addLine(to: CGPoint(x: x == inset ? x + length : x - length, y: y))
                    }
                }
                context.stroke(corners, with: .color(.black.opacity(0.60)),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                context.stroke(corners, with: .color(animate && !settled ? CinemaColor.ink : CinemaColor.cinemaBlue),
                               style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 56, height: 56)
            .scaleEffect(animate && !settled ? 1.25 : 1)
            .opacity(fading ? 0 : 1)
            .task {
                do {
                    if animate {
                        try await Task.sleep(for: .milliseconds(40))
                        withAnimation(CinemaMotion.autofocus) { settled = true }
                        try await Task.sleep(for: .milliseconds(260))
                    } else {
                        try await Task.sleep(for: .milliseconds(650))
                    }
                    withAnimation(.easeIn(duration: animate ? 0.60 : 0.20)) { fading = true }
                } catch { return }
            }
        }
    }

    private struct TouchRipple: View {
        let feedback: TapFeedback
        let animate: Bool
        @State private var expanded = false
        @State private var faded = false

        var body: some View {
            ZStack {
                ZStack {
                    Circle().strokeBorder(CinemaColor.cinemaBlue, lineWidth: 1.2).frame(width: 32, height: 32)
                        .scaleEffect(expanded ? 1.5 : 0.65)
                        .opacity(expanded ? 0.2 : 0.87)
                    Circle().fill(CinemaColor.cinemaBlue).frame(width: 4, height: 4)
                }
                .position(feedback.location)
                Text("\(feedback.coordinate.x), \(feedback.coordinate.y)")
                    .font(.cinemaMono)
                    .foregroundStyle(CinemaColor.cinemaBlue)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.black.opacity(0.8), in: Capsule())
                    .position(x: feedback.location.x, y: max(18, feedback.location.y - 32))
            }
            .opacity(faded ? 0 : 1)
            .task {
                if animate {
                    withAnimation(.easeOut(duration: 0.52)) { expanded = true }
                } else {
                    do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
                    withAnimation(CinemaMotion.fade) { faded = true }
                }
            }
        }
    }
}

private struct RestoreHUD: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "eye")
                .font(.system(size: 15))
                .foregroundStyle(CinemaColor.ink)
                .frame(width: 52, height: 48)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .opacity(hovering ? 1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("恢复控制栏（H）")
        .help("恢复控制栏（H）")
    }
}

enum CinemaDockStyle {
    static let compact = CGSize(width: CinemaMonitorWidth.dockCard, height: 60)
    static let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    static let fill = Color(red: 0.035, green: 0.039, blue: 0.046)
    static let border = Color.white.opacity(0.13)
}

private extension View {
    func compactCinemaDockCard() -> some View {
        frame(width: CinemaDockStyle.compact.width, height: CinemaDockStyle.compact.height)
            .background(CinemaDockStyle.fill, in: CinemaDockStyle.shape)
            .overlay { CinemaDockStyle.shape.strokeBorder(CinemaDockStyle.border, lineWidth: 0.5).allowsHitTesting(false) }
    }
}

private struct CinemaStorageTelemetry: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let raw: UInt32?
    let reference: UInt32
    let recording: Bool
    let bitrate: Int?
    let title: String
    let icon: String
    let note: String?
    let remainingShots: UInt32?

    private var remaining: UInt32? { raw.flatMap { $0 < UInt32.max - 1 ? $0 : nil } }
    private var progress: Double {
        guard let remaining, reference > 0 else { return 0 }
        return min(1, Double(remaining) / Double(reference))
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium)).id(icon)
                .transition(reduceMotion ? .opacity : .offset(y: 4).combined(with: .opacity))
                .foregroundStyle(CinemaColor.ink)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title).lineLimit(1).minimumScaleFactor(0.72).id(title)
                        .transition(reduceMotion ? .opacity : .offset(y: 4).combined(with: .opacity))
                    if let note { Text(note).lineLimit(1).layoutPriority(1) }
                }.font(.system(size: 10, weight: .medium)).foregroundStyle(CinemaColor.muted)
                Text(remaining.map { CinemaReadout.timecode(Int($0)) } ?? "—")
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .contentTransition(reduceMotion ? .identity : .numericText())
                GeometryReader { ruler in
                    Capsule().fill(.white.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(recording ? CinemaColor.red : CinemaColor.cinemaBlue)
                                .frame(width: ruler.size.width * progress)
                        }
                }.frame(height: 3)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: progress)
                HStack {
                    if let remainingShots { Text("\(remainingShots) 张").contentTransition(reduceMotion ? .identity : .numericText()) }
                    else { Text("REM \(CinemaReadout.remaining(raw))") }
                    Spacer()
                    if let bitrate { Text("\(bitrate) Mbps") }
                }
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(CinemaColor.muted)
            }.frame(width: 120)
        }
        .compactCinemaDockCard()
        .accessibilityElement(children: .combine)
        .accessibilityHint("余量条相对于本次连接所见的最多剩余时长")
    }
}

private struct CinemaLinkGlyph: View {
    let transport: CinemaLinkTransport
    let stageHero: Namespace.ID?

    var body: some View {
        Group {
            if stageHero == nil {
                Image(systemName: transport.rawValue)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(CinemaColor.ink)
            } else {
                Color.clear
            }
        }
        .frame(width: 18, height: 18)
        .stageHeroAnchor(CinemaConnectionHero.transport.rawValue, in: stageHero)
        .accessibilityHidden(true)
    }
}

private struct CinemaLinkCard: View {
    let transport: CinemaLinkTransport
    let pixelHeight: Int?
    let latency: Double?
    let framesPerSecond: Double?
    let audio: GH7AudioLevel?
    let stageHero: Namespace.ID?
    @Binding var linkVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var resolution: String { CinemaLinkTransport.resolution(for: pixelHeight) }
    private var latencyLabel: String { CinemaLinkTransport.latency(for: latency) }
    private var frameRateLabel: String {
        guard let framesPerSecond, framesPerSecond.isFinite, framesPerSecond > 0 else { return "— fps" }
        return String(format: "%.0ffps", framesPerSecond)
    }

    private var audioStatus: String { audio?.decibels ?? "未输出" }

    private var flip: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: CinemaDockFlip(angle: 82, opacity: 0), identity: CinemaDockFlip(angle: 0, opacity: 1)),
            removal: .modifier(active: CinemaDockFlip(angle: -82, opacity: 0), identity: CinemaDockFlip(angle: 0, opacity: 1))
        )
    }

    var body: some View {
        Button {
            withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panelMorph) { linkVisible.toggle() }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    if linkVisible { linkHeader.transition(flip) }
                    else { audioHeader.transition(flip) }
                }
                .frame(height: 18)
                if linkVisible {
                    let health = CinemaLinkHealth(latency: latency, framesPerSecond: framesPerSecond)
                    meter("ms", lit: health.latencySegments)
                    meter("fps", lit: health.cadenceSegments)
                } else {
                    CinemaAudioMeterRows(left: audio?.leftMeterLevel,
                                         right: audio?.rightMeterLevel,
                                         rowSpacing: 4, rowHeight: nil, segmentSpacing: 3, labelColor: CinemaColor.muted)
                        .transition(.identity)
                }
            }
            .padding(.horizontal, 10)
            .compactCinemaDockCard()
            .contentShape(CinemaDockStyle.shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(linkVisible ? "图传状态" : "音频电平")
        .accessibilityValue(linkVisible ? "\(resolution)，\(latencyLabel)，\(frameRateLabel)" : "\(audioStatus)，\(resolution)")
        .accessibilityHint(linkVisible ? "切换至音频电平" : "切换至图传状态")
        .help(linkVisible ? "上排为延迟压力，下排为图传帧率不足" : "音频电平来自相机取景数据，点击切换图传状态")
    }

    private var audioHeader: some View {
        HStack(spacing: 5) {
            ZStack {
                CinemaLinkGlyph(transport: transport, stageHero: stageHero).opacity(0)
                Image(systemName: "mic.fill").font(.system(size: 11, weight: .semibold))
                    .opacity(stageHero == nil ? 1 : 0)
            }
            .frame(width: 18, height: 18)
            Text("AUDIO").fontWeight(.semibold)
            Spacer(minLength: 4)
            Text("\(audioStatus) · \(resolution)")
                .foregroundStyle(CinemaColor.muted)
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .minimumScaleFactor(0.76)
    }

    private var linkHeader: some View {
        HStack(spacing: 5) {
            CinemaLinkGlyph(transport: transport, stageHero: stageHero)
            Text(resolution).fontWeight(.semibold)
            Text(latencyLabel).foregroundStyle(CinemaColor.muted)
            Spacer(minLength: 2)
            Text(frameRateLabel)
                .foregroundStyle(CinemaColor.muted)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .minimumScaleFactor(0.76)
    }

    private func meter(_ label: String, lit: Int) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(CinemaColor.muted)
                .frame(width: 18, alignment: .leading)
            ForEach(0 ..< 12, id: \.self) { index in
                let color: Color = index < 6 ? Color(red: 0.20, green: 0.82, blue: 0.41)
                    : index < 9 ? Color(red: 1, green: 0.61, blue: 0.19)
                    : Color(red: 1, green: 0.27, blue: 0.27)
                let shape = RoundedRectangle(cornerRadius: 1)
                shape.fill(color.opacity(index < lit ? 0.95 : 0.23))
                    .frame(height: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct CinemaDockFlip: ViewModifier {
    let angle: Double
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.28)
            .opacity(opacity)
    }
}
