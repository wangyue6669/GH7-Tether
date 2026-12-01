import Foundation

public enum PTPReplyCorrelation: Equatable, Sendable {
    /// Generic transports must return the same wire transaction ID as the encoded request.
    case wireTransaction
    /// ImageCaptureCore completion identifies the immutable local request. Its raw response
    /// transaction ID may differ; the system's wire-ID remapping is not confirmed.
    /// The adapter must separately validate its captured session epoch before returning.
    case frameworkCallback(requestTransactionID: UInt32)
}

public struct PTPExchangeObservation: Equatable, Sendable {
    public let opcode: UInt16
    public let requestTransactionID: UInt32
    public let rawResponseTransactionID: UInt32
    public let responseCode: UInt16
    public let correlation: PTPReplyCorrelation
    public let observedAt: Date
}

public struct PTPTransportReply: Equatable, Sendable {
    public let inData: Data
    public let responseData: Data
    public let correlation: PTPReplyCorrelation
    public init(inData: Data = Data(), responseData: Data, correlation: PTPReplyCorrelation = .wireTransaction) {
        self.inData = inData; self.responseData = responseData; self.correlation = correlation
    }
}

/// The platform adapter owns ImageCaptureCore authorization, browsing, callbacks and cancellation.
/// LAN is a formal transport candidate; no endpoint, authentication or framing is fabricated.
public protocol PTPTransport: Sendable {
    var kind: CameraTransportKind { get }
    func discover() async throws -> [CameraDeviceDescriptor]
    func openSession(device: CameraDeviceDescriptor) async throws
    func closeSession() async
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply
}

public struct LANPTPCandidateTransport: PTPTransport {
    public let kind = CameraTransportKind.lan
    public init() {}
    public func discover() async throws -> [CameraDeviceDescriptor] {
        throw GH7CameraError.unsupported("GH7 官方支持有线 LAN；本构建尚未实现并验收其配对与流会话，未发起网络请求。")
    }
    public func openSession(device: CameraDeviceDescriptor) async throws {
        throw GH7CameraError.unsupported("LAN 传输层尚未实现。")
    }
    public func closeSession() async {}
    public func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        throw GH7CameraError.unsupported("LAN PTP 封装尚未验证。")
    }
}

/// This is not a user preference toggle. A future hardware-validation harness must inject
/// a model/firmware-specific acceptance record; the shipped foundation uses an empty policy.
public struct GH7ValidatedPolicy: Sendable {
    public var model: String?
    public var firmware: String?
    public var features: Set<GH7Feature>
    public var writableRawValues: [CameraParameter: Set<UInt32>]
    public var movieStopSelector: UInt8?
    public var acceptedVendorOpcodes: Set<UInt16>
    public init(model: String? = nil, firmware: String? = nil, features: Set<GH7Feature> = [],
                writableRawValues: [CameraParameter: Set<UInt32>] = [:], movieStopSelector: UInt8? = nil,
                acceptedVendorOpcodes: Set<UInt16> = []) {
        self.model = model; self.firmware = firmware; self.features = features
        self.writableRawValues = writableRawValues; self.movieStopSelector = movieStopSelector
        self.acceptedVendorOpcodes = acceptedVendorOpcodes
    }
    func matches(_ info: CameraDeviceInfo) -> Bool {
        guard let model, let firmware else { return false }
        return info.isGH7 && info.model == model && info.deviceVersion == firmware
    }
}

public enum GH7FeatureCatalog {
    public static func foundationFeatures(connected: Bool = false) -> [FeatureAvailability] {
        GH7Feature.allCases.map { feature in
            let implementation: FeatureImplementation
            let detail: String
            switch feature {
            case .deviceInfo:
                implementation = .implemented; detail = "公开框架会话与标准只读 DeviceInfo；未完成 GH7 iOS 真机验收。"
            case .liveView:
                implementation = .staticUnverified; detail = "开始／结束与 0x9706 帧提取已静态还原；连续预览与编码需实机验证。"
            case .exposure:
                implementation = .staticUnverified; detail = "ISO／快门／光圈 bytes 已还原；显示值、范围和能力表仍待验证。"
            case .whiteBalance:
                implementation = .staticUnverified; detail = "白平衡 mode u16 读写已静态还原；枚举与 GH7 模式限制仍待验证。"
            case .recording:
                implementation = .staticUnverified; detail = "开始／停止构造已还原；Tether 停止参数为 1，GH7 接受性与状态枚举尚未验证。"
            case .manualFocus:
                implementation = .staticUnverified; detail = "近远方向驱动与 MF 条读取已还原；镜头兼容需验证。"
            case .cameraMenu:
                implementation = .staticUnverified; detail = "菜单开启／关闭／触摸构造已还原；画面与坐标映射尚未验证。"
            case .capturePhoto:
                implementation = .staticUnverified; detail = "单张拍摄 0x9404／0x03000011 已静态还原；完成事件与 GH7 接受性未验收。"
            case .zoom, .autofocus, .touchAF, .browsePhotos, .transferPhotos:
                implementation = .partial; detail = "二进制存在相关业务路径；本项目尚未接入完整协议及状态反馈。"
            case .monitoring:
                implementation = .implemented; detail = "应用全屏布局与本地取景辅助；真实画面来源尚未验收。"
            case .nativeFocusPositions:
                implementation = .missing; detail = "原生 POS1／2／3 协议 UNKNOWN；后续候选，非本轮重点。"
            }
            return FeatureAvailability(feature, implementation: implementation,
                canUse: feature == .deviceInfo && connected, detail: detail)
        }
    }
}

public actor TransportGH7CameraService: GH7CameraService, LiveViewExperimentBackend {
    private let transport: any PTPTransport
    private let policy: GH7ValidatedPolicy
    private var current = CameraSnapshot(features: GH7FeatureCatalog.foundationFeatures())
    private var nextTransactionID: UInt32 = 1
    private var sessionGeneration: UInt64 = 0
    private let serviceInstanceID = UUID()
    private var commandInFlight = false
    private var closingSession = false
    public nonisolated let transportKind: CameraTransportKind
    private let experimentEvidenceOrigin: LiveViewEvidenceOrigin
    private var experimentID: UUID?
    private var experimentStarted = false
    private var experimentStartAttempted = false
    private var experimentStartExplicitlyRejected = false
    private var experimentVendorSessionAttempted = false
    private var experimentVendorStarted = false
    private var experimentVendorUncertain = false
    private var experimentVendorCloseAttempted = false
    private var experimentMonitorAttempted = false
    private var experimentMonitorStarted = false
    private var experimentMonitorUncertain = false
    private var experimentStopAttempted = false
    private var experimentMonitorStopAttempted = false
    private var experimentFrameCount = 0
    private var usedExperimentIDs: [UUID: Date] = [:]
    private var activeExperimentExpiresAt: Date?

    public init(transport: any PTPTransport, policy: GH7ValidatedPolicy = GH7ValidatedPolicy(),
                experimentEvidenceOrigin: LiveViewEvidenceOrigin = .synthetic) {
        self.transport = transport; self.policy = policy
        self.transportKind = transport.kind; self.experimentEvidenceOrigin = experimentEvidenceOrigin
    }
    public func state() -> CameraConnectionState { current.connection }
    public func snapshot() -> CameraSnapshot { current }
    public func photoAssets() -> [CameraPhotoAsset] { [] }

    public func discover() async throws -> [CameraDeviceDescriptor] {
        guard !commandInFlight, !closingSession else { throw GH7CameraError.busy }
        guard !current.connection.isRealConnection else { throw GH7CameraError.busy }
        commandInFlight = true; defer { commandInFlight = false }
        let generation = sessionGeneration; current.connection = .discovering
        do {
            let devices = try await transport.discover()
            guard generation == sessionGeneration else { throw GH7CameraError.cancelled }
            current.connection = .disconnected
            return devices
        } catch {
            if generation == sessionGeneration { current.connection = .unsupported(error.localizedDescription) }
            throw error
        }
    }
    public func connect(to device: CameraDeviceDescriptor) async throws -> CameraSnapshot {
        guard !commandInFlight, !closingSession else { throw GH7CameraError.busy }
        guard !current.connection.isRealConnection else { throw GH7CameraError.busy }
        guard device.transport == transport.kind, device.transport != .demo, device.canAcceptPTPCommands else {
            throw GH7CameraError.unsupported("设备传输类型不符，或未声明可接受 PTP 命令。")
        }
        commandInFlight = true; defer { commandInFlight = false }
        sessionGeneration &+= 1; let generation = sessionGeneration
        current = CameraSnapshot(connection: .connecting(device), features: GH7FeatureCatalog.foundationFeatures())
        do {
            try await transport.openSession(device: device)
            guard generation == sessionGeneration else { throw GH7CameraError.cancelled }
            nextTransactionID = 1
            current.connection = .connected(device)
            current.features = GH7FeatureCatalog.foundationFeatures(connected: true)
            current.message = "系统会话已打开。请主动读取设备信息；尚未发送厂商命令。"
            return current
        } catch {
            if generation == sessionGeneration { current.connection = .unsupported(error.localizedDescription) }
            throw error
        }
    }
    public func disconnect() async {
        guard !closingSession else { return }
        closingSession = true; defer { closingSession = false }
        sessionGeneration &+= 1
        if let experimentID, let activeExperimentExpiresAt { usedExperimentIDs[experimentID] = activeExperimentExpiresAt }
        experimentID = nil; activeExperimentExpiresAt = nil
        experimentStarted = false; experimentStartAttempted = false; experimentStartExplicitlyRejected = false
        experimentVendorSessionAttempted = false; experimentFrameCount = 0
            experimentVendorStarted = false; experimentVendorUncertain = false; experimentVendorCloseAttempted = false
            experimentMonitorAttempted = false; experimentMonitorStarted = false; experimentMonitorUncertain = false
            experimentStopAttempted = false; experimentMonitorStopAttempted = false
        current = CameraSnapshot(features: GH7FeatureCatalog.foundationFeatures())
        await transport.closeSession()
    }

    public func readDeviceInfo() async throws -> CameraDeviceInfo {
        let bytes = try await execute(GH7CommandRecipes.deviceInfo)
        let info = try CameraDeviceInfo.parse(bytes)
        guard info.isGH7 else {
            await disconnect()
            current.connection = .unsupported("设备报告型号为 \(info.model)，当前只支持 GH7。")
            throw GH7CameraError.unsupported("此设备尚未纳入 GH7 单机型支持。")
        }
        current.deviceInfo = info; current.observedAt = Date()
        current.message = "已读取真实设备身份。厂商功能仍需按机型、固件与镜头逐项验收。"
        return info
    }

    public func refreshSnapshot() async throws -> CameraSnapshot {
        try require(.exposure, opcode: 0x9402)
        var parameters: [CameraParameter] = [.iso, .shutter, .aperture]
        if policy.features.contains(.whiteBalance) { parameters.append(.whiteBalance) }
        for parameter in parameters {
            let bytes = try await execute(GH7CommandRecipes.readParameter(parameter))
            let raw = try GH7CommandRecipes.parseParameter(parameter, data: bytes)
            current.parameters[parameter] = CameraParameterValue(rawValue: raw,
                displayValue: String(format: "RAW 0x%08X · 单位未验证", raw))
        }
        // Recording state is not inferred from command success or UI intent.
        current.observedAt = Date(); current.message = "已读取参数 raw 值；显示映射仍需真实能力表。"
        return current
    }

    public func perform(_ action: CameraAction) async throws -> CameraSnapshot {
        let recipe: GH7CommandRecipe
        switch action {
        case .startLiveView, .stopLiveView:
            try require(.liveView, opcode: 0x9412)
            recipe = GH7CommandRecipes.liveView(start: action == .startLiveView)
        case .startRecording:
            try require(.recording, opcode: 0x940c); recipe = GH7CommandRecipes.movieStart()
        case .stopRecording:
            try require(.recording, opcode: 0x940c)
            guard let selector = policy.movieStopSelector else { throw GH7CameraError.unverified("录像停止 selector 为 UNKNOWN；不发送。") }
            recipe = GH7CommandRecipes.movieStop(verifiedSelector: selector)
        case .setParameter(let parameter, let value):
            try require(parameter == .whiteBalance ? .whiteBalance : .exposure, opcode: 0x9403)
            guard policy.writableRawValues[parameter]?.contains(value) == true else {
                throw GH7CameraError.unverified("该参数 raw 值尚未验证为当前模式允许值。")
            }
            recipe = try GH7CommandRecipes.writeParameter(parameter, rawValue: value)
        case .focus(let direction):
            try require(.manualFocus, opcode: 0x9416); recipe = try GH7CommandRecipes.focus(direction)
        case .openMenu, .closeMenu:
            try require(.cameraMenu, opcode: 0x9416); recipe = try GH7CommandRecipes.menu(open: action == .openMenu)
        case .autofocus: throw GH7CameraError.unverified("自动对焦的完整协议与状态反馈尚未接入。")
        case .capturePhoto:
            try require(.capturePhoto, opcode: 0x9404); recipe = GH7CommandRecipes.captureSinglePhoto
        }
        _ = try await execute(recipe)
        current.message = "命令收到成功响应；等待真实相机状态确认。未自动重发。"
        // 0x2001 confirms protocol acceptance, not actual recording/focus/live-view state.
        return current
    }

    public func fetchLiveViewFrame() async throws -> LiveViewFrame {
        try require(.liveView, opcode: 0x9706)
        let bytes = try await execute(GH7CommandRecipes.liveViewFrame)
        let frame = try LiveViewFrameParser.parse(bytes)
        // Encoded candidate only: ImageIO decode and UI delivery determine preview status.
        current.observedAt = frame.receivedAt
        if frame.encoding == .unknown { current.message = "取景数据编码 UNKNOWN，保留原始帧，不显示为已支持画面。" }
        return frame
    }

    public func liveViewSessionBinding() async -> String {
        guard case .connected(let device) = current.connection else { return "UNKNOWN" }
        return "\(serviceInstanceID.uuidString)/\(device.id)/\(sessionGeneration)"
    }

    /// Explicit M1 experiment lane, separate from product feature acceptance.
    /// There is no raw-opcode caller API or persistent bypass preference.
    public func submitLiveView(_ recipe: GH7CommandRecipe,
                               authorization: LiveViewAuthorization) async throws -> LiveViewExperimentExchange {
        // Reject re-entry before consuming any step, frame budget or Stop intent.
        guard !commandInFlight, !closingSession else { throw GH7CameraError.busy }
        try Task.checkCancellation()
        guard transportKind == .usb, let identity = current.deviceInfo else { throw GH7CameraError.disconnected }
        try authorization.validate(recipe: recipe, info: identity)
        usedExperimentIDs = usedExperimentIDs.filter { $0.value >= Date() }
        guard usedExperimentIDs[authorization.id] == nil else { throw GH7CameraError.unverified("该实验授权已结束；需要新的明确操作意图。") }
        guard experimentID == nil || experimentID == authorization.id else { throw GH7CameraError.busy }
        if experimentID == nil {
            guard recipe == ControlledLiveViewSession.vendorSessionRecipe || recipe == GH7CommandRecipes.liveView(start: true) else {
                throw GH7CameraError.unverified("必须从已授权的实验开始步骤进入。")
            }
            experimentID = authorization.id; activeExperimentExpiresAt = authorization.expiresAt
            experimentStarted = false; experimentStartAttempted = false; experimentStartExplicitlyRejected = false
            experimentVendorSessionAttempted = false; experimentFrameCount = 0
            experimentVendorStarted = false; experimentVendorUncertain = false; experimentVendorCloseAttempted = false
            experimentMonitorAttempted = false; experimentMonitorStarted = false; experimentMonitorUncertain = false
            experimentStopAttempted = false; experimentMonitorStopAttempted = false
        }
        let generation = sessionGeneration
        let starting = recipe == GH7CommandRecipes.liveView(start: true)
        let stopping = recipe == GH7CommandRecipes.liveView(start: false)
        let frame = recipe == GH7CommandRecipes.liveViewFrame
        let vendorClose = recipe == ControlledLiveViewSession.vendorCloseRecipe
        let monitorStart = recipe == ControlledLiveViewSession.monitorStartRecipe
        let monitorStop = recipe == ControlledLiveViewSession.monitorStopRecipe
        if recipe == ControlledLiveViewSession.vendorSessionRecipe {
            guard !experimentVendorSessionAttempted, !experimentStartAttempted else {
                throw GH7CameraError.unverified("可选厂商会话仅允许在开始取景前尝试一次。")
            }
            experimentVendorSessionAttempted = true; experimentVendorUncertain = true
        } else if vendorClose {
            guard !experimentVendorCloseAttempted, experimentVendorStarted || experimentVendorUncertain,
                  !experimentStartAttempted || experimentStopAttempted || experimentStartExplicitlyRejected else { throw GH7CameraError.unverified("9103仅允许vendor成功/不明确且普通Stop步骤已处理后一次。") }
            experimentVendorCloseAttempted = true
        } else if starting {
            guard !authorization.allowVendorCleanup || experimentVendorStarted else { throw GH7CameraError.unverified("厂商Open未确认2001，不得开始取景。") }
            guard !experimentStartAttempted else { throw GH7CameraError.unverified("开始命令不允许重放。") }
            experimentStartAttempted = true; current.liveView = .starting
        } else if monitorStart {
            guard experimentStarted, !experimentMonitorAttempted, !experimentStopAttempted else { throw GH7CameraError.unverified("F0仅允许普通Start确认后一次。") }
            experimentMonitorAttempted = true; experimentMonitorUncertain = true
        } else if monitorStop {
            guard experimentStopAttempted, !experimentMonitorStopAttempted, experimentMonitorStarted || experimentMonitorUncertain else { throw GH7CameraError.unverified("F1仅允许普通Stop尝试之后，且F0成功或不明确。") }
            experimentMonitorStopAttempted = true
        } else if frame {
            guard !experimentStopAttempted, !authorization.allowMonitorPair || experimentMonitorStarted else { throw GH7CameraError.unverified("F0未确认或已停止，不允许取帧。") }
            guard experimentStarted else { throw GH7CameraError.unverified("开始未确认，不能取帧。") }
            let limit = authorization.scope == .singleFrame ? 1 : 3_600
            guard experimentFrameCount < limit else { throw GH7CameraError.unverified("达到本次授权的取帧上限。") }
            experimentFrameCount += 1
        } else if stopping {
            guard !experimentStopAttempted else { throw GH7CameraError.unverified("普通Stop不重放。") }
            experimentStopAttempted = true
            guard experimentStarted || (experimentStartAttempted && authorization.allowStopAfterUncertainStart) else { throw GH7CameraError.unverified("开始未确认且未授权不确定状态清理。") }
            current.liveView = .stopping
        }
        defer {
            let monitorPending = authorization.allowMonitorPair && (experimentMonitorStarted || experimentMonitorUncertain)
            let vendorPending = authorization.allowVendorCleanup && (experimentVendorStarted || experimentVendorUncertain)
            let endIntent = vendorClose || monitorStop || (stopping && !monitorPending && !vendorPending)
            if endIntent, generation == sessionGeneration {
                usedExperimentIDs[authorization.id] = authorization.expiresAt
                experimentID = nil; activeExperimentExpiresAt = nil; experimentStarted = false
            }
        }
        do {
            let exchange = try await exchange(recipe, timeout: 10, experiment: authorization.id, preserveAcknowledgement: true)
            guard generation == sessionGeneration else { throw GH7CameraError.cancelled }
            if recipe == ControlledLiveViewSession.vendorSessionRecipe { experimentVendorStarted = true; experimentVendorUncertain = false }
            if starting { experimentStarted = true }
            if monitorStart { experimentMonitorStarted = true; experimentMonitorUncertain = false }
            if stopping { current.liveView = .stopped }
            return exchange
        } catch {
            if generation == sessionGeneration {
                current.liveView = .failed
                if starting, case .responseCode = error as? GH7CameraError { experimentStartExplicitlyRejected = true }
                if monitorStart, case .responseCode = error as? GH7CameraError { experimentMonitorUncertain = false }
                if recipe == ControlledLiveViewSession.vendorSessionRecipe,
                   case .responseCode(let code) = error as? GH7CameraError { experimentVendorUncertain = code == 0x201e }
                let vendorFailureMustEnd = recipe == ControlledLiveViewSession.vendorSessionRecipe && !(authorization.allowVendorCleanup && experimentVendorUncertain)
                if (starting && !authorization.allowStopAfterUncertainStart) || vendorFailureMustEnd {
                    usedExperimentIDs[authorization.id] = authorization.expiresAt
                    experimentID = nil; activeExperimentExpiresAt = nil
                }
            }
            if (error as? GH7CameraError) == .timeout || (error as? GH7CameraError) == .drainTimeout {
                throw LiveViewExperimentError.timeout
            }
            throw error
        }
    }

    public func markLiveViewImageDelivered(continuous: Bool) {
        guard current.connection.isRealConnection else { return }
        current.liveView = continuous ? .streaming : .frameCaptured
        current.observedAt = Date()
    }

    public func markLiveViewImageFailure() {
        if current.connection.isRealConnection { current.liveView = .failed }
    }

    private func require(_ feature: GH7Feature, opcode: UInt16) throws {
        guard current.connection.isRealConnection else { throw GH7CameraError.disconnected }
        guard let info = current.deviceInfo, policy.matches(info), policy.features.contains(feature) else {
            throw GH7CameraError.unverified("\(feature.title) 尚无对应 GH7 固件的实机验收记录；不会发送命令。")
        }
        guard info.operationsSupported.contains(opcode) || policy.acceptedVendorOpcodes.contains(opcode) else {
            throw GH7CameraError.unverified(String(format: "Opcode 0x%04X 未在标准能力表或该机型固件的已验收记录中确认。", opcode))
        }
    }

    private func execute(_ recipe: GH7CommandRecipe) async throws -> Data {
        try await exchange(recipe, timeout: 2).inData
    }

    private func exchange(_ recipe: GH7CommandRecipe, timeout: TimeInterval,
                          experiment: UUID? = nil, preserveAcknowledgement: Bool = false) async throws -> LiveViewExperimentExchange {
        guard current.connection.isRealConnection else { throw GH7CameraError.disconnected }
        guard experimentID == nil || experiment == experimentID else { throw GH7CameraError.busy }
        guard !commandInFlight else { throw GH7CameraError.busy }
        try Task.checkCancellation()
        commandInFlight = true; defer { commandInFlight = false }
        let generation = sessionGeneration; let transactionID = nextTransactionID
        guard nextTransactionID != UInt32.max else {
            throw GH7CameraError.unsupported("事务计数已耗尽；需要显式重新连接。")
        }
        nextTransactionID += 1
        let command = try PTPCodec.command(opcode: recipe.opcode, transactionID: transactionID, parameters: recipe.parameters)
        // Exactly one transport call per intent. No automatic retry of any command.
        let began = ProcessInfo.processInfo.systemUptime
        let reply = try await transport.send(command: command, outData: recipe.outData, timeout: timeout)
        if !preserveAcknowledgement { try Task.checkCancellation() }
        guard generation == sessionGeneration else { throw GH7CameraError.cancelled }
        let response: PTPResponse
        switch reply.correlation {
        case .wireTransaction:
            response = try PTPResponse.parse(reply.responseData, expectedTransactionID: transactionID)
        case .frameworkCallback(let callbackRequestID):
            guard callbackRequestID == transactionID else {
                throw GH7CameraError.transactionMismatch(expected: transactionID, received: callbackRequestID)
            }
            response = try PTPResponse.parse(reply.responseData)
        }
        current.lastPTPExchange = PTPExchangeObservation(opcode: recipe.opcode,
            requestTransactionID: transactionID, rawResponseTransactionID: response.transactionID,
            responseCode: response.code, correlation: reply.correlation, observedAt: Date())
        guard response.isSuccess else { throw GH7CameraError.responseCode(response.code) }
        if recipe.isReadOnly, reply.inData.isEmpty { throw GH7CameraError.malformed("读取命令成功响应但没有数据。") }
        return LiveViewExperimentExchange(commandData: command, outData: recipe.outData, inData: reply.inData,
            responseData: reply.responseData, requestTransactionID: transactionID,
            correlation: String(describing: reply.correlation),
            elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1000,
            origin: experimentEvidenceOrigin)
    }
}
