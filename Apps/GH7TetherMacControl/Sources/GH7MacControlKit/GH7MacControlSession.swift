import Combine
import CoreGraphics
import Foundation
import GH7MacLabKit
import GH7TetherCore

public enum GH7ControlAction: Sendable {
    case refresh
    case setLiveViewQuality(GH7LiveViewQuality)
    case setRecordingFormat(UInt16)
    case setRecordingQuality(UInt16)
    case setRecordingFrameRateFilter(UInt32)
    case write(GH7ControlParameter, UInt32)
    case menu(Bool)
    case touch(GH7TouchPoint)
    case touchAF(GH7TouchPoint)
    case afOneshot
    case opticalMagnifyStart(x: UInt16, y: UInt16)
    case opticalMagnifyMove(x: UInt16, y: UInt16)
    case opticalMagnifyAssist(GH7OpticalMagnificationCommands.Assist, x: UInt16, y: UInt16)
    case opticalMagnifyRatio(GH7OpticalMagnificationCommands.RatioDirection)
    case opticalMagnifyEnd
    case workflow(GH7WorkflowAction)
    case focus(FocusDrive)
    case stopFocus
    case capturePhoto
    case record(Bool)

    fileprivate var changesRecordingFormat: Bool {
        switch self {
        case .setRecordingFormat, .setRecordingQuality, .setRecordingFrameRateFilter: return true
        default: return false
        }
    }
}

public enum GH7ControlPhase: String, Sendable {
    case disconnected = "未连接"
    case connecting = "正在连接"
    case streaming = "正在取景"
    case disconnecting = "正在安全断开"
    case waitingForDrain = "等待会话释放"
}

public struct GH7ControlLogEntry: Identifiable, Encodable {
    public let id = UUID()
    public let timestamp: Date
    public let operation: String
    public let opcode: String?
    public let params: [UInt32]
    public let outHex: String?
    public let responseCode: String?
    public let elapsedMilliseconds: Double?
    public let error: String?
}

struct GH7IdleRecordingSync {
    private var liveSize: (width: Int, height: Int)?
    private var lastStatusAt = -Double.infinity
    private var status: Data?
    private var refreshRequested = false
    private var frameBudget = false
    private var latestFrameIsMenu = false
    private(set) var receipts: [Data?]?

    mutating func observeFrame(width: Int, height: Int) {
        latestFrameIsMenu = width == 960 && height == 640
        guard !latestFrameIsMenu else { return }
        if let liveSize, liveSize.width != width || liveSize.height != height {
            receipts = nil
            refreshRequested = true
        }
        liveSize = (width, height)
        frameBudget = true
    }

    mutating func observeMenuExit() {
        receipts = nil
        refreshRequested = true
    }

    mutating func setBaseline(_ bytes: Data, at time: Double) {
        status = bytes
        lastStatusAt = time
        refreshRequested = false
        receipts = nil
    }

    mutating func nextStep(at time: Double, idle: Bool, previewSlack: Double) -> Int? {
        guard idle, !latestFrameIsMenu, frameBudget, previewSlack >= 0.006,
              receipts != nil || refreshRequested || time - lastStatusAt >= 2.5 else { return nil }
        frameBudget = false
        return receipts?.count ?? 0
    }

    mutating func accept(_ bytes: Data?, at time: Double) {
        if receipts != nil {
            receipts?.append(bytes)
        } else {
            lastStatusAt = time
            if let bytes, refreshRequested || bytes != status { receipts = [bytes] }
            refreshRequested = false
        }
    }

    mutating func invalidateBatch() {
        if receipts != nil {
            refreshRequested = true
            receipts = nil
        }
    }
}

private final class ControlLogFile {
    let url: URL
    private let file: FileHandle
    private let encoder: JSONEncoder

    init(root: URL) throws {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent("control.ndjson")
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw GH7CameraError.transport("无法创建控制日志。")
        }
        file = try FileHandle(forWritingTo: url)
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
    }

    func append(_ entry: GH7ControlLogEntry) throws {
        var line = try encoder.encode(entry)
        line.append(0x0a)
        try file.write(contentsOf: line)
    }

    deinit { try? file.close() }
}

@MainActor protocol GH7MacFlowEventSource: AnyObject {
    var onPTPEvent: ((Data) -> Void)? { get set }
}

extension GH7ICCControlTransport: GH7MacFlowEventSource {}

@MainActor public final class GH7MacControlSession: ObservableObject {
    @Published public private(set) var phase: GH7ControlPhase = .disconnected
    @Published public private(set) var device: CameraDeviceInfo?
    @Published public private(set) var frame: CGImage?
    @Published public private(set) var fps = 0.0
    @Published public private(set) var recordingFormat: GH7RecordingFormat?
    @Published public private(set) var recordingCatalog: GH7RecordingFormatCatalog?
    @Published public private(set) var recordingFilter: GH7RecordingFilterState?
    @Published public private(set) var switchingRecordingFormat = false
    @Published public private(set) var recordingFormatNotice: String?
    @Published public private(set) var previewRTTMilliseconds: Double?
    @Published public private(set) var previewJPEGBytes: Int?
    @Published public private(set) var audioLevel: GH7AudioLevel?
    @Published public private(set) var liveViewTLVTags: [UInt32] = []
    private var didLogLiveViewTLVTags = false
    @Published public private(set) var usbMode: GH7USBMode?
    @Published public private(set) var flowStateActive = false
    public let flowPlayback: GH7FlowPlayback
    private var flowStateAttempted = false
    private var pendingFlowClips: [(handle: UInt32, thumbnail: CGImage?)] = []
    private var readingFlowHandle: UInt32?
    private var recordingPoster: CGImage?
    private var stoppedRecordingPoster: CGImage?
    private var performingControlAction = false
    public var cameraMenuSupported: Bool { usbMode != .flow }
    public static let flowMenuNotice = "LUMIX Flow 模式固件不支持远程菜单触控，切回 PC(Tether) 可用"
    private var frameMetadataLog = GH7LiveViewMetadataLog()
    private var flowRecovery = GH7FlowFrameRecovery()
    private var startupFramePacing = GH7StartupFramePacing()
    private let previewJPEGPublisher = PassthroughSubject<Data, Never>()
    public var previewJPEGs: AnyPublisher<Data, Never> { previewJPEGPublisher.eraseToAnyPublisher() }
    @Published public private(set) var parameters: [GH7ControlParameter: UInt32] = [:]
    @Published public private(set) var capabilities: [GH7ControlParameter: GH7Capability] = [:]
    @Published public private(set) var bodyState = GH7BodyState()
    private var menuObservation = GH7MenuObservation()
    @Published public private(set) var menuIsOpen = false {
        didSet { if oldValue && !menuIsOpen && phase == .streaming { idleSync.observeMenuExit() } }
    }
    @Published public private(set) var recordingStartedAt: Date? {
        didSet {
            guard usbMode == .flow || flowStateActive else { return }
            if oldValue == nil && recordingStartedAt != nil {
                recordingPoster = menuIsOpen ? nil : frame
            } else if oldValue != nil && recordingStartedAt == nil {
                stoppedRecordingPoster = recordingPoster ?? (menuIsOpen ? nil : frame)
                recordingPoster = nil
            }
        }
    }
    @Published public private(set) var recordingStopConfirmed = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var logURL: URL?
    @Published public private(set) var recentLogs: [GH7ControlLogEntry] = []

    @Published public private(set) var liveViewQualities: [GH7LiveViewQuality] = []
    @Published public private(set) var currentLiveViewQuality: GH7LiveViewQuality?
    @Published public private(set) var switchingQuality = false

    @Published public private(set) var cardBrowsePhase: GH7CardBrowsePhase = .idle
    @Published public private(set) var cardObjects: [GH7CardMediaObject] = []
    @Published public private(set) var cardStorages: [UInt32] = []
    @Published public private(set) var selectedCardStorage: UInt32?
    @Published public private(set) var cardHasMore = false
    @Published public private(set) var cardLoading = false
    @Published public private(set) var cardProgress: GH7CardDownloadProgress?
    @Published public private(set) var cachedCardFiles: [UInt32: URL] = [:]
    @Published public private(set) var cardError: String?
    public var cardBrowseActive: Bool { cardBrowsePhase == .reading }

    private enum CardWork {
        case inventory, openStorage(UInt32), page
    }

    // The preview worker owns every camera request, including card work and cleanup.
    private var cardRequested = false
    private var cardWork: CardWork?
    private var cardRevision = UUID()
    private var queuedCardDownload: (handle: UInt32, id: UUID)?
    private var cardDownloadID: UUID?
    private var cardHandles: [UInt32] = []
    private var cardNextIndex = 0
    private var cardCacheSession = UUID()
    private let cardCache = GH7CardCache()
    private let cardCacheRoot: () throws -> URL

    public var canExit: Bool { worker == nil && (transport?.isFullyClosed ?? true) }

    public var canChangeRecordingFormat: Bool {
        recordingChangeContextIsSafe && !switchingRecordingFormat
    }

    @Published public private(set) var workflowSnapshot: GH7WorkflowSnapshot?
    private var workflow = GH7CameraWorkflow()

    private func publishWorkflow() {
        if workflowSnapshot != workflow.state { workflowSnapshot = workflow.state }
    }

    @Published public private(set) var opticalFocus: GH7OpticalFocusState?
    @Published public private(set) var opticalMagnificationMode: GH7OpticalMagnificationMode?
    public var opticalMagnifyActive: Bool { opticalMagnificationMode != nil }
    private var opticalMoves = GH7OpticalMoveThrottle()
    private var opticalStartInFlight = false
    private var opticalAvailable = true
    private var disconnectAfterOpticalEnd = false

    public var canStartFlowPlayback: Bool {
        usbMode == .flow && flowStateActive && phase == .streaming && !stopRequested &&
            !disconnectAfterOpticalEnd && !performingControlAction && actions.isEmpty &&
            !switchingQuality && !switchingRecordingFormat && !menuIsOpen &&
            recordingStartedAt == nil && !cardRequested && cardBrowsePhase == .idle &&
            !opticalMagnifyActive && !opticalStartInFlight && !focusDriving && pendingTouchRelease == nil
    }

    public func beginFlowPlayback(_ clip: GH7FlowClipRecord) {
        guard canStartFlowPlayback else { return }
        flowPlayback.open(clip)
    }

    private var recordingChangeContextIsSafe: Bool {
        phase == .streaming && !stopRequested && !switchingQuality && !menuIsOpen &&
            recordingStartedAt == nil && !recordingPlaybackActive && !flowPlayback.isEngaged && !cardRequested && cardBrowsePhase == .idle
    }

    public func setOpticalMagnifyAvailable(_ available: Bool) {
        opticalAvailable = available
        if !available { enqueue(.opticalMagnifyEnd) }
    }

    public func setRecordingPlaybackActive(_ active: Bool) {
        recordingPlaybackActive = active
        if active {
            actions.removeAll { $0.action.changesRecordingFormat }
            if opticalMagnifyActive || opticalStartInFlight { enqueue(.opticalMagnifyEnd) }
        }
    }

    private let makeTransport: () throws -> any GH7ControlTransport
    private let logRoot: () throws -> URL
    private let now: () -> Double
    private let sleep: @MainActor (Double) async throws -> Void
    private let decoder = MacJPEGDecoder()
    private var transport: (any GH7ControlTransport)?
    private var worker: Task<Void, Never>?
    private var logger: ControlLogFile?
    private var stopRequested = false
    private var recordingPlaybackActive = false
    private var disconnectCallbacks: [(Bool) -> Void] = []
    private struct QueuedAction {
        let action: GH7ControlAction
        let wireless: Bool

        func isAllowed(menuIsOpen: Bool) -> Bool {
            guard wireless else { return true }
            switch action {
            case .menu(let open): return open != menuIsOpen
            case .touch: return menuIsOpen
            case .focus(.stop), .stopFocus, .opticalMagnifyEnd: return true
            default: return !menuIsOpen
            }
        }
    }

    private var actions: [QueuedAction] = []
    private var nextTID: UInt32 = 1
    private var vendorSessionAttempted = false
    private var pendingTouchRelease: GH7TouchPoint?
    private var focusDriving = false
    private var lastBatteryPollAt = -Double.infinity
    private var recordingProtectedUntil = -Double.infinity

    public var videoShutterMode: Bool {
        guard let angle = parameters[.shutterAngle], (1...36_000).contains(angle) else { return false }
        if parameters[.shutterSpeed] == nil { return true }
        // Device status may include a stale speed even when its capability has no speed choices.
        return capabilities[.shutterAngle]?.choices.isEmpty == false &&
            capabilities[.shutterSpeed]?.choices.isEmpty != false
    }

    private var focusStatusUntil = 0.0
    private var autofocusStatus: (deadline: Double, nextPoll: Double)?
    private var attemptedCleanup = Set<Int>()
    private var idleSync = GH7IdleRecordingSync()
    private var nextPreviewAt = 0.0
    private var recentFrameTimes: [Double] = []

    public convenience init() {
        self.init(makeTransport: { try GH7ICCControlTransport.interactive() }, logRoot: {
            try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("GH7TetherMacControl/logs", isDirectory: true)
        })
    }

    init(makeTransport: @escaping () throws -> any GH7ControlTransport, logRoot: @escaping () throws -> URL,
         cardCacheRoot: @escaping () throws -> URL = {
             try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                 .appendingPathComponent("GH7CardMedia", isDirectory: true)
         },
         flowPlayback: GH7FlowPlayback? = nil,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         sleep: @escaping @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.makeTransport = makeTransport
        self.logRoot = logRoot
        self.cardCacheRoot = cardCacheRoot
        self.flowPlayback = flowPlayback ?? GH7FlowPlayback()
        self.now = now
        self.sleep = sleep
    }

    public static var offlineCounters: (transportInstances: Int, hardwareRequests: Int) {
        (GH7ICCControlTransport.instanceCount, GH7ICCControlTransport.hardwareRequests)
    }

    public static var offlineBrowserInstances: Int { GH7ICCControlTransport.browserInstanceCount }

    public func connect(preferredLiveViewQuality: Data? = nil, usbProductID: UInt16? = nil) {
        guard canExit else { return }
        reset()
        flowPlayback.beginSession()
        usbMode = GH7USBMode(productID: usbProductID)
        recentLogs = []
        logURL = nil
        lastError = nil
        phase = .connecting
        worker = Task { await runSession(preferredLiveViewQuality: preferredLiveViewQuality) }
    }

    public func enqueue(_ action: GH7ControlAction) {
        enqueue(action, wireless: false)
    }

    public func enqueueWirelessAction(_ action: GH7ControlAction) {
        enqueue(action, wireless: true)
    }

    private func enqueue(_ action: GH7ControlAction, wireless: Bool) {
        guard phase == .streaming, !stopRequested, !disconnectAfterOpticalEnd, !flowPlayback.isEngaged,
              !switchingQuality, !switchingRecordingFormat, !cardRequested, cardBrowsePhase == .idle else { return }
        if case let .opticalMagnifyMove(x, y) = action {
            if opticalAvailable && opticalMagnifyActive && !menuIsOpen {
                opticalMoves.offer(GH7OpticalPoint(x: x, y: y))
            }
            return
        }
        if action.changesRecordingFormat {
            guard canChangeRecordingFormat, !actions.contains(where: { $0.action.changesRecordingFormat }) else { return }
        }
        let queued = QueuedAction(action: action, wireless: wireless)
        if case .opticalMagnifyEnd = action {
            opticalMoves = GH7OpticalMoveThrottle()
            actions.removeAll {
                switch $0.action {
                case .opticalMagnifyStart, .opticalMagnifyAssist, .opticalMagnifyRatio, .opticalMagnifyEnd: return true
                default: return false
                }
            }
            actions.insert(queued, at: 0)
        } else if case .stopFocus = action {
            actions.removeAll {
                switch $0.action {
                case .focus, .stopFocus: return true
                default: return false
                }
            }
            actions.insert(queued, at: 0)
        } else if case let .write(parameter, _) = action,
                  let tail = actions.indices.last, actions[tail].wireless == wireless,
                  case let .write(queuedParameter, _) = actions[tail].action, parameter == queuedParameter {
            actions[tail] = queued
        } else if actions.count < 32 {
            actions.append(queued)
        } else {
            lastError = "控制队列已满，请等待当前操作处理完成。"
        }
    }

    public func disconnect(then completion: ((Bool) -> Void)? = nil) {
        discardFlowLibrary()
        if canExit {
            if transport != nil {
                record("会话已关闭")
                reset()
                logger = nil
            }
            phase = .disconnected
            completion?(true)
            return
        }
        if let completion { disconnectCallbacks.append(completion) }
        if phase == .streaming && (opticalMagnifyActive || opticalStartInFlight || workflow.whiteBalanceInFlight) {
            actions.removeAll()
            opticalMoves = GH7OpticalMoveThrottle()
            disconnectAfterOpticalEnd = true
            return
        }
        stopRequested = true
        exitCardBrowse()
        phase = .disconnecting
        actions.removeAll()
        if worker == nil { worker = Task { await shutdown() } }
    }

    private func runSession(preferredLiveViewQuality: Data?) async {
        do {
            logger = try ControlLogFile(root: logRoot())
            logURL = logger?.url
            record("连接")
            if let usbMode { record(usbMode.label) }
            try checkStop()
            let transport = try makeTransport()
            self.transport = transport
            (transport as? GH7MacFlowEventSource)?.onPTPEvent = { [weak self] data in
                self?.observeFlowEvent(data)
            }
            try await transport.open()
            try checkStop()
            let identityReply = try await exchange(GH7CommandRecipes.deviceInfo)
            let identity = try CameraDeviceInfo.parse(identityReply.data)
            guard identity.model == "DC-GH7" else { throw GH7CameraError.unverified("设备型号不是 DC-GH7。") }
            device = identity
            try checkStop()
            vendorSessionAttempted = true
            _ = try await exchange(GH7CommandRecipe(opcode: 0x9102, parameters: [0x00010001], isReadOnly: false))
            try await activateFlowStateIfNeeded()
            _ = try await exchange(GH7CommandRecipes.liveView(start: false))
            _ = try await exchange(Self.monitorOff)
            try await sleep(0.250)
            try await prepareLiveViewQuality(preferred: preferredLiveViewQuality)
            try await sleep(0.250)
            try await startLiveView()
            try await sleep(0.426)

            for _ in 0..<28 {
                if try await pullPreview(routine: false) { break }
                let wait = nextPreviewAt - now()
                if wait > 0 { try await sleep(wait) }
            }
            guard frame != nil else { throw GH7CameraError.unverified("未取得可解码的首帧。") }
            try await refreshParameters(paced: usbMode == .flow)
            try checkStop()
            phase = .streaming
            record("取景就绪")
            try await runPreviewLoop()
        } catch is CancellationError {
            // A cooperative disconnect leaves the physical request with its owner.
        } catch {
            lastError = error.localizedDescription
            record("会话错误", error: error.localizedDescription)
        }
        await shutdown()
    }

    private static let autofocusPollInterval = 0.2

    private func runPreviewLoop() async throws {
        var lastStatusAt = now()
        while !stopRequested {
            if disconnectAfterOpticalEnd {
                // END is a normal serial PTP operation. Close only after it has been attempted.
                do { try await finishOpticalMagnification() }
                catch { record("结束传感器放大", error: error.localizedDescription) }
                disconnectAfterOpticalEnd = false
                stopRequested = true
                exitCardBrowse()
                break
            }
            try await activateFlowStateIfNeeded()
            if flowPlayback.isEngaged {
                guard flowStateActive else {
                    flowPlayback.resetSession()
                    continue
                }
                idleSync.invalidateBatch()
                if try await flowPlayback.service(send: { [self] command in
                    let pullsMedia = command.opcode == 0x9906 || command.opcode == 0x9907
                    return try await exchange(command, routine: pullsMedia, logRefusal: !pullsMedia).data
                }, sleep: sleep) {
                    lastStatusAt = now()
                    nextPreviewAt = lastStatusAt
                    if !flowPlayback.isEngaged {
                        flowRecovery = GH7FlowFrameRecovery()
                        recentFrameTimes.removeAll(keepingCapacity: true)
                        fps = 0
                    }
                    continue
                }
            }
            if cardRequested || cardBrowsePhase != .idle {
                idleSync.invalidateBatch()
                try await serviceCardBrowse()
                lastStatusAt = now()
                continue
            }
            let queuedAction: QueuedAction?
            if !actions.isEmpty {
                queuedAction = actions.removeFirst()
            } else if let point = opticalMoves.take(at: now()), opticalMagnifyActive, !menuIsOpen {
                queuedAction = QueuedAction(action: .opticalMagnifyMove(x: point.x, y: point.y), wireless: false)
            } else {
                queuedAction = nil
            }
            if let queued = queuedAction {
                idleSync.invalidateBatch()
                guard queued.isAllowed(menuIsOpen: menuIsOpen) else { continue }
                let action = queued.action
                performingControlAction = true
                defer { performingControlAction = false }
                do {
                    try await perform(action)
                } catch GH7CameraError.responseCode(let code) {
                    guard transport?.canContinueAfterRejection == true else { throw GH7CameraError.responseCode(code) }
                    try await recoverRejectedAction(action, code: code)
                    if !stopRequested {
                        lastError = String(format: "相机拒绝了当前操作（响应码 0x%04X），当前连接与取景保持正常。", code)
                    }
                }
                continue
            }
            if !pendingFlowClips.isEmpty {
                try await readNextFlowClip()
                continue
            }
            let time = now()
            let statusInterval = recordingStartedAt != nil || time < focusStatusUntil ? 1.0 : 2.0
            let previewSlack = nextPreviewAt - time
            let statusAge = time - lastStatusAt
            if statusAge >= statusInterval && (previewSlack >= 0.008 || statusAge >= statusInterval + 0.12) {
                let includeFocus = autofocusStatus.map { time >= $0.deadline || time >= $0.nextPoll } ?? true
                do { try await refreshBody(includeFocus: includeFocus) }
                catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
                    // Periodic polling can be refused while the camera writes or switches modes.
                }
                lastStatusAt = now()
                if includeFocus { autofocusStatus?.nextPoll = lastStatusAt + Self.autofocusPollInterval }
            } else if let status = autofocusStatus, time < status.deadline, time >= status.nextPoll {
                do {
                    bodyState.focusBar = try await readBody(GH7CommandRecipes.focusBar, routine: true).focusBar
                } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
                    // A focus status request can be refused while the camera is focusing.
                }
                autofocusStatus?.nextPoll = now() + Self.autofocusPollInterval
            } else if time - lastBatteryPollAt >= 10 &&
                        (previewSlack >= 0.007 || time - lastBatteryPollAt >= 10.12) {
                let percent = try await readBattery(routine: true)
                if bodyState.batteryPercent != percent { bodyState.batteryPercent = percent }
            } else if time >= nextPreviewAt {
                let shown = try await pullPreview()
                if shown, !canChangeRecordingFormat { idleSync.invalidateBatch() }
            } else if !menuIsOpen && nextPreviewAt - time >= 0.004,
                      let recipe = workflow.nextPoll(at: time) {
                try await workflow.poll(recipe, video: videoShutterMode) { command in
                    try await self.exchange(command, routine: true, logRefusal: false).data
                }
                publishWorkflow()
            } else if let step = idleSync.nextStep(at: time, idle: canChangeRecordingFormat && !focusDriving,
                                                   previewSlack: nextPreviewAt - time) {
                try await runIdleRecordingSyncStep(step)
            } else {
                try await sleep(min(0.008, nextPreviewAt - time))
            }
        }
    }

    @discardableResult public func enterCardBrowse() -> Bool {
        guard phase == .streaming, !stopRequested, !switchingQuality, !switchingRecordingFormat,
              recordingStartedAt == nil, !menuIsOpen, !flowPlayback.isEngaged else {
            cardError = "请在已连接、关闭相机菜单且停止录像后读取存储卡。"
            return false
        }
        guard !cardRequested else { return true }
        actions.removeAll()
        cardRequested = true
        cardObjects = []
        cardError = nil
        cardWork = .inventory
        cardLoading = true
        return true
    }

    public func exitCardBrowse() {
        cardRequested = false
        cardRevision = UUID()
        cancelCardDownload()
        cardWork = nil
        cardLoading = false
    }

    public func selectCardStorage(_ storage: UInt32) {
        guard cardRequested, cardBrowseActive, cardStorages.contains(storage), storage != selectedCardStorage else { return }
        cancelCardDownload()
        cardRevision = UUID()
        cardLoading = true
        cardError = nil
        cardObjects = []
        cardWork = .openStorage(storage)
    }

    public func loadMoreCardObjects() {
        guard cardRequested, cardBrowseActive, cardHasMore, !cardLoading, cardWork == nil, cardDownloadID == nil else { return }
        cardLoading = true
        cardError = nil
        cardWork = .page
    }

    public func downloadCardObject(handle: UInt32) {
        guard cardRequested, cardBrowseActive, !stopRequested,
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

    public func cancelCardDownload() {
        cardDownloadID = nil
        cardProgress = nil
        queuedCardDownload = nil
    }

    private func serviceCardBrowse() async throws {
        if cardBrowsePhase == .idle {
            guard recordingStartedAt == nil, !menuIsOpen else {
                exitCardBrowse()
                cardError = "请停止录像并关闭相机菜单后重试。"
                return
            }
            do { try await finishOpticalMagnification() }
            catch GH7CameraError.responseCode(let code) where transport?.canContinueAfterRejection == true {
                exitCardBrowse()
                cardError = String(format: "相机拒绝结束传感器放大（0x%04X）。", code)
                return
            }
            cardBrowsePhase = .pausing
            if focusDriving { try await stopFocusDrive() }
            try await releasePendingTouch()
            _ = try await exchange(GH7CommandRecipes.liveView(start: false))
            _ = try await exchange(Self.monitorOff)
            cardBrowsePhase = .reading
            fps = 0
            autofocusStatus = nil
            recentFrameTimes.removeAll(keepingCapacity: true)
        }
        if !cardRequested {
            cardBrowsePhase = .resuming
            try await startLiveView()
            try await sleep(0.426)
            nextPreviewAt = now()
            lastBatteryPollAt = now()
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
            guard transport?.canContinueAfterRejection == true else { throw error }
            cardError = error.localizedDescription
            record("存储卡", error: error.localizedDescription)
        }
    }

    private func checkCardWork(_ revision: UUID) throws {
        try checkStop()
        guard cardRequested, cardBrowseActive, revision == cardRevision else { throw CancellationError() }
    }

    private func cardExchange(_ command: GH7CardCommand, revision: UUID) async throws -> (response: PTPResponse, data: Data) {
        try checkCardWork(revision)
        let reply = try await exchange(command.recipe)
        try checkCardWork(revision)
        return reply
    }

    private func discoverCardStorage(_ revision: UUID) async throws {
        var ids: [UInt32] = []
        do {
            ids = try GH7CardCommand.identifiers(try await cardExchange(.storageIDs, revision: revision).data, limit: 32)
        } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {}
        var storages: [UInt32] = []
        for candidate in GH7CardCommand.candidates(ids) {
            do {
                let count = try await cardExchange(.count(candidate), revision: revision).response.parameters.first
                if let count, count > 0 { storages.append(candidate) }
            } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {}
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
                    } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {}
                }
                page.append(item)
            } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {}
        }
        try checkCardWork(revision)
        cardObjects.append(contentsOf: page)
        cardNextIndex = end
        cardHasMore = end < cardHandles.count
    }

    private func downloadCardFile(_ handle: UInt32, id: UUID) async throws {
        guard let object = cardObjects.first(where: { $0.handle == handle }) else { return }
        let revision = cardRevision
        let file = try await cardCache.download(root: cardCacheRoot(), session: cardCacheSession, object: object,
            read: { command in
                guard self.cardDownloadID == id else { throw CancellationError() }
                return try await self.cardExchange(command, revision: revision).data
            },
            canRetry: { self.transport?.canContinueAfterRejection == true },
            check: {
                try self.checkCardWork(revision)
                guard self.cardDownloadID == id else { throw CancellationError() }
            }, progress: { self.cardProgress = $0 })
        guard cardDownloadID == id, revision == cardRevision, !stopRequested else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        cachedCardFiles[handle] = file
    }

    private func prepareLiveViewQuality(preferred: Data?) async throws {
        if let data = try await optionalQualityRead(GH7ControlCommandBuilder.liveViewQualityList) {
            do { liveViewQualities = try GH7LiveViewQualityParser.list(data) }
            catch { record("取景画质表", error: error.localizedDescription) }
        }
        currentLiveViewQuality = try await readLiveViewQuality()
        let target = liveViewQualities.first { $0.rawEntry == preferred } ?? liveViewQualities.last
        guard let target, let currentLiveViewQuality, target != currentLiveViewQuality else { return }
        if let warning = try await writeAndReadLiveViewQuality(target, attempts: 5) { lastError = warning }
    }

    private func optionalQualityRead(_ command: GH7CommandRecipe) async throws -> Data? {
        do { return try await exchange(command).data }
        catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
            return nil
        }
    }

    private func readLiveViewQuality() async throws -> GH7LiveViewQuality? {
        guard let data = try await optionalQualityRead(GH7ControlCommandBuilder.liveViewQualityCurrent) else { return nil }
        do { return try GH7LiveViewQualityParser.current(data) }
        catch { record("取景画质读回", error: error.localizedDescription); return nil }
    }

    private func writeAndReadLiveViewQuality(_ target: GH7LiveViewQuality, attempts: Int) async throws -> String? {
        guard liveViewQualities.contains(target) else { return "当前相机能力表未提供该图传档位。" }
        let recipe = try GH7ControlCommandBuilder.setLiveViewQuality(target)
        var rejection: UInt16?
        for attempt in 0..<attempts {
            if attempt > 0 { try await sleep(0.150) }
            do {
                _ = try await exchange(recipe)
                rejection = nil
                break
            } catch GH7CameraError.responseCode(let code) where transport?.canContinueAfterRejection == true {
                rejection = code
                if code != 0x201d && code != 0x2019 { break }
            }
        }
        let readback = try await readLiveViewQuality()
        if rejection == nil || readback != nil { currentLiveViewQuality = readback }
        if let rejection { return String(format: "相机拒绝切换图传档位（0x%04X）。", rejection) }
        guard readback == target else { return "相机未确认所选图传档位，取景将继续。" }
        return nil
    }

    private func switchLiveViewQuality(_ target: GH7LiveViewQuality) async throws {
        guard phase == .streaming, !stopRequested, recordingStartedAt == nil, !menuIsOpen,
              !cardRequested, cardBrowsePhase == .idle, liveViewQualities.contains(target),
              target != currentLiveViewQuality else { return }
        try await finishOpticalMagnification()
        switchingQuality = true
        defer { switchingQuality = false }
        if focusDriving { try await stopFocusDrive() }
        try await releasePendingTouch()
        // Once Stop is confirmed, resume even if a subsequent quality operation is refused.
        _ = try await exchange(GH7CommandRecipes.liveView(start: false))
        let warning: String?
        do {
            _ = try await exchange(Self.monitorOff)
            try await sleep(0.250)
            warning = try await writeAndReadLiveViewQuality(target, attempts: 4)
        } catch GH7CameraError.responseCode(let code) where transport?.canContinueAfterRejection == true {
            warning = String(format: "图传切换未完成（0x%04X）。", code)
        }

        do { try await startLiveView() }
        catch GH7CameraError.responseCode(let code) {
            throw GH7CameraError.transport(String(format: "相机未确认恢复取景（0x%04X），正在安全关闭。", code))
        }
        try await sleep(0.426)
        try checkStop()
        recentFrameTimes.removeAll(keepingCapacity: true)
        fps = 0
        nextPreviewAt = now()
        lastError = warning
    }

    private func recoverRejectedAction(_ action: GH7ControlAction, code: UInt16) async throws {
        if case .record(false) = action, code == 0x2002 || code == 0x201d, recordingStartedAt != nil {
            recordingStartedAt = nil
            recordingStopConfirmed = true
            recordingProtectedUntil = now() + 2.5
        }
        do {
            switch action {
            case .touch: try await releasePendingTouch()
            case .focus where focusDriving: try await stopFocusDrive()
            default: break
            }
        } catch GH7CameraError.responseCode(let recoveryCode) {
            guard transport?.canContinueAfterRejection == true else { throw GH7CameraError.responseCode(recoveryCode) }
            // exchange has already recorded the refused compensation with its PTP response code.
            pendingTouchRelease = nil
            focusDriving = false
        }
    }

    private func startLiveView(reactivating: Bool = false) async throws {
        if !reactivating { flowRecovery = GH7FlowFrameRecovery() }
        do { _ = try await exchange(GH7CommandRecipes.liveView(start: true)) }
        catch GH7CameraError.responseCode where reactivating && transport?.canContinueAfterRejection == true {
            // The stream could already be enabled; still submit the monitor command.
        }
        do { _ = try await exchange(Self.monitorOn) }
        catch GH7CameraError.responseCode where transport?.canContinueAfterRejection == true {
            // Some PC(Tether) modes leave the monitor running and refuse this optional command.
        }
    }

    private func pullPreview(routine: Bool = true) async throws -> Bool {
        try checkStop()
        let began = now()
        nextPreviewAt = began + 0.030
        let recipe = GH7CommandRecipes.liveViewFrame
        let reply = try await exchange(recipe, allowBusy: true, routine: routine)
        let roundTrip = (now() - began) * 1000
        if GH7FlowFrameRecovery.isSoftResponse(reply.response.code) {
            return try await softFrameFailure(response: reply.response.code)
        }
        let parsed = LiveViewFrameParser.inspect(reply.data)
        if parsed.diagnostics.failureReason == .noImagePayload {
            record("取景无图", recipe: recipe, code: reply.response.code, elapsed: (now() - began) * 1000,
                   error: "相机暂未返回图像。")
            return try await softFrameFailure()
        }
        let decoded: LiveViewDecodedImage
        do {
            guard let parsedFrame = parsed.frame else { throw GH7CameraError.malformed("取景帧声明无效。") }
            decoded = try await decoder.decode(parsedFrame)
        } catch {
            record("取景帧错误", recipe: recipe, code: reply.response.code, elapsed: (now() - began) * 1000,
                   error: error.localizedDescription)
            throw error
        }
        let image = await decoder.image()
        try checkStop()
        flowRecovery.frameDidArrive()
        observeLiveViewMetadata(reply.data)
        workflow.observeFrame(level: GH7LiveViewTelemetry.inspect(reply.data).level, at: now())
        publishWorkflow()
        idleSync.observeFrame(width: decoded.width, height: decoded.height)
        if menuObservation.observe(width: decoded.width, height: decoded.height) {
            record("机身菜单首帧 · \(decoded.width)×\(decoded.height)")
        }
        synchronizeMenu()
        if (usbMode == .flow || flowStateActive), recordingStartedAt != nil, !menuIsOpen, let image {
            recordingPoster = image
        }
        frame = image
        previewRTTMilliseconds = roundTrip
        previewJPEGBytes = decoded.encodedImageData.count
        let time = now()
        recentFrameTimes.append(time)
        recentFrameTimes.removeAll { time - $0 > 2 }
        if let first = recentFrameTimes.first, time > first { fps = Double(recentFrameTimes.count - 1) / (time - first) }
        previewJPEGPublisher.send(decoded.encodedImageData)
        return true
    }

    private func synchronizeMenu() {
        guard menuIsOpen != menuObservation.isOpen else { return }
        menuIsOpen = menuObservation.isOpen
        if menuIsOpen {
            workflow.suspendFocusBoxes()
            publishWorkflow()
            if opticalMagnifyActive { enqueue(.opticalMagnifyEnd) }
        } else { workflow.requestRefresh() }
    }

    private func observeLiveViewMetadata(_ data: Data) {
        let metadata = GH7LiveViewAudioParser.inspect(rawPayload: data)
        if audioLevel != metadata.audio { audioLevel = metadata.audio }
        if liveViewTLVTags != metadata.tags { liveViewTLVTags = metadata.tags }
        if usbMode == nil, metadata.hasFlowTelemetry {
            usbMode = .flow
            record("LUMIX Flow 模式 · 取景元数据")
        }
        for event in frameMetadataLog.changes(metadata, at: now()) { record(event) }
        if !didLogLiveViewTLVTags, !metadata.tags.isEmpty {
            didLogLiveViewTLVTags = true
            let tags = metadata.tags.map { String(format: "0x%08X", $0) }.joined(separator: ", ")
            record("首帧取景 TLV 标签：\(tags)")
        }
    }

    private func softFrameFailure(response: UInt16? = nil) async throws -> Bool {
        let time = now()
        nextPreviewAt = max(nextPreviewAt, time + 0.025)
        if let action = flowRecovery.observeFailure(response: response, at: time) {
            record("取景缓冲重激活 · 第 \(flowRecovery.rounds) 轮 · \(action.label)")
            if action == .fullRestart {
                // Restart commands are ordinary serial exchanges, leaving tail cleanup available.
                for command in [GH7CommandRecipes.liveView(start: false), Self.monitorOff] {
                    do { _ = try await exchange(command) }
                    catch GH7CameraError.responseCode where transport?.canContinueAfterRejection == true {}
                }
                try await sleep(GH7FlowFrameRecovery.restartSettleTime)
            }
            try await startLiveView(reactivating: true)
            flowRecovery.roundDidFinish(at: now())
            nextPreviewAt = max(nextPreviewAt, now() + 0.025)
        }
        if flowRecovery.hasTimedOut(at: now()) {
            throw GH7CameraError.unverified("相机持续忙碌或未返回图像。")
        }
        return false
    }

    private static let idleSyncRecipes: [GH7CommandRecipe] =
        [GH7ControlCommandBuilder.recordingFormat, GH7ControlCommandBuilder.recordingFormatCapability,
         GH7ControlCommandBuilder.recordingFilterStatus, GH7ControlCommandBuilder.recordingFilterCapability]
        + GH7MacControlSession.parameterGroups.flatMap { parameter in
            [GH7ControlCommandBuilder.read(parameter),
             GH7ControlCommandBuilder.capability(mainTag: parameter.mainTag, sizeOnly: true),
             GH7ControlCommandBuilder.capability(mainTag: parameter.mainTag, sizeOnly: false)]
        }

    private func runIdleRecordingSyncStep(_ step: Int) async throws {
        let recipes = Self.idleSyncRecipes
        let response = try await optionalRecordingRead(recipes[step], routine: true)
        idleSync.accept(response, at: now())
        guard let receipts = idleSync.receipts, receipts.count == recipes.count, let status = receipts[0] else { return }
        updateRecordingCatalog(status: status, capability: receipts[1])
        updateRecordingFilter(status: receipts[2], capability: receipts[3])
        for (index, parameter) in Self.parameterGroups.enumerated() {
            let offset = 4 + index * 3
            do {
                if let current = receipts[offset] {
                    parameters.merge(try GH7LiveStateParser.parameters(current)) { _, new in new }
                }
                if let capability = receipts[offset + 2] {
                    let options = try GH7CapabilityParser.parse(capability, expectedMainTag: parameter.mainTag)
                    capabilities.merge(options) { _, new in new }
                    for (key, option) in options where parameters[key] == nil { parameters[key] = option.current }
                }
            } catch {
                record("自动同步曝光", recipe: recipes[offset], error: error.localizedDescription)
            }
        }
        idleSync.setBaseline(status, at: now())
    }

    private func serviceStartupPreview(paced: Bool) async throws {
        guard paced, startupFramePacing.needsFrame(now: now(), nextFrame: nextPreviewAt) else { return }
        let delay = nextPreviewAt - now()
        if delay > 0 { try await sleep(delay) }
        _ = try await pullPreview()
    }

    private func refreshParameters(paced: Bool = false) async throws {
        try await refreshExposureAndBody(paced: paced)
        try await refreshRecordingCatalog(includeFilter: true, paced: paced)
    }

    private func refreshExposureAndBody(paced: Bool = false) async throws {
        var refreshed: [GH7ControlParameter: UInt32] = [:]
        for parameter in Self.parameterGroups {
            let data = try await exchange(GH7ControlCommandBuilder.read(parameter)).data
            refreshed.merge(try GH7LiveStateParser.parameters(data)) { _, new in new }
            try await serviceStartupPreview(paced: paced)
        }
        var state = try await readBody(GH7CommandRecipes.cameraStatus)
        try await serviceStartupPreview(paced: paced)
        var options: [GH7ControlParameter: GH7Capability] = [:]
        for parameter in Self.parameterGroups {
            _ = try await exchange(GH7ControlCommandBuilder.capability(mainTag: parameter.mainTag, sizeOnly: true))
            try await serviceStartupPreview(paced: paced)
            let data = try await exchange(GH7ControlCommandBuilder.capability(mainTag: parameter.mainTag, sizeOnly: false)).data
            options.merge(try GH7CapabilityParser.parse(data, expectedMainTag: parameter.mainTag)) { _, new in new }
            try await serviceStartupPreview(paced: paced)
        }
        state.focusBar = try await readBody(GH7CommandRecipes.focusBar).focusBar
        try await serviceStartupPreview(paced: paced)
        state.batteryPercent = try await readBattery(routine: false)
        try await serviceStartupPreview(paced: paced)
        for (key, option) in options where refreshed[key] == nil { refreshed[key] = option.current }
        parameters = refreshed
        capabilities = options
        applyBodyState(state)
    }

    private func optionalRecordingRead(_ recipe: GH7CommandRecipe, routine: Bool = false) async throws -> Data? {
        do { return try await exchange(recipe, routine: routine).data }
        catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true { return nil }
    }

    private func refreshRecordingCatalog(includeFilter: Bool, paced: Bool = false) async throws {
        let status = try await optionalRecordingRead(GH7ControlCommandBuilder.recordingFormat)
        try await serviceStartupPreview(paced: paced)
        let capability = try await optionalRecordingRead(GH7ControlCommandBuilder.recordingFormatCapability)
        try await serviceStartupPreview(paced: paced)
        updateRecordingCatalog(status: status, capability: capability)
        if let status { idleSync.setBaseline(status, at: now()) }
        else { idleSync.accept(nil, at: now()) }
        if includeFilter {
            let filterStatus = try await optionalRecordingRead(GH7ControlCommandBuilder.recordingFilterStatus)
            try await serviceStartupPreview(paced: paced)
            let filterSupport = try await optionalRecordingRead(GH7ControlCommandBuilder.recordingFilterCapability)
            try await serviceStartupPreview(paced: paced)
            updateRecordingFilter(status: filterStatus, capability: filterSupport)
        }
    }

    private func updateRecordingCatalog(status: Data?, capability: Data?) {
        var catalog: GH7RecordingFormatCatalog?
        if let status {
            do { catalog = try GH7RecordingFormatParser.catalog(status, capability: capability) }
            catch {
                record("录像规格解析", recipe: GH7ControlCommandBuilder.recordingFormat, error: error.localizedDescription)
                catalog = try? GH7RecordingFormatParser.catalog(status, capability: nil)
            }
        }
        recordingCatalog = catalog
        recordingFormat = catalog?.current?.recordingFormat
    }

    private func updateRecordingFilter(status: Data?, capability: Data?) {
        do { recordingFilter = try GH7RecordingFormatParser.filter(status: status, capability: capability) }
        catch {
            record("帧率筛选解析", recipe: GH7ControlCommandBuilder.recordingFilterStatus, error: error.localizedDescription)
            recordingFilter = (try? GH7RecordingFormatParser.filter(status: status, capability: nil))
                ?? (try? GH7RecordingFormatParser.filter(status: nil, capability: capability))
        }
    }

    private enum RecordingChange {
        case container(UInt16), quality(UInt16), frameRate(UInt32)

        var settleSeconds: Double {
            switch self {
            case .container: return 0.250
            case .quality: return 0.150
            case .frameRate: return 0.200
            }
        }

        var refreshFilter: Bool {
            if case .quality = self { return false }
            return true
        }

        var refreshExposure: Bool {
            if case .frameRate = self { return false }
            return true
        }

        var refusal: String {
            if case .frameRate = self {
                return "机身未允许远程修改帧率筛选，可在相机菜单关闭录像画质筛选。"
            }
            return "机身未接受所选录像规格，当前取景继续。"
        }

        func isApplied(catalog: GH7RecordingFormatCatalog?, filter: GH7RecordingFilterState?) -> Bool {
            switch self {
            case .container(let value): return catalog?.currentFormatCode == value
            case .quality(let value): return catalog?.currentQualityID == value
            case .frameRate(let value): return filter?.currentFrameRateRaw == value
            }
        }
    }

    private func changeRecordingFormat(_ choice: RecordingChange) async throws {
        guard canChangeRecordingFormat else { return }
        guard !choice.isApplied(catalog: recordingCatalog, filter: recordingFilter) else { return }
        let recipe: GH7CommandRecipe
        switch choice {
        case .container(let value):
            guard recordingCatalog?.availableFormatCodes.contains(value) == true else { return }
            recipe = try GH7ControlCommandBuilder.setRecordingFormatCode(value)
        case .quality(let value):
            guard recordingCatalog?.allowedQualityIDs.contains(value) == true else { return }
            recipe = try GH7ControlCommandBuilder.setRecordingQualityID(value)
        case .frameRate(let value):
            guard recordingFilter?.allowedFrameRateRaws.contains(value) == true else { return }
            recipe = try GH7ControlCommandBuilder.setRecordingFrameRateFilter(value)
        }
        try await finishOpticalMagnification()
        switchingRecordingFormat = true
        recordingFormatNotice = nil
        defer { switchingRecordingFormat = false }
        do {
            // Recheck physical recording state immediately before the setter, independent of the HUD poll cadence.
            let freshBody = try await readBody(GH7CommandRecipes.cameraStatus, routine: true)
            let isRecording = freshBody.elapsedRaw.map {
                $0 < UInt32.max - 1 && ($0 > 0 || freshBody.stateRaw == 1 || freshBody.stateRaw == 2)
            } ?? (freshBody.stateRaw == 1 || freshBody.stateRaw == 2)
            guard !isRecording, recordingChangeContextIsSafe else {
                recordingFormatNotice = "当前机身正在录像或控制状态已变化，暂不能切换录像规格。"
                return
            }
        } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
            recordingFormatNotice = "暂时无法核对机身录像状态，请稍后重试。"
            return
        }
        do {
            _ = try await exchange(recipe, permitSubmission: { self.recordingChangeContextIsSafe })
        } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
            recordingFormatNotice = choice.refusal
            return
        } catch is CancellationError where !stopRequested && !Task.isCancelled {
            // A concurrent workspace change revoked a request that had not been submitted.
            return
        }
        flowRecovery.recordingDidChange()
        try await sleep(choice.settleSeconds)
        try await refreshRecordingCatalog(includeFilter: choice.refreshFilter)
        if !choice.isApplied(catalog: recordingCatalog, filter: recordingFilter) {
            recordingFormatNotice = "相机读回暂未确认所选录像规格，请刷新后核对。"
        }
        if choice.refreshExposure {
            do { try await refreshExposureAndBody() }
            catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
                if recordingFormatNotice == nil { recordingFormatNotice = "部分曝光参数暂未更新，请稍后刷新。" }
            }
        }
    }

    private func refreshBody(includeFocus: Bool) async throws {
        var state = try await readBody(GH7CommandRecipes.cameraStatus, routine: true)
        state.focusBar = includeFocus
            ? try await readBody(GH7CommandRecipes.focusBar, routine: true).focusBar
            : bodyState.focusBar
        state.batteryPercent = bodyState.batteryPercent
        applyBodyState(state)
    }

    private static func isRecordingBodyStatus(_ raw: UInt16?) -> Bool {
        guard let raw else { return false }
        return raw == 1 || raw == 2 || (8...11).contains(raw)
    }

    private func applyBodyState(_ state: GH7BodyState) {
        if let elapsed = state.elapsedRaw, now() >= recordingProtectedUntil {
            let statusIsRecording = Self.isRecordingBodyStatus(state.stateRaw)
            let explicitlyIdle = state.stateRaw != nil && !statusIsRecording
            if elapsed >= UInt32.max - 1 || explicitlyIdle {
                if recordingStartedAt != nil {
                    recordingStartedAt = nil
                    recordingStopConfirmed = true
                    record("录像态结束：state=\(state.stateRaw.map(String.init) ?? "nil"), elapsed=\(elapsed)")
                }
            } else if recordingStartedAt == nil {
                // Only treat the camera as recording when CameraStatus explicitly reports a REC phase,
                // or (if CameraStatus is absent) elapsed is strictly positive and non-sentinel.
                if statusIsRecording || (state.stateRaw == nil && elapsed > 0) {
                    recordingStartedAt = Date().addingTimeInterval(-Double(elapsed))
                    recordingStopConfirmed = false
                    recordingProtectedUntil = now() + 2.5
                    record("检测到机身录像：state=\(state.stateRaw.map(String.init) ?? "nil"), elapsed=\(elapsed)")
                }
            }
        }
        bodyState = state
    }

    private func readBattery(routine: Bool) async throws -> Int? {
        defer { lastBatteryPollAt = now() }
        do {
            let reply = try await exchange(GH7ControlCommandBuilder.battery, routine: routine)
            do { return try GH7LiveStateParser.battery(reply.data) }
            catch GH7CameraError.malformed(_) { return bodyState.batteryPercent }
        } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
            return bodyState.batteryPercent
        }
    }

    private func readBody(_ recipe: GH7CommandRecipe, routine: Bool = false) async throws -> GH7BodyState {
        let began = now()
        let reply = try await exchange(recipe, routine: routine)
        if recipe == GH7CommandRecipes.cameraStatus {
            workflow.status(reply.data)
            publishWorkflow()
        }
        do { return try GH7LiveStateParser.body(reply.data) }
        catch {
            record("状态解析错误", recipe: recipe, code: reply.response.code, elapsed: (now() - began) * 1000,
                   error: error.localizedDescription)
            throw error
        }
    }

    private func perform(_ action: GH7ControlAction) async throws {
        switch action {
        case .refresh:
            workflow.requestRefresh()
            try await refreshParameters()
        case .workflow(let action):
            guard !menuIsOpen else { return }
            if recordingStartedAt != nil {
                if case .focusBoxes = action {} else { return }
            }
            try await workflow.perform(action, video: videoShutterMode) { command in
                try await self.exchange(command).data
            }
            publishWorkflow()
        case .setLiveViewQuality(let quality):
            try await switchLiveViewQuality(quality)
            return
        case .setRecordingFormat(let value):
            return try await changeRecordingFormat(.container(value))
        case .setRecordingQuality(let value):
            return try await changeRecordingFormat(.quality(value))
        case .setRecordingFrameRateFilter(let value):
            return try await changeRecordingFormat(.frameRate(value))
        case let .write(parameter, value):
            guard capabilities[parameter]?.choices.contains(value) == true else {
                lastError = "当前能力表不允许该档位，请刷新参数。"
                return
            }
            _ = try await exchange(GH7ControlCommandBuilder.write(parameter, value: value))
            let data = try await exchange(GH7ControlCommandBuilder.read(parameter)).data
            parameters.merge(try GH7LiveStateParser.parameters(data)) { _, new in new }
        case let .menu(open):
            guard cameraMenuSupported else { record(Self.flowMenuNotice); return }
            if open { try await finishOpticalMagnification() }
            do { _ = try await exchange(GH7ControlCommandBuilder.menu(open: open)) }
            catch GH7CameraError.responseCode(let code)
                where GH7MenuObservation.alreadyInRequestedState(open: open, code: code)
                    && transport?.canContinueAfterRejection == true {}
            menuObservation.confirm(open: open)
            synchronizeMenu()
        case let .touch(point):
            guard cameraMenuSupported else { return }
            _ = try await exchange(GH7ControlCommandBuilder.touch(down: true, x: point.x, y: point.y))
            pendingTouchRelease = point
            try await sleep(0.080)
            try await releasePendingTouch()
            if !stopRequested { _ = try await pullPreview(routine: false) }
        case let .touchAF(point):
            guard !menuIsOpen, try await touchAutofocus(point) else { return }
            try await finishOpticalMagnification()
            try await updateAfterAutofocus()
        case let .opticalMagnifyStart(x, y):
            guard opticalAvailable, !opticalMagnifyActive, !menuIsOpen, !switchingQuality, !switchingRecordingFormat,
                  !recordingPlaybackActive, !cardRequested, phase == .streaming else { return }
            opticalStartInFlight = true
            defer { opticalStartInFlight = false }
            opticalMoves = GH7OpticalMoveThrottle()
            opticalMagnificationMode = try await GH7OpticalMagnificationCommands.startWithFallback(
                point: GH7OpticalPoint(x: x, y: y),
                canRetry: { self.transport?.canContinueAfterRejection == true &&
                    self.opticalAvailable && !self.disconnectAfterOpticalEnd }
            ) { recipe in _ = try await self.exchange(recipe) }
            opticalFocus = try await focusState(assist: .zoom, estimated: 400)
        case let .opticalMagnifyMove(x, y):
            guard let opticalMagnificationMode, !menuIsOpen else { return }
            _ = try await exchange(GH7OpticalMagnificationCommands.move(opticalMagnificationMode,
                point: GH7OpticalPoint(x: x, y: y)))
        case let .opticalMagnifyAssist(assist, x, y):
            guard opticalAvailable, !menuIsOpen, let mode = opticalMagnificationMode, let previous = opticalFocus,
                  previous.assist != assist else { return }
            opticalMoves = GH7OpticalMoveThrottle()
            opticalStartInFlight = true
            defer { opticalStartInFlight = false }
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
                opticalMagnificationMode = nil
                throw GH7CameraError.responseCode(code)
            }
        case let .opticalMagnifyRatio(direction):
            guard opticalAvailable, !menuIsOpen, let mode = opticalMagnificationMode, let previous = opticalFocus,
                  let estimated = previous.estimate(direction) else { return }
            let difference = UInt16(abs(Int(estimated) - Int(previous.ratioHundredths)))
            _ = try await exchange(GH7OpticalMagnificationCommands.setRatio(mode, direction: direction, differenceHundredths: difference))
            opticalFocus = try await focusState(assist: previous.assist, estimated: estimated)
        case .opticalMagnifyEnd:
            try await finishOpticalMagnification()
        case .afOneshot:
            guard !menuIsOpen,
                  try await autofocusStep(GH7ControlCommandBuilder.afOneshot, operation: "单次自动对焦") else { return }
            try await finishOpticalMagnification()
            try await updateAfterAutofocus()
        case .focus(.stop), .stopFocus:
            try await stopFocusDrive()
        case let .focus(direction):
            try checkStop()
            let deadline = now() + 0.250
            // Until stopped, even a drive that timed out may have reached the camera.
            focusDriving = true
            do { _ = try await exchange(GH7ControlCommandBuilder.focus(direction)) }
            catch GH7CameraError.responseCode(0x201d) where transport?.canContinueAfterRejection == true {
                focusDriving = false
                lastError = GH7MonitorFeedback.manualFocusRequired
                return
            }
            while !stopRequested && !stopFocusQueued {
                let remaining = deadline - now()
                guard remaining > 0 else { break }
                try await sleep(min(0.025, remaining))
            }
            try await stopFocusDrive()
        case .capturePhoto:
            _ = try await exchange(GH7ControlCommandBuilder.capturePhoto)
            if videoShutterMode, !stopRequested {
                do { try await refreshBody(includeFocus: false) }
                catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true { }
            }
        case let .record(start):
            if start {
                try await activateFlowStateIfNeeded()
                _ = try await exchange(GH7ControlCommandBuilder.startRecording)
            } else if usbMode == .flow {
                do {
                    _ = try await exchange(GH7FlowPlaybackCommand.recordStop)
                } catch GH7CameraError.responseCode(0x2006) where transport?.canContinueAfterRejection == true {
                    _ = try await exchange(GH7ControlCommandBuilder.stopRecording)
                }
            } else {
                _ = try await exchange(GH7ControlCommandBuilder.stopRecording)
            }
            recordingStartedAt = start ? Date() : nil
            recordingStopConfirmed = !start
            recordingProtectedUntil = now() + 2.5
        }
        if !stopRequested { lastError = nil }
    }

    private func focusState(assist: GH7OpticalMagnificationCommands.Assist, estimated: UInt16) async throws -> GH7OpticalFocusState {
        let recipe = GH7OpticalMagnificationCommands.readFocusFrame
        let data = try await optionalRecordingRead(recipe, routine: true) ?? Data()
        let ratio = GH7OpticalMagnificationCommands.readRatio(data, assist: assist)
        return GH7OpticalFocusState(assist: assist, ratioHundredths: ratio ?? estimated, ratioConfirmed: ratio != nil)
    }

    private func finishOpticalMagnification() async throws {
        opticalMoves = GH7OpticalMoveThrottle()
        guard let mode = opticalMagnificationMode else { return }
        defer {
            opticalFocus = nil
            opticalMagnificationMode = nil
        }
        try await GH7OpticalMagnificationCommands.finish(mode) { recipe in
            _ = try await self.exchange(recipe)
        }
    }

    private func touchAutofocus(_ point: GH7TouchPoint) async throws -> Bool {
        do {
            _ = try await exchange(GH7ControlCommandBuilder.touchAF(x: point.x, y: point.y))
            return true
        } catch GH7CameraError.responseCode(_) where transport?.canContinueAfterRejection == true {
            let start = try GH7ControlCommandBuilder.afAreaStart(x: point.x, y: point.y)
            guard try await autofocusStep(start, operation: "移动自动对焦区域") else { return false }
            // A confirmed start owns one End, even if the operator has requested disconnect.
            guard try await autofocusStep(GH7ControlCommandBuilder.afAreaEnd(),
                                          operation: "结束自动对焦区域调整", cleanup: true) else { return false }
            return try await autofocusStep(GH7ControlCommandBuilder.afOneshot, operation: "单次自动对焦")
        }
    }

    private func autofocusStep(_ recipe: GH7CommandRecipe, operation: String, cleanup: Bool = false) async throws -> Bool {
        do {
            _ = try await exchange(recipe, cleanup: cleanup)
            return true
        } catch GH7CameraError.responseCode(let code) where transport?.canContinueAfterRejection == true {
            if !stopRequested {
                lastError = String(format: "相机拒绝了%@（响应码 0x%04X），当前连接与取景保持正常。", operation, code)
            }
            return false
        }
    }

    private func updateAfterAutofocus() async throws {
        guard !stopRequested else { return }
        let acknowledgedAt = now()
        autofocusStatus = (acknowledgedAt + 1, acknowledgedAt)
        _ = try await pullPreview(routine: false)
    }

    private func releasePendingTouch() async throws {
        guard let point = pendingTouchRelease else { return }
        _ = try await exchange(GH7ControlCommandBuilder.touch(down: false, x: point.x, y: point.y), cleanup: true)
        pendingTouchRelease = nil
    }

    private func stopFocusDrive() async throws {
        _ = try await exchange(GH7ControlCommandBuilder.focus(.stop), cleanup: true)
        focusDriving = false
        focusStatusUntil = now() + 2
        if stopFocusQueued { actions.removeFirst() }
    }

    private func activateFlowStateIfNeeded() async throws {
        guard usbMode == .flow, !flowStateAttempted, !stopRequested else { return }
        flowStateAttempted = true
        do {
            _ = try await exchange(GH7FlowPlaybackCommand.flowState(true))
            flowStateActive = true
        } catch GH7CameraError.responseCode where transport?.canContinueAfterRejection == true {
            // Keep the established preview available when the camera rejects FlowState.
        }
    }

    private func observeFlowEvent(_ data: Data) {
        guard usbMode == .flow, !stopRequested, !disconnectAfterOpticalEnd, data.count == 16,
              let handle = try? GH7FlowPlaybackCommand.clipHandle(eventData: data),
              handle != 0, handle != readingFlowHandle, !pendingFlowClips.contains(where: { $0.handle == handle }),
              pendingFlowClips.count < 200 else { return }
        let poster = stoppedRecordingPoster ?? recordingPoster ?? (menuIsOpen ? nil : frame)
        stoppedRecordingPoster = nil
        pendingFlowClips.append((handle, poster))
    }

    private func readNextFlowClip() async throws {
        let (handle, thumbnail) = pendingFlowClips.removeFirst()
        readingFlowHandle = handle
        defer { readingFlowHandle = nil }
        guard let device else { return }
        do {
            let data = try await exchange(GH7FlowPlaybackCommand.clipInfo(handle)).data
            guard !stopRequested, !disconnectAfterOpticalEnd else { return }
            let clip = try GH7FlowClipRecord.parse(data, cameraModel: device.model)
            guard clip.handle == handle else { throw GH7CameraError.malformed("Flow 片段句柄与查询不符。") }
            flowPlayback.ingest(clip, thumbnail: thumbnail)
        } catch GH7CameraError.responseCode where transport?.canContinueAfterRejection == true {
            // A removed or unavailable card object does not interrupt live preview.
        } catch GH7CameraError.malformed(let message) {
            record("Flow 片段解析", error: message)
        }
    }

    private func discardFlowLibrary() {
        flowPlayback.clearLibrary()
        pendingFlowClips.removeAll()
        recordingPoster = nil
        stoppedRecordingPoster = nil
    }

    private func exchange(_ recipe: GH7CommandRecipe, cleanup: Bool = false,
                          allowBusy: Bool = false, routine: Bool = false,
                          logRefusal: Bool = true,
                          permitSubmission: (() -> Bool)? = nil,
                          flowShutdown: Bool = false) async throws -> (response: PTPResponse, data: Data) {
        guard let transport else { throw GH7CameraError.disconnected }
        guard device != nil || recipe == GH7CommandRecipes.deviceInfo else {
            throw GH7CameraError.unverified("尚未确认相机身份。")
        }
        if recipe.opcode == 0x9901 || (0x9905...0x9907).contains(recipe.opcode) ||
            (recipe.opcode == 0x9415 && recipe.parameters.first == 0x51000021) ||
            (recipe.opcode == 0x940c && recipe.parameters == [0x07000012]) {
            guard GH7FlowPlaybackCommand.validate(recipe) else {
                throw GH7CameraError.unverified("Flow 请求不符合白名单。")
            }
        }
        if flowShutdown {
            guard transport.canContinueAfterRejection,
                  recipe == GH7FlowPlaybackCommand.playResume || recipe == GH7FlowPlaybackCommand.playEnd ||
                    recipe == GH7FlowPlaybackCommand.flowState(false) || recipe == Self.flowVendorClose else {
                throw GH7CameraError.unverified("无法安全提交 Flow 收尾命令。")
            }
        } else if !cleanup { try checkStop() }
        guard nextTID < UInt32.max else { throw GH7CameraError.unverified("PTP 序号耗尽，请重新连接。") }
        let tid = nextTID
        nextTID += 1
        let began = now()
        var code: UInt16?
        do {
            let reply = try await transport.send(recipe, transactionID: tid, cleanup: cleanup, shouldStop: { (!flowShutdown && self.stopRequested) || permitSubmission?() == false })
            let response: PTPResponse
            switch reply.correlation {
            case .wireTransaction: response = try PTPResponse.parse(reply.responseData, expectedTransactionID: tid)
            case .frameworkCallback(let id):
                guard id == tid else { throw GH7CameraError.transactionMismatch(expected: tid, received: id) }
                response = try PTPResponse.parse(reply.responseData)
            }
            code = response.code
            let softFrameWait = allowBusy && recipe == GH7CommandRecipes.liveViewFrame && GH7FlowFrameRecovery.isSoftResponse(response.code)
            guard response.isSuccess || softFrameWait else {
                throw GH7CameraError.responseCode(response.code)
            }
            let elapsed = (now() - began) * 1000
            if !routine || elapsed > 200 {
                record("PTP", recipe: recipe, code: code, elapsed: elapsed)
            }
            return (response, reply.inData)
        } catch GH7CameraError.responseCode(let refused) where !logRefusal {
            throw GH7CameraError.responseCode(refused)
        } catch {
            record("PTP", recipe: recipe, code: code, elapsed: (now() - began) * 1000, error: error.localizedDescription)
            throw error
        }
    }

    private func shutdown() async {
        discardFlowLibrary()
        if !stopRequested, transport?.canContinueAfterRejection == true {
            try? await finishOpticalMagnification()
        }
        phase = .disconnecting
        var confirmed = true
        if let transport {
            do {
                if !transport.isFullyClosed {
                    // If a physical request misses its deadline, keep the adapter and resume cleanup
                    // only once its callback has drained. A logical failure never authorizes a parallel close.
                    if flowPlayback.isEngaged {
                        try await transport.drain()
                        if transport.canContinueAfterRejection {
                            do {
                                try await flowPlayback.shutdown(send: { [self] command in
                                    try await exchange(command, flowShutdown: true).data
                                }, sleep: sleep)
                            } catch {
                                record("Flow 停播未确认", error: error.localizedDescription)
                            }
                        }
                    }
                    if vendorSessionAttempted {
                        let touchUp = try pendingTouchRelease.map { try GH7ControlCommandBuilder.touch(down: false, x: $0.x, y: $0.y) }
                        let focusStop = focusDriving ? try GH7ControlCommandBuilder.focus(.stop) : nil
                        let cleanup: [GH7CommandRecipe?] = [touchUp, focusStop,
                                       GH7CommandRecipes.liveView(start: false), Self.monitorOff]
                        for (index, recipe) in cleanup.enumerated() {
                            guard let recipe, !attemptedCleanup.contains(index) else { continue }
                            try await transport.drain()
                            attemptedCleanup.insert(index)
                            do { _ = try await exchange(recipe, cleanup: true) }
                            catch {
                                lastError = "清理命令未获确认：\(error.localizedDescription)"
                                record("清理错误", error: error.localizedDescription)
                            }
                        }
                    }
                    if flowStateAttempted {
                        try await transport.drain()
                        if flowStateActive, !attemptedCleanup.contains(4), transport.canContinueAfterRejection {
                            attemptedCleanup.insert(4)
                            do {
                                _ = try await exchange(GH7FlowPlaybackCommand.flowState(false), flowShutdown: true)
                                flowStateActive = false
                            } catch {
                                record("Flow 状态退出未确认", error: error.localizedDescription)
                            }
                        }
                        try await transport.drain()
                        if !attemptedCleanup.contains(5), transport.canContinueAfterRejection {
                            attemptedCleanup.insert(5)
                            do { _ = try await exchange(Self.flowVendorClose, flowShutdown: true) }
                            catch { record("Flow 关闭会话未确认", error: error.localizedDescription) }
                        }
                    }
                    try await transport.close()
                }
                confirmed = transport.isFullyClosed
            } catch {
                confirmed = transport.isFullyClosed
                lastError = error.localizedDescription
                record("断开", error: error.localizedDescription)
            }
        }
        flowPlayback.resetSession(clearClips: true)
        if confirmed {
            record("会话已关闭")
            if let root = try? cardCacheRoot() { await cardCache.removeSession(root: root, session: cardCacheSession) }
            reset()
            logger = nil
            phase = .disconnected
        } else {
            phase = .waitingForDrain
            if lastError == nil { lastError = "尚未收到 ICC 关闭确认，可再次请求安全断开。" }
        }
        worker = nil
        let callbacks = disconnectCallbacks
        disconnectCallbacks = []
        for callback in callbacks { callback(confirmed) }
    }

    private func reset() {
        workflow = GH7CameraWorkflow()
        workflowSnapshot = nil
        opticalFocus = nil
        opticalMagnificationMode = nil
        opticalMoves = GH7OpticalMoveThrottle()
        opticalStartInFlight = false
        disconnectAfterOpticalEnd = false
        transport = nil
        exitCardBrowse()
        cardBrowsePhase = .idle
        cardObjects = []
        cardStorages = []
        selectedCardStorage = nil
        cardHandles = []
        cardHasMore = false
        cardLoading = false
        cardNextIndex = 0
        cachedCardFiles = [:]
        cardError = nil
        cardCacheSession = UUID()
        stopRequested = false
        vendorSessionAttempted = false
        pendingTouchRelease = nil
        focusDriving = false
        focusStatusUntil = 0
        autofocusStatus = nil
        attemptedCleanup.removeAll()
        actions.removeAll()
        nextTID = 1
        nextPreviewAt = 0
        idleSync = GH7IdleRecordingSync()
        recentFrameTimes.removeAll()
        frame = nil
        fps = 0
        device = nil
        menuObservation = GH7MenuObservation()
        menuIsOpen = false
        parameters = [:]
        capabilities = [:]
        liveViewQualities = []
        currentLiveViewQuality = nil
        switchingQuality = false
        recordingFormat = nil
        recordingCatalog = nil
        recordingFilter = nil
        switchingRecordingFormat = false
        recordingFormatNotice = nil
        recordingPlaybackActive = false
        previewRTTMilliseconds = nil
        previewJPEGBytes = nil
        audioLevel = nil
        liveViewTLVTags = []
        didLogLiveViewTLVTags = false
        frameMetadataLog = GH7LiveViewMetadataLog()
        flowRecovery = GH7FlowFrameRecovery()
        startupFramePacing = GH7StartupFramePacing()
        usbMode = nil
        flowStateActive = false
        flowStateAttempted = false
        pendingFlowClips = []
        readingFlowHandle = nil
        recordingPoster = nil
        stoppedRecordingPoster = nil
        performingControlAction = false
        bodyState = GH7BodyState()
        recordingStartedAt = nil
        recordingStopConfirmed = false
        recordingProtectedUntil = -Double.infinity
        lastBatteryPollAt = -Double.infinity
    }

    private func checkStop() throws {
        if stopRequested || Task.isCancelled { throw CancellationError() }
    }

    private var stopFocusQueued: Bool {
        if case .stopFocus? = actions.first?.action { return true }
        return false
    }

    private func record(_ operation: String, recipe: GH7CommandRecipe? = nil, code: UInt16? = nil,
                        elapsed: Double? = nil, error: String? = nil) {
        let entry = GH7ControlLogEntry(timestamp: Date(), operation: operation,
            opcode: recipe.map { String(format: "0x%04X", $0.opcode) }, params: recipe?.parameters ?? [],
            outHex: recipe?.outData?.map { String(format: "%02x", $0) }.joined(),
            responseCode: code.map { String(format: "0x%04X", $0) }, elapsedMilliseconds: elapsed, error: error)
        recentLogs.append(entry)
        if recentLogs.count > 50 { recentLogs.removeFirst() }
        do { try logger?.append(entry) }
        catch {
            lastError = "控制日志写入失败，正在安全断开。"
            stopRequested = true
        }
    }

    private static let parameterGroups: [GH7ControlParameter] = [.iso, .shutterSpeed, .aperture, .whiteBalance]
    private static let flowVendorClose = GH7CommandRecipe(opcode: 0x9103, parameters: [], isReadOnly: false)
    private static let monitorOn = GH7CommandRecipe(opcode: 0x9705, parameters: [0x800500f0], isReadOnly: false)
    private static let monitorOff = GH7CommandRecipe(opcode: 0x9705, parameters: [0x800500f1], isReadOnly: false)
}
