import Combine
import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

enum MobileUSBPhase: Equatable {
    case idle, discovering, connecting, streaming, disconnecting
}

struct MobileUSBResyncState {
    private var previousSize: CGSize?
    private var wasMenu = false
    private var baseline: Data?
    private var lastRead = -Double.infinity
    private(set) var refreshPending = false
    private(set) var revision: UInt64 = 0

    mutating func observeFrame(size: CGSize, menu: Bool) {
        if !menu {
            if wasMenu || (previousSize.map { $0 != size } ?? false) {
                refreshPending = true
                revision &+= 1
            }
            previousSize = size
        }
        wasMenu = menu
    }

    func pollDue(at uptime: Double) -> Bool { uptime - lastRead >= 2.5 }

    mutating func observeStatus(_ data: Data?, at uptime: Double) -> Bool {
        lastRead = uptime
        guard let data, baseline != data else { return false }
        refreshPending = true
        return true
    }

    mutating func complete(status: Data?, at uptime: Double) {
        lastRead = uptime
        if let status { baseline = status }
        refreshPending = false
    }
}

struct MobileUSBTraceSnapshot {
    let ptpEvents: [PTPEventArrival]
}

@MainActor
protocol MobileUSBPTPClient: AnyObject {
    var onDiscoveryChanged: (([CameraDeviceDescriptor]) -> Void)? { get set }
    var onRemoval: (() -> Void)? { get set }
    var isFrameworkClosePending: Bool { get }
    var usesHardware: Bool { get }
    var usbProductID: UInt16? { get }
    func discover() async throws -> [CameraDeviceDescriptor]
    func openSession(device: CameraDeviceDescriptor) async throws
    func send(command: Data, outData: Data?, timeout: TimeInterval, liveViewCleanup: Bool?) async throws -> PTPTransportReply
    func traceSnapshot() -> MobileUSBTraceSnapshot
    func closeSession() async
}

extension MobileUSBPTPClient {
    var usesHardware: Bool { false }
    var usbProductID: UInt16? { nil }
    func traceSnapshot() -> MobileUSBTraceSnapshot { MobileUSBTraceSnapshot(ptpEvents: []) }
}

@MainActor
final class GH7MobileUSBFrameFeed: ObservableObject {
    @Published fileprivate(set) var frame: CGImage?
}

enum MobileVerifiedExposureError: Error {
    case unavailable, stale, unconfirmed
}

@MainActor
final class GH7MobileUSBSession: ObservableObject {
    @Published private(set) var devices: [CameraDeviceDescriptor] = []
    @Published private(set) var phase: MobileUSBPhase = .idle
    @Published private(set) var snapshot: GH7MobileWirelessSnapshot?
    @Published private(set) var error: String?
    @Published private(set) var linkRTTMilliseconds: Double?
    var cameraMenuSupported: Bool { state.usbMode != .flow }
    static let flowMenuNotice = "LUMIX Flow 模式固件不支持远程菜单触控，切回 PC(Tether) 可用"
    let frameFeed = GH7MobileUSBFrameFeed()
    let flowPlayback: GH7FlowPlayback
    var canStartFlowPlayback: Bool {
        phase == .streaming && flowStateActive && !stopping && !cardRequested && cardBrowsePhase == .idle &&
            state.recordingStart == nil && !state.menu && state.switchingQuality != true && !state.switchingRecordingFormat &&
            !performingAction && actions.isEmpty && verifiedExposure == nil && !exposureInFlight
    }
    var onPreviewJPEG: ((Data) -> Void)?
    var onDiagnostic: ((String) -> Void)?

    private(set) static var offlineCounters = (transportInstances: 0, deviceBrowsers: 0, hardwareRequests: 0)
    static func countTransportInstance() { offlineCounters.transportInstances += 1 }
    static func countDeviceBrowser() { offlineCounters.deviceBrowsers += 1 }
    static func countHardwareRequest() { offlineCounters.hardwareRequests += 1 }

    @Published private(set) var cardBrowsePhase: GH7CardBrowsePhase = .idle
    @Published private(set) var cardObjects: [GH7CardMediaObject] = []
    @Published private(set) var cardProgress: GH7CardDownloadProgress?
    @Published private(set) var cachedCardFiles: [UInt32: URL] = [:]
    @Published private(set) var cardError: String?
    @Published private(set) var cardLoading = false
    @Published private(set) var cardHasMore = false
    @Published private(set) var cardStorages: [UInt32] = []
    @Published private(set) var selectedCardStorage: UInt32?
    private var cardBrowseActive: Bool { cardBrowsePhase == .reading }
    private enum CardWork {
        case inventory, openStorage(UInt32), page
    }
    private var cardRequested = false
    private var cardWork: CardWork?
    private var cardRevision = UUID()
    private var queuedCardDownload: (handle: UInt32, id: UUID)?
    private var cardDownloadID: UUID?
    private var cardCacheSession = UUID()
    private let cardCache = GH7CardCache()
    private var cardHandles: [UInt32] = []
    private var cardNextIndex = 0
    private let cardCacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GH7CardMedia", isDirectory: true)

    private let makeClient: (@MainActor () -> (any MobileUSBPTPClient))?
    private let hasFlowPlaybackOverride: Bool
    private let sleep: @MainActor (Double) async throws -> Void
    private let decoder = MobileUSBFrameDecoder()
    private let frameworkCloseTimeout: Duration
    private var client: (any MobileUSBPTPClient)?
    private var quarantinedClient: (any MobileUSBPTPClient)?
    private var resumeDiscoveryAfterClose = false
    private var scan: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var stopping = false
    private var nextTransactionID: UInt32 = 1
    private var vendorAttempted = false
    private var flowStateAttempted = false
    private var flowStateActive = false
    private var lastFlowEventSequence: UInt64 = 0
    private var flowPlaybackOwnsWorker = false
    private var latestRecordingPoster: CGImage?
    private var finishedRecordingPosters: [(stoppedAt: Double, image: CGImage)] = []
    private var performingAction = false
    private var actions: [GH7WirelessCommand] = []
    private struct VerifiedExposure {
        let id: UUID
        let parameter: GH7ControlParameter
        let expected: UInt32
        let value: UInt32
        let completion: CheckedContinuation<Void, Error>
    }
    private var verifiedExposure: VerifiedExposure?
    private var exposureInFlight = false
    private var menuObservation = GH7MenuObservation()
    private var touchDown: (UInt16, UInt16)?
    private var focusMoving = false
    @Published private(set) var cinemaFocus = GH7CinemaFocusState()
    private var cinemaFocusScheduler = GH7CinemaFocusScheduler()
    private var focusRevision = 0
    private var focusWriteInFlight = false
    private var cinemaStopPending = false
    private var autofocusAreaOpen = false
    private var state = GH7MobileWirelessSnapshot()
    private var workflow = GH7CameraWorkflow()
    private var bodyLog: FileHandle?
    private(set) var diagnosticEntries: [String] = []
    private var flowRecovery = GH7FlowFrameRecovery()
    private var frameMetadataLog = GH7LiveViewMetadataLog()
    private var lastAudioPublishAt = -Double.infinity
    private var startupFramePacing = GH7StartupFramePacing()
    private var startupReadsPaced = false
    private var startupNextFrame: Double = 0
    private let now: () -> Double
    private var opticalMode: GH7OpticalMagnificationMode?
    private var opticalFocus: GH7OpticalFocusState?
    private var opticalMoves = GH7OpticalMoveThrottle()
    private var opticalAvailable = true
    private var frameTimes: [Double] = []
    private var lastMetricsTime = -Double.infinity
    private var resync = MobileUSBResyncState()
    private var automaticRefresh: AutomaticRefresh?

    // Admit one read after a preview frame. A full refresh spans frames so
    // physical PTP requests stay serial without starving the live image.
    private struct AutomaticRefresh {
        static let recipes = [MobileUSBCommand.recordingFormat,
                              MobileUSBCommand.recordingFormatCapability,
                              MobileUSBCommand.recordingFilterStatus,
                              MobileUSBCommand.recordingFilterCapability]
            + MobileUSBCommand.parameterGroups.flatMap { GH7MobileUSBSession.exposureRecipes(for: $0) }

        var cursor = 0
        var results: [(GH7CommandRecipe, Data)] = []

        init(status: Data?) {
            if let status {
                results.append((MobileUSBCommand.recordingFormat, status))
                cursor = 1
            }
        }
    }
    private var protectRecordingStateUntil = -Double.infinity
    #if canImport(UIKit)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    init(offline: Bool = false,
         makeClient: (@MainActor () -> (any MobileUSBPTPClient))? = nil,
         flowPlayback: GH7FlowPlayback? = nil,
         frameworkCloseTimeout: Duration = .seconds(6),
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         sleep: @escaping @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.sleep = sleep
        self.now = now
        self.flowPlayback = flowPlayback ?? GH7FlowPlayback()
        hasFlowPlaybackOverride = flowPlayback != nil
        self.frameworkCloseTimeout = frameworkCloseTimeout
        let processOffline = ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] == "1"
            || !Set(CommandLine.arguments).isDisjoint(with: ["--offline", "--offline-app-audit", "--offline-ui-showcase"])
        if offline {
            self.makeClient = nil
        } else if let makeClient {
            self.makeClient = makeClient
        } else if processOffline {
            self.makeClient = nil
        } else {
            #if !SWIFT_PACKAGE && os(iOS) && !targetEnvironment(simulator)
            self.makeClient = { MobileUSBDirectTransport.shared }
            #else
            self.makeClient = nil
            #endif
        }
    }

    func startDiscovery() {
        guard let makeClient else { return }
        if phase == .disconnecting {
            resumeDiscoveryAfterClose = true
            return
        }
        guard phase == .idle else { return }
        guard quarantinedClient?.isFrameworkClosePending != true else {
            error = "USB 会话尚未释放。请等待相机响应，或拔插 USB 后重试。"
            return
        }
        quarantinedClient = nil
        let client = makeClient()
        self.client = client
        error = nil
        phase = .discovering
        client.onDiscoveryChanged = { [weak self] candidates in
            self?.updateDiscovery(candidates)
        }
        client.onRemoval = { [weak self] in
            guard let self, self.phase == .connecting || self.phase == .streaming else { return }
            self.disconnect()
            self.error = "USB 相机已断开。"
        }
        scan = Task {
            do {
                let candidates = try await client.discover()
                updateDiscovery(candidates)
            } catch {
                guard phase == .discovering, !Task.isCancelled else { return }
                self.error = error.localizedDescription
                stopDiscovery()
            }
        }
    }

    private func updateDiscovery(_ candidates: [CameraDeviceDescriptor]) {
        guard phase == .discovering else { return }
        devices = candidates.filter { $0.transport == .usb && $0.canAcceptPTPCommands }
    }

    func stopDiscovery() {
        resumeDiscoveryAfterClose = false
        guard phase == .discovering, let client else { return }
        phase = .disconnecting
        devices = []
        let pending = scan
        pending?.cancel()
        worker = Task {
            await pending?.value
            await close(client)
        }
    }

    func connect(_ device: CameraDeviceDescriptor) {
        guard phase == .discovering, devices.contains(device), let client else { return }
        phase = .connecting
        devices = []
        let pending = scan
        worker = Task {
            await pending?.value
            await run(client, device: device)
        }
    }

    func disconnect() {
        clearFlowLibrary()
        if phase == .discovering { stopDiscovery(); return }
        guard phase == .streaming || phase == .connecting else { return }
        // The worker owns both in-flight commands and teardown. No second task
        // may submit while a logical USB timeout still retains a physical lease.
        stopping = true
        error = nil
        phase = .disconnecting
        actions.removeAll()
        cancelVerifiedExposure()
    }

    func applicationPhaseChanged(background: Bool) {
        guard background else { return }
        resumeDiscoveryAfterClose = false
        guard phase != .idle else { return }
        #if canImport(UIKit) && !targetEnvironment(simulator)
        if client?.usesHardware == true, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "GH7 USB 安全关闭") { [weak self] in
                Task { @MainActor in self?.endBackgroundTask() }
            }
        }
        #endif
        disconnect()
    }

    func applicationWillTerminate() {
        resumeDiscoveryAfterClose = false
        disconnect()
    }

    #if canImport(UIKit) && !targetEnvironment(simulator)
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif

    private var cinemaFocusReady: Bool {
        phase == .streaming && !stopping && !state.menu && opticalAvailable &&
            !cardRequested && cardBrowsePhase == .idle && !flowPlayback.isEngaged &&
            !state.switchingRecordingFormat && state.switchingQuality != true
    }

    func changeCinemaFocus(_ action: MobileFocusAction) {
        guard cinemaFocusReady, cinemaFocus.isManualFocusMode else { return }
        if action.interrupts(cinemaFocus) { cancelCinemaFocus() }
        action.apply(to: &cinemaFocusScheduler, at: uptime)
        publishCinemaFocus()
    }

    private func publishCinemaFocus() {
        let next = cinemaFocusScheduler.state
        if cinemaFocus != next { cinemaFocus = next }
    }

    private func cancelCinemaFocus(invalidate: Bool = false) {
        let wasRacking = cinemaFocusScheduler.cancelActiveMotion()
        if wasRacking || focusWriteInFlight || (invalidate && focusMoving) {
            focusRevision += 1
            cinemaStopPending = true
        }
        if invalidate || focusWriteInFlight { cinemaFocusScheduler.invalidatePosition() }
        publishCinemaFocus()
    }

    private func serviceCinemaFocus(at time: Double) async throws -> Bool {
        guard !cinemaStopPending, cinemaFocusReady, cinemaFocus.isManualFocusMode else { return false }
        if cinemaFocusScheduler.advanceCompletion(at: time) { publishCinemaFocus() }
        guard let step = cinemaFocusScheduler.nextCommand(at: time) else { return false }
        let revision = focusRevision
        focusWriteInFlight = true
        defer { focusWriteInFlight = false }
        focusMoving = true
        do {
            _ = try await exchange(MobileUSBCommand.focusEncoderPosition(step.target, speed: step.speed))
            if revision == focusRevision, !stopping {
                cinemaFocusScheduler.confirm(step.target)
                publishCinemaFocus()
            }
        } catch GH7CameraError.responseCode(let code) {
            cancelCinemaFocus(invalidate: true)
            state.error = code == 0x201d ? GH7MonitorFeedback.manualFocusRequired : MobileUserNotice.rejected(code)
            logDiagnostic(String(format: "电影跟焦 · 0x%04X", code))
            publish()
        }
        return true
    }

    func setOpticalMagnifyAvailable(_ available: Bool) {
        opticalAvailable = available
        if !available { cancelCinemaFocus(invalidate: true); _ = send(.opticalMagnifyEnd) }
    }

    func beginFlowPlayback(_ clip: GH7FlowClipRecord) {
        guard canStartFlowPlayback else { return }
        flowPlayback.open(clip)
    }

    @discardableResult
    func send(_ command: GH7WirelessCommand) -> Bool {
        guard phase == .streaming, command.valid, !stopping, !cardRequested, cardBrowsePhase == .idle,
              !flowPlayback.isEngaged else { return false }
        switch command {
        case .focus, .afOneshot, .touchAF, .menu(true), .opticalMagnifyStart,
             .workflow(.set(.focusMode, _)), .workflow(.set(.afMF, _)):
            cancelCinemaFocus(invalidate: true)
        default: break
        }
        if case let .opticalMagnifyMove(x, y) = command {
            guard opticalAvailable, opticalMode != nil, !state.menu else { return false }
            opticalMoves.offer(GH7OpticalPoint(x: x, y: y))
            return true
        }
        if case .opticalMagnifyEnd = command {
            opticalMoves = GH7OpticalMoveThrottle()
            actions.removeAll {
                switch $0 {
                case .opticalMagnifyStart, .opticalMagnifyAssist, .opticalMagnifyRatio, .opticalMagnifyEnd: return true
                default: return false
                }
            }
            actions.insert(command, at: 0)
            return true
        }
        guard actions.count < 32 else { return false }
        actions.append(command)
        return true
    }

    private func run(_ client: any MobileUSBPTPClient, device: CameraDeviceDescriptor) async {
        do {
            try checkStop()
            try await client.openSession(device: device)
            let info = try CameraDeviceInfo.parse(await exchange(GH7CommandRecipes.deviceInfo))
            guard info.model.trimmingCharacters(in: .whitespacesAndNewlines) == "DC-GH7" else {
                throw GH7CameraError.unverified("所选 USB 设备未通过 DC-GH7 身份校验。")
            }
            state.model = info.model
            state.firmware = info.deviceVersion
            state.usbMode = GH7USBMode(productID: client.usbProductID)
            if let mode = state.usbMode { logDiagnostic(mode.label) }

            try checkStop()
            if client.usesHardware || hasFlowPlaybackOverride { flowPlayback.beginSession() }
            vendorAttempted = true
            _ = try await exchange(MobileUSBCommand.vendorOpen)
            try await activateFlowStateIfNeeded()
            // These two commands are the regular defensive prelude, not the
            // single-use tail cleanup intents tracked by USBPTPTransport.
            _ = try await exchange(GH7CommandRecipes.liveView(start: false), liveViewCleanup: false)
            _ = try await exchange(MobileUSBCommand.monitorOff, liveViewCleanup: false)
            try await sleep(0.250)
            try await upgradeLiveView()
            try await sleep(0.250)
            try await startLiveView()
            try await sleep(0.426)

            for _ in 0..<28 {
                if try await pullFrame() { break }
                try await sleep(0.030)
            }
            guard frameFeed.frame != nil else { throw GH7CameraError.unverified("暂未收到相机画面，请确认相机未停留在菜单或回放界面。") }
            try await activateFlowStateIfNeeded()
            try await refreshOnConnect()
            try checkStop()
            phase = .streaming
            publish()
            try await previewLoop()
        } catch {
            if !stopping { self.error = MobileUserNotice.camera(error, fallback: "无法继续取景，请检查相机后重新连接。") }
        }
        await shutdown(client)
    }

    private func activateFlowStateIfNeeded() async throws {
        guard state.usbMode == .flow, !flowStateAttempted else { return }
        flowStateAttempted = true
        do {
            _ = try await exchange(GH7FlowPlaybackCommand.flowState(true))
            flowStateActive = true
        } catch GH7CameraError.responseCode(let code) {
            logDiagnostic(String(format: "FlowState 启用 · 0x%04X", code))
        }
    }

    private func startLiveView(reactivating: Bool = false) async throws {
        if !reactivating { flowRecovery = GH7FlowFrameRecovery() }
        do { _ = try await exchange(GH7CommandRecipes.liveView(start: true)) }
        catch GH7CameraError.responseCode where reactivating {
            // The stream could already be enabled; still submit the monitor command.
        }
        do { _ = try await exchange(MobileUSBCommand.monitorOn) }
        catch GH7CameraError.responseCode(let code) {
            logDiagnostic(String(format: "Monitor On 0x9705[0x800500F0] · 0x%04X", code))
        }
    }

    private func exchange(_ recipe: GH7CommandRecipe, cleanup: Bool = false,
                          liveViewCleanup: Bool? = nil) async throws -> Data {
        try await exchangeReply(recipe, cleanup: cleanup, liveViewCleanup: liveViewCleanup).data
    }

    private func exchangeReply(_ recipe: GH7CommandRecipe, cleanup: Bool = false,
                               liveViewCleanup: Bool? = nil) async throws -> (response: PTPResponse, data: Data) {
        guard let client else { throw GH7CameraError.disconnected }
        guard MobileUSBCommand.permitted(recipe) else {
            throw GH7CameraError.unsupported("该命令不在有线控制白名单中。")
        }
        if !cleanup { try checkStop() }
        guard nextTransactionID < UInt32.max else {
            throw GH7CameraError.unsupported("PTP 事务序号已耗尽，请重新连接。")
        }
        let transaction = nextTransactionID
        nextTransactionID += 1
        let packet = try PTPCodec.command(opcode: recipe.opcode, transactionID: transaction, parameters: recipe.parameters)
        let timeout: TimeInterval = recipe.opcode == 0x940c ? 3 : 2.5
        let reply = try await client.send(command: packet, outData: recipe.outData, timeout: timeout, liveViewCleanup: liveViewCleanup)
        let response: PTPResponse
        switch reply.correlation {
        case .wireTransaction:
            response = try PTPResponse.parse(reply.responseData, expectedTransactionID: transaction)
        case .frameworkCallback(let requestID):
            guard requestID == transaction else { throw GH7CameraError.transactionMismatch(expected: transaction, received: requestID) }
            response = try PTPResponse.parse(reply.responseData)
        }
        guard response.isSuccess else { throw GH7CameraError.responseCode(response.code) }
        return (response, reply.inData)
    }

    private func exchangeBodyCommand(_ recipe: GH7CommandRecipe) async throws -> Data {
        do {
            let data = try await exchange(recipe)
            logBodyCommand(recipe, code: 0x2001)
            return data
        } catch GH7CameraError.responseCode(let code) {
            logBodyCommand(recipe, code: code)
            throw GH7CameraError.responseCode(code)
        }
    }

    private func logBodyCommand(_ recipe: GH7CommandRecipe, code: UInt16) {
        appendControlLog(["opcode": String(format: "0x%04X", recipe.opcode), "params": recipe.parameters,
                          "outHex": recipe.outData?.map { String(format: "%02x", $0) }.joined() ?? "",
                          "responseCode": String(format: "0x%04X", code)])
    }

    private func logDiagnostic(_ message: String) {
        diagnosticEntries.append(message)
        if diagnosticEntries.count > 60 { diagnosticEntries.removeFirst() }
        onDiagnostic?(message)
        if client?.usesHardware == true { appendControlLog(["operation": message]) }
    }

    private func appendControlLog(_ payload: [String: Any]) {
        do {
            if bodyLog == nil {
                let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                    .appendingPathComponent("GH7-Control", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("control.ndjson")
                try Data().write(to: url)
                bodyLog = try FileHandle(forWritingTo: url)
            }
            var entry = payload
            entry["timestamp"] = ISO8601DateFormatter().string(from: .now)
            try bodyLog?.write(contentsOf: JSONSerialization.data(withJSONObject: entry) + Data([0x0a]))
        } catch {
            onDiagnostic?("机身日志写入失败")
        }
    }

    private func refreshOnConnect() async throws {
        startupReadsPaced = state.usbMode == .flow
        startupNextFrame = uptime + 0.030
        defer { startupReadsPaced = false }
        try await refreshExposure()
        try await refreshRecording()
    }

    private func read(_ recipe: GH7CommandRecipe) async throws -> Data? {
        let bytes: Data
        do { bytes = try await exchange(recipe) }
        catch GH7CameraError.responseCode { bytes = Data() }
        if startupReadsPaced, startupFramePacing.needsFrame(now: uptime, nextFrame: startupNextFrame) {
            let delay = startupNextFrame - uptime
            if delay > 0 { try await sleep(delay) }
            startupNextFrame = uptime + 0.030
            _ = try await pullFrame()
        }
        return bytes.isEmpty ? nil : bytes
    }

    private func upgradeLiveView() async throws {
        guard let table = try await read(LiveViewConfigurationCodec.readRecommended),
              let target = try? MobileUSBCommand.highestLiveViewQuality(table),
              let currentData = try await read(LiveViewConfigurationCodec.readCurrent),
              let current = try? LiveViewConfigurationCodec.current(currentData), current != target else { return }
        let recipe = try MobileUSBCommand.setLiveViewQuality(target)
        for attempt in 0..<5 {
            if attempt > 0 { try await sleep(0.150) }
            do {
                _ = try await exchange(recipe)
                break
            } catch GH7CameraError.responseCode(let code) where attempt < 4 && (code == 0x2019 || code == 0x201d) {
                continue
            } catch GH7CameraError.responseCode(_) { break }
        }
        _ = try await read(LiveViewConfigurationCodec.readCurrent)
    }

    private nonisolated static func exposureRecipes(for group: UInt32) -> [GH7CommandRecipe] {
        [GH7CommandRecipe(opcode: 0x9402, parameters: [group], isReadOnly: true),
         MobileUSBCommand.capability(mainTag: group, sizeOnly: true),
         MobileUSBCommand.capability(mainTag: group, sizeOnly: false)]
    }

    private func refreshExposure() async throws {
        var results: [(GH7CommandRecipe, Data)] = []
        for group in MobileUSBCommand.parameterGroups {
            for recipe in Self.exposureRecipes(for: group) {
                if let bytes = try await read(recipe) { results.append((recipe, bytes)) }
            }
        }
        applyExposure(results)
        try await refreshBody(battery: true)
    }

    private func applyExposure(_ results: [(GH7CommandRecipe, Data)]) {
        var readings: [UInt32: UInt32] = [:]
        var options: [UInt32: GH7Capability] = [:]
        for group in MobileUSBCommand.parameterGroups {
            let recipes = Self.exposureRecipes(for: group)
            if let bytes = results.first(where: { $0.0 == recipes[0] })?.1,
               let values = try? MobileUSBStateParser.parameters(bytes) {
                for (key, value) in values { readings[key.rawValue] = value }
            }
            if let bytes = results.first(where: { $0.0 == recipes[2] })?.1,
               let values = try? MobileUSBCapabilityParser.parse(bytes, expectedMainTag: group) {
                for (key, entry) in values {
                    options[key.rawValue] = entry
                    if readings[key.rawValue] == nil { readings[key.rawValue] = entry.current }
                }
            }
        }
        state.parameters = readings
        state.capabilities = options
        state.videoShutterMode = readings[GH7ControlParameter.shutterAngle.rawValue] != nil
    }

    private func refreshBody(battery: Bool) async throws {
        if let bytes = try await read(GH7CommandRecipes.cameraStatus) {
            workflow.status(bytes)
            if let latest = try? MobileUSBStateParser.body(bytes) { applyBody(latest) }
        }
        if let bytes = try await read(GH7CommandRecipes.focusBar),
           let latest = try? MobileUSBStateParser.body(bytes), let focusBar = latest.focusBar {
            state.body.focusBar = focusBar
        }
        if battery, let bytes = try await read(MobileUSBCommand.battery), let percent = try? MobileUSBStateParser.battery(bytes) {
            state.body.batteryPercent = percent
        }
    }

    private static func isRecordingBodyStatus(_ raw: UInt16?) -> Bool {
        guard let raw else { return false }
        return raw == 1 || raw == 2 || (8...11).contains(raw)
    }

    private func applyBody(_ latest: GH7BodyState) {
        var body = latest
        body.batteryPercent = state.body.batteryPercent
        body.focusBar = latest.focusBar ?? state.body.focusBar
        state.body = body
        guard uptime >= protectRecordingStateUntil, let elapsed = latest.elapsedRaw else { return }
        let statusIsRecording = Self.isRecordingBodyStatus(latest.stateRaw)
        let explicitlyIdle = latest.stateRaw != nil && !statusIsRecording
        if elapsed >= UInt32.max - 1 || explicitlyIdle {
            updateRecordingStart(nil)
        } else if state.recordingStart == nil, statusIsRecording || (latest.stateRaw == nil && elapsed > 0) {
            updateRecordingStart(Date().addingTimeInterval(-Double(elapsed)))
            protectRecordingStateUntil = uptime + 2.5
        }
    }

    private func updateRecordingStart(_ start: Date?) {
        if flowStateActive, (state.recordingStart == nil) != (start == nil) {
            if start != nil {
                latestRecordingPoster = state.menu ? nil : frameFeed.frame
            } else {
                if let poster = latestRecordingPoster {
                    finishedRecordingPosters.append((uptime, poster))
                    if finishedRecordingPosters.count > 4 { finishedRecordingPosters.removeFirst() }
                }
                latestRecordingPoster = nil
            }
        }
        state.recordingStart = start
    }

    private func refreshRecording() async throws {
        let status = try await read(MobileUSBCommand.recordingFormat)
        let capability = try await read(MobileUSBCommand.recordingFormatCapability)
        let filter = try await read(MobileUSBCommand.recordingFilterStatus)
        let filterSupport = try await read(MobileUSBCommand.recordingFilterCapability)
        applyRecording(status: status, capability: capability, filter: filter, filterSupport: filterSupport)
    }

    private func applyRecording(status: Data?, capability: Data?, filter: Data?, filterSupport: Data?) {
        if let status {
            state.recordingCatalog = (try? MobileUSBRecordingParser.catalog(status, capability: capability))
                ?? (try? MobileUSBRecordingParser.catalog(status, capability: nil))
            state.recordingFormat = state.recordingCatalog?.current?.recordingFormat
        } else {
            state.recordingCatalog = nil
            state.recordingFormat = nil
        }
        state.recordingFilter = (try? MobileUSBRecordingParser.filter(status: filter, capability: filterSupport))
            ?? (try? MobileUSBRecordingParser.filter(status: filter, capability: nil))
        resync.complete(status: status, at: uptime)
    }

    private func advanceAutomaticRefresh() async throws {
        guard state.recordingStart == nil, !state.menu, !state.switchingRecordingFormat, actions.isEmpty else {
            automaticRefresh = nil
            return
        }
        if automaticRefresh == nil {
            if resync.refreshPending {
                automaticRefresh = AutomaticRefresh(status: nil)
            } else if resync.pollDue(at: uptime) {
                let status = try await read(MobileUSBCommand.recordingFormat)
                if resync.observeStatus(status, at: uptime) {
                    automaticRefresh = AutomaticRefresh(status: status)
                }
                return
            }
        }
        guard var refresh = automaticRefresh else { return }
        let recipe = AutomaticRefresh.recipes[refresh.cursor]
        if let bytes = try await read(recipe) { refresh.results.append((recipe, bytes)) }
        refresh.cursor += 1
        guard refresh.cursor == AutomaticRefresh.recipes.count else {
            automaticRefresh = refresh
            return
        }
        func result(_ recipe: GH7CommandRecipe) -> Data? { refresh.results.first { $0.0 == recipe }?.1 }
        automaticRefresh = nil
        guard let status = result(MobileUSBCommand.recordingFormat) else {
            resync.complete(status: nil, at: uptime)
            return
        }
        applyRecording(status: status, capability: result(MobileUSBCommand.recordingFormatCapability),
            filter: result(MobileUSBCommand.recordingFilterStatus),
            filterSupport: result(MobileUSBCommand.recordingFilterCapability))
        applyExposure(refresh.results)
        publish()
    }

    private func previewLoop() async throws {
        var lastStatus = uptime
        var lastBattery = uptime
        var lastBackgroundRead = uptime
        while !stopping {
            if cinemaStopPending {
                cinemaStopPending = false
                do { try await finishFocus() }
                catch GH7CameraError.responseCode(let code) {
                    logDiagnostic(String(format: "停止跟焦 · 0x%04X", code))
                }
            }
            if flowPlayback.isEngaged {
                if !flowPlaybackOwnsWorker {
                    cancelCinemaFocus(invalidate: true)
                    actions.removeAll()
                    cancelVerifiedExposure()
                    automaticRefresh = nil
                    try await finishOpticalMagnification()
                    try await releaseTouch()
                    try await endAF()
                    try await finishFocus()
                    flowPlaybackOwnsWorker = true
                }
                if try await flowPlayback.service(send: { try await self.exchange($0) }, sleep: sleep) { continue }
            }
            if flowPlaybackOwnsWorker {
                flowPlaybackOwnsWorker = false
                flowRecovery = GH7FlowFrameRecovery()
                frameTimes.removeAll(keepingCapacity: true)
                lastMetricsTime = -Double.infinity
                state.fps = 0
                linkRTTMilliseconds = nil
                publish()
            }
            try await activateFlowStateIfNeeded()
            if cardRequested || cardBrowsePhase != .idle {
                try await serviceCardBrowse()
                continue
            }
            let handledExposure = try await serviceVerifiedExposure()
            let nextAction: GH7WirelessCommand?
            if !actions.isEmpty {
                nextAction = actions.removeFirst()
            } else if let point = opticalMoves.take(at: uptime), opticalMode != nil, !state.menu {
                nextAction = .opticalMagnifyMove(x: point.x, y: point.y)
            } else {
                nextAction = nil
            }
            let handledAction = handledExposure || nextAction != nil
            if let action = nextAction {
                performingAction = true
                defer { performingAction = false }
                automaticRefresh = nil
                if state.error != nil {
                    state.error = nil
                    publish()
                }
                do { try await perform(action) }
                catch GH7CameraError.responseCode(let code) {
                    state.error = MobileUserNotice.rejected(code)
                    logDiagnostic(String(format: "相机拒绝操作 · 0x%04X", code))
                }
                publish()
            }
            try await consumeFlowEvents()
            let beginning = uptime
            let hasFrame = try await pullFrame()
            let clock = uptime
            let slack = 0.030 - (clock - beginning)
            let backgroundSlot = hasFrame && !handledAction && !state.menu &&
                (slack >= 0.004 || clock - lastBackgroundRead >= 0.12)
            if backgroundSlot, try await serviceCinemaFocus(at: clock) {
                lastBackgroundRead = clock
            } else if hasFrame && !state.menu, clock - lastStatus >= 0.9 &&
                (slack >= 0.008 || clock - lastStatus >= 1.02) {
                let battery = uptime - lastBattery >= 15
                try await refreshBody(battery: battery)
                lastStatus = uptime
                if battery { lastBattery = uptime }
                publish()
            } else if backgroundSlot, slack >= 0.004, let recipe = workflow.nextPoll(at: clock) {
                lastBackgroundRead = clock
                try await workflow.poll(recipe, video: state.videoShutterMode) { command in
                    try await self.exchange(command)
                }
                publish()
            } else if backgroundSlot {
                lastBackgroundRead = clock
                try await advanceAutomaticRefresh()
            }
            try checkStop()
            let remaining = max(hasFrame ? 0 : 0.025, 0.030 - (uptime - beginning))
            if remaining > 0 { try await sleep(remaining) }
        }
    }

    private func consumeFlowEvents() async throws {
        guard flowStateActive, let client else { return }
        for arrival in client.traceSnapshot().ptpEvents where arrival.sequence > lastFlowEventSequence {
            lastFlowEventSequence = arrival.sequence
            guard let handle = try? GH7FlowPlaybackCommand.clipHandle(eventData: arrival.packet) else { continue }
            let livePoster = state.menu ? nil : frameFeed.frame
            let data: Data
            do {
                data = try await exchange(GH7FlowPlaybackCommand.clipInfo(handle))
            } catch GH7CameraError.responseCode(let code) {
                logDiagnostic(String(format: "Flow 片段元数据 · 0x%08X · 0x%04X", handle, code))
                continue
            }
            try checkStop()
            do {
                let clip = try GH7FlowClipRecord.parse(data, cameraModel: state.model ?? "DC-GH7", capturedAt: arrival.receivedAt)
                guard clip.handle == handle else { continue }
                finishedRecordingPosters.removeAll { arrival.receivedUptime - $0.stoppedAt > 10 }
                let poster = finishedRecordingPosters.isEmpty ? latestRecordingPoster : finishedRecordingPosters.removeFirst().image
                flowPlayback.ingest(clip, thumbnail: poster ?? livePoster)
            } catch {
                logDiagnostic("Flow 片段元数据无效 · \(error.localizedDescription)")
            }
        }
    }

    @discardableResult func enterCardBrowse() -> Bool {
        guard phase == .streaming, !stopping, state.switchingQuality != true, !state.switchingRecordingFormat,
              state.recordingStart == nil, !state.menu, !flowPlayback.isEngaged else {
            cardError = "请在已连接、关闭相机菜单且停止录像后读取存储卡。"
            return false
        }
        guard !cardRequested else { return true }
        cancelCinemaFocus(invalidate: true)
        actions.removeAll()
        cancelVerifiedExposure()
        cardRequested = true
        cardObjects = []
        cardError = nil
        cardWork = .inventory
        cardLoading = true
        return true
    }

    func exitCardBrowse() {
        cardRequested = false
        cardRevision = UUID()
        cancelCardDownload()
        cardWork = nil
        cardLoading = false
    }

    func selectCardStorage(_ storage: UInt32) {
        guard cardRequested, cardBrowseActive, cardStorages.contains(storage), storage != selectedCardStorage else { return }
        cancelCardDownload()
        cardRevision = UUID()
        cardLoading = true
        cardError = nil
        cardObjects = []
        cardWork = .openStorage(storage)
    }

    func loadMoreCardObjects() {
        guard cardRequested, cardBrowseActive, cardHasMore, !cardLoading, cardWork == nil, cardDownloadID == nil else { return }
        cardLoading = true
        cardError = nil
        cardWork = .page
    }

    func downloadCardObject(handle: UInt32) {
        guard cardRequested, cardBrowseActive, !stopping,
              cardObjects.contains(where: { $0.handle == handle }) else { return }
        cancelCardDownload()
        cardError = nil
        if let url = cachedCardFiles[handle] {
            if FileManager.default.fileExists(atPath: url.path) { return }
            cachedCardFiles.removeValue(forKey: handle)
        }
        let id = UUID()
        cardDownloadID = id
        queuedCardDownload = (handle, id)
    }

    func cancelCardDownload() {
        cardDownloadID = nil
        cardProgress = nil
        queuedCardDownload = nil
    }

    private func serviceCardBrowse() async throws {
        if cardBrowsePhase == .idle {
            guard state.recordingStart == nil, !state.menu else {
                exitCardBrowse()
                cardError = "请停止录像并关闭相机菜单后重试。"
                return
            }
            do { try await finishOpticalMagnification() }
            catch GH7CameraError.responseCode(let code) {
                exitCardBrowse()
                cardError = String(format: "相机拒绝结束传感器放大（0x%04X）。", code)
                return
            }
            cardBrowsePhase = .pausing
            if focusMoving { try await finishFocus() }
            try await releaseTouch()
            try await endAF()
            _ = try await exchange(GH7CommandRecipes.liveView(start: false), liveViewCleanup: false)
            _ = try await exchange(MobileUSBCommand.monitorOff, liveViewCleanup: false)
            cardBrowsePhase = .reading
            state.fps = 0
            frameTimes.removeAll(keepingCapacity: true)
            publish()
        }
        if !cardRequested {
            cardBrowsePhase = .resuming
            try await startLiveView()
            try await sleep(0.426)
            lastMetricsTime = -Double.infinity
            cardBrowsePhase = .idle
            return
        }
        let work = cardWork
        let download = work == nil ? queuedCardDownload : nil
        guard work != nil || download != nil else {
            try await sleep(0.008)
            return
        }
        cardWork = nil
        if download != nil { queuedCardDownload = nil }
        let revision = cardRevision
        defer {
            if work != nil, revision == cardRevision { cardLoading = false }
            if let download, download.id == cardDownloadID { cancelCardDownload() }
        }
        do {
            switch work {
            case .inventory:
                try await discoverCardStorage(revision)
            case .openStorage(let storage):
                try await openCardStorage(storage, revision: revision)
            case .page:
                try await loadCardPage(revision)
            case nil:
                if let download { try await downloadCardFile(download.handle, id: download.id) }
            }
        } catch is CancellationError {
            // The outstanding callback has returned. The next iteration can resume or shut down.
        } catch {
            if let cameraError = error as? GH7CameraError {
                switch cameraError {
                case .responseCode, .malformed: break
                default: throw cameraError
                }
            } else if (error as NSError).domain != NSCocoaErrorDomain {
                throw error
            }
            cardError = MobileUserNotice.camera(error, fallback: "无法读取存储卡，请返回媒体页重试。")
        }
    }

    private func checkCardWork(_ revision: UUID) throws {
        try checkStop()
        guard cardRequested, cardBrowseActive, revision == cardRevision else { throw CancellationError() }
    }

    private func cardExchange(_ command: GH7CardCommand, revision: UUID) async throws -> (response: PTPResponse, data: Data) {
        try checkCardWork(revision)
        let reply = try await exchangeReply(command.recipe)
        try checkCardWork(revision)
        return reply
    }

    private func discoverCardStorage(_ revision: UUID) async throws {
        var ids: [UInt32] = []
        do {
            ids = try GH7CardCommand.identifiers(try await cardExchange(.storageIDs, revision: revision).data, limit: 32)
        } catch GH7CameraError.responseCode(_) {}
        var storages: [UInt32] = []
        for candidate in GH7CardCommand.candidates(ids) {
            do {
                let count = try await cardExchange(.count(candidate), revision: revision).response.parameters.first
                if let count, count > 0 { storages.append(candidate) }
            } catch GH7CameraError.responseCode(_) {}
        }
        cardStorages = storages
        guard let storage = storages.first else {
            cardObjects = []
            cardHasMore = false
            selectedCardStorage = nil
            return
        }
        try await openCardStorage(storages.contains(.max) ? .max : storage, revision: revision)
    }

    private func openCardStorage(_ storage: UInt32, revision: UUID) async throws {
        let data = try await cardExchange(.handles(storage), revision: revision).data
        cardHandles = Array(try GH7CardCommand.identifiers(data, limit: 300_000).reversed())
        selectedCardStorage = storage
        cardObjects = []
        cardNextIndex = 0
        try await loadCardPage(revision)
    }

    private func loadCardPage(_ revision: UUID) async throws {
        let end = min(cardNextIndex + 40, cardHandles.count)
        var page = [GH7CardMediaObject]()
        for index in cardNextIndex..<end {
            let handle = cardHandles[index]
            do {
                var item = try GH7CardMediaObject(handle: handle,
                    info: try await cardExchange(.info(handle), revision: revision).data)
                guard item.kind != .other else { continue }
                if item.thumbnailBytes > 0 {
                    do {
                        let reply = try await cardExchange(.thumb(handle), revision: revision)
                        if let image = await cardCache.thumbnail(reply.data) { item = item.withThumbnail(image) }
                        try checkCardWork(revision)
                    } catch GH7CameraError.responseCode(_) {}
                }
                page.append(item)
            } catch GH7CameraError.responseCode(_) {}
        }
        try checkCardWork(revision)
        cardObjects.append(contentsOf: page)
        cardNextIndex = end
        cardHasMore = end < cardHandles.count
    }

    private func downloadCardFile(_ handle: UInt32, id: UUID) async throws {
        guard let object = cardObjects.first(where: { $0.handle == handle }) else { return }
        let revision = cardRevision
        let file = try await cardCache.download(root: cardCacheRoot, session: cardCacheSession, object: object,
            read: { command in
                guard self.cardDownloadID == id else { throw CancellationError() }
                return try await self.cardExchange(command, revision: revision).data
            },
            canRetry: { true },
            check: {
                try self.checkCardWork(revision)
                guard self.cardDownloadID == id else { throw CancellationError() }
            }, progress: { self.cardProgress = $0 })
        guard cardDownloadID == id, revision == cardRevision, !stopping else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        cachedCardFiles[handle] = file
    }

    private func pullFrame() async throws -> Bool {
        let sent = uptime
        let raw: Data
        do { raw = try await exchange(GH7CommandRecipes.liveViewFrame) }
        catch GH7CameraError.responseCode(let code) where GH7FlowFrameRecovery.isSoftResponse(code) {
            return try await softFrameFailure(response: code)
        }
        let received = uptime
        guard let decoded = await decoder.decode(raw) else { return try await softFrameFailure() }
        try checkStop()
        flowRecovery.frameDidArrive()
        if state.usbMode == nil, decoded.metadata.hasFlowTelemetry {
            state.usbMode = .flow
            logDiagnostic("LUMIX Flow 模式 · 取景元数据")
        }
        for event in frameMetadataLog.changes(decoded.metadata, at: received) { logDiagnostic(event) }
        let wasMenu = state.menu
        workflow.observeFrame(level: decoded.level, at: received)
        let hadFrame = frameFeed.frame != nil
        if menuObservation.observe(width: decoded.image.width, height: decoded.image.height) {
            logDiagnostic("机身菜单首帧 · \(decoded.image.width)×\(decoded.image.height)")
        }
        synchronizeMenu()
        if flowStateActive, state.recordingStart != nil, !state.menu { latestRecordingPoster = decoded.image }
        let contextRevision = resync.revision
        resync.observeFrame(size: CGSize(width: decoded.image.width, height: decoded.image.height),
                            menu: state.menu)
        if resync.revision != contextRevision { automaticRefresh = nil }
        state.audioLevel = decoded.metadata.audio
        let audioDue = state.audioLevel != snapshot?.audioLevel && received - lastAudioPublishAt >= 0.08
        if audioDue { lastAudioPublishAt = received }
        state.jpegBytes = decoded.jpeg.count
        frameTimes.append(received)
        frameTimes.removeAll { received - $0 > 2 }
        let metricsDue = received - lastMetricsTime >= 0.20 || wasMenu != state.menu || !hadFrame || state.workflow?.level != workflow.state.level
        if metricsDue {
            if let first = frameTimes.first, received > first {
                state.fps = min(120, Double(frameTimes.count - 1) / (received - first))
            }
            linkRTTMilliseconds = (received - sent) * 1000
            lastMetricsTime = received
        }
        if metricsDue || audioDue { publish() }
        frameFeed.frame = decoded.image
        // Forward the accepted camera payload, never a recompressed CGImage.
        onPreviewJPEG?(decoded.jpeg)
        return true
    }

    private func synchronizeMenu() {
        guard state.menu != menuObservation.isOpen else { return }
        state.menu = menuObservation.isOpen
        if state.menu {
            workflow.suspendFocusBoxes()
            if opticalMode != nil { _ = send(.opticalMagnifyEnd) }
        } else { workflow.requestRefresh() }
    }

    private func softFrameFailure(response: UInt16? = nil) async throws -> Bool {
        if let action = flowRecovery.observeFailure(response: response, at: uptime) {
            logDiagnostic("取景缓冲重激活 · 第 \(flowRecovery.rounds) 轮 · \(action.label)")
            if action == .fullRestart {
                // Keep these distinct from the single-use tail cleanup pair.
                for command in [GH7CommandRecipes.liveView(start: false), MobileUSBCommand.monitorOff] {
                    do { _ = try await exchange(command, liveViewCleanup: false) }
                    catch GH7CameraError.responseCode(let code) {
                        logDiagnostic(String(format: "取景重启 OFF · 0x%04X · 0x%04X", command.opcode, code))
                    }
                }
                try await sleep(GH7FlowFrameRecovery.restartSettleTime)
            }
            try await startLiveView(reactivating: true)
            flowRecovery.roundDidFinish(at: uptime)
        }
        if flowRecovery.hasTimedOut(at: uptime) {
            throw GH7CameraError.unverified("GH7 长时间未输出取景图像。")
        }
        return false
    }

    func verifiedExposureChoices(for parameter: GH7ControlParameter) -> [UInt32] {
        guard exposureAvailable, (parameter != .shutterAngle || state.videoShutterMode),
              (parameter != .shutterSpeed || !state.videoShutterMode) else { return [] }
        return state.capabilities[parameter.rawValue]?.choices ?? []
    }

    private var exposureAvailable: Bool {
        phase == .streaming && !stopping && !state.menu && opticalMode == nil &&
            state.recordingStart == nil && state.switchingQuality != true && !state.switchingRecordingFormat &&
            !cardRequested && cardBrowsePhase == .idle && !flowPlayback.isEngaged
    }

    func writeVerifiedExposure(_ parameter: GH7ControlParameter, expected: UInt32, value: UInt32) async throws {
        try Task.checkCancellation()
        guard exposureAvailable, !performingAction, !exposureInFlight, actions.isEmpty, verifiedExposure == nil else {
            throw MobileVerifiedExposureError.unavailable
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                verifiedExposure = VerifiedExposure(id: id, parameter: parameter, expected: expected,
                                                    value: value, completion: completion)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.verifiedExposure?.id == id { self?.cancelVerifiedExposure() }
            }
        }
    }

    private func cancelVerifiedExposure() {
        let pending = verifiedExposure
        verifiedExposure = nil
        pending?.completion.resume(throwing: CancellationError())
    }

    private func serviceVerifiedExposure() async throws -> Bool {
        guard let pending = verifiedExposure else { return false }
        exposureInFlight = true
        defer {
            if verifiedExposure?.id == pending.id { verifiedExposure = nil }
            exposureInFlight = false
        }
        let parameter = pending.parameter
        do {
            guard verifiedExposureChoices(for: parameter).contains(pending.value),
                  state.parameters[parameter.rawValue] == pending.expected, actions.isEmpty else {
                throw MobileVerifiedExposureError.stale
            }
            try await refreshExposureValue(parameter)
            guard verifiedExposure?.id == pending.id else { return true }
            guard exposureAvailable, actions.isEmpty, state.parameters[parameter.rawValue] == pending.expected else {
                throw MobileVerifiedExposureError.stale
            }
            _ = try await exchange(MobileUSBCommand.write(parameter, value: pending.value))
            try await refreshExposureValue(parameter)
            publish()
            guard state.parameters[parameter.rawValue] == pending.value else {
                throw MobileVerifiedExposureError.unconfirmed
            }
            if verifiedExposure?.id == pending.id { pending.completion.resume() }
        } catch {
            publish()
            if verifiedExposure?.id == pending.id { pending.completion.resume(throwing: error) }
            if error is MobileVerifiedExposureError { return true }
            if case GH7CameraError.responseCode = error { return true }
            throw error
        }
        return true
    }

    private func refreshExposureValue(_ key: GH7ControlParameter) async throws {
        guard let bytes = try await read(MobileUSBCommand.read(key)),
              let values = try? MobileUSBStateParser.parameters(bytes), values[key] != nil else {
            throw MobileVerifiedExposureError.unconfirmed
        }
        for (parameter, value) in values { state.parameters[parameter.rawValue] = value }
    }

    private func perform(_ command: GH7WirelessCommand) async throws {
        switch command {
        case .menu, .focus(0), .opticalMagnifyEnd: break
        case .touch: guard state.menu, cameraMenuSupported else { return }
        default: guard !state.menu else { return }
        }
        switch command {
        case .workflow(let action):
            if state.recordingStart != nil {
                if case .focusBoxes = action {} else { return }
            }
            try await workflow.perform(action, video: state.videoShutterMode) { command in
                if command.opcode == 0x940a || command.opcode == 0x940b {
                    return try await self.exchangeBodyCommand(command)
                }
                return try await self.exchange(command, cleanup: command.parameters == [0x03000093])
            }
        case .refresh:
            workflow.requestRefresh()
            try await refreshExposure()
            try await refreshRecording()
        case let .write(raw, value):
            guard let key = GH7ControlParameter(rawValue: raw),
                  state.capabilities[raw]?.choices.contains(value) == true else { return }
            _ = try await exchange(MobileUSBCommand.write(key, value: value))
            if let bytes = try await read(MobileUSBCommand.read(key)),
               let values = try? MobileUSBStateParser.parameters(bytes) {
                for (key, value) in values { state.parameters[key.rawValue] = value }
            }
        case let .menu(open):
            guard cameraMenuSupported else { logDiagnostic(Self.flowMenuNotice); return }
            guard open != state.menu else { return }
            if open { try await finishOpticalMagnification() }
            do { _ = try await exchange(MobileUSBCommand.menu(open: open)) }
            catch GH7CameraError.responseCode(let code) where GH7MenuObservation.alreadyInRequestedState(open: open, code: code) {
                logDiagnostic(String(format: "机身菜单状态已同步（0x%04X）", code))
            }
            menuObservation.confirm(open: open)
            synchronizeMenu()
        case let .touch(x, y):
            _ = try await exchange(MobileUSBCommand.touch(down: true, x: x, y: y))
            touchDown = (x, y)
            try await sleep(0.080)
            try await releaseTouch()
        case let .touchAF(x, y):
            do { _ = try await exchange(MobileUSBCommand.touchAF(x: x, y: y)) }
            catch GH7CameraError.responseCode(_) {
                _ = try await exchange(MobileUSBCommand.afAreaStart(x: x, y: y))
                autofocusAreaOpen = true
                try await endAF()
                _ = try await exchange(MobileUSBCommand.afOneshot)
            }
            try await finishOpticalMagnification()
        case let .opticalMagnifyStart(x, y):
            guard opticalAvailable, opticalMode == nil, !state.switchingRecordingFormat, !state.menu else { return }
            opticalMoves = GH7OpticalMoveThrottle()
            opticalMode = try await GH7OpticalMagnificationCommands.startWithFallback(
                point: GH7OpticalPoint(x: x, y: y), canRetry: { !self.stopping && self.opticalAvailable }
            ) { recipe in _ = try await self.exchange(recipe) }
            opticalFocus = try await focusState(assist: .zoom, estimated: 400)
        case let .opticalMagnifyMove(x, y):
            guard opticalAvailable, let opticalMode, !state.menu else { return }
            _ = try await exchange(GH7OpticalMagnificationCommands.move(opticalMode,
                point: GH7OpticalPoint(x: x, y: y)))
        case let .opticalMagnifyAssist(assist, x, y):
            guard opticalAvailable, !state.menu, let mode = opticalMode, let previous = opticalFocus,
                  previous.assist != assist else { return }
            opticalMoves = GH7OpticalMoveThrottle()
            let point = GH7OpticalPoint(x: x, y: y).clamped(zoomFactor: previous.zoomFactor)
            let outcome = try await GH7OpticalMagnificationCommands.switchAssist(mode, from: previous.assist,
                to: assist, point: point) { recipe in _ = try await self.exchange(recipe) }
            switch outcome {
            case .applied:
                opticalFocus = try await focusState(assist: assist, estimated: previous.ratioHundredths)
            case .restored(let code):
                opticalFocus = try await focusState(assist: previous.assist, estimated: previous.ratioHundredths)
                throw GH7CameraError.responseCode(code)
            case .ended(let code):
                opticalFocus = nil
                opticalMode = nil
                throw GH7CameraError.responseCode(code)
            }
        case let .opticalMagnifyRatio(direction):
            guard opticalAvailable, !state.menu, let mode = opticalMode, let previous = opticalFocus,
                  let estimated = previous.estimate(direction) else { return }
            let difference = UInt16(abs(Int(estimated) - Int(previous.ratioHundredths)))
            _ = try await exchange(GH7OpticalMagnificationCommands.setRatio(mode, direction: direction, differenceHundredths: difference))
            opticalFocus = try await focusState(assist: previous.assist, estimated: estimated)
        case .opticalMagnifyEnd:
            try await finishOpticalMagnification()
        case .afOneshot:
            _ = try await exchange(MobileUSBCommand.afOneshot)
            try await finishOpticalMagnification()
        case let .focus(raw):
            guard let direction = FocusDrive(rawValue: raw) else { return }
            if direction == .stop { try await finishFocus(); return }
            focusMoving = true
            do { _ = try await exchange(MobileUSBCommand.focus(direction)) }
            catch GH7CameraError.responseCode(0x201d) {
                focusMoving = false
                state.error = GH7MonitorFeedback.manualFocusRequired
                return
            }
            try await sleep(0.200)
            try await finishFocus()
        case .capturePhoto:
            _ = try await exchange(MobileUSBCommand.capturePhoto)
        case let .record(start):
            guard (state.recordingStart != nil) != start else { return }
            do {
                if !start && state.usbMode == .flow {
                    do { _ = try await exchange(MobileUSBCommand.stopFlowRecording) }
                    catch GH7CameraError.responseCode(0x2006) {
                        _ = try await exchange(MobileUSBCommand.stopRecording)
                    }
                } else {
                    _ = try await exchange(start ? MobileUSBCommand.startRecording : MobileUSBCommand.stopRecording)
                }
                updateRecordingStart(start ? Date() : nil)
                protectRecordingStateUntil = uptime + 2.5
            } catch GH7CameraError.responseCode(let code) where !start && (code == 0x2002 || code == 0x201d) {
                updateRecordingStart(nil)
                protectRecordingStateUntil = uptime + 2.5
            }
        case let .setRecordingFormat(code):
            guard state.recordingCatalog?.availableFormatCodes.contains(code) == true else { return }
            try await changeRecording(MobileUSBCommand.setRecordingFormatCode(code), settleTime: 0.300)
        case let .setRecordingQuality(id):
            guard state.recordingCatalog?.allowedQualityIDs.contains(id) == true else { return }
            try await changeRecording(MobileUSBCommand.setRecordingQualityID(id), settleTime: 0.250)
        case let .setRecordingFrameRateFilter(raw):
            guard state.recordingFilter?.allowedFrameRateRaws.contains(raw) == true else { return }
            try await changeRecording(MobileUSBCommand.setRecordingFrameRateFilter(raw), settleTime: 0.300)
        }
    }

    private func changeRecording(_ recipe: GH7CommandRecipe, settleTime: Double) async throws {
        guard state.recordingStart == nil, !state.menu else { return }
        guard let body = try await read(GH7CommandRecipes.cameraStatus),
              let fresh = try? MobileUSBStateParser.body(body),
              fresh.stateRaw != nil, fresh.elapsedRaw != nil else {
            state.recordingFormatNotice = "无法核对机身录像状态，未发送格式切换。"
            return
        }
        guard fresh.stateRaw != 1 && fresh.stateRaw != 2,
              fresh.elapsedRaw.map({ $0 == 0 || $0 >= UInt32.max - 1 }) == true else { return }
        try await finishOpticalMagnification()
        state.switchingRecordingFormat = true
        state.recordingFormatNotice = nil
        publish()
        defer {
            state.switchingRecordingFormat = false
            publish()
        }
        _ = try await exchange(recipe)
        flowRecovery.recordingDidChange()
        try await sleep(settleTime)
        try await refreshRecording()
        try await refreshExposure()
    }

    private func focusState(assist: GH7OpticalMagnificationCommands.Assist, estimated: UInt16) async throws -> GH7OpticalFocusState {
        let data = try await read(GH7OpticalMagnificationCommands.readFocusFrame) ?? Data()
        let ratio = GH7OpticalMagnificationCommands.readRatio(data, assist: assist)
        return GH7OpticalFocusState(assist: assist, ratioHundredths: ratio ?? estimated, ratioConfirmed: ratio != nil)
    }

    private func finishOpticalMagnification(cleanup: Bool = false) async throws {
        opticalMoves = GH7OpticalMoveThrottle()
        guard let mode = opticalMode else { return }
        defer {
            opticalFocus = nil
            opticalMode = nil
        }
        try await GH7OpticalMagnificationCommands.finish(mode) { recipe in
            _ = try await self.exchange(recipe, cleanup: cleanup)
        }
    }

    private func releaseTouch() async throws {
        guard let point = touchDown else { return }
        touchDown = nil
        _ = try await exchange(MobileUSBCommand.touch(down: false, x: point.0, y: point.1), cleanup: true)
    }

    private func endAF() async throws {
        guard autofocusAreaOpen else { return }
        autofocusAreaOpen = false
        _ = try await exchange(MobileUSBCommand.afAreaEnd(), cleanup: true)
    }

    private func finishFocus() async throws {
        guard focusMoving else { return }
        focusMoving = false
        _ = try await exchange(MobileUSBCommand.focus(.stop), cleanup: true)
    }

    private func shutdown(_ client: any MobileUSBPTPClient) async {
        clearFlowLibrary()
        phase = .disconnecting
        if vendorAttempted {
            do { try await flowPlayback.shutdown(send: { try await self.exchange($0, cleanup: true) }, sleep: sleep) }
            catch { logDiagnostic("相机关闭确认 · \(error.localizedDescription)") }
            do { try await finishOpticalMagnification(cleanup: true) }
            catch { logDiagnostic("相机关闭确认 · \(error.localizedDescription)") }
            try? await releaseTouch()
            try? await endAF()
            try? await finishFocus()
            for command in [GH7CommandRecipes.liveView(start: false), MobileUSBCommand.monitorOff] {
                do { _ = try await exchange(command, cleanup: true, liveViewCleanup: true) }
                catch { logDiagnostic("相机关闭确认 · \(error.localizedDescription)") }
            }
            if flowStateActive {
                do { _ = try await exchange(GH7FlowPlaybackCommand.flowState(false), cleanup: true) }
                catch { logDiagnostic("相机关闭确认 · \(error.localizedDescription)") }
            }
            if state.usbMode == .flow {
                do { _ = try await exchange(MobileUSBCommand.vendorClose, cleanup: true) }
                catch { logDiagnostic("相机关闭确认 · \(error.localizedDescription)") }
            }
        }
        await close(client)
    }

    private func clearFlowLibrary() {
        latestRecordingPoster = nil
        finishedRecordingPosters.removeAll()
        flowPlayback.clearLibrary()
    }

    private func close(_ client: any MobileUSBPTPClient) async {
        client.onDiscoveryChanged = nil
        client.onRemoval = nil
        let deadline = ContinuousClock.now.advanced(by: frameworkCloseTimeout)
        await client.closeSession()
        snapshot = nil
        frameFeed.frame = nil
        linkRTTMilliseconds = nil
        // End the UI wait without dropping an uncertain physical lease.
        while client.isFrameworkClosePending, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
        let restart = resumeDiscoveryAfterClose
        resumeDiscoveryAfterClose = false
        if client.isFrameworkClosePending {
            quarantinedClient = client
            error = "USB 会话关闭超时。请等待相机响应，或拔插 USB 后重试。"
        }
        cancelVerifiedExposure()
        self.client = nil
        scan = nil
        worker = nil
        actions.removeAll()
        devices = []
        exitCardBrowse()
        await cardCache.removeSession(root: cardCacheRoot, session: cardCacheSession)
        cardCacheSession = UUID()
        cardBrowsePhase = .idle
        cardObjects = []
        cardHandles = []
        cardStorages = []
        selectedCardStorage = nil
        cardHasMore = false
        cachedCardFiles = [:]
        cardError = nil
        state = GH7MobileWirelessSnapshot()
        workflow = GH7CameraWorkflow()
        try? bodyLog?.close()
        bodyLog = nil
        opticalFocus = nil
        opticalMode = nil
        opticalMoves = GH7OpticalMoveThrottle()
        opticalAvailable = true
        cinemaFocusScheduler = GH7CinemaFocusScheduler()
        focusRevision += 1
        cinemaStopPending = false
        focusWriteInFlight = false
        publishCinemaFocus()
        frameTimes.removeAll()
        nextTransactionID = 1
        vendorAttempted = false
        flowStateAttempted = false
        flowStateActive = false
        lastFlowEventSequence = 0
        flowPlaybackOwnsWorker = false
        stopping = false
        touchDown = nil
        menuObservation = GH7MenuObservation()
        focusMoving = false
        autofocusAreaOpen = false
        protectRecordingStateUntil = -Double.infinity
        lastMetricsTime = -Double.infinity
        frameMetadataLog = GH7LiveViewMetadataLog()
        flowRecovery = GH7FlowFrameRecovery()
        lastAudioPublishAt = -Double.infinity
        startupFramePacing = GH7StartupFramePacing()
        resync = MobileUSBResyncState()
        automaticRefresh = nil
        phase = .idle
        #if canImport(UIKit) && !targetEnvironment(simulator)
        endBackgroundTask()
        #endif
        if restart, quarantinedClient == nil { startDiscovery() }
    }

    private func checkStop() throws {
        if stopping || Task.isCancelled { throw GH7CameraError.cancelled }
    }

    private var uptime: Double { now() }

    private func publish() {
        state.cameraMenuSupported = cameraMenuSupported
        state.workflow = workflow.state
        let manual = workflow.state.value(.afMF).map { $0 == 1 } ?? (workflow.state.value(.focusMode) == 3)
        if !manual, cinemaFocus.isManualFocusMode { cancelCinemaFocus(invalidate: true) }
        cinemaFocusScheduler.setManualFocusMode(manual)
        publishCinemaFocus()
        state.opticalFocus = opticalFocus
        state.opticalMagnifyActive = opticalMode != nil
        state.canChangeRecordingFormat = phase == .streaming && !state.menu && state.recordingStart == nil
            && !state.switchingRecordingFormat && state.recordingCatalog != nil
        if snapshot != state { snapshot = state }
    }
}

private actor MobileUSBFrameDecoder {
    struct Image {
        let image: CGImage
        let jpeg: Data
        let metadata: GH7LiveViewMetadata
        let level: GH7LevelReading?
    }

    func decode(_ payload: Data) -> Image? {
        let result = LiveViewFrameParser.inspect(payload)
        guard let frame = result.frame, frame.encoding == .jpeg,
              let source = CGImageSourceCreateWithData(frame.imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 8_388_608,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return Image(image: image, jpeg: frame.imageData,
                     metadata: GH7LiveViewAudioParser.inspect(rawPayload: payload, before: frame.sourceOffset),
                     level: GH7LiveViewTelemetry.inspect(payload, before: frame.sourceOffset).level)
    }
}

