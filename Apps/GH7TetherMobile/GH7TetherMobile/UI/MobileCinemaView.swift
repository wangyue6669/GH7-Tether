import Combine
import CoreGraphics
import ImageIO
import SwiftUI
import UIKit

enum MobileCinemaShowcase: String {
    case ipadM2AI = "m2-ipad-ai"
    case iphoneM2AI = "m2-iphone-ai"
    case iphoneM2AIMax = "m2-iphone-ai-max"
    case ipadConnect = "ipad-connect"
    case ipadM1Focus = "m1-ipad-glass-focus"
    case phoneM1Monitor = "m1-iphone-monitor"
    case ipadLive = "ipad-live"
    case iphoneLive = "iphone-live"
    case iphoneDial = "iphone-dial"
    case ipadDock = "ipad-unified-dock"
    case iphoneIdenticalDial = "iphone-mac-identical-dial"
    case ipadFormat = "ipad-format-sheet-2col"
    case ipadMedia = "ipad-media-playback-room"
    case phoneCameraMenu = "iphone-custom-camera-menu"
    case phoneHostCapsule = "iphone-custom-host-capsule"
    case phoneCompactDial = "iphone-compact-iris-dial"
    case phoneMenuGenie = "iphone-menu-genie-midflight"
    case ipadAudioTally = "ipad-audio-meter-and-laser-tally"
    case phoneUSBConnect = "iphone-unified-connect-usb-and-wifi"
    case phoneUSBLive = "iphone-usb-direct-live-link-dock"
    case phoneUSBHost = "iphone-usb-host-capsule"
    case ipadFluidGate = "ipad-fluid-gate-midflight"
    case phoneTransmitterIdle = "iphone-usb-transmitter-idle"
    case phoneTransmitterActive = "iphone-usb-transmitter-active-peers"
    case ipadTransmitterActive = "ipad-usb-transmitter-active"
    case phoneGuideScope = "iphone-guide-scope-239"
    case phoneDockAudio = "iphone-dock-audio-aligned"
    case ipadGuideSafe = "ipad-guide-safe-90"
    case phoneCinemaSettings = "iphone-cinema-settings-red-peaking"
    case phoneCinemaMF = "iphone-cinema-mf-bar"
    case ipadClean = "ipad-clean-fullscreen"
    case ipadExpandedWFM = "ipad-expanded-wfm-fixed"
    case iphoneClean = "iphone-clean-fullscreen-safe"
    case iphoneLocalePK = "iphone-settings-locale-pk"
    case iphoneLoupe = "iphone-loupe-and-focus"
    case ipadMediaCN = "ipad-media-room-cn"
    case ipadPortrait = "ipad-portrait-safe"
    case phoneBootMidflight = "iphone-boot-midflight"

    var ai: Bool { self == .ipadM2AI || self == .iphoneM2AI || self == .iphoneM2AIMax }

    var clean: Bool { self == .ipadClean || self == .iphoneClean }
    var settings: Bool { self == .phoneCinemaSettings || self == .iphoneLocalePK }
    var media: Bool { self == .ipadMedia || self == .ipadMediaCN }

    var tablet: Bool {
        switch self {
        case .iphoneM2AI, .iphoneM2AIMax, .phoneM1Monitor, .iphoneLive, .iphoneDial, .iphoneIdenticalDial, .phoneCameraMenu, .phoneHostCapsule,
             .phoneCompactDial, .phoneMenuGenie, .phoneUSBConnect, .phoneUSBLive, .phoneUSBHost,
             .phoneTransmitterIdle, .phoneTransmitterActive, .phoneGuideScope, .phoneDockAudio,
             .phoneCinemaSettings, .phoneCinemaMF, .iphoneClean, .iphoneLocalePK, .iphoneLoupe, .phoneBootMidflight: false
        default: true
        }
    }
    var live: Bool { self != .ipadConnect && self != .phoneUSBConnect && self != .ipadMediaCN && self != .phoneBootMidflight }
    var wired: Bool {
        switch self {
        case .phoneUSBLive, .phoneUSBHost, .phoneTransmitterIdle, .phoneTransmitterActive, .ipadTransmitterActive: true
        default: false
        }
    }
    var showsUSBHost: Bool { self == .phoneUSBHost || self == .phoneTransmitterIdle || transmitting }
    var transmitting: Bool { self == .phoneTransmitterActive || self == .ipadTransmitterActive }

    var guide: CinemaGuide {
        switch self {
        case .phoneGuideScope, .phoneDockAudio: return .scope
        case .ipadGuideSafe, .ipadPortrait: return .safe
        default: return .off
        }
    }
}

@MainActor struct MobileCinemaView: View {
    let showcase: MobileCinemaShowcase?
    let demo: Bool
    let toggleDemo: (() -> Void)?
    @State private var demoSnapshot: GH7MobileWirelessSnapshot?
    @State private var demoFocus = GH7CinemaFocusScheduler()
    @State private var selectedCameraName: String?
    private let offline: Bool
    @AppStorage("keepScreenAwake") private var keepScreenAwake = true
    @AppStorage("autoClearProxyOnExit") private var autoClearProxyOnExit = true
    @AppStorage("mobilePeakingColor") private var preferredPeakingColor = MobilePeakingColor.green
    @State private var mediaSource: GH7FlowMediaPolicy.Source?
    @State private var flowPlaybackPresented = false
    @State private var monitorPresentation = MobileMonitorPresentation()
    @StateObject private var session: GH7MobileWirelessSession
    @StateObject private var usb: GH7MobileUSBSession
    @StateObject private var transmitter: GH7MobileWirelessTransmitter
    @State private var peerArrivalNotice: UUID?
    @State private var scope = MobileWaveformFeed()
    @State private var recorder: MobileProxyRecorder
    @StateObject private var aiAssistant: MobileAIController
    @State private var aiSettings = false
    @State private var frameSize: CGSize = .zero
    @State private var linkCadence = MobileLinkCadence()
    @State private var remainingReference: UInt32 = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var hero
    @State private var bootPlayback: MobileCinemaBootPlayback?
    @State private var openingPending: Bool
    @State private var formatPulseID: UUID?
    @State private var formatPulse = false
    @State private var focusMarkID = UUID()
    @State private var magnifyDrag = GH7OpticalMoveThrottle()
    @State private var magnifyPoint: GH7OpticalPoint = .center
    @State private var magnifyPanOrigin: GH7OpticalPoint?
    @AppStorage("gh7ElectronicLevel") private var levelEnabled = true
    @AppStorage("gh7LevelSwapAxes") private var swapLevelAxes = false
    @AppStorage("gh7LevelFlipRoll") private var flipLevelRoll = false
    @AppStorage("gh7LevelFlipPitch") private var flipLevelPitch = false
    @AppStorage("gh7Rec709Preview") private var restoreLUT = false
    @State private var workflowCardSlot = 1
    @State private var shutterID: UUID?
    @State private var shutterOpacity = 0.0
    @State private var listOpen = false
    @State private var monitorVisible = false
    @State private var opticalReveal = CinemaOpticalRevealState()
    @State private var liveViewport = CinemaOpticalFrameCache<CGRect>()
    @State private var frozenViewport: CGRect?
    @State private var returningHero = false
    @State private var liveFrames = CinemaOpticalFrameCache<CGImage>()
    @State private var liveSnapshots = CinemaOpticalFrameCache<GH7MobileWirelessSnapshot>()
    @State private var monitorTransport: MobileCinemaTransport?
    @State private var waitingForOpticalDisconnect: MobileCinemaTransport?
    @State private var frozenSnapshot: GH7MobileWirelessSnapshot?
    @State private var selected: String?
    @State private var resumeUSBDiscoveryAfterClose = false
    @State private var panel: Panel?
    @State private var scopeExpanded = false
    @State private var nearbyOpen = false
    @State private var cameraMenu = false
    @State private var showsAudio = false
    @State private var menuIntent: MenuIntent?
    @State private var menuOutlet: CGPoint?
    @State private var menuShowcase: MobileMenuShowcase?
    @State private var rolePulse: UUID?
    @State private var rolePulsing = false
    @State private var recordIntent: RecordIntent?
    @State private var absorptionPulse: UUID?
    @State private var absorbed = false
    @State private var guide: CinemaGuide = .off
    @State private var peakEnabled = false
    @State private var gate = CinemaGateTransitionState()
    @State private var gateToken: UUID?
    @State private var gateWaiting = false
    @State private var pendingGateFormat: CinemaGateFormat?
    @State private var fixture: CGImage?
    @State private var demoMenuFrame: CGImage?
    @State private var focusPoint: CGPoint?
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var focusTask: Task<Void, Never>?

    private struct MenuIntent {
        let id = UUID()
        let open: Bool
    }

    private struct RecordIntent {
        let id = UUID()
        let active: Bool
        let timestamp = Date()
    }

    init(showcase: MobileCinemaShowcase? = nil, offline: Bool = false, demo: Bool = false,
         toggleDemo: (() -> Void)? = nil) {
        self.showcase = showcase
        self.demo = demo
        self.toggleDemo = toggleDemo
        let offline = GH7MobileWirelessSession.isOffline(offline || demo || showcase != nil)
        _aiAssistant = StateObject(wrappedValue: MobileAIController(previewOnly: offline))
        let demoTablet = showcase?.tablet ?? (UIDevice.current.userInterfaceIdiom == .pad)
        _demoSnapshot = State(initialValue: demo ? .mobileUIFixture(tablet: demoTablet) : nil)
        var focus = GH7CinemaFocusScheduler()
        if demo || showcase == .ipadM1Focus || showcase == .phoneCinemaMF || showcase == .iphoneLoupe {
            focus.setManualFocusMode(true)
            focus.confirm(1150)
            focus.setBookmark(.a)
            focus.confirm(2370)
            focus.setBookmark(.b)
            focus.confirm(1800)
        }
        _demoFocus = State(initialValue: focus)
        _openingPending = State(initialValue: !demo && showcase == nil &&
            MobileCinemaBootPlayback.shouldAutoplay(arguments: ProcessInfo.processInfo.arguments))
        self.offline = offline
        _recorder = State(initialValue: MobileProxyRecorder(offline: offline || showcase != nil))
        _peakEnabled = State(initialValue: showcase?.settings == true || showcase == .ipadPortrait)
        _monitorPresentation = State(initialValue: MobileMonitorPresentation(clean: showcase?.clean == true))
        let tablet = showcase?.tablet ?? (UIDevice.current.userInterfaceIdiom == .pad)
        _session = StateObject(wrappedValue: GH7MobileWirelessSession(offline: offline || showcase != nil,
                                                                     kind: tablet ? .ipad : .iphone))
        _usb = StateObject(wrappedValue: GH7MobileUSBSession(offline: offline || showcase != nil))
        _transmitter = StateObject(wrappedValue: GH7MobileWirelessTransmitter(offline: offline || showcase != nil))
        _listOpen = State(initialValue: showcase == .ipadConnect || showcase == .phoneUSBConnect)
        _showsAudio = State(initialValue: showcase == .ipadAudioTally || showcase == .phoneDockAudio)
        _guide = State(initialValue: showcase?.guide ?? .off)
        _cameraMenu = State(initialValue: showcase == .phoneCameraMenu)
        _nearbyOpen = State(initialValue: showcase == .phoneHostCapsule || showcase?.showsUSBHost == true)
        let start: Panel?
        switch showcase {
        case .iphoneDial, .iphoneIdenticalDial, .phoneCompactDial: start = .dial(.iris)
        case .ipadFormat: start = .format
        case .ipadMedia, .ipadMediaCN: start = .media
        case .phoneCinemaSettings, .iphoneLocalePK: start = .settings
        case .phoneCinemaMF, .ipadM1Focus: start = .focus
        default: start = nil
        }
        _panel = State(initialValue: start)
        _scopeExpanded = State(initialValue: showcase == .ipadLive || showcase == .ipadExpandedWFM || showcase == .ipadPortrait)
    }

    private static let tabletSnapshot = GH7MobileWirelessSnapshot.mobileUIFixture(tablet: true)
    private static let phoneSnapshot = GH7MobileWirelessSnapshot.mobileUIFixture(tablet: false)
    private static let portraitSnapshot: GH7MobileWirelessSnapshot = {
        var snapshot = tabletSnapshot
        if let format = snapshot.recordingFormat {
            snapshot.recordingFormat = GH7RecordingFormat(width: format.width, height: format.height,
                fpsLabel: format.fpsLabel, resolutionBadge: format.resolutionBadge, aspectBadge: format.aspectBadge,
                bitrateMbps: format.bitrateMbps, isHLG: false, summary: "5.8K · 29.97p · ProRes RAW HQ")
        }
        return snapshot
    }()
    private static let meterAlignmentSnapshot: GH7MobileWirelessSnapshot = {
        var snapshot = phoneSnapshot
        snapshot.audioLevel = GH7AudioLevel(leftLevel: 13, rightLevel: 9, leftPeak: 23, rightPeak: 19)
        return snapshot
    }()

    private static let transmitterShowcasePeers = [
        GH7WirelessPeer(name: "MacBook", kind: .mac, state: .connected, permission: .master),
        GH7WirelessPeer(name: "iPad Pro", kind: .ipad, state: .connected, permission: .monitor)
    ]

    private var transmitting: Bool { showcase?.transmitting ?? transmitter.isTransmitting }
    private var transmittingPeers: [GH7WirelessPeer] {
        showcase?.transmitting == true ? Self.transmitterShowcasePeers : transmitter.peers
    }

    private static let tallySnapshot: GH7MobileWirelessSnapshot = {
        var snapshot = GH7MobileWirelessSnapshot.mobileUIFixture(tablet: true)
        snapshot.recordingStart = Date(timeIntervalSince1970: 1_795_824_000)
        snapshot.audioLevel = GH7AudioLevel(leftLevel: 17, rightLevel: 13, leftPeak: 23, rightPeak: 21)
        return snapshot
    }()

    private var tablet: Bool { showcase?.tablet ?? (UIDevice.current.userInterfaceIdiom == .pad) }
    private var inMonitor: Bool {
        MobileMediaRoute.showsMonitor(connected: monitorVisible, showcaseLive: demo || showcase?.live == true,
                                     mediaOpen: panel == .media)
    }
    private var hasCameraChrome: Bool {
        MobileMediaRoute.showsConnectionRail(connected: monitorVisible, showcaseLive: demo || showcase?.live == true)
    }
    private var opticalClosing: Bool { opticalReveal.flight?.direction == .closing }
    private var activeTransport: MobileCinemaTransport? {
        if usb.phase == .streaming { return .cable }
        return session.connectedPeer == nil ? nil : .wifi
    }
    private var canUseCameraMedia: Bool { !offline && showcase == nil && activeTransport == .cable }
    private var canStartFlowPlayback: Bool { canUseCameraMedia && usb.canStartFlowPlayback }
    private var mediaPolicy: GH7FlowMediaPolicy {
        GH7FlowMediaPolicy(isFlowMode: !offline && showcase == nil && snapshot?.usbMode == .flow)
    }
    private var resolvedMediaSource: GH7FlowMediaPolicy.Source {
        mediaPolicy.resolve(mediaSource ?? mediaPolicy.defaultSource)
    }
    private var displayedTransport: MobileCinemaTransport {
        demo || showcase?.wired == true ? .cable : monitorTransport ?? activeTransport ?? .wifi
    }
    private var canWrite: Bool {
        demo || showcase?.live == true || activeTransport == .cable || session.connectedPeer?.permission == .master
    }
    private var magnified: Bool { snapshot?.opticalMagnifyActive == true }
    private var canMagnify: Bool {
        (demo || (!offline && showcase == nil && activeTransport != nil)) && canWrite && !menuOpen &&
            menuIntent == nil && snapshot?.switchingRecordingFormat != true &&
            snapshot?.switchingQuality != true &&
            panel != .media && panel != .settings && panel != .workflow(.body) && snapshot?.opticalMagnifyActive != nil &&
            currentFrame != nil
    }

    private var currentFrame: CGImage? { demo ? fixture : (activeTransport == .cable ? usb.frameFeed.frame : session.frame) }
    private var snapshot: GH7MobileWirelessSnapshot? {
        if demo { return demoSnapshot }
        if showcase == .ipadAudioTally { return Self.tallySnapshot }
        if showcase == .ipadPortrait { return Self.portraitSnapshot }
        if showcase == .phoneGuideScope || showcase == .phoneDockAudio { return Self.meterAlignmentSnapshot }
        if showcase?.live == true { return tablet ? Self.tabletSnapshot : Self.phoneSnapshot }
        if opticalClosing { return frozenSnapshot }
        return activeTransport == .cable ? usb.snapshot : session.snapshot
    }
    private var recording: Date? {
        if let intent = recordIntent { return intent.active ? (snapshot?.recordingStart ?? intent.timestamp) : nil }
        return snapshot?.recordingStart
    }
    private var roleMotion: Animation { reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.78) }
    private let recLive = MobileCinemaGlass.red
    private let recIdle = Color(red: 158 / 255, green: 23 / 255, blue: 20 / 255)
    private var menuOpen: Bool { snapshot?.menu == true }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.48, dampingFraction: 0.81) }
    private var blue: Color { MobileCinemaGlass.blue }
    private var panelBackground: Color { .init(red: 13 / 255, green: 16 / 255, blue: 23 / 255) }

    private var peakingColor: MobilePeakingColor { showcase?.settings == true ? .red : preferredPeakingColor }

    private var aiSimulated: Bool { demo || showcase?.ai == true }
    private var allowsAI: Bool {
        (aiSimulated || (!offline && activeTransport != nil && inMonitor)) &&
            !opticalClosing && !flowPlaybackPresented && !monitorPresentation.clean && !menuOpen &&
            menuIntent?.open != true && !magnified && snapshot?.switchingQuality != true &&
            snapshot?.switchingRecordingFormat != true
    }

    private var holdsDisplayAwake: Bool {
        MobileDisplayWakePolicy.shouldHold(enabled: keepScreenAwake, offline: offline,
            foreground: scenePhase == .active, monitoring: activeTransport != nil,
            recording: recording != nil, transmitting: transmitter.isTransmitting)
    }

    var body: some View {
        withTransmitter(withVisualEffects(cinematicScene))
            .sheet(isPresented: $aiSettings) { MobileAISettingsView(offline: offline) }
            .onAppear {
                if openingPending { playOpening() }
            }
            .task(id: bootPlayback?.endsAt) { await awaitBootCompletion() }
            .onChange(of: holdsDisplayAwake, initial: true) { _, active in
                UIApplication.shared.isIdleTimerDisabled = active
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                UIApplication.shared.isIdleTimerDisabled = false
                usb.applicationWillTerminate()
                recorder.applicationWillTerminate(autoClear: autoClearProxyOnExit)
            }
            .task {
                recorder.prepareAtLaunch(autoClear: autoClearProxyOnExit)
                if !offline { await recorder.loadLibrary() }
            }
    }

    private var stageCanvas: some View {
        GeometryReader { proxy in
            let layout = MobileCinemaLayout(tablet: tablet, size: proxy.size, leadingInset: proxy.safeAreaInsets.leading,
                                            trailingInset: proxy.safeAreaInsets.trailing, topInset: proxy.safeAreaInsets.top)
            ZStack {
                if inMonitor {
                    monitor(layout: layout)
                        .allowsHitTesting(!flowPlaybackPresented && !opticalClosing)
                        .accessibilityHidden(flowPlaybackPresented || opticalClosing)
                        .transition(.identity)
                }
                if opticalClosing { frozenMonitor(in: proxy.size, layout: layout) }
                if !inMonitor { standby.transition(opticalClosing ? .identity : .opacity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                if opticalClosing && monitorVisible && activeTransport == nil {
                    connectionControl(matching: false).padding(16)
                }
            }
            .overlay {
                if canUseCameraMedia && !opticalClosing {
                    GH7FlowPlaybackLayer(playback: usb.flowPlayback, enabled: canStartFlowPlayback,
                                         play: startFlowPlayback)
                }
            }
        }
        .coordinateSpace(name: "mobile.opticalStage")
        .environment(\.mobileOpticalFlight, opticalReveal.flight)
        .environment(\.mobileHeroProgress, monitorVisible ? 1 : 0)
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
    }

    private var cameraSessionEvents: some View {
        stageCanvas
        .modifier(MobileCinemaMediaEvents(wireless: session, usb: usb, mode: snapshot?.usbMode,
            onFrame: { frame, transport in
                if activeTransport == transport { receiveFrame(frame, from: transport) }
            }, onSnapshot: { snapshot, transport in
                if showcase == nil && activeTransport == transport {
                    liveSnapshots.remember(snapshot)
                    observeProxy(snapshot)
                }
            }, modeChanged: {
                if let mediaSource { self.mediaSource = mediaPolicy.resolve(mediaSource) }
            }))
        .modifier(MobileCinemaCaptureEvents(recordingStart: snapshot?.recordingStart, recordIntentID: recordIntent?.id,
            absorptionPulse: absorptionPulse, menuOpen: menuOpen, menuIntentID: menuIntent?.id,
            recordingChanged: recordingChanged, expireRecordIntent: expireRecordIntent, pulseAbsorption: pulseAbsorption,
            menuChanged: menuChanged, expireMenuIntent: expireMenuIntent))
        .onReceive(usb.flowPlayback.$state.map { $0 != .idle }.removeDuplicates()) { presented in
            if flowPlaybackPresented && !presented { linkCadence.reset() }
            flowPlaybackPresented = presented
        }
        .onChange(of: activeTransport) { _, transport in transportChanged(to: transport) }
        .task(id: opticalReveal.flight) { await finishOpticalFlight(opticalReveal.flight) }
        .onChange(of: session.connectedPeer?.permission) { previous, permission in
            guard let previous, let permission, previous != permission else { return }
            withAnimation(roleMotion) {
                if permission == .monitor {
                    if case .dial? = panel { panel = nil }
                    if panel == .focus { panel = nil }
                }
            }
            rolePulse = UUID()
            showNotice(permission == .master ? "已获得主控权限" : "已切换为仅监看")
        }
        .task(id: rolePulse) {
            guard rolePulse != nil, !reduceMotion else { return }
            withAnimation(roleMotion) { rolePulsing = true }
            do { try await Task.sleep(for: .milliseconds(145)) } catch { return }
            withAnimation(roleMotion) { rolePulsing = false }
        }
        .onChange(of: snapshot?.error) { _, error in
            guard let error else { return }
            showNotice(error)
            recordIntent = nil
            menuIntent = nil
            if gateWaiting, let format = snapshot?.recordingFormat, let target = gateFormat(format) {
                completeGate(toward: target)
            }
        }
        .onChange(of: snapshot?.body.remainingRaw) { _, remaining in
            if let remaining, remaining < UInt32.max - 1 { remainingReference = max(remainingReference, remaining) }
        }
        .onChange(of: allowsAI) { _, available in
            if !available { aiAssistant.close() }
        }
        .onChange(of: panel) { previous, next in
            if next != nil { aiAssistant.close() }
            guard showcase == nil, !demo else { return }
            let camera = next != .media && next != .settings && next != .workflow(.body)
            usb.setOpticalMagnifyAvailable(camera)
            if !camera && previous != .media && previous != .settings && activeTransport == .wifi &&
                snapshot?.opticalMagnifyActive != nil {
                _ = send(.opticalMagnifyEnd)
            }
        }
    }

    private var cinematicScene: some View {
        cameraSessionEvents
        .onChange(of: magnified) { _, active in
            if active { focusPoint = nil }
        }
        .onChange(of: snapshot?.recordingFormat) { before, after in
            guard inMonitor, let before, let after, before != after,
                  let format = gateFormat(after) else { return }
            if !gateWaiting { beginAnticipation(after, from: before) }
            pendingGateFormat = format
        }
        .task(id: gateToken) {
            guard gateToken != nil else { return }
            let waiting = gateWaiting
            do { try await Task.sleep(for: .seconds(waiting ? 3 : CinemaGateTransitionState.duration)) }
            catch { return }
            if waiting, let format = snapshot?.recordingFormat, let target = gateFormat(format) {
                completeGate(toward: target)
            } else {
                gate.clear()
                gateWaiting = false
                pendingGateFormat = nil
                gateToken = nil
            }
        }
        .onChange(of: session.lastError) { _, error in
            if let error { connectionError(error, prefix: "wifi-") }
        }
        .onChange(of: usb.error) { _, error in
            if let error { connectionError(error, prefix: "usb-") }
        }
        .onChange(of: usb.phase) { _, phase in
            if phase == .idle && resumeUSBDiscoveryAfterClose {
                resumeUSBDiscoveryAfterClose = false
                if listOpen && selected == nil { usb.startDiscovery() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            let background = phase == .background
            if background {
                aiAssistant.close()
                stopTransmission()
                resumeUSBDiscoveryAfterClose = false
                if usb.phase == .discovering || usb.phase == .connecting {
                    selected = nil
                    listOpen = false
                    session.stopDiscovery()
                }
            }
            session.applicationPhaseChanged(background: background)
            usb.applicationPhaseChanged(background: background)
        }
        .onDisappear {
            aiAssistant.resetSession()
            liveFrames.clear()
            liveSnapshots.clear()
            frozenSnapshot = nil
            session.stop()
            usb.disconnect()
            recorder.observe(nil)
            noticeTask?.cancel()
            focusTask?.cancel()
        }
        .task { await prepareShowcase() }
        .task(id: demoFocus.state.activeRack?.beganAt) {
            guard let rack = demoFocus.state.activeRack else { return }
            do { try await Task.sleep(for: .seconds(rack.duration)) } catch { return }
            if demoFocus.state.activeRack == rack { demoFocus.confirm(rack.target) }
        }
    }

    private func recordingChanged(_ previous: Date?, _ now: Date?) {
        guard showcase == nil else { return }
        let stoppingIntent = recordIntent?.active == false
        recordIntent = nil
        if previous != nil && now == nil && !stoppingIntent { absorptionPulse = UUID() }
    }

    private func expireRecordIntent() async {
        guard let intent = recordIntent else { return }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        if recordIntent?.id == intent.id { recordIntent = nil }
    }

    private func pulseAbsorption() async {
        guard absorptionPulse != nil, !reduceMotion else { return }
        do { try await Task.sleep(for: .milliseconds(430)) } catch { return }
        withAnimation(.easeOut(duration: 0.05)) { absorbed = true }
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        withAnimation(.easeOut(duration: 0.15)) { absorbed = false }
    }

    private func menuChanged(_ opened: Bool) {
        if menuIntent?.open == opened { menuIntent = nil }
        if opened { panel = nil; focusPoint = nil }
    }

    private func expireMenuIntent() async {
        guard let intent = menuIntent else { return }
        do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
        if menuIntent?.id == intent.id { menuIntent = nil }
    }

    private func withVisualEffects<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: snapshot?.recordingFormat) { old, new in
                guard old != nil, new != nil, !reduceMotion else { return }
                formatPulseID = UUID()
            }
            .task(id: formatPulseID) { await pulseFormatBadge() }
            .task(id: shutterID) { await flashShutter() }
            .overlay(alignment: .top) {
                if let notice {
                    Text(notice).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 15).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule()).padding(.top, inMonitor ? 52 : 18)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
    }

    private func pulseFormatBadge() async {
        guard formatPulseID != nil else { return }
        withAnimation(.easeOut(duration: 0.12)) { formatPulse = true }
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        withAnimation(.easeOut(duration: 0.38)) { formatPulse = false }
    }

    private func flashShutter() async {
        guard let id = shutterID else { return }
        shutterOpacity = 0.88
        do { try await Task.sleep(for: .milliseconds(28)) } catch { return }
        withAnimation(.easeOut(duration: 0.16)) { shutterOpacity = 0 }
        do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
        if shutterID == id { shutterID = nil }
    }

    private func withTransmitter<Content: View>(_ content: Content) -> some View {
        content
            .onAppear {
                usb.onPreviewJPEG = { [weak transmitter = transmitter] bytes in
                    transmitter?.publishJPEG(bytes)
                }
                transmitter.onCommand = { [weak usb = usb] command in
                    guard let usb, usb.phase == .streaming else { return }
                    usb.send(command)
                }
            }
            .onReceive(usb.$snapshot) { value in
                if let value, usb.phase == .streaming { transmitter.publishSnapshot(value) }
            }
            .onChange(of: usb.phase) { _, phase in
                if phase != .streaming { stopTransmission() }
            }
            .onChange(of: transmitter.peers.map(\.id)) { previous, current in
                if !Set(current).subtracting(previous).isEmpty {
                    withAnimation(roleMotion) { peerArrivalNotice = UUID() }
                }
            }
            .onChange(of: transmitter.lastError) { _, error in
                if let error { showNotice(error) }
            }
            .task(id: peerArrivalNotice) {
                guard let notice = peerArrivalNotice else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if peerArrivalNotice == notice { withAnimation(roleMotion) { peerArrivalNotice = nil } }
            }
            .overlay(alignment: .bottom) {
                if peerArrivalNotice != nil, inMonitor {
                    Text("设备已连入 · 点左侧无线图标可切换主控")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 15).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, (scopeExpanded ? (tablet ? 166 : 108) : (tablet ? 60 : 48)) + 12)
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onDisappear {
                stopTransmission()
                usb.onPreviewJPEG = nil
                transmitter.onCommand = nil
            }
    }

    private func setTransmission(_ enabled: Bool) {
        guard showcase == nil else { return }
        if enabled {
            guard usb.phase == .streaming, let snapshot = usb.snapshot else { return }
            transmitter.start(name: UIDevice.current.name, kind: tablet ? .ipad : .iphone,
                              usbStreaming: true, cameraModel: snapshot.model ?? "相机",
                              format: snapshot.recordingFormat?.summary)
            transmitter.publishSnapshot(snapshot)
        } else {
            stopTransmission()
        }
    }

    private func stopTransmission() {
        guard transmitter.isTransmitting else { return }
        withAnimation(roleMotion) { transmitter.stop(); peerArrivalNotice = nil }
    }

    private func prepareShowcase() async {
        guard demo || (showcase?.live == true && showcase?.media == false) else { return }
        let picture = Self.showcaseFrame(brightEdge: !tablet)
        fixture = picture
        if aiSimulated, let picture {
            aiAssistant.useShowcase(.mobile(frame: picture, open: showcase?.ai == true,
                                            opacity: showcase == .iphoneM2AIMax ? 1 : 0.55))
        }
        if let picture { scope.submit(picture, peaking: peakEnabled, tint: peakingColor.rgba) }

        if demo, let url = Bundle.main.url(forResource: "request-8-declared-image", withExtension: "jpg"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            demoMenuFrame = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard showcase == .phoneMenuGenie,
              let url = Bundle.main.url(forResource: "request-8-declared-image", withExtension: "jpg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let menu = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        if let retina = await MenuRetinaEnhancer().enhance(menu) {
            menuShowcase = MobileMenuShowcase(image: retina, progress: MobileGenieTiming.showcase)
        }
    }

    private var standby: MobileCinemaStandbyBootSurface {
        MobileCinemaStandbyBootSurface(playback: bootPlayback, pending: openingPending,
            staticMidflight: showcase == .phoneBootMidflight, expanded: listOpen,
            hero: reduceMotion ? nil : hero, connections: AnyView(connectCapsule),
            closeConnections: { if listOpen { closeList() } }, skip: skipOpening)
    }

    private func playOpening() {
        guard !demo, showcase == nil, !inMonitor, bootPlayback == nil else { return }
        if listOpen { closeList() }
        bootPlayback = MobileCinemaBootPlayback(motion: reduceMotion ? .reduced : .cinematic,
                                                 startedAt: ProcessInfo.processInfo.systemUptime)
        openingPending = false
    }

    private func skipOpening() {
        bootPlayback?.skip(at: ProcessInfo.processInfo.systemUptime)
    }

    private func awaitBootCompletion() async {
        guard let playback = bootPlayback else { return }
        let remaining = max(0, playback.endsAt - ProcessInfo.processInfo.systemUptime)
        do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
        if bootPlayback == playback { bootPlayback = nil }
    }

    private var connectCapsule: some View { connectionControl(matching: true) }

    private func connectionControl(matching: Bool) -> some View {
        Group {
            if listOpen {
                VStack(spacing: 3) {
                    if showcase == .ipadConnect || showcase == .phoneUSBConnect {
                        connectionRow(transport: .cable, name: "DC-GH7", id: nil) {}
                        connectionRow(transport: .wifi, name: "DC-GH7", id: nil) {}
                    } else if let selected, selected.hasPrefix("usb-"), usb.phase == .connecting {
                        connectionRow(transport: .cable, name: MobileCinemaDemoLaunch.cameraName(usb.snapshot?.model ?? selectedCameraName), id: selected) {
                            selectConnection(selected) {}
                        }
                    } else if usb.devices.isEmpty && session.peers.isEmpty {
                        ProgressView().tint(.white.opacity(0.64))
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .accessibilityLabel("正在查找相机")
                    } else {
                        ScrollView {
                            VStack(spacing: 3) {
                                ForEach(usb.devices) { device in
                                    let id = "usb-" + device.id
                                    connectionRow(transport: .cable, name: MobileCinemaDemoLaunch.cameraName(device.name), id: id) {
                                        selectConnection(id) {
                                            selectedCameraName = device.name
                                            session.stopDiscovery()
                                            usb.connect(device)
                                        }
                                    }
                                    .disabled(selected != nil && selected != id)
                                }
                                ForEach(session.peers) { peer in
                                    let id = "wifi-" + peer.id.uuidString
                                    connectionRow(transport: .wifi, name: MobileCinemaDemoLaunch.cameraName(peer.cameraModel), id: id) {
                                        selectConnection(id) {
                                            usb.stopDiscovery()
                                            session.connect(peer.id)
                                        }
                                    }
                                    .disabled(selected != nil && selected != id)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .frame(height: CGFloat(min(usb.devices.count + session.peers.count, 3) * 47 - 3))
                    }
                }
                .padding(5)
                .frame(width: 256)
            } else {
                Button {
                    withAnimation(motion) { listOpen = true }
                    startDiscovery()
                } label: {
                    Text("连接").font(.system(size: 13, weight: .semibold))
                        .frame(width: 112, height: 44).contentShape(Capsule())
                }
                .buttonStyle(MobileCinemaButtonStyle())
                .contextMenu {
                    if let toggleDemo, MobileCinemaDemoLaunch.canEnter(usbIdle: usb.phase == .idle,
                        wirelessActive: session.connectedPeer != nil, awaitingConnection: selected != nil) {
                        Button {
                            usb.stopDiscovery()
                            session.stopDiscovery()
                            toggleDemo()
                        } label: { Label("无相机 UI 预览", systemImage: "rectangle.viewfinder") }
                    }
                    Button { withAnimation(motion) { panel = .media } } label: {
                        Label("浏览本地素材", systemImage: "play.rectangle")
                    }
                    Button("AI 副导设置", systemImage: "sparkles", action: openAISettings)
                    Button(action: playOpening) {
                        Label("重播开机动画", systemImage: "arrow.counterclockwise")
                    }
                }
                .accessibilityAction(named: Text("浏览本地素材")) {
                    withAnimation(motion) { panel = .media }
                }
            }
        }
        .background(panelBackground.opacity(0.90), in: RoundedRectangle(cornerRadius: listOpen ? 17 : 22))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: listOpen ? 17 : 22))
        .overlay { RoundedRectangle(cornerRadius: listOpen ? 17 : 22).strokeBorder(.white.opacity(0.20), lineWidth: 0.5).allowsHitTesting(false) }
        .overlay {
            if matching && returningHero && opticalClosing && !listOpen {
                HStack {
                    Color.clear.frame(width: 25, height: 21).modifier(heroAnchor(.cameraGlyph))
                    Spacer()
                    Color.clear.frame(width: 25, height: 21).modifier(heroAnchor(.transport))
                }
                .padding(.horizontal, 12)
                .allowsHitTesting(false)
            }
        }
        .modifier(heroAnchor(.connectBattery, enabled: matching))
    }

    private func connectionRow(transport: MobileCinemaTransport, name: String, id: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                MobileCameraGlyph().frame(width: 25, height: 21)
                    .modifier(heroAnchor(.cameraGlyph, enabled: id != nil && id == selected))
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: transport.symbol).font(.system(size: 14, weight: .medium))
                    .frame(width: 25)
                    .modifier(heroAnchor(.transport, enabled: id != nil && id == selected))
            }
            .padding(.horizontal, 12).frame(height: 44)
            .background(selected != nil && id == selected ? blue.opacity(0.13) : .white.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityLabel(id != nil && id == selected ? "取消连接 \(name)" : "\(name)，\(transport == .wifi ? "无线" : "有线")")
    }

    private func startDiscovery() {
        guard showcase == nil else { return }
        session.startDiscovery()
        if usb.phase == .disconnecting { resumeUSBDiscoveryAfterClose = true }
        else { usb.startDiscovery() }
    }

    private func selectConnection(_ id: String, connect: () -> Void) {
        if selected == id {
            resumeUSBDiscoveryAfterClose = id.hasPrefix("usb-")
            disconnect()
            selected = nil
            startDiscovery()
        } else if selected == nil {
            selected = id
            connect()
        }
    }

    private func connectionError(_ error: String, prefix: String) {
        if selected?.hasPrefix(prefix) == true {
            selected = nil
            if listOpen && !monitorVisible {
                resumeUSBDiscoveryAfterClose = prefix == "usb-" && usb.phase != .idle
                startDiscovery()
            }
        }
        showNotice(error)
    }

    private func disconnect() {
        if demo { toggleDemo?(); return }
        if let transport = activeTransport, monitorVisible, panel != .media {
            waitingForOpticalDisconnect = transport
            startOpticalClose()
        }
        if activeTransport == .cable || selected?.hasPrefix("usb-") == true {
            stopTransmission()
            usb.disconnect()
        } else { session.disconnect() }
    }

    private func closeList() {
        resumeUSBDiscoveryAfterClose = false
        if selected != nil { disconnect(); selected = nil }
        session.stopDiscovery()
        usb.stopDiscovery()
        withAnimation(motion) { listOpen = false }
    }

    private func monitor(layout: MobileCinemaLayout) -> some View {
        let workspaceTransition: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985))
        return ZStack {
            if !monitorPresentation.showsChrome {
                cleanMonitor(layout: layout)
                    .modifier(MobileMonitorInput(handleKey: handleMonitorKey))
                    .transition(.opacity)
            } else if panel == .media {
                localMedia(layout: layout).transition(workspaceTransition)
            } else {
                cameraMonitor(layout: layout)
                    .modifier(MobileMonitorInput(handleKey: handleMonitorKey))
                    .transition(workspaceTransition)
            }
        }
        .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: panel == .media)
        .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: monitorPresentation.showsChrome)
    }

    private func handleMonitorKey(_ key: KeyPress) -> KeyPress.Result {
        guard !flowPlaybackPresented, key.modifiers.isEmpty,
              let action = MobileMonitorKey(rawValue: key.characters.lowercased()),
              action.allowed(canWrite: canWrite, menuOpen: menuOpen,
                             overlayOpen: panel != nil || cameraMenu || nearbyOpen) else { return .ignored }
        switch action {
        case .guides: cycleGuide()
        case .peaking: togglePeaking()
        case .menu: toggleCameraMenu()
        case .fullscreen: toggleCleanFullscreen()
        case .record, .space: toggleRecording()
        }
        return .handled
    }

    private func cleanMonitor(layout: MobileCinemaLayout) -> some View {
            viewfinder(layout: layout)
                .ignoresSafeArea()
                .coordinateSpace(name: "mobile.monitor")
                .overlay(alignment: .topTrailing) {
                    if monitorPresentation.showsRestore && !opticalClosing {
                        Button(action: toggleCleanFullscreen) {
                            Image(systemName: "eye")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.70))
                                .frame(width: 46, height: 44)
                                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.13), lineWidth: 0.5) }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(MobileCinemaButtonStyle())
                        .padding(.top, layout.restoreTopPadding)
                        .padding(.trailing, layout.restoreTrailingPadding)
                        .accessibilityLabel("恢复控制栏")
                    }
                }
                .transition(.opacity)
    }

    private func localMedia(layout: MobileCinemaLayout) -> some View {
        let back: (() -> Void)? = hasCameraChrome ? nil : { closePanel() }
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                if canUseCameraMedia {
                    Picker("素材来源", selection: Binding(get: { resolvedMediaSource }, set: { mediaSource = $0 })) {
                        ForEach(mediaPolicy.sources, id: \.self) { source in
                            Text(mediaSourceTitle(source)).tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 330).padding(8)
                }
                switch canUseCameraMedia ? resolvedMediaSource : mediaPolicy.defaultSource {
                case .card:
                    MobileCardMediaRoom(usb: usb, policy: mediaPolicy, showAlternative: {
                        mediaSource = mediaPolicy.defaultSource
                    })
                case .flow:
                    if canUseCameraMedia {
                        GH7FlowClipLibrary(playback: usb.flowPlayback, flowMode: snapshot?.usbMode == .flow,
                                           enabled: canStartFlowPlayback, play: startFlowPlayback)
                            .onAppear { usb.flowPlayback.markClipsRead() }
                    } else {
                        Text("请在 USB 直连主机上打开 Flow 带声回放。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(16)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .proxy:
                    MobileProxyMediaRoom(recorder: recorder, showcase: demo || showcase?.media == true, back: back)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDisappear { mediaSource = nil }
            if hasCameraChrome { makeWorkspaceRail(layout: layout) }
        }
    }

    private func mediaSourceTitle(_ source: GH7FlowMediaPolicy.Source) -> String {
        switch source {
        case .proxy: return "场记代理"
        case .card: return "相机卡"
        case .flow: return "Flow 带声回放"
        }
    }

    private func startFlowPlayback(_ clip: GH7FlowClipRecord) {
        guard canStartFlowPlayback else { return }
        dismissPopups()
        closePanel()
        usb.beginFlowPlayback(clip)
    }

    private func cameraMonitor(layout: MobileCinemaLayout) -> some View {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    makeHUD(layout: layout)
                    HStack(spacing: 0) {
                        CinemaOpticalRevealHUD(flight: opticalReveal.flight) { bezel }
                        ZStack {
                            viewfinder(layout: layout)
                            if aiAssistant.enabled && allowsAI { aiOverlay(layout: layout) }
                            if !opticalClosing { panelOverlay }
                            if nearbyOpen {
                                Color.clear.contentShape(Rectangle()).onTapGesture { dismissPopups() }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .overlay(alignment: .leading) {
                        if nearbyOpen {
                            connectionCapsule
                                .offset(x: layout.bezelWidth + 6)
                                .transition(reduceMotion ? .opacity :
                                    .offset(x: -10).combined(with: .scale(scale: 0.94, anchor: .leading)).combined(with: .opacity))
                        }
                    }
                    makeDock(layout: layout)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if monitorPresentation.showsChrome {
                    makeActionRail(layout: layout)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    CinemaOpticalRevealHUD(flight: opticalReveal.flight) { makeWorkspaceRail(layout: layout) }
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .coordinateSpace(name: "mobile.monitor")
            .onPreferenceChange(MenuOutletPreference.self) { menuOutlet = $0 }
            .overlay(alignment: .topLeading) {
                if cameraMenu {
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { dismissPopups() }
                            .padding(.top, layout.hudHeight)
                            .accessibilityHidden(true)
                        cameraActions
                            .padding(.leading, 6)
                            .padding(.top, layout.hudHeight + 2)
                            .transition(reduceMotion ? .opacity :
                                .offset(y: -5).combined(with: .scale(scale: 0.94, anchor: .topLeading)).combined(with: .opacity))
                    }
                }
            }
            .animation(motion, value: scopeExpanded)
            .animation(roleMotion, value: cameraMenu)
            .animation(roleMotion, value: nearbyOpen)
    }

    private var aiFrame: CGImage? { aiSimulated ? fixture : currentFrame }

    private func toggleAI() {
        guard allowsAI else { return }
        if !aiAssistant.enabled {
            closePanel()
            dismissPopups()
        }
        withAnimation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring) {
            aiAssistant.toggle(frame: aiFrame, context: aiContext)
        }
    }

    private func openAISettings() {
        aiAssistant.close()
        aiSettings = true
    }

    private func aiOverlay(layout: MobileCinemaLayout) -> some View {
        GeometryReader { area in
            let size = frameSize == .zero ? aiFrame.map { CGSize(width: $0.width, height: $0.height) } ?? .zero : frameSize
            MobileAIAssistantView(assistant: aiAssistant, imageRect: layout.fittedImage(in: area.size, frame: size),
                canCapture: aiFrame != nil, refresh: {
                    if allowsAI, let frame = aiFrame { aiAssistant.diagnose(frame, context: aiContext()) }
                }, saveReference: {
                    if allowsAI { aiAssistant.setReference(aiFrame) }
                }, openSettings: openAISettings, canChange: canChangeAI, change: changeAI)
        }
        .transition(.opacity)
    }

    private func aiContext() -> GH7AISceneContext {
        var metadata: [String: String] = [:]
        metadata["机型"] = snapshot?.model
        if let focalLength = snapshot?.workflow?.focalLengthMm { metadata["镜头焦段"] = "\(focalLength) mm" }
        var values: [GH7AIParameter: [UInt32]] = [:]
        for parameter in GH7AIParameter.allCases {
            if let camera = parameter.cameraParameter, let value = aiValue(parameter) {
                metadata[camera.title] = parameter.label(value)
            }
            values[parameter] = aiChoices(parameter)
        }
        return GH7AISceneContext(metadata: metadata, allowedValues: values)
    }

    private func aiValue(_ parameter: GH7AIParameter) -> UInt32? {
        if parameter == .peaking { return peakEnabled ? 1 : 0 }
        return parameter.cameraParameter.flatMap { snapshot?.parameters[$0.rawValue] }
    }

    private func aiChoices(_ parameter: GH7AIParameter) -> [UInt32] {
        guard allowsAI else { return [] }
        if parameter == .peaking { return [0, 1] }
        guard let camera = parameter.cameraParameter else { return [] }
        if demo { return demoSnapshot?.capabilities[camera.rawValue]?.choices ?? [] }
        return activeTransport == .cable ? usb.verifiedExposureChoices(for: camera) : []
    }

    private func canChangeAI(_ item: GH7AIDiagnosisItem) -> Bool {
        guard let adjustment = item.cameraAction, let current = aiValue(adjustment.parameter) else { return false }
        let choices = aiChoices(adjustment.parameter)
        if let receipt = aiAssistant.receipts[item.index] {
            return current == receipt.adjustment.value && choices.contains(receipt.originalValue)
        }
        return current != adjustment.value && choices.contains(adjustment.value)
    }

    private func changeAI(_ item: GH7AIDiagnosisItem) {
        guard canChangeAI(item), let adjustment = item.cameraAction, let original = aiValue(adjustment.parameter) else { return }
        aiAssistant.change(item, original: original) { parameter, expected, value in
            guard aiValue(parameter) == expected, aiChoices(parameter).contains(value) else { throw GH7AIError.staleAdjustment }
            if parameter == .peaking { setPeaking(value == 1); return }
            guard let camera = parameter.cameraParameter else { throw GH7AIError.unavailable }
            if demo { applyDemo(.write(parameter: camera.rawValue, value: value)); return }
            do {
                try await usb.writeVerifiedExposure(camera, expected: expected, value: value)
            } catch MobileVerifiedExposureError.stale {
                throw GH7AIError.staleAdjustment
            } catch MobileVerifiedExposureError.unconfirmed {
                throw GH7AIError.unconfirmedWrite
            } catch MobileVerifiedExposureError.unavailable {
                throw GH7AIError.unavailable
            }
        }
    }

    private func dismissPopups() {
        withAnimation(roleMotion) { cameraMenu = false; nearbyOpen = false }
    }

    private func makeHUD(layout: MobileCinemaLayout) -> MobileCinemaHUD {
        let activeDial: MobileCinemaParameter?
        if case .dial(let parameter) = panel { activeDial = parameter }
        else { activeDial = nil }
        return MobileCinemaHUD(layout: layout, snapshot: snapshot, activeDial: activeDial,
            canWrite: canWrite, recording: recording, tallyShowcase: showcase == .ipadAudioTally,
            peakEnabled: peakEnabled, peakingColor: peakingColor, formatPulse: formatPulse,
            batteryLabel: batteryLabel, batteryTint: batteryTint, panelBackground: panelBackground,
            blue: blue, recLive: recLive, roleMotion: roleMotion, motion: motion,
            cameraAnchor: heroAnchor(.cameraGlyph), batteryAnchor: heroAnchor(.connectBattery),
            openCamera: { withAnimation(roleMotion) { nearbyOpen = false; cameraMenu.toggle() } },
            openFormat: { toggle(.format) }, openWorkflow: { toggle(.workflow($0)) },
            restoredLUT: restoreLUT && GH7MonitorLog(photoStyle: snapshot?.workflow?.value(.photoStyle)) != nil,
            openDial: { dial in
                if canWrite && !menuOpen { toggle(.dial(dial)) }
                else if !canWrite { showNotice("仅监看 · 由主机授予主控权限后可调节") }
            })
    }

    private var batteryLabel: String {
        if let percent = snapshot?.body.batteryPercent { return "\(percent)%" }
        return showcase == nil ? "—" : "88%"
    }

    private var batteryTint: Color {
        switch snapshot?.body.batteryPercent {
        case let percent? where percent < 15: return MobileCinemaGlass.red.opacity(0.84)
        case .some: return .white.opacity(0.16)
        case .none: return .white.opacity(0.08)
        }
    }

    private func cinemaPopup<Content: View>(_ radius: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content()
            .background(panelBackground.opacity(0.92), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.55), radius: 18, y: 7)
    }

    private var cameraActions: some View {
        cinemaPopup(11) {
            VStack(alignment: .leading, spacing: 0) {
                if let mode = snapshot?.usbMode {
                    Text(mode.label).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62)).padding(.vertical, 6)
                }
                Button {
                    dismissPopups()
                    refreshCamera()
                } label: {
                    Label("刷新机身参数", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                }
                Button(role: .destructive) {
                    dismissPopups()
                    disconnect()
                } label: {
                    Label("断开连接", systemImage: "power")
                        .foregroundStyle(recLive)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(MobileCinemaButtonStyle()).font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 13).padding(.vertical, 3).frame(width: 180)
        }
    }

    private var bezel: some View {
        let wired = displayedTransport == .cable
        let connected = session.connectedPeer != nil || (showcase?.live == true && !wired)
        let active = wired ? transmitting : connected
        return ZStack(alignment: .trailing) {
            Color.black
            Rectangle().fill(.white.opacity(0.09)).frame(width: 0.5).allowsHitTesting(false)
            MobileWirelessRailButton(active: active, transmitting: wired && transmitting, expanded: nearbyOpen, tint: blue,
                title: wired ? "无线发射" : "无线连接",
                status: wired ? (active ? "发射中" : "未发射") : (active ? "已连接" : "未连接")) {
                withAnimation(roleMotion) { cameraMenu = false; nearbyOpen.toggle() }
            }
        }
        .frame(width: 30)
        .animation(roleMotion, value: active)
    }

    @ViewBuilder private var connectionCapsule: some View {
        if displayedTransport == .cable { transmitterCapsule }
        else { wirelessCapsule }
    }

    private var transmitterCapsule: some View {
        cinemaPopup(16) {
            VStack(alignment: .leading, spacing: 4) {
                CinemaWirelessTransmissionButton(transmitting: transmitting, tint: blue, hitHeight: 44) {
                    setTransmission(!transmitting)
                }
                if transmitting && !transmittingPeers.isEmpty {
                    let rowWidth = min(200, CGFloat(transmittingPeers.count) * 84 + CGFloat(transmittingPeers.count - 1) * 10)
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            ForEach(transmittingPeers) { peer in
                                MobileTransmitterPeerTile(peer: peer, blue: blue,
                                    changeRole: {
                                        transmitter.setPermission(peer.permission == .master ? .monitor : .master,
                                                                  for: peer.id)
                                    },
                                    disconnect: { transmitter.disconnect(peer.id) })
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: rowWidth, height: 120)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .animation(roleMotion, value: transmitting)
    }

    private var wirelessCapsule: some View {
        cinemaPopup(16) {
            if session.connectedPeer != nil || showcase == .phoneHostCapsule {
                VStack(spacing: 6) {
                    Image(systemName: MobileTransmitterPeerTile.icon(for: session.connectedPeer?.kind ?? .mac))
                        .font(.system(size: 22))
                        .frame(width: 53, height: 53)
                        .foregroundStyle(canWrite ? .white : .black)
                        .background(canWrite ? blue : .white, in: Circle())
                        .shadow(color: canWrite ? blue.opacity(0.5) : .clear, radius: 9)
                        .scaleEffect(rolePulsing ? 1.08 : 1)
                        .overlay {
                            Circle().strokeBorder(blue.opacity(rolePulsing ? 0.68 : 0), lineWidth: 1)
                                .scaleEffect(rolePulsing ? 1.22 : 0.98)
                                .allowsHitTesting(false)
                        }
                        .modifier(MobileWirelessAvatarActions(role: .receiving, disconnect: nil))
                        .accessibilityHidden(true)
                    Text(session.connectedPeer?.name ?? "MacBook · GH7")
                        .font(.system(size: 11, weight: .medium)).lineLimit(1).frame(maxWidth: 140)
                    Label(canWrite ? "主控" : "监看", systemImage: canWrite ? "crown.fill" : "eye.fill")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(canWrite ? .white : .white.opacity(0.82))
                        .contentTransition(.opacity)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(canWrite ? blue.opacity(0.22) : .white.opacity(0.1), in: Capsule())
                        .overlay { Capsule().strokeBorder(canWrite ? blue.opacity(0.5) : .white.opacity(0.15), lineWidth: 0.5) }
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(12)
            } else if session.isBrowsing {
                MobileWirelessSearchStatus(tint: blue)
            } else {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("未连接主机")
            }
        }
        .animation(roleMotion, value: canWrite)
    }

    private func viewfinder(layout: MobileCinemaLayout) -> some View {
        Group {
            if opticalClosing { Color.black }
            else if displayedTransport == .cable { frameCanvas(usb.frameFeed, layout: layout) }
            else { frameCanvas(session.frameFeed, layout: layout) }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: MobileOpticalViewport.self,
                    value: proxy.frame(in: .named("mobile.opticalStage")))
            }
        }
        .onPreferenceChange(MobileOpticalViewport.self) { rect in
            if !opticalClosing { liveViewport.remember(rect) }
        }
    }

    @ViewBuilder private func frozenMonitor(in size: CGSize, layout: MobileCinemaLayout) -> some View {
        if let frame = liveFrames.lastLiveFrame {
            let viewport = frozenViewport ?? CGRect(origin: .zero, size: size)
            let rect = layout.fittedImage(in: viewport.size, frame: CGSize(width: frame.width, height: frame.height))
            CinemaOpticalRevealVideo(flight: opticalReveal.flight) {
                Image(decorative: frame, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .frame(width: rect.width, height: rect.height)
            }
            .position(x: viewport.minX + rect.midX, y: viewport.minY + rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var demoFrame: CGImage? {
        guard demo else { return nil }
        if menuOpen { return demoMenuFrame ?? fixture }
        guard magnified, let original = fixture, let focus = snapshot?.opticalFocus, focus.assist == .zoom else { return fixture }
        let width = max(1, Int(CGFloat(original.width) / focus.zoomFactor))
        let height = max(1, Int(CGFloat(original.height) / focus.zoomFactor))
        let x = min(max(0, Int(magnifyPoint.x) * original.width / 1000 - width / 2), original.width - width)
        let y = min(max(0, Int(magnifyPoint.y) * original.height / 1000 - height / 2), original.height - height)
        return original.cropping(to: CGRect(x: x, y: y, width: width, height: height)) ?? original
    }

    private func frameCanvas<Feed: MobileCinemaFrameSource>(_ feed: Feed, layout: MobileCinemaLayout) -> some View {
        TimelineView(.animation(paused: gateToken == nil || showcase != nil)) { _ in
            let gateFrame = showcase == .ipadFluidGate
                ? Self.gateShowcase.frame(reduceMotion: reduceMotion)
                : gate.sample(at: ProcessInfo.processInfo.systemUptime, reduceMotion: reduceMotion)
            MobileLiveFrameCanvas(feed: feed, scope: scope, fallback: demoFrame ?? fixture, layout: layout,
                                  opticalFlight: opticalReveal.flight,
                                  gateFrame: gateFrame, recording: recording != nil,
                                  guide: monitorPresentation.clean ? .off : guide,
                                  peaking: peakEnabled && !monitorPresentation.clean,
                                  clean: monitorPresentation.clean, menu: menuOpen, menuIntent: menuIntent?.open,
                                  outlet: monitorPresentation.clean ? nil : menuOutlet, menuShowcase: menuShowcase,
                                  tallyShowcaseProgress: showcase == .ipadAudioTally ? 0.95 : nil,
                                  focusPoint: monitorPresentation.clean ? nil : focusPoint, focusMarkID: focusMarkID,
                                  shutterOpacity: shutterOpacity,
                                  buildsLoupe: showcase == .iphoneLoupe,
                                  workflow: snapshot?.workflow, levelEnabled: levelEnabled,
                                  swapLevelAxes: swapLevelAxes, flipLevelRoll: flipLevelRoll, flipLevelPitch: flipLevelPitch,
                                  localLog: restoreLUT ? GH7MonitorLog(photoStyle: snapshot?.workflow?.value(.photoStyle)) : nil,
                                  magnified: magnified, magnifyPoint: magnifyPoint, canMoveMagnification: canMagnify,
                                  opticalFocus: snapshot?.opticalFocus,
                                  selectAssist: { assist in
                                      _ = send(.opticalMagnifyAssist(assist, x: magnifyPoint.x, y: magnifyPoint.y))
                                  },
                                  stepRatio: { _ = send(.opticalMagnifyRatio($0)) },
                                  magnifyPan: { translation, rect, began, final in
                                      panMagnification(translation, in: rect, began: began, final: final)
                                  },
                                  magnifyJump: { point, final in
                                      jumpMagnification(point, final: final)
                                  },
                                  togglePeaking: { peakEnabled.toggle() },
                                  endMagnification: {
                                      magnifyPoint = .center
                                      magnifyPanOrigin = nil
                                      _ = send(.opticalMagnifyEnd)
                                  },
                                  sizeChanged: { frameSize = $0 },
                                  tap: { location, rect, displayingMenu in
                if displayingMenu {
                    guard canWrite, menuOpen else { return false }
                    guard supportsCameraMenu else { return false }
                    if let point = GH7MenuGeometry.menuPoint(location, in: rect) {
                        return send(.touch(x: point.x, y: point.y))
                    }
                    if send(.menu(false)) { menuIntent = MenuIntent(open: false) }
                    return false
                }
                if aiAssistant.enabled { aiAssistant.selected = nil }
                if let panel, panel != .focus { closePanel(); return false }
                guard !magnified, canWrite, let point = layout.focus(at: location, in: rect) else { return false }
                if send(.touchAF(x: point.x, y: point.y)) { showFocus(at: location) }
                return false
            }, toggleFullscreen: {
                guard panel == nil, !nearbyOpen, !cameraMenu, !menuOpen else { return }
                toggleCleanFullscreen()
            })
        }
    }

    private func toggleMagnification() {
        guard canMagnify else { return }
        magnifyPoint = .center
        magnifyPanOrigin = nil
        if magnified { _ = send(.opticalMagnifyEnd) }
        else { _ = send(.opticalMagnifyStart(x: 500, y: 500)) }
    }

    private func panMagnification(_ translation: CGSize, in rect: CGRect, began: Bool, final: Bool) {
        guard canMagnify, magnified else { return }
        if began || magnifyPanOrigin == nil { magnifyPanOrigin = magnifyPoint }
        let origin = magnifyPanOrigin ?? magnifyPoint
        let point = origin.panned(by: translation, in: rect, zoomFactor: snapshot?.opticalFocus?.zoomFactor ?? 4)
        magnifyPoint = point
        if final { magnifyPanOrigin = nil }
        magnifyDrag.offer(point)
        let due = magnifyDrag.take(at: ProcessInfo.processInfo.systemUptime)
        if let target = final ? point : due {
            _ = send(.opticalMagnifyMove(x: target.x, y: target.y))
        }
    }

    private func jumpMagnification(_ point: GH7OpticalPoint, final: Bool) {
        guard canMagnify, magnified else { return }
        let clamped = point.clamped(zoomFactor: snapshot?.opticalFocus?.zoomFactor ?? 4)
        magnifyPoint = clamped
        magnifyPanOrigin = nil
        magnifyDrag.offer(clamped)
        let due = magnifyDrag.take(at: ProcessInfo.processInfo.systemUptime)
        if let target = final ? clamped : due {
            _ = send(.opticalMagnifyMove(x: target.x, y: target.y))
        }
    }

    private static let gateShowcase = CinemaGateShowcase(fromAspect: 16.0 / 9,
        to: CinemaGateFormat(aspectRatio: 4.0 / 3, title: "5.8K · 4:3 OPEN GATE",
                             primary: "29.97 fps", secondary: "4:2:2 10-bit · 200 Mbps", isProRes: false), elapsed: 0.175)

    private func gateFormat(_ format: GH7RecordingFormat) -> CinemaGateFormat? {
        guard format.width > 0, format.height > 0 else { return nil }
        return CinemaGateFormat(aspectRatio: Double(format.width) / Double(format.height),
                                title: format.resolutionBadge + " · " + format.aspectBadge,
                                primary: format.fpsLabel + " fps", secondary: format.summary,
                                isProRes: format.summary.contains("ProRes"))
    }

    private func beginAnticipation(_ desired: GH7RecordingFormat, from current: GH7RecordingFormat) {
        guard let format = gateFormat(desired), let source = gateFormat(current) else { return }
        gate.anticipate(fromAspect: source.aspectRatio, to: format, at: ProcessInfo.processInfo.systemUptime)
        pendingGateFormat = nil
        gateWaiting = true
        gateToken = UUID()
    }

    private func completeGate(toward format: CinemaGateFormat) {
        gate.begin(fromAspect: format.aspectRatio, to: format, at: ProcessInfo.processInfo.systemUptime)
        pendingGateFormat = nil
        gateWaiting = false
        gateToken = UUID()
    }

    private func transportChanged(to transport: MobileCinemaTransport?) {
        if !aiSimulated { aiAssistant.resetSession() }
        if let transport {
            waitingForOpticalDisconnect = nil
            if transport == .wifi { usb.stopDiscovery() }
            session.stopDiscovery()
            acceptLiveFrame(transport == .cable ? usb.frameFeed.frame : session.frameFeed.frame, from: transport)
        } else {
            waitingForOpticalDisconnect = nil
            selected = nil
            if opticalClosing { return }
            if monitorVisible, panel != .media { startOpticalClose() }
            else { settleOpticalStandby() }
        }
    }

    private func acceptLiveFrame(_ frame: CGImage?, from transport: MobileCinemaTransport) {
        guard !offline, showcase == nil, waitingForOpticalDisconnect == nil,
              let frame, !(frame.width == 960 && frame.height == 640),
              !flowPlaybackPresented else { return }
        if transport != monitorTransport || !monitorVisible || opticalClosing {
            opticalReveal.start(.opening, at: ProcessInfo.processInfo.systemUptime, reduceMotion: reduceMotion)
            monitorTransport = transport
            returningHero = false
            withAnimation(motion) { monitorVisible = true }
            frozenViewport = nil
            frozenSnapshot = nil
        }
        if !magnified { liveFrames.remember(frame) }
    }

    private func startOpticalClose() {
        guard !offline, showcase == nil, monitorVisible, !opticalClosing else { return }
        guard liveFrames.lastLiveFrame != nil else { settleOpticalStandby(); return }
        frozenSnapshot = liveSnapshots.lastLiveFrame ?? snapshot
        frozenViewport = liveViewport.lastLiveFrame
        opticalReveal.start(.closing, at: ProcessInfo.processInfo.systemUptime, reduceMotion: reduceMotion)
        if opticalReveal.flight == nil { settleOpticalStandby(); return }
        gate.clear()
        gateToken = nil
        gateWaiting = false
        pendingGateFormat = nil
        nearbyOpen = false
        cameraMenu = false
    }

    private func finishOpticalFlight(_ flight: CinemaOpticalRevealFlight?) async {
        guard let flight else { return }
        if flight.direction == .closing {
            let handoff = flight.standbyHeroHandoff
            do { try await Task.sleep(for: .seconds(max(0, handoff - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            guard opticalReveal.flight == flight else { return }
            let remaining = max(0.08, flight.deadline - handoff)
            let animation: Animation = flight.reducedMotion ? .easeOut(duration: remaining)
                : .spring(duration: remaining, bounce: 0.12)
            returningHero = true
            withAnimation(animation) { monitorVisible = false }
        }
        let delay = max(0, flight.deadline - ProcessInfo.processInfo.systemUptime)
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        guard opticalReveal.finish(flight), flight.direction == .closing else { return }
        settleOpticalStandby()
    }

    private func settleOpticalStandby() {
        liveFrames.clear()
        liveSnapshots.clear()
        liveViewport.clear()
        frozenViewport = nil
        returningHero = false
        frozenSnapshot = nil
        monitorTransport = nil
        opticalReveal = CinemaOpticalRevealState()
        withAnimation(.easeOut(duration: 0.18)) {
            monitorVisible = false
            if panel != .media { panel = nil }
            nearbyOpen = false
            cameraMenu = false
            recordIntent = nil
            menuIntent = nil
            monitorPresentation.clean = false
        }
        if !listOpen { selected = nil }
        scope.reset()
        recorder.observe(nil)
        linkCadence.reset()
        remainingReference = 0
        gate.clear()
        gateToken = nil
        gateWaiting = false
        pendingGateFormat = nil
    }

    private func receiveFrame(_ frame: CGImage?, from transport: MobileCinemaTransport) {
        guard showcase == nil, let frame else { return }
        acceptLiveFrame(frame, from: transport)
        linkCadence.markFrame()
        let menuFrame = frame.width == 960 && frame.height == 640
        if !menuFrame {
            scope.submit(frame, peaking: peakEnabled && !menuOpen && !monitorPresentation.clean, tint: peakingColor.rgba)
            if let format = pendingGateFormat { completeGate(toward: format) }
        }
        if mediaPolicy.allowsProxy { recorder.receive(frame, snapshot: snapshot) }
    }

    private func observeProxy(_ snapshot: GH7MobileWirelessSnapshot?) {
        let policy = GH7FlowMediaPolicy(isFlowMode: !offline && snapshot?.usbMode == .flow)
        recorder.observe(policy.allowsProxy ? snapshot : nil)
    }

    private func makeDock(layout: MobileCinemaLayout) -> MobileCinemaDock {
        let rtt = (activeTransport == .cable ? usb.linkRTTMilliseconds : session.connectedPeer?.rttMilliseconds)
            ?? (showcase == nil ? nil : (displayedTransport == .cable ? 25 : 36))
        let storage = GH7WorkflowStorageSelection(cards: snapshot?.workflow?.slots, index: workflowCardSlot)
        return MobileCinemaDock(layout: layout, scope: scope, scopeExpanded: scopeExpanded, workflow: snapshot?.workflow,
            storage: MobileDockStorageCard(tablet: tablet, remaining: storage.seconds(fallback: snapshot?.body.remainingRaw),
                title: storage.title, icon: storage.icon, note: storage.note, shots: storage.slot?.remainingShots,
                reference: showcase?.live == true ? 8_000 : remainingReference,
                bitrateMbps: snapshot?.recordingFormat?.bitrateMbps, blue: blue),
            link: MobileDockLinkCard(tablet: tablet, showsAudio: showsAudio, rtt: rtt, sourceFPS: snapshot?.fps,
                resolution: MobileCinemaTransport.quality(forHeight: Int(frameSize.height)),
                audio: snapshot?.audioLevel, transport: displayedTransport, cadence: linkCadence,
                fixtureFPS: showcase == .ipadDock ? 12.5 : (showcase == nil ? nil : 30),
                hero: heroAnchor(.transport),
                toggleAudio: { withAnimation(roleMotion) { showsAudio.toggle() } }),
            toggleScope: { withAnimation(motion) { scopeExpanded.toggle() } },
            switchStorage: storage.canSwitch ? {
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.82)) {
                    workflowCardSlot = workflowCardSlot == 1 ? 2 : 1
                }
            } : nil)
    }

    private func makeActionRail(layout: MobileCinemaLayout) -> MobileCinemaActionRail {
        MobileCinemaActionRail(layout: layout, canWrite: canWrite, menuOpen: menuOpen,
            menuShown: menuIntent?.open ?? menuOpen, menuSupported: supportsCameraMenu,
            guideActive: guide != .off, guidePanelOpen: panel == .workflow(.guides),
            peakingPanelOpen: panel == .peaking, focusActive: panel == .focus,
            canMagnify: canMagnify, magnified: magnified, toggleMagnification: toggleMagnification,
            recording: recording != nil, recordPending: recordIntent != nil, absorbed: absorbed,
            peaking: peakEnabled, haptics: !offline && showcase == nil,
            blue: blue, recIdle: recIdle, recLive: recLive, redOrb: heroAnchor(.redOrb),
            aiAvailable: allowsAI, aiActive: aiAssistant.enabled, toggleAI: toggleAI,
            cycleGuide: cycleGuide, openGuides: { openRailPanel(.workflow(.guides)) },
            focus: { openRailPanel(.focus) },
            toggleRecording: toggleRecording, capturePhoto: capturePhoto, togglePeaking: togglePeaking,
            openPeaking: { openRailPanel(.peaking) }, toggleMenu: toggleCameraMenu)
    }

    private func cycleGuide() {
        withAnimation(motion) { guide = guide.next }
        showNotice(guide == .off ? "参考线已关闭" : guide.label, kind: .quick)
    }

    private func togglePeaking() { setPeaking(!peakEnabled) }

    private func setPeaking(_ enabled: Bool) {
        withAnimation(motion) { peakEnabled = enabled }
        resamplePeaking()
        showNotice("峰值对焦\(enabled ? "已开启" : "已关闭") · \(peakingColor.rawValue)", kind: .quick)
    }

    private var supportsCameraMenu: Bool {
        snapshot?.usbMode != .flow && (snapshot?.cameraMenuSupported ?? true)
    }

    private func toggleCameraMenu() {
        guard canWrite else { return }
        guard supportsCameraMenu else { showNotice(GH7MobileUSBSession.flowMenuNotice); return }
        closePanel()
        let opening = !(menuIntent?.open ?? menuOpen)
        if send(.menu(opening)) { menuIntent = MenuIntent(open: opening) }
    }

    private func toggleRecording() {
        guard canWrite, !menuOpen, recordIntent == nil else { return }
        impact()
        let active = recording == nil
        if send(.record(active)) {
            recordIntent = RecordIntent(active: active)
            if !active { absorptionPulse = UUID() }
        }
    }

    private func capturePhoto() {
        guard canWrite, !menuOpen, send(.capturePhoto) else { return }
        if !offline && showcase == nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        shutterID = UUID()
    }

    private func peakTint(_ color: MobilePeakingColor) -> Color {
        let rgba = color.rgba
        return Color(red: Double(rgba.x), green: Double(rgba.y), blue: Double(rgba.z))
    }

    private func selectPeakingColor(_ color: MobilePeakingColor) {
        withAnimation(motion) {
            preferredPeakingColor = color
        }
        setPeaking(true)
    }

    private func resamplePeaking() {
        if let frame = fixture ?? currentFrame, !menuOpen {
            scope.submit(frame, peaking: peakEnabled && !monitorPresentation.clean, tint: peakingColor.rgba)
        }
    }

    private func toggleCleanFullscreen() {
        withAnimation(motion) {
            panel = nil
            nearbyOpen = false
            cameraMenu = false
            monitorPresentation.clean.toggle()
        }
        resamplePeaking()
    }

    private func makeWorkspaceRail(layout: MobileCinemaLayout) -> MobileCinemaWorkspaceRail {
        let selection: MobileCinemaWorkspaceRail.Selection
        if panel == .settings { selection = .settings }
        else if panel == .media { selection = .media }
        else if panel == .workflow(.body) { selection = .body }
        else { selection = .camera }
        return MobileCinemaWorkspaceRail(layout: layout, selection: selection, blue: blue, playback: usb.flowPlayback) { next in
            switch next {
            case .camera: withAnimation(motion) { panel = nil }
            case .media: toggle(.media)
            case .settings: toggle(.settings)
            case .body: toggle(.workflow(.body))
            }
        }
    }

    @ViewBuilder private var panelOverlay: some View {
        if let panel {
            Group {
                switch panel {
                case let .dial(dial):
                    MobileCinemaParameterDial(parameter: dial, snapshot: snapshot, enabled: canWrite && !menuOpen,
                                              haptics: !tablet && showcase == nil, compact: !tablet,
                                              select: { key, value in command(.write(parameter: key.rawValue, value: value)) },
                                              refresh: refreshCamera, dismiss: closePanel)
                case .focus:
                    focusPanel
                case .format:
                    formatPanel
                case .settings:
                    settingsPanel
                case .peaking:
                    CinemaPeakingSettingsPanel(enabled: peakEnabled, selected: peakingColor,
                        options: MobilePeakingColor.allCases, accent: blue,
                        title: { $0.rawValue }, tint: peakTint, setEnabled: setPeaking,
                        choose: selectPeakingColor, dismiss: closePanel)
                case let .workflow(drawer):
                    workflowPanel(drawer)
                case .media:
                    EmptyView()
                }
            }
            .frame(maxWidth: panel == .focus ? .infinity : (panel == .format ? (tablet ? 680 : 520) : 492))
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: panel == .focus ? .trailing : (panel == .format ? .center : .bottom))
            .padding(.horizontal, panel == .focus ? 0 : 13).padding(.bottom, panel == .focus ? 0 : 9)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
        }
    }

    private func workflowPanel(_ drawer: GH7WorkflowDrawer) -> GH7WorkflowPanel {
        GH7WorkflowPanel(drawer: drawer, state: snapshot?.workflow, editable: canWrite && !menuOpen && recording == nil,
            clockButtonTitle: "同步相机时间", restoreLUT: $restoreLUT, showLevel: $levelEnabled,
            swapAxes: $swapLevelAxes, flipRoll: $flipLevelRoll, flipPitch: $flipLevelPitch,
            guides: CinemaGuide.allCases.map(\.label), selectedGuide: guide.rawValue,
            chooseGuide: { if let selected = CinemaGuide(rawValue: $0) { guide = selected } },
            perform: { command(.workflow($0)) }, dismiss: closePanel)
    }

    private var focusPanel: some View {
        GeometryReader { viewport in
            let local = demo || showcase == .ipadM1Focus || showcase == .phoneCinemaMF || showcase == .iphoneLoupe
            MobileFocusRockerBar(focus: local ? demoFocus.state : usb.cinemaFocus,
                viewportWidth: viewport.size.width,
                electronicAvailable: local || activeTransport == .cable,
                autofocusEnabled: canWrite && !menuOpen && !magnified,
                autofocus: { command(.afOneshot) }, drive: { command(.focus($0.rawValue)) },
                close: closePanel, workflow: snapshot?.workflow, perform: { command(.workflow($0)) },
                dispatch: { action in
                    if local {
                        let now = ProcessInfo.processInfo.systemUptime
                        if action.interrupts(demoFocus.state) { demoFocus.cancelActiveMotion() }
                        action.apply(to: &demoFocus, at: now)
                        if case .scrub(let position) = action {
                            demoFocus.confirm(position)
                            _ = demoFocus.nextCommand(at: now)
                        }
                    } else { usb.changeCinemaFocus(action) }
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
    }

    private var formatPanel: some View {
        GeometryReader { proxy in
            MobileRecordingFormatPicker(state: MobileFormatPanelState(snapshot), tablet: tablet,
                                        writable: canWrite && snapshot?.canChangeRecordingFormat == true && !menuOpen,
                                        availableHeight: proxy.size.height, send: command, complete: closePanel, haptic: impact)
                .equatable()
                .frame(maxHeight: .infinity)
        }
    }

    private var settingsPanel: some View {
        MobileCinemaSettingsPanel(recorder: recorder, peakingColor: peakingColor, blue: blue,
            keepScreenAwake: $keepScreenAwake, autoClearProxyOnExit: $autoClearProxyOnExit,
            diagnostics: usb.diagnosticEntries, exitDemo: demo ? toggleDemo : nil, aiSettings: openAISettings,
            pickColor: selectPeakingColor, showFullscreen: toggleCleanFullscreen, dismiss: closePanel)
    }

    private enum Panel: Equatable {
        case dial(MobileCinemaParameter), format, focus, peaking, settings, media, workflow(GH7WorkflowDrawer)
    }

    private func toggle(_ next: Panel) {
        withAnimation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring) { panel = GH7MonitorFeedback.toggledPanel(next, current: panel) }
    }

    private func openRailPanel(_ next: Panel) { toggle(next) }

    private func closePanel() { withAnimation(motion) { panel = nil } }

    @discardableResult private func send(_ command: GH7WirelessCommand) -> Bool {
        if demo { applyDemo(command); return true }
        guard showcase == nil, canWrite else { return false }
        if activeTransport == .cable { return usb.send(command) }
        return session.send(command)
    }

    private func applyDemo(_ command: GH7WirelessCommand) {
        guard var state = demoSnapshot else { return }
        switch command {
        case .write(let parameter, let value): state.parameters[parameter] = value
        case .record(let active): state.recordingStart = active ? .now : nil
        case .menu(let open): state.menu = open
        case .opticalMagnifyStart: state.opticalMagnifyActive = true; state.opticalFocus = .init(ratioConfirmed: true)
        case .opticalMagnifyEnd: state.opticalMagnifyActive = false; state.opticalFocus = nil
        case .opticalMagnifyAssist(let assist, _, _): state.opticalFocus = .init(assist: assist, ratioConfirmed: true)
        case .opticalMagnifyRatio(let direction):
            if let focus = state.opticalFocus, let ratio = focus.estimate(direction) {
                state.opticalFocus = .init(assist: focus.assist, ratioHundredths: ratio, ratioConfirmed: true)
            }
        case .workflow(.set(let parameter, let value)):
            state.workflow?.values?[parameter.rawValue] = value
            if parameter == .afMF { demoFocus.setManualFocusMode(value == 1) }
        case .workflow(.syncClock(let clock)): state.workflow?.cameraClock = clock
        case .setRecordingQuality(let id):
            if let catalog = state.recordingCatalog, let entry = catalog.entries.first(where: { $0.id == id }) {
                state.recordingCatalog = .init(currentFormatCode: catalog.currentFormatCode, currentQualityID: id,
                    availableFormatCodes: catalog.availableFormatCodes, allowedQualityIDs: catalog.allowedQualityIDs, entries: catalog.entries)
                state.recordingFormat = entry.recordingFormat
            }
        case .setRecordingFormat(let code):
            if let catalog = state.recordingCatalog, catalog.availableFormatCodes.contains(code) {
                state.recordingCatalog = .init(currentFormatCode: code, currentQualityID: catalog.currentQualityID,
                    availableFormatCodes: catalog.availableFormatCodes, allowedQualityIDs: catalog.allowedQualityIDs, entries: catalog.entries)
            }
        case .setRecordingFrameRateFilter(let value):
            if let filter = state.recordingFilter {
                state.recordingFilter = .init(currentFrameRateRaw: value, allowedFrameRateRaws: filter.allowedFrameRateRaws)
            }
        default: break
        }
        demoSnapshot = state
    }

    private func command(_ command: GH7WirelessCommand) {
        guard showcase == nil || demo else { return }
        guard send(command) else {
            showNotice("仅监看或相机暂未连接")
            return
        }
        guard let current = snapshot?.recordingFormat else { return }
        switch command {
        case let .setRecordingQuality(id):
            if let desired = snapshot?.recordingCatalog?.entries.first(where: { $0.id == id })?.recordingFormat {
                beginAnticipation(desired, from: current)
            }
        case .setRecordingFormat, .setRecordingFrameRateFilter:
            beginAnticipation(current, from: current)
        default:
            break
        }
    }

    private func refreshCamera() {
        if canWrite { command(.refresh) }
        else { showNotice("仅监看 · 参数由主机同步") }
    }

    private func impact() {
        if !tablet && !offline && showcase == nil { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    private func showNotice(_ text: String, kind: GH7MonitorFeedback.Notice = .warning) {
        noticeTask?.cancel()
        withAnimation(reduceMotion ? MobileCinemaGlass.fade : motion) { notice = MobileUserNotice.plain(text) }
        noticeTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(kind.duration)) } catch { return }
            withAnimation(.easeOut(duration: 0.2)) { notice = nil }
        }
    }

    private func showFocus(at location: CGPoint) {
        focusTask?.cancel()
        focusMarkID = UUID()
        withAnimation(.easeOut(duration: 0.1)) { focusPoint = location }
        focusTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            withAnimation(.easeOut(duration: 0.2)) { focusPoint = nil }
        }
    }

    private func heroAnchor(_ id: MobileCinemaHero, enabled: Bool = true) -> MobileHeroAnchor {
        MobileHeroAnchor(id: id, namespace: hero, enabled: enabled && !reduceMotion)
    }
}

private struct MobileCinemaCaptureEvents: ViewModifier {
    let recordingStart: Date?
    let recordIntentID: UUID?
    let absorptionPulse: UUID?
    let menuOpen: Bool
    let menuIntentID: UUID?
    let recordingChanged: (Date?, Date?) -> Void
    let expireRecordIntent: () async -> Void
    let pulseAbsorption: () async -> Void
    let menuChanged: (Bool) -> Void
    let expireMenuIntent: () async -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: recordingStart) { recordingChanged($0, $1) }
            .task(id: recordIntentID) { await expireRecordIntent() }
            .task(id: absorptionPulse) { await pulseAbsorption() }
            .onChange(of: menuOpen) { _, opened in menuChanged(opened) }
            .task(id: menuIntentID) { await expireMenuIntent() }
    }
}

private struct MobileCinemaMediaEvents: ViewModifier {
    let wireless: GH7MobileWirelessSession
    let usb: GH7MobileUSBSession
    let mode: GH7USBMode?
    let onFrame: (CGImage?, MobileCinemaTransport) -> Void
    let onSnapshot: (GH7MobileWirelessSnapshot?, MobileCinemaTransport) -> Void
    let modeChanged: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(wireless.frameFeed.$frame) { onFrame($0, .wifi) }
            .onReceive(usb.frameFeed.$frame) { onFrame($0, .cable) }
            .onReceive(wireless.$snapshot) { onSnapshot($0, .wifi) }
            .onReceive(usb.$snapshot) { onSnapshot($0, .cable) }
            .onChange(of: mode) { _, _ in modeChanged() }
    }
}

private struct MobileOpticalViewport: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

extension EnvironmentValues {
    @Entry var mobileOpticalFlight: CinemaOpticalRevealFlight? = nil
    @Entry var mobileHeroProgress: Double = 0
}

struct MobileHeroArc: GeometryEffect {
    var progress: Double
    let lift: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let height = sin(min(1, max(0, progress)) * .pi) * lift
        return ProjectionTransform(CGAffineTransform(translationX: 0, y: -height))
    }
}

@MainActor private struct MobileOpticalChrome: ViewModifier {
    @Environment(\.mobileOpticalFlight) private var flight
    func body(content: Content) -> some View {
        CinemaOpticalRevealHUD(flight: flight) { content }
    }
}

@MainActor private extension View {
    func mobileOpticalChrome() -> some View { modifier(MobileOpticalChrome()) }
}

private struct MobileHeroAnchor: ViewModifier {
    @Environment(\.mobileHeroProgress) private var progress
    let id: MobileCinemaHero
    let namespace: Namespace.ID
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.matchedGeometryEffect(id: id, in: namespace)
                .modifier(MobileHeroArc(progress: progress, lift: id == .redOrb ? 58 : 28))
        } else { content }
    }
}

private struct MobileCameraGlyph: View {
    var body: some View {
        Canvas { context, size in
            let sx = size.width / 36
            let sy = size.height / 28
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy)
            }

            let cap = Path(roundedRect: rect(3.5, 5, 6.2, 3), cornerRadius: 0.9)
            context.fill(cap, with: .color(Color(white: 0.55)))
            var finder = Path()
            finder.move(to: CGPoint(x: 11.5 * sx, y: 8.5 * sy))
            finder.addLine(to: CGPoint(x: 14 * sx, y: 1.8 * sy))
            finder.addLine(to: CGPoint(x: 22 * sx, y: 1.8 * sy))
            finder.addLine(to: CGPoint(x: 24.5 * sx, y: 8.5 * sy))
            finder.closeSubpath()
            context.fill(finder, with: .color(Color(white: 0.62)))
            let body = Path(roundedRect: rect(2.5, 7.5, 31, 17.5), cornerRadius: 2.7)
            context.fill(body, with: .color(Color(red: 0.46, green: 0.49, blue: 0.55)))
            let glass = Path(ellipseIn: rect(11, 9.3, 14, 14))
            context.fill(glass, with: .color(Color(red: 0.08, green: 0.095, blue: 0.13)))
            context.stroke(Path(ellipseIn: rect(13.2, 11.5, 9.6, 9.6)), with: .color(.white.opacity(0.54)), lineWidth: 0.7)
            context.fill(Path(ellipseIn: rect(15.3, 13.6, 5.4, 5.4)), with: .color(.black))
        }
        .accessibilityHidden(true)
    }
}

@MainActor private struct MobileWaveformTile: View {
    @ObservedObject var feed: MobileWaveformFeed
    let expanded: Bool

    var body: some View {
        MobileWaveformPanel(histogram: feed.histogram, expanded: expanded)
    }
}

private struct MobileWaveformPanel: View {
    let histogram: CinemaHistogram?
    let expanded: Bool
    let marks = [1023, 896, 768, 640, 512, 384, 256, 128, 0]
    private var gold: Color { .init(red: 218 / 255, green: 158 / 255, blue: 56 / 255) }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text("WFM").fontWeight(.bold)
                Text("LUMA").foregroundStyle(.white.opacity(0.45))
                Spacer(minLength: 0)
                if histogram?.waveformClipped == true { Circle().fill(.red).frame(width: 4, height: 4) }
                Image(systemName: expanded ? "arrow.down.left" : "arrow.up.right")
                    .foregroundStyle(.white.opacity(0.52))
            }
            .font(.system(size: expanded ? 9 : 8, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 3) {
                if expanded {
                    GeometryReader { ruler in
                        ForEach(marks, id: \.self) { mark in
                            Text(String(mark)).font(.system(size: 8, weight: .medium, design: .monospaced))
                                .foregroundStyle(gold)
                                .frame(width: 23, alignment: .trailing)
                                .position(x: 11.5, y: max(4, min(ruler.size.height - 4,
                                   ruler.size.height * (1 - CGFloat(mark) / 1023))))
                        }
                    }.frame(width: 23)
                }
                ZStack {
                    Color.black
                    if let raster = histogram?.waveformImage() {
                        Image(decorative: raster, scale: 1).resizable().interpolation(.high)
                    }
                    Canvas { context, size in
                        var grid = Path()
                        for mark in expanded ? marks : [1023, 512] {
                            let y = 0.25 + (size.height - 0.5) * (1 - CGFloat(mark) / 1023)
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(grid, with: .color(gold.opacity(0.28)), lineWidth: 0.5)
                        guard expanded else { return }
                        var ticks = Path()
                        for mark in 1..<32 where mark % 4 != 0 {
                            let y = size.height * CGFloat(mark) / 32
                            ticks.move(to: CGPoint(x: 0, y: y))
                            ticks.addLine(to: CGPoint(x: mark.isMultiple(of: 2) ? 5 : 3, y: y))
                        }
                        for mark in 0...32 {
                            let x = size.width * CGFloat(mark) / 32
                            ticks.move(to: CGPoint(x: x, y: size.height - 0.25))
                            ticks.addLine(to: CGPoint(x: x, y: size.height - (mark.isMultiple(of: 4) ? 5 : 3)))
                        }
                        context.stroke(ticks, with: .color(gold.opacity(0.45)), lineWidth: 0.5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
            }
        }
        .padding(5)
    }
}

private extension MobileCinemaView {
    static func showcaseFrame(brightEdge: Bool) -> CGImage? {
        let width = 1280
        let height = brightEdge ? 720 : 960
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let source = Bundle.main.url(forResource: "declared-image", withExtension: "jpg")
            .flatMap { UIImage(contentsOfFile: $0.path)?.cgImage }
        if let source {
            let scale = max(bounds.width / CGFloat(source.width), bounds.height / CGFloat(source.height))
            let w = CGFloat(source.width) * scale, h = CGFloat(source.height) * scale
            canvas.interpolationQuality = .high
            canvas.draw(source, in: CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h))
        } else {
            canvas.setFillColor(red: 0.12, green: 0.18, blue: 0.25, alpha: 1)
            canvas.fill(bounds)
            canvas.setFillColor(red: 0.038, green: 0.045, blue: 0.065, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height / 3))
            canvas.setFillColor(red: 0.70, green: 0.74, blue: 0.78, alpha: 1)
            canvas.fillEllipse(in: CGRect(x: 449, y: 194, width: 425, height: 209))
            canvas.setFillColor(red: 0.16, green: 0.45, blue: 0.20, alpha: 1)
            canvas.fillEllipse(in: CGRect(x: 433, y: 350, width: 455, height: 81))
            canvas.setFillColor(red: 0.55, green: 0.23, blue: 0.17, alpha: 1)
            canvas.fill(CGRect(x: 1040, y: 220, width: 100, height: 384))
        }
        if brightEdge, let light = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 0.98, green: 0.99, blue: 1, alpha: 1),
            CGColor(red: 0.90, green: 0.94, blue: 1, alpha: 0.82),
            CGColor(red: 0.90, green: 0.94, blue: 1, alpha: 0)
        ] as CFArray, locations: [0, 0.32, 1]) {
            canvas.drawLinearGradient(light, start: .zero, end: CGPoint(x: 465, y: 0), options: [])
        } else if let light = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            CGColor(red: 0.93, green: 0.96, blue: 1, alpha: 0)
        ] as CFArray, locations: [0, 1]) {
            let center = CGPoint(x: 1000, y: 755)
            canvas.drawRadialGradient(light, startCenter: center, startRadius: 24,
                                      endCenter: center, endRadius: 203, options: [.drawsBeforeStartLocation])
        }
        return canvas.makeImage()
    }
}

private struct MobileWirelessRailButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let active: Bool
    let transmitting: Bool
    let expanded: Bool
    let tint: Color
    let title: String
    let status: String
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            CinemaWirelessSignalDot(tint: tint, active: active, transmitting: transmitting,
                                    size: 6, idleOpacity: hovered || expanded ? 0.85 : 0.62)
                .frame(width: 20, height: 46)
                .background(.white.opacity(hovered || expanded ? 0.09 : 0.045), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(hovered || expanded ? tint.opacity(0.58) : .white.opacity(0.15), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .frame(width: 30, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .help("无线图传")
        .accessibilityLabel(title)
        .accessibilityValue(status)
        .accessibilityHint(expanded ? "收起无线面板" : "打开无线面板")
    }
}

private struct MobileWirelessSearchStatus: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            ProgressView().controlSize(.small).tint(tint)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在查找主机")
        .help("正在查找主机")
    }
}

private struct MobileDockTitleFlip: ViewModifier {
    let angle: Double
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.28)
            .opacity(opacity)
    }
}

private struct MobileWirelessAvatarActions: ViewModifier {
    let role: MobileWirelessAvatarRole
    let disconnect: (() -> Void)?

    @ViewBuilder func body(content: Content) -> some View {
        if role.offersDisconnectMenu, let disconnect {
            content
                .contentShape(Circle())
                .contextMenu {
                    Button(role: .destructive, action: disconnect) {
                        Label("断开设备", systemImage: "wifi.slash")
                    }
                }
                .accessibilityAction(named: Text("断开设备"), disconnect)
        } else {
            content
        }
    }
}

private struct MobileTransmitterPeerTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0.0
    @State private var pulse: UUID?
    @State private var pulsing = false

    let peer: GH7WirelessPeer
    let blue: Color
    let changeRole: () -> Void
    let disconnect: () -> Void

    static func icon(for kind: GH7WirelessDeviceKind) -> String {
        switch kind {
        case .mac: "laptopcomputer"
        case .iphone: "iphone"
        case .ipad: "ipad"
        }
    }

    var body: some View {
        let master = peer.permission == .master
        let motion = reduceMotion ? Animation.easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.78)
        return VStack(spacing: 6) {
            Image(systemName: Self.icon(for: peer.kind))
                .font(.system(size: 22))
                .frame(width: 49, height: 49)
                .foregroundStyle(master ? .white : .black)
                .background(master ? blue : .white, in: Circle())
                .shadow(color: master ? blue.opacity(0.48) : .clear, radius: 8)
                .overlay {
                    Circle().strokeBorder((master ? blue : .white).opacity(pulsing ? 0.62 : 0), lineWidth: 1)
                        .scaleEffect(pulsing ? 1.30 : 0.98)
                        .allowsHitTesting(false)
                }
                .scaleEffect(pulsing ? 1.08 : 1)
                .modifier(MobileWirelessAvatarActions(role: .transmitting, disconnect: disconnect))
                .accessibilityLabel(peer.name)
            Text(peer.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            Button(action: changeRole) {
                HStack(spacing: 4) {
                    Image(systemName: master ? "crown.fill" : "eye.fill").contentTransition(.opacity)
                    Image(systemName: "arrow.left.arrow.right").rotationEffect(.degrees(turns))
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(master ? .white : .white.opacity(0.82))
                .padding(.horizontal, 8)
                .frame(minHeight: 28)
                .background(master ? blue.opacity(0.22) : .white.opacity(0.10), in: Capsule())
                .overlay { Capsule().strokeBorder(master ? blue.opacity(0.5) : .white.opacity(0.15), lineWidth: 0.5) }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(MobileCinemaButtonStyle())
            .accessibilityLabel("\(peer.name)，\(master ? "主控" : "监看")，切换权限")
        }
        .frame(width: 84)
        .animation(motion, value: master)
        .onChange(of: peer.permission) { _, _ in
            if !reduceMotion {
                withAnimation(motion) { turns += 180 }
                pulse = UUID()
            }
        }
        .task(id: pulse) {
            guard pulse != nil, !reduceMotion else { return }
            withAnimation(motion) { pulsing = true }
            do { try await Task.sleep(for: .milliseconds(135)) } catch { return }
            withAnimation(motion) { pulsing = false }
        }
    }
}

private struct MobileCinemaSettingsPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var diagnosticsOpen = false
    @ObservedObject var recorder: MobileProxyRecorder
    let peakingColor: MobilePeakingColor
    let blue: Color
    @Binding var keepScreenAwake: Bool
    @Binding var autoClearProxyOnExit: Bool
    let diagnostics: [String]
    let exitDemo: (() -> Void)?
    let aiSettings: () -> Void
    let pickColor: (MobilePeakingColor) -> Void
    let showFullscreen: () -> Void
    let dismiss: () -> Void

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("监看设置", systemImage: "gearshape").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭设置")
            }
            VStack(spacing: 0) {
                HStack {
                    Text("峰值对焦颜色")
                    Spacer()
                    ForEach(MobilePeakingColor.allCases) { color in
                        Button { pickColor(color) } label: { colorChip(color) }
                            .accessibilityAddTraits(color == peakingColor ? .isSelected : [])
                    }
                }.frame(minHeight: 27)
                Divider().overlay(.white.opacity(0.07))
                Toggle("监看防息屏常亮", isOn: $keepScreenAwake)
                Divider().overlay(.white.opacity(0.07))
                Button(action: showFullscreen) {
                    HStack {
                        Label("纯净全屏", systemImage: "arrow.up.left.and.arrow.down.right")
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                    }
                    .contentShape(Rectangle())
                }
                .frame(minHeight: 29)
                Divider().overlay(.white.opacity(0.07))
                Toggle("退出自动清空本地回看", isOn: $autoClearProxyOnExit)
                HStack {
                    Text(MobileCacheLabels.size(recorder.totalBytes))
                        .monospacedDigit().foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Button("立即清空缓存", role: .destructive) { recorder.clearAllClips() }
                        .foregroundStyle(.red)
                }
                .frame(minHeight: 24)
                if let error = recorder.error {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            Button(action: aiSettings) {
                Label("AI 副导设置", systemImage: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            if let exitDemo { Button("退出无相机 UI 预览", action: exitDemo) }
            DisclosureGroup("高级 · 开发者诊断", isExpanded: $diagnosticsOpen) {
                if diagnostics.isEmpty {
                    Text("暂无会话日志").foregroundStyle(.secondary)
                } else {
                    Text(diagnostics.suffix(30).joined(separator: "\n"))
                        .font(.system(size: 9, design: .monospaced)).textSelection(.enabled)
                }
            }
            .font(.system(size: 11))
            .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: diagnosticsOpen)
        }
        .tint(blue)
        .buttonStyle(MobileCinemaButtonStyle())
        .controlSize(.mini)
        .foregroundStyle(.white.opacity(0.91))
        .padding(11)
        }
        .frame(maxHeight: UIDevice.current.userInterfaceIdiom == .pad ? 360 : 235)
        .mobileCinemaGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func colorChip(_ color: MobilePeakingColor) -> some View {
        let rgba = color.rgba
        let tint = Color(red: Double(rgba.x), green: Double(rgba.y), blue: Double(rgba.z))
        return HStack(spacing: 3) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(color.rawValue)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(blue.opacity(color == peakingColor ? 0.28 : 0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(blue.opacity(color == peakingColor ? 0.65 : 0.15), lineWidth: 0.5) }
    }
}

// Keep the HUD, dock and rails nominal so that their bodies do not become
// part of the monitor's nested SwiftUI runtime type metadata.
private struct MobileMonitorInput: ViewModifier {
    @FocusState private var focused: Bool
    let handleKey: (KeyPress) -> KeyPress.Result

    func body(content: Content) -> some View {
        content
            .persistentSystemOverlays(.hidden)
            .defersSystemGestures(on: .bottom)
            .focusable()
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress { handleKey($0) }
    }
}

private struct MobileCinemaHUD: View {
    @Namespace private var dialIndicator
    let layout: MobileCinemaLayout
    let snapshot: GH7MobileWirelessSnapshot?
    let activeDial: MobileCinemaParameter?
    let canWrite: Bool
    let recording: Date?
    let tallyShowcase: Bool
    let peakEnabled: Bool
    let peakingColor: MobilePeakingColor
    let formatPulse: Bool
    let batteryLabel: String
    let batteryTint: Color
    let panelBackground: Color
    let blue: Color
    let recLive: Color
    let roleMotion: Animation
    let motion: Animation
    let cameraAnchor: MobileHeroAnchor
    let batteryAnchor: MobileHeroAnchor
    let openCamera: () -> Void
    let openFormat: () -> Void
    let openWorkflow: (GH7WorkflowDrawer) -> Void
    let restoredLUT: Bool
    let openDial: (MobileCinemaParameter) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if layout.twoRowHUD {
                HStack(spacing: layout.hudSpacing) {
                    camera
                    Spacer(minLength: 3)
                    timecode.mobileOpticalChrome()
                    Spacer(minLength: 3)
                    badges
                }
                HStack(spacing: layout.hudSpacing) {
                    lens.mobileOpticalChrome().frame(maxWidth: .infinity)
                    frameRate.mobileOpticalChrome().frame(maxWidth: .infinity)
                    dial(.shutter).mobileOpticalChrome().frame(maxWidth: .infinity)
                    dial(.iris).mobileOpticalChrome().frame(maxWidth: .infinity)
                    dial(.iso).mobileOpticalChrome().frame(maxWidth: .infinity)
                    dial(.whiteBalance).mobileOpticalChrome().frame(maxWidth: .infinity)
                    tint.mobileOpticalChrome().frame(maxWidth: .infinity)
                }
                .frame(height: 28)
            } else {
                HStack(spacing: layout.hudSpacing) {
                    camera
                    lens.mobileOpticalChrome()
                    frameRate.mobileOpticalChrome()
                    dial(.shutter).mobileOpticalChrome()
                    dial(.iris).mobileOpticalChrome()
                    Spacer(minLength: 3)
                    timecode.mobileOpticalChrome()
                    Spacer(minLength: 3)
                    dial(.iso).mobileOpticalChrome()
                    dial(.whiteBalance).mobileOpticalChrome()
                    tint.mobileOpticalChrome()
                    badges
                }
            }
        }
        .padding(.trailing, layout.compactHUD ? 5 : 9)
        .frame(height: layout.hudHeight)
        .background {
            LinearGradient(colors: [.black, panelBackground.opacity(0.52)],
                           startPoint: .top, endPoint: .bottom).mobileOpticalChrome()
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.10)).frame(height: 0.5).allowsHitTesting(false)
        }
    }

    private var camera: MobileHUDCameraButton {
        MobileHUDCameraButton(layout: layout, hero: cameraAnchor, action: openCamera)
    }

    private var timecode: MobileHUDTimecode {
        MobileHUDTimecode(compact: layout.compactHUD, recording: recording,
            fpsLabel: snapshot?.recordingFormat?.fpsLabel, tallyShowcase: tallyShowcase,
            canWrite: canWrite, recLive: recLive, roleMotion: roleMotion)
    }

    private var lens: GH7WorkflowReadout {
        GH7WorkflowReadout(title: "镜头",
            value: snapshot?.workflow?.focalLengthMm.flatMap { $0 > 0 ? "\($0)mm" : nil } ?? "--mm",
            compact: layout.compactHUD)
    }

    private var tint: some View {
        Button { openWorkflow(.tint) } label: {
            GH7WorkflowReadout(title: "色调",
                value: snapshot?.workflow?.value(.wbGM).map(GH7WorkflowParameter.wbGM.label) ?? "—",
                compact: layout.compactHUD)
        }
        .buttonStyle(.plain)
    }

    private var frameRate: MobileHUDDialButton {
        MobileHUDDialButton(readout: MobileHUDReadout(label: "帧率",
            value: snapshot?.recordingFormat?.fpsLabel ?? "—", compact: layout.compactHUD, blue: blue),
            indicator: dialIndicator, motion: motion, action: openFormat)
    }

    private func dial(_ parameter: MobileCinemaParameter) -> MobileHUDDialButton {
        let value = parameter.readout(snapshot)
        let angle = parameter == .shutter && parameter.key(snapshot) == .shutterAngle && value != "—"
        return MobileHUDDialButton(readout: MobileHUDReadout(label: parameter.label, value: value,
            compact: layout.compactHUD, blue: blue, active: activeDial == parameter, angle: angle),
            indicator: dialIndicator, motion: motion, action: { openDial(parameter) })
    }

    private var badges: MobileHUDStatusBadges {
        MobileHUDStatusBadges(layout: layout, format: snapshot?.recordingFormat, peakEnabled: peakEnabled,
            peakingColor: peakingColor, formatPulse: formatPulse, batteryLabel: batteryLabel,
            batteryTint: batteryTint, panelBackground: panelBackground, blue: blue,
            batteryAnchor: batteryAnchor, openFormat: openFormat, workflow: snapshot?.workflow,
            restoredLUT: restoredLUT, openLUT: { openWorkflow(.lut) })
    }
}

private struct MobileHUDTimecode: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let compact: Bool
    let recording: Date?
    let fpsLabel: String?
    let tallyShowcase: Bool
    let canWrite: Bool
    let recLive: Color
    let roleMotion: Animation

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: recording == nil)) { time in
            HStack(spacing: 5) {
                if recording != nil { MobileTallyLight() }
                Text(timecode(at: tallyShowcase ? (recording?.addingTimeInterval(83.2) ?? time.date) : time.date))
                    .font(.system(size: compact ? 14 : 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(recording == nil ? .white : recLive)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !canWrite {
                    Image(systemName: "lock").font(.system(size: 9)).foregroundStyle(.white.opacity(0.52))
                        .accessibilityLabel("仅监看")
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .animation(roleMotion, value: canWrite)
            .allowsHitTesting(false)
        }
    }

    private func timecode(at time: Date) -> String {
        guard let recording else { return "00:00:00:00" }
        let interval = time.timeIntervalSince(recording)
        guard interval.isFinite else { return "00:00:00:00" }
        let elapsed = min(359_999, max(0, interval))
        let seconds = Int(elapsed)
        let fps = Double(fpsLabel ?? "") ?? 30
        let clockRate = fps.isFinite ? Int(min(120, max(1, fps.rounded()))) : 30
        let number = min(clockRate - 1, Int((elapsed - Double(seconds)) * Double(clockRate)))
        return String(format: "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60, number)
    }
}

private struct MobileHUDCameraButton: View {
    let layout: MobileCinemaLayout
    let hero: MobileHeroAnchor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MobileCameraGlyph()
                .modifier(hero)
                .frame(width: layout.compactHUD ? 24 : 30, height: 21)
                .overlay(alignment: .topTrailing) {
                    Circle().fill(Color(red: 0.15, green: 0.83, blue: 0.54)).frame(width: 4, height: 4)
                }
                .frame(width: 44, height: layout.twoRowHUD ? 40 : layout.hudHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityLabel("GH7 机身菜单")
    }
}

private struct MobileHUDReadout: View {
    let label: String
    let value: String
    let compact: Bool
    let blue: Color
    var active = false
    var angle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                Text(label).font(.system(size: compact ? 8 : 9, weight: .medium))
                    .foregroundStyle(active ? blue : .white.opacity(0.49))
                if angle {
                    Text("角").font(.system(size: 7, weight: .bold))
                        .padding(.horizontal, 2).padding(.vertical, 1)
                        .background(blue, in: RoundedRectangle(cornerRadius: 2))
                }
            }
            Text(value)
                .font(.system(size: compact ? 11 : 14, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.60)
                .cinemaNumeric(value)
        }
        .padding(.horizontal, compact ? 2 : 4)
        .padding(.vertical, 3)
    }
}

private struct MobileHUDDialButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let readout: MobileHUDReadout
    let indicator: Namespace.ID
    let motion: Animation
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            readout.overlay(alignment: .bottom) {
                if readout.active {
                    let underline = Capsule().fill(readout.blue).frame(height: 2).allowsHitTesting(false)
                    if reduceMotion { underline }
                    else { underline.matchedGeometryEffect(id: "dial-underline", in: indicator) }
                }
            }
            .animation(motion, value: readout.active)
        }
        .buttonStyle(MobileCinemaButtonStyle())
    }
}

private struct MobileHUDStatusBadges: View {
    let layout: MobileCinemaLayout
    let format: GH7RecordingFormat?
    let peakEnabled: Bool
    let peakingColor: MobilePeakingColor
    let formatPulse: Bool
    let batteryLabel: String
    let batteryTint: Color
    let panelBackground: Color
    let blue: Color
    let batteryAnchor: MobileHeroAnchor
    let openFormat: () -> Void
    let workflow: GH7WorkflowSnapshot?
    let restoredLUT: Bool
    let openLUT: () -> Void

    var body: some View {
        HStack(spacing: layout.compactHUD ? 3 : 6) {
            HStack(spacing: layout.compactHUD ? 3 : 6) {
                GH7LUTBadge(workflow: workflow, restored: restoredLUT, action: openLUT)
            if format?.isHLG == true { MobileHUDTag(label: "HLG", tint: .red) }
            if format?.isRAW == true { MobileHUDTag(label: "RAW", tint: blue) }
            if peakEnabled {
                MobileHUDTag(label: "PK", tint: blue)
                    .accessibilityLabel("峰值对焦：\(peakingColor.rawValue)")
            }
            Button(action: openFormat) {
                MobileHUDFormatBadge(tablet: layout.tablet, format: format, pulse: formatPulse,
                                     panelBackground: panelBackground, blue: blue)
            }
            .buttonStyle(MobileCinemaButtonStyle()).accessibilityLabel("录像格式")
            }
            .mobileOpticalChrome()
            Text(batteryLabel)
                .font(.system(size: layout.compactHUD ? 9 : 11, weight: .bold, design: .monospaced))
                .padding(.horizontal, layout.compactHUD ? 5 : 9).padding(.vertical, 4)
                .background(batteryTint, in: RoundedRectangle(cornerRadius: 4))
                .modifier(batteryAnchor)
                .cinemaNumeric(batteryLabel)
        }
    }
}

private struct MobileHUDTag: View {
    let label: String
    let tint: Color

    var body: some View {
        Text(label).font(.system(size: 8, weight: .bold, design: .monospaced))
            .foregroundStyle(tint).padding(2)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
    }
}

private struct MobileHUDFormatBadge: View {
    let tablet: Bool
    let format: GH7RecordingFormat?
    let pulse: Bool
    let panelBackground: Color
    let blue: Color

    var body: some View {
        VStack(spacing: 0) {
            Text(format?.resolutionBadge ?? "—")
                .foregroundStyle(.black).frame(maxWidth: .infinity).background(.white)
            Text(format?.aspectBadge ?? "—")
                .foregroundStyle(.white).frame(maxWidth: .infinity).background(panelBackground)
        }
        .font(.system(size: tablet ? 9 : 8, weight: .bold, design: .monospaced))
        .frame(width: tablet ? 39 : 34)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay {
            RoundedRectangle(cornerRadius: 3).strokeBorder(pulse ? blue : .white.opacity(0.26), lineWidth: pulse ? 1 : 0.5)
        }
        .shadow(color: pulse ? blue.opacity(0.88) : .clear, radius: 6)
    }
}

@MainActor private struct MobileCinemaDock: View {
    let layout: MobileCinemaLayout
    let scope: MobileWaveformFeed
    let scopeExpanded: Bool
    let workflow: GH7WorkflowSnapshot?
    let storage: MobileDockStorageCard
    let link: MobileDockLinkCard
    let toggleScope: () -> Void
    let switchStorage: (() -> Void)?

    var body: some View {
        let dimensions = layout.dock(expanded: scopeExpanded)
        HStack(alignment: .bottom, spacing: 0) {
            Button(action: toggleScope) {
                MobileWaveformTile(feed: scope, expanded: scopeExpanded)
                    .frame(width: dimensions.waveformWidth, height: dimensions.waveformHeight)
                    .modifier(MobileDockBox())
            }
            .buttonStyle(MobileCinemaButtonStyle())
            .accessibilityLabel(scopeExpanded ? "收起亮度波形" : "展开亮度波形")
            Spacer(minLength: dimensions.gap)
            Group {
                if let switchStorage {
                    Button(action: switchStorage) { storage }.buttonStyle(.plain)
                        .accessibilityHint("仅查看指定卡槽的余量")
                }
                else { storage }
            }
            .frame(width: dimensions.storageWidth, height: dimensions.cardHeight)
            .modifier(MobileDockBox())
            Spacer(minLength: dimensions.gap)
            HStack(spacing: 5) {
                if !scopeExpanded && layout.monitorWidth >= 850 && (workflow?.focusSummary != nil || workflow?.exposureSummary != nil) {
                    GH7WorkflowStatusSummary(state: workflow, horizontal: false).frame(width: 100, alignment: .leading)
                }
                link.frame(width: dimensions.linkWidth, height: dimensions.cardHeight)
            }
            .modifier(MobileDockBox())
        }
        .padding(.horizontal, dimensions.inset)
        .padding(.vertical, 5)
        .background(.black)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.11)).frame(height: 0.5) }
    }
}

private struct MobileDockStorageCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tablet: Bool
    let remaining: UInt32?
    let title: String
    let icon: String
    let note: String?
    let shots: UInt32?
    let reference: UInt32
    let bitrateMbps: Int?
    let blue: Color

    private var remainingLabel: String {
        guard let remaining, remaining < UInt32.max - 1 else { return "—" }
        return String(format: "%02u:%02u:%02u", remaining / 3600, remaining / 60 % 60, remaining % 60)
    }

    var body: some View {
        let ratio = MobileLinkHealth.reserves(remaining: remaining, reference: reference)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.white.opacity(0.66)).id(icon)
                    .transition(reduceMotion ? .opacity : .offset(y: 4).combined(with: .opacity))
                VStack(alignment: .leading, spacing: 2) {
                    Text([title, note].compactMap { $0 }.joined(separator: "  ")).font(.system(size: 9)).lineLimit(1)
                        .minimumScaleFactor(0.55).foregroundStyle(.white.opacity(0.53)).id(title)
                        .transition(reduceMotion ? .opacity : .offset(y: 4).combined(with: .opacity))
                    Text(remainingLabel).font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }
            }
            HStack(spacing: 6) {
                GeometryReader { bar in
                    Capsule().fill(.white.opacity(0.10))
                    Capsule().fill(blue).frame(width: bar.size.width * ratio)
                }.frame(height: 3)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: ratio)
                Text(shots.map { "\($0) 张" } ?? bitrateMbps.map { "\($0) Mbps" } ?? "—")
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .font(.system(size: 8, design: .monospaced)).lineLimit(1)
                    .minimumScaleFactor(0.6).foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, tablet ? 12 : 8)
    }
}

@MainActor private struct MobileDockLinkCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tablet: Bool
    let showsAudio: Bool
    let rtt: Double?
    let sourceFPS: Double?
    let resolution: String
    let audio: GH7AudioLevel?
    let transport: MobileCinemaTransport
    @ObservedObject var cadence: MobileLinkCadence
    let fixtureFPS: Double?
    let hero: MobileHeroAnchor
    let toggleAudio: () -> Void

    var body: some View {
        let face: MobileDockMeterFace = showsAudio ? .audio : .link
        let latency = MobileCinemaTransport.latency(rtt)
        let fps = fixtureFPS ?? cadence.fps ?? sourceFPS
        let fpsLabel = fps.flatMap { $0.isFinite && $0 > 0 ? String(format: "%.0f fps", $0) : nil } ?? "— fps"
        Button(action: toggleAudio) {
            VStack(spacing: 3) {
                HStack(spacing: tablet ? 6 : 4) {
                    Image(systemName: showsAudio ? "mic.fill" : transport.symbol)
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 12, height: MobileDockMeterFace.titleHeight)
                        .modifier(hero)
                        .contentTransition(.opacity)
                    ZStack {
                        HStack(spacing: tablet ? 6 : 4) {
                            if showsAudio {
                                Text("AUDIO").fontWeight(.semibold)
                                Spacer(minLength: 0)
                                Text("\(audio?.decibels ?? "未输出") · \(resolution)")
                                    .foregroundStyle(.white.opacity(0.68))
                            } else {
                                Text(resolution).fontWeight(.semibold)
                                Text(latency).foregroundStyle(.white.opacity(0.68))
                                Spacer(minLength: 0)
                                Text(fpsLabel)
                                    .foregroundStyle(.white.opacity(0.68))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .font(.system(size: tablet ? 10 : 8, design: .monospaced))
                        .lineLimit(1)
                        .id(face)
                        .transition(titleTransition)
                    }
                    .mobileOpticalChrome()
                }
                .frame(height: MobileDockMeterFace.titleHeight)
                MobileDockLampRows(face: face, latency: rtt, sourceFPS: fps, audio: audio)
                    .mobileOpticalChrome()
            }
            .padding(.horizontal, tablet ? 12 : 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityLabel(showsAudio ? "音频电平，轻点显示图传" : "图传质量，轻点显示音频")
        .accessibilityValue(showsAudio ? "\(audio?.decibels ?? "未输出")，\(resolution)" : "\(resolution)，\(latency)，\(fpsLabel)")
    }

    private var titleTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let rest = MobileDockTitleFlip(angle: 0, opacity: 1)
        return .asymmetric(
            insertion: .modifier(active: MobileDockTitleFlip(angle: 82, opacity: 0), identity: rest),
            removal: .modifier(active: MobileDockTitleFlip(angle: -82, opacity: 0), identity: rest))
    }
}

private struct MobileCinemaActionRail: View {
    let layout: MobileCinemaLayout
    let canWrite: Bool
    let menuOpen: Bool
    let menuShown: Bool
    let menuSupported: Bool
    let guideActive: Bool
    let guidePanelOpen: Bool
    let peakingPanelOpen: Bool
    let focusActive: Bool
    let canMagnify: Bool
    let magnified: Bool
    let toggleMagnification: () -> Void
    let recording: Bool
    let recordPending: Bool
    let absorbed: Bool
    let peaking: Bool
    let haptics: Bool
    let blue: Color
    let recIdle: Color
    let recLive: Color
    let redOrb: MobileHeroAnchor
    let aiAvailable: Bool
    let aiActive: Bool
    let toggleAI: () -> Void
    let cycleGuide: () -> Void
    let openGuides: () -> Void
    let focus: () -> Void
    let toggleRecording: () -> Void
    let capturePhoto: () -> Void
    let togglePeaking: () -> Void
    let openPeaking: () -> Void
    let toggleMenu: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: layout.tablet ? 6 : 2) {
                pressSlot("构图参考线", symbol: "grid", hint: "轻点切换参考线，按住打开参考线与水平仪",
                          panel: "参考线与水平仪", active: guideActive, panelOpen: guidePanelOpen,
                          tap: cycleGuide, hold: openGuides)
                action("电影跟焦", symbol: "scope", enabled: !menuOpen, active: focusActive, run: focus)
                action(magnified ? "退出传感器放大" : "4× 光学放大", symbol: "plus.magnifyingglass",
                       enabled: canMagnify, active: magnified, run: toggleMagnification)
                pressSlot("峰值对焦", symbol: "mountain.2", hint: "轻点切换峰值，按住打开设置",
                          panel: "峰值对焦设置", active: peaking, panelOpen: peakingPanelOpen,
                          tap: togglePeaking, hold: openPeaking)
            }
            Spacer(minLength: 3)
            VStack(spacing: 3) {
                MobileCinemaRecordButton(tablet: layout.tablet, canWrite: canWrite,
                    isEnabled: canWrite && !menuOpen && !recordPending, recording: recording, absorbed: absorbed,
                    recIdle: recIdle, recLive: recLive, hero: redOrb, toggle: toggleRecording)
                Button(action: capturePhoto) {
                    Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.3)
                        .overlay { Circle().fill(.white.opacity(0.84)).frame(width: 23, height: 23) }
                        .frame(width: 34, height: 34)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(MobileCinemaButtonStyle())
                .accessibilityLabel("拍摄照片").help("拍摄照片")
                .disabled(!canWrite || menuOpen)
                .mobileOpticalChrome()
            }
            Spacer(minLength: 3)
            VStack(spacing: layout.tablet ? 6 : 2) {
                action("AI 副导", symbol: "sparkles", enabled: aiAvailable, active: aiActive, run: toggleAI)
                if menuSupported {
                    action(menuShown ? "关闭机身菜单" : "打开机身菜单", symbol: "list.bullet.rectangle",
                           enabled: canWrite, active: menuShown, run: toggleMenu)
                        .background {
                            GeometryReader { geometry in
                                let rect = geometry.frame(in: .named("mobile.monitor"))
                                Color.clear.preference(key: MenuOutletPreference.self,
                                                       value: CGPoint(x: rect.midX, y: rect.midY))
                            }
                        }
                }
            }
        }
        .padding(.vertical, layout.tablet ? 5 : 2)
        .frame(width: layout.cameraRailWidth)
        .background(Color(red: 9 / 255, green: 12 / 255, blue: 18 / 255))
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.11)).frame(width: 0.5).allowsHitTesting(false) }
    }

    private func action(_ label: String, symbol: String, enabled: Bool = true, active: Bool = false,
                        run: @escaping () -> Void) -> some View {
        Button(action: run) { MobileGlassToolSlot(symbol: symbol, active: active) }
            .buttonStyle(MobileCinemaButtonStyle())
            .accessibilityLabel(label).help(label)
            .accessibilityAddTraits(active ? .isSelected : [])
            .disabled(!enabled)
            .mobileOpticalChrome()
    }

    private func pressSlot(_ title: String, symbol: String, hint: String, panel: String, active: Bool,
                           panelOpen: Bool, tap: @escaping () -> Void, hold: @escaping () -> Void) -> some View {
        CinemaRailPressButton(title: title, hint: hint, panelTitle: (panelOpen ? "关闭" : "打开") + panel,
            selected: active || panelOpen, ringColor: blue, haptics: haptics, toggle: tap, openPanel: hold) {
            MobileGlassToolSlot(symbol: symbol, active: active || panelOpen)
        }
        .mobileOpticalChrome()
    }
}

private struct MobileGlassToolSlot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    let symbol: String
    let active: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.white.opacity(enabled ? (active ? 1 : 0.68) : 0.34))
            .frame(width: 40, height: 40)
            .background {
                if active || (hovered && enabled) {
                    shape.fill(.clear)
                        .mobileCinemaGlass(shape, tint: active ? MobileCinemaGlass.blue.opacity(0.48) : .clear,
                                         shadow: false)
                        .transition(.opacity)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: active)
            .animation(reduceMotion ? MobileCinemaGlass.fade : MobileCinemaGlass.spring, value: hovered)
    }
}

private struct MobileCinemaRecordButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tablet: Bool
    let canWrite: Bool
    let isEnabled: Bool
    let recording: Bool
    let absorbed: Bool
    let recIdle: Color
    let recLive: Color
    let hero: MobileHeroAnchor
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            ZStack {
                Circle().strokeBorder(recLive.opacity(canWrite ? 1 : 0.39), lineWidth: 1.6)
                    .frame(width: 44, height: 44)
                    .shadow(color: absorbed ? recLive.opacity(0.9) : .clear, radius: 10)
                    .overlay { Circle().strokeBorder(recLive.opacity(absorbed ? 0.84 : 0), lineWidth: 2) }
                    .mobileOpticalChrome()
                RoundedRectangle(cornerRadius: recording ? 4 : 18)
                    .fill(recLive)
                    .frame(width: recording ? 17 : 25, height: recording ? 17 : 25)
                    .modifier(hero)
            }
            .frame(maxWidth: .infinity).frame(height: 44).contentShape(Rectangle())
            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.70),
                       value: recording)
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityLabel(recording ? "停止录像" : "开始录像")
        .help(recording ? "停止录像" : "开始录像")
        .disabled(!isEnabled)
    }
}

@MainActor private struct MobileCinemaWorkspaceRail: View {
    enum Selection: CaseIterable {
        case camera, media, body, settings

        var title: String {
            switch self { case .camera: return "摄影机"; case .media: return "媒体"; case .body: return "机身"; case .settings: return "设置" }
        }

        var icon: String {
            switch self { case .camera: return "video"; case .media: return "play.rectangle"; case .body: return "camera.aperture"; case .settings: return "gearshape" }
        }
    }

    let layout: MobileCinemaLayout
    let selection: Selection
    let blue: Color
    let playback: GH7FlowPlayback
    let select: (Selection) -> Void

    var body: some View {
        VStack(spacing: layout.tablet ? 13 : 8) {
            ForEach(Selection.allCases, id: \.self) { item in
                if item == .media {
                    workspaceButton(item).modifier(GH7FlowUnreadBadge(playback: playback))
                } else {
                    workspaceButton(item)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .frame(width: layout.navigatorRailWidth)
        .background(Color(red: 5 / 255, green: 7 / 255, blue: 11 / 255))
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.09)).frame(width: 0.5).allowsHitTesting(false) }
    }

    private func workspaceButton(_ item: Selection) -> some View {
        Button { select(item) } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon).font(.system(size: layout.tablet ? 16 : 13, weight: .medium))
                Text(item.title).font(.system(size: layout.tablet ? 9 : 8, weight: .medium))
            }
            .foregroundStyle(selection == item ? blue : .white.opacity(0.54))
            .frame(width: layout.tablet ? 43 : 37, height: 40)
            .background(selection == item ? blue.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .frame(maxWidth: .infinity).frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selection == item ? .isSelected : [])
        .help(item.title)
    }
}
