import Foundation

public enum LiveViewAuthorizationScope: String, Codable, Sendable { case singleFrame, continuous60 }
public enum LiveViewEvidenceOrigin: String, Codable, Sendable { case realCamera, synthetic }

/// Ephemeral experiment intent, deliberately separate from validated product policy.
/// Creating this value in application code does not establish human authorization;
/// the caller must obtain the human's explicit consent before constructing it.
public struct LiveViewAuthorization: Sendable {
    public let id: UUID
    public let scope: LiveViewAuthorizationScope
    public let expectedModel: String
    public let expectedFirmware: String?
    public let expectedSerialNumber: String?
    public let allowVendorSession: Bool
    public let allowStopAfterUncertainStart: Bool
    public let allowMonitorPair: Bool
    public let allowVendorCleanup: Bool
    public let humanAuthorizationNote: String
    public let expiresAt: Date
    public init(scope: LiveViewAuthorizationScope, expectedModel: String = "DC-GH7",
                expectedFirmware: String? = nil, expectedSerialNumber: String? = nil, allowVendorSession: Bool = false, allowStopAfterUncertainStart: Bool = false, allowMonitorPair: Bool = false, allowVendorCleanup: Bool = false,
                humanAuthorizationNote: String, now: Date = Date()) throws {
        guard !humanAuthorizationNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GH7CameraError.unverified("缺少明确的本次实机操作授权记录。")
        }
        guard !allowMonitorPair || (scope == .singleFrame && !allowVendorSession) else {
            throw GH7CameraError.unverified("监看单变量仅限单帧且禁止厂商会话。")
        }
        guard !allowVendorCleanup || (scope == .singleFrame && allowVendorSession && !allowMonitorPair) else {
            throw GH7CameraError.unverified("厂商清理仅限独立单帧vendor因素，不与monitor或连续混合。")
        }
        id = UUID(); self.scope = scope; self.expectedModel = expectedModel
        self.expectedFirmware = expectedFirmware; self.expectedSerialNumber = expectedSerialNumber; self.allowVendorSession = allowVendorSession
        self.allowStopAfterUncertainStart = allowStopAfterUncertainStart
        self.allowMonitorPair = allowMonitorPair
        self.allowVendorCleanup = allowVendorCleanup
        self.humanAuthorizationNote = humanAuthorizationNote; expiresAt = now.addingTimeInterval(300)
    }
    public func validate(recipe: GH7CommandRecipe, info: CameraDeviceInfo) throws {
        guard Date() <= expiresAt, info.isGH7, info.model == expectedModel,
              (expectedFirmware == nil || expectedFirmware == info.deviceVersion),
              expectedSerialNumber == nil || expectedSerialNumber == info.serialNumber else {
            throw GH7CameraError.unverified("实验授权已过期或设备身份不匹配。")
        }
        let allowed = recipe == GH7CommandRecipes.liveViewFrame ||
            recipe == GH7CommandRecipes.liveView(start: true) ||
            recipe == GH7CommandRecipes.liveView(start: false) ||
            (allowVendorSession && recipe == ControlledLiveViewSession.vendorSessionRecipe) ||
            (allowVendorCleanup && recipe == ControlledLiveViewSession.vendorCloseRecipe) ||
            (allowMonitorPair && (recipe == ControlledLiveViewSession.monitorStartRecipe || recipe == ControlledLiveViewSession.monitorStopRecipe))
        guard allowed else { throw GH7CameraError.unverified("此实验只允许已确认的取景命令；不扫描或写入配置。") }
    }
}

public struct LiveViewExperimentExchange: Equatable, Codable, Sendable {
    public let commandData: Data
    public let outData: Data?
    public let inData: Data
    public let responseData: Data
    public let requestTransactionID: UInt32
    public let correlation: String
    public let elapsedMilliseconds: Double
    public let observedAt: Date
    public let origin: LiveViewEvidenceOrigin
    public init(commandData: Data, outData: Data? = nil, inData: Data,
                responseData: Data, requestTransactionID: UInt32, correlation: String,
                elapsedMilliseconds: Double, observedAt: Date = Date(), origin: LiveViewEvidenceOrigin) {
        self.commandData = commandData; self.outData = outData; self.inData = inData
        self.responseData = responseData; self.requestTransactionID = requestTransactionID
        self.correlation = correlation; self.elapsedMilliseconds = elapsedMilliseconds
        self.observedAt = observedAt; self.origin = origin
    }
}

/// Backend owns the existing serial transport lane, immutable callback ownership,
/// device/session generation checks, timeout and PTP response validation.
public protocol LiveViewExperimentBackend: Sendable {
    var transportKind: CameraTransportKind { get }
    func liveViewSessionBinding() async -> String
    func readDeviceInfo() async throws -> CameraDeviceInfo
    func submitLiveView(_ recipe: GH7CommandRecipe,
                        authorization: LiveViewAuthorization) async throws -> LiveViewExperimentExchange
}
public extension LiveViewExperimentBackend {
    func liveViewSessionBinding() async -> String { "UNKNOWN" }
}

public struct LiveViewDecodedImage: Equatable, Codable, Sendable {
    public let encodedImageData: Data
    public let width: Int
    public let height: Int
    /// Digest of decoded pixel bytes, not a digest of the changing transport header.
    public let pixelDigest: String
    public let decodeMilliseconds: Double
    public let residentMemoryBytes: UInt64?
    public let receivedAt: Date?
    public let fetchMilliseconds: Double?
    public init(encodedImageData: Data, width: Int, height: Int, pixelDigest: String, decodeMilliseconds: Double,
                residentMemoryBytes: UInt64? = nil, receivedAt: Date? = nil, fetchMilliseconds: Double? = nil) {
        self.encodedImageData = encodedImageData; self.width = width; self.height = height
        self.pixelDigest = pixelDigest; self.decodeMilliseconds = decodeMilliseconds
        self.residentMemoryBytes = residentMemoryBytes; self.receivedAt = receivedAt
        self.fetchMilliseconds = fetchMilliseconds
    }
}
public protocol LiveViewImageDecoding: Sendable {
    func decode(_ frame: LiveViewFrame) async throws -> LiveViewDecodedImage
}

public enum LiveViewFailureLayer: String, Codable, Sendable {
    case authorization, deviceIdentity, vendorInitialization, startCommand, frameCommand
    case imageParsing, noImagePayload, imageDecoding, cancelled, stopCommand, monitorStartCommand, monitorStopCommand, vendorCloseCommand
}
public enum LiveViewStage: String, Codable, Sendable {
    case deviceIdentity, vendorInitialization, start, frameRequest, parse, decode, delivery, stop, monitorStart, monitorStop, vendorClose
}
public enum LiveViewStageOutcome: String, Codable, Sendable { case completed, failed, skipped }
public struct LiveViewStageRecord: Equatable, Codable, Sendable {
    public let stage: LiveViewStage
    public let outcome: LiveViewStageOutcome
    public let at: Date
    public let detail: String
}
public struct LiveViewMetrics: Equatable, Codable, Sendable {
    public fileprivate(set) var requestedFrames = 0
    public fileprivate(set) var completedFrameReplies = 0
    public fileprivate(set) var decodedFrames = 0
    public fileprivate(set) var emptyImagePayloads = 0
    public fileprivate(set) var timeoutCount = 0
    public fileprivate(set) var droppedFrames = 0
    public fileprivate(set) var uniquePixelDigests = 0
    public fileprivate(set) var elapsedSeconds: Double = 0
    public fileprivate(set) var runElapsedSeconds: Double = 0
    public fileprivate(set) var framesPerSecond: Double = 0
    public fileprivate(set) var averageFetchMilliseconds: Double = 0
    public fileprivate(set) var maxFetchMilliseconds: Double = 0
    public fileprivate(set) var maxDecodeMilliseconds: Double = 0
    public fileprivate(set) var maxDeliveryMilliseconds: Double = 0
    public fileprivate(set) var peakResidentMemoryBytes: UInt64?
    /// At most one encoded/decode candidate in flight. Reports retain first + latest payloads.
    public fileprivate(set) var maximumQueuedFrames = 1
}
public struct LiveViewFirstFrameReceipt: Equatable, Codable, Sendable {
    public let experimentID: UUID
    public let model: String
    public let firmware: String
    public let serialNumber: String
    public let pixelDigest: String
    public let humanSceneConfirmation: String
    public let confirmedAt: Date
    public let sessionBinding: String?
}

public struct LiveViewExperimentTiming: Codable, Sendable {
    public fileprivate(set) var nominalWaitMilliseconds: Double = 200
    public fileprivate(set) var ordinaryStartAcknowledgedUptime: Double?
    public fileprivate(set) var monitorStartAcknowledgedUptime: Double?
    public fileprivate(set) var frameRequestedUptime: Double?
    public fileprivate(set) var remainingWaitMilliseconds: Double?
    public fileprivate(set) var startAckToFrameRequestMilliseconds: Double?
}

public struct LiveViewExperimentReport: Codable, Sendable {
    public let experimentID: UUID
    public let scope: LiveViewAuthorizationScope
    public fileprivate(set) var monitorPair: Bool?
    public fileprivate(set) var timing: LiveViewExperimentTiming?
    public fileprivate(set) var vendorSession: Bool?
    public fileprivate(set) var vendorOpenResponseParameters: [UInt32]?
    public fileprivate(set) var vendorCloseFailureMessage: String?
    public fileprivate(set) var monitorStopFailureMessage: String?
    public fileprivate(set) var model: String?
    public fileprivate(set) var firmware: String?
    public fileprivate(set) var serialNumber: String?
    public fileprivate(set) var sessionBinding: String?
    public fileprivate(set) var origin: LiveViewEvidenceOrigin?
    public fileprivate(set) var stages: [LiveViewStageRecord] = []
    public fileprivate(set) var failureLayer: LiveViewFailureLayer?
    public fileprivate(set) var failureMessage: String?
    public fileprivate(set) var stopFailureMessage: String?
    public fileprivate(set) var metrics = LiveViewMetrics()
    public fileprivate(set) var firstDecodedImage: LiveViewDecodedImage?
    public fileprivate(set) var lastParseDiagnostics: LiveViewParseDiagnostics?
    /// Bounded: start/init/stop and first + latest 9706 only, never an unbounded raw frame queue.
    public fileprivate(set) var exchanges: [LiveViewExperimentExchange] = []
    public var decodedFirstFrame: Bool { firstDecodedImage != nil }
    public var continuousDurationReached: Bool {
        scope == .continuous60 && failureLayer == nil && metrics.elapsedSeconds >= 60 &&
            metrics.decodedFrames > 1 && metrics.uniquePixelDigests > 1 && origin == .realCamera
    }
    /// Does not automatically claim hardware acceptance. Human scene recognition is separate.
    public func confirmFirstFrameScene(humanNote: String) throws -> LiveViewFirstFrameReceipt {
        guard scope == .singleFrame, origin == .realCamera, failureLayer == nil,
              let image = firstDecodedImage, let model, let firmware, let serialNumber, let sessionBinding,
              !humanNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GH7CameraError.unverified("需要真实首帧、正常停止和人工可辨认画面确认，才能进入连续实验。")
        }
        return LiveViewFirstFrameReceipt(experimentID: experimentID, model: model, firmware: firmware,
            serialNumber: serialNumber, pixelDigest: image.pixelDigest,
            humanSceneConfirmation: humanNote, confirmedAt: Date(), sessionBinding: sessionBinding)
    }
}

public enum LiveViewExperimentError: Error, Sendable {
    case timeout, rejectedResponse(UInt16)
}

/// One explicit human intent per run. No non-idempotent replay or hidden handshake.
public actor ControlledLiveViewSession {
    public nonisolated static let vendorSessionRecipe = GH7CommandRecipe(
        opcode: 0x9102, parameters: [0x10001], isReadOnly: false)
    public nonisolated static let vendorCloseRecipe = GH7CommandRecipe(opcode: 0x9103, isReadOnly: false)
    public nonisolated static let monitorStartRecipe = GH7CommandRecipe(opcode: 0x9705, parameters: [0x800500f0], isReadOnly: false)
    public nonisolated static let monitorStopRecipe = GH7CommandRecipe(opcode: 0x9705, parameters: [0x800500f1], isReadOnly: false)
    private let backend: any LiveViewExperimentBackend
    private let decoder: any LiveViewImageDecoding
    private var running = false
    private var stopRequested = false
    private var consumedPermits: [UUID: Date] = [:]
    public init(backend: any LiveViewExperimentBackend, decoder: any LiveViewImageDecoding) {
        self.backend = backend; self.decoder = decoder
    }
    public func requestStop() { stopRequested = true }

    public func run(authorization: LiveViewAuthorization, continuousReceipt: LiveViewFirstFrameReceipt? = nil,
                    onFrame: @Sendable (LiveViewDecodedImage) async -> Void = { _ in }) async -> LiveViewExperimentReport {
        var report = LiveViewExperimentReport(experimentID: authorization.id, scope: authorization.scope)
        report.monitorPair = authorization.allowMonitorPair
        report.vendorSession = authorization.allowVendorSession
        report.timing = LiveViewExperimentTiming()
        guard !running, Date() <= authorization.expiresAt, consumedPermits[authorization.id] == nil,
              backend.transportKind == .usb else {
            report.failureLayer = .authorization
            report.failureMessage = "实验忙碌、授权已消费/过期，或当前不是 USB 受控路径。"
            return report
        }
        consumedPermits = consumedPermits.filter { $0.value >= Date() }
        consumedPermits[authorization.id] = authorization.expiresAt
        running = true; stopRequested = false
        defer { running = false }
        let runStart = ProcessInfo.processInfo.systemUptime
        var failureLayer = LiveViewFailureLayer.deviceIdentity
        var currentStage = LiveViewStage.deviceIdentity
        var startAcknowledged = false
        var startAttempted = false
        var startExplicitlyRejected = false
        var monitorAttempted = false
        var monitorAcknowledged = false
        var monitorExplicitlyRejected = false
        var vendorAttempted = false
        var vendorAcknowledged = false
        var vendorExplicitlyRejected = false
        var pixelDigests = Set<String>()
        var fetchTotal: Double = 0
        var previewStart: Double?
        var info: CameraDeviceInfo?
        func record(_ stage: LiveViewStage, _ outcome: LiveViewStageOutcome, _ detail: String) {
            // Keep the first occurrence of each phase/outcome; repeated frames live in metrics.
            // Cleanup remains observable even after thousands of completed frames.
            if !report.stages.contains(where: { $0.stage == stage && $0.outcome == outcome }) {
                report.stages.append(LiveViewStageRecord(stage: stage, outcome: outcome, at: Date(), detail: detail))
            }
        }
        func capture(_ exchange: LiveViewExperimentExchange, frame: Bool = false) {
            if report.origin == nil { report.origin = exchange.origin }
            if report.origin != exchange.origin { report.origin = .synthetic }
            if frame, report.metrics.requestedFrames > 2,
               let index = report.exchanges.lastIndex(where: { (try? PTPCodec.uint16($0.commandData, at: 6)) == 0x9706 }) {
                report.exchanges[index] = exchange
            } else { report.exchanges.append(exchange) }
        }
        do {
            try Task.checkCancellation()
            let identity = try await backend.readDeviceInfo(); info = identity
            report.model = identity.model; report.firmware = identity.deviceVersion; report.serialNumber = identity.serialNumber
            let binding = await backend.liveViewSessionBinding()
            if binding != "UNKNOWN", !binding.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                report.sessionBinding = binding
            }
            try authorization.validate(recipe: GH7CommandRecipes.liveViewFrame, info: identity)
            if authorization.scope == .continuous60 {
                failureLayer = .authorization
                guard let receipt = continuousReceipt, receipt.model == identity.model,
                      receipt.firmware == identity.deviceVersion, receipt.serialNumber == identity.serialNumber,
                      let currentBinding = report.sessionBinding, receipt.sessionBinding == currentBinding,
                      !receipt.humanSceneConfirmation.isEmpty, receipt.confirmedAt <= Date() else {
                    throw GH7CameraError.unverified("连续实验缺少对应设备的已解码真实首帧与人工画面确认。")
                }
            }
            record(.deviceIdentity, .completed, "\(identity.model) / \(identity.deviceVersion)；只允许 GH7。")
            if authorization.allowVendorSession {
                currentStage = .vendorInitialization; failureLayer = .vendorInitialization
                try await checkBinding(report.sessionBinding)
                vendorAttempted = true
                let exchange = try await backend.submitLiveView(Self.vendorSessionRecipe, authorization: authorization)
                capture(exchange); try Self.checkResponse(exchange); vendorAcknowledged = true
                report.vendorOpenResponseParameters = try PTPResponse.parse(exchange.responseData).parameters
                record(.vendorInitialization, .completed, "仅发送明确授权的 9102/10001 一次；必要性仍待实机证据。")
            } else { record(.vendorInitialization, .skipped, "未授权可选厂商会话；不猜初始化或写配置。") }
            try checkStop()
            currentStage = .start; failureLayer = .startCommand
            try await checkBinding(report.sessionBinding)
            startAttempted = true
            let start = try await backend.submitLiveView(GH7CommandRecipes.liveView(start: true), authorization: authorization)
            capture(start); try Self.checkResponse(start); startAcknowledged = true
            let startAckTime = ProcessInfo.processInfo.systemUptime
            report.timing?.ordinaryStartAcknowledgedUptime = startAckTime
            record(.start, .completed, "9412 开始响应 2001；静态 Mac worker 随后等待 200ms，不保证 GH7 已就绪。")
            try checkStop()
            if authorization.allowMonitorPair {
                currentStage = .monitorStart; failureLayer = .monitorStartCommand
                try await checkBinding(report.sessionBinding)
                monitorAttempted = true
                let monitor = try await backend.submitLiveView(Self.monitorStartRecipe, authorization: authorization)
                capture(monitor); try Self.checkResponse(monitor); monitorAcknowledged = true
                report.timing?.monitorStartAcknowledgedUptime = ProcessInfo.processInfo.systemUptime
                record(.monitorStart, .completed, "9705/800500F0 一次返回2001；仅此单变量，不发送9102。")
            }
            let remainingWait = max(0, 0.2 - (ProcessInfo.processInfo.systemUptime - startAckTime))
            report.timing?.remainingWaitMilliseconds = remainingWait * 1000
            if remainingWait > 0 { try await Task.sleep(nanoseconds: UInt64(remainingWait * 1_000_000_000)) }
            try checkStop()
            repeat {
                try checkStop()
                if authorization.scope == .continuous60,
                   let previewStart, ProcessInfo.processInfo.systemUptime - previewStart >= 60 { break }
                currentStage = .frameRequest; failureLayer = .frameCommand
                try await checkBinding(report.sessionBinding)
                if report.timing?.frameRequestedUptime == nil {
                    let now = ProcessInfo.processInfo.systemUptime
                    report.timing?.frameRequestedUptime = now
                    report.timing?.startAckToFrameRequestMilliseconds = (now - startAckTime) * 1000
                }
                report.metrics.requestedFrames += 1
                let exchange = try await backend.submitLiveView(GH7CommandRecipes.liveViewFrame, authorization: authorization)
                capture(exchange, frame: true); try Self.checkResponse(exchange)
                report.metrics.completedFrameReplies += 1
                fetchTotal += exchange.elapsedMilliseconds
                report.metrics.maxFetchMilliseconds = max(report.metrics.maxFetchMilliseconds, exchange.elapsedMilliseconds)
                record(.frameRequest, .completed, "9706 \(exchange.inData.count)B；PTP 成功不等于图像成功。")
                try checkStop()
                currentStage = .parse; failureLayer = .imageParsing
                let parsed = LiveViewFrameParser.inspect(exchange.inData, receivedAt: exchange.observedAt)
                report.lastParseDiagnostics = parsed.diagnostics
                guard let frame = parsed.frame else {
                    if parsed.diagnostics.status == .metadataOnly {
                        failureLayer = .noImagePayload; report.metrics.emptyImagePayloads += 1
                    }
                    throw GH7CameraError.malformed(parsed.diagnostics.failureReason?.rawValue ?? "unknown_image_boundary")
                }
                record(.parse, .completed, "唯一有界图像切片 \(frame.sourceOffset)+\(frame.imageData.count)；编码候选 \(frame.encoding.rawValue)。")
                currentStage = .decode; failureLayer = .imageDecoding
                let decoded = try await decoder.decode(frame)
                guard decoded.width > 0, decoded.height > 0, !decoded.pixelDigest.isEmpty,
                      decoded.encodedImageData == frame.imageData else {
                    throw GH7CameraError.malformed("平台解码结果不完整或来源切片不一致。")
                }
                let image = LiveViewDecodedImage(encodedImageData: decoded.encodedImageData,
                    width: decoded.width, height: decoded.height, pixelDigest: decoded.pixelDigest,
                    decodeMilliseconds: decoded.decodeMilliseconds, residentMemoryBytes: decoded.residentMemoryBytes,
                    receivedAt: exchange.observedAt, fetchMilliseconds: exchange.elapsedMilliseconds)
                if let memory = image.residentMemoryBytes {
                    report.metrics.peakResidentMemoryBytes = max(report.metrics.peakResidentMemoryBytes ?? 0, memory)
                }
                try await checkBinding(report.sessionBinding)
                try checkStop()
                report.metrics.decodedFrames += 1
                // A capped digest set measures observed content change without growing by runtime.
                if pixelDigests.count < 128 { pixelDigests.insert(image.pixelDigest) }
                report.metrics.uniquePixelDigests = pixelDigests.count
                report.metrics.maxDecodeMilliseconds = max(report.metrics.maxDecodeMilliseconds, image.decodeMilliseconds)
                if report.firstDecodedImage == nil { report.firstDecodedImage = image }
                record(.decode, .completed, "平台解码 \(image.width)×\(image.height)；仍须人工确认画面。")
                currentStage = .delivery
                let deliveredAt = ProcessInfo.processInfo.systemUptime
                await onFrame(image) // Awaited delivery = backpressure; no unbounded frame buffering.
                if authorization.scope == .continuous60, previewStart == nil {
                    previewStart = ProcessInfo.processInfo.systemUptime
                }
                report.metrics.maxDeliveryMilliseconds = max(report.metrics.maxDeliveryMilliseconds,
                    (ProcessInfo.processInfo.systemUptime - deliveredAt) * 1000)
                record(.delivery, .completed, "交给现有取景 UI；不自动宣布 GH7 功能已验收。")
                try checkStop()
                if authorization.scope == .singleFrame { break }
                // Hard duration and frame-count limits; the camera never receives concurrent PTP.
                if let previewStart, ProcessInfo.processInfo.systemUptime - previewStart >= 60 { break }
                guard report.metrics.requestedFrames < 3_600 else {
                    throw GH7CameraError.unsupported("已到有界帧数上限；需要新的明确实验意图。")
                }
                try await Task.sleep(nanoseconds: 16_000_000)
            } while true
        } catch {
            if failureLayer == .startCommand {
                if case .responseCode = error as? GH7CameraError { startExplicitlyRejected = true }
                if case .rejectedResponse = error as? LiveViewExperimentError { startExplicitlyRejected = true }
            }
            if failureLayer == .vendorInitialization {
                if case .responseCode(let code) = error as? GH7CameraError { vendorExplicitlyRejected = code != 0x201e }
                if case .rejectedResponse(let code) = error as? LiveViewExperimentError { vendorExplicitlyRejected = code != 0x201e }
            }
            if failureLayer == .monitorStartCommand {
                if case .responseCode = error as? GH7CameraError { monitorExplicitlyRejected = true }
                if case .rejectedResponse = error as? LiveViewExperimentError { monitorExplicitlyRejected = true }
            }
            report.failureLayer = (error is CancellationError || (error as? GH7CameraError) == .cancelled) ? .cancelled : failureLayer
            report.failureMessage = String(describing: error)
            if Self.isTimeout(error) { report.metrics.timeoutCount += 1 }
            record(currentStage, .failed, report.failureMessage!)
        }
        if let previewStart {
            report.metrics.elapsedSeconds = ProcessInfo.processInfo.systemUptime - previewStart
            report.metrics.framesPerSecond = Double(max(0, report.metrics.decodedFrames - 1)) / max(0.001, report.metrics.elapsedSeconds)
        }
        if report.metrics.completedFrameReplies > 0 {
            report.metrics.averageFetchMilliseconds = fetchTotal / Double(report.metrics.completedFrameReplies)
        }
        // Cancellation must not suppress one cleanup intent after an acknowledged start.
        // A separate task is deliberately limited to Stop, never replay or restart.
        if (startAcknowledged || (startAttempted && (!startExplicitlyRejected || authorization.allowMonitorPair) && authorization.allowStopAfterUncertainStart)), let info {
            do {
                try authorization.validate(recipe: GH7CommandRecipes.liveView(start: false), info: info)
                try await checkBinding(report.sessionBinding)
                let backend = self.backend
                let cleanup = Task.detached {
                    try await backend.submitLiveView(GH7CommandRecipes.liveView(start: false), authorization: authorization)
                }
                let stop = try await cleanup.value
                capture(stop); try Self.checkResponse(stop)
                record(.stop, .completed, startAcknowledged ? "9412 停止一次；未重发。" : "用户明确授权启动不确定时清理：9412停止一次，未取帧、未重发开始。")
            } catch {
                report.stopFailureMessage = String(describing: error)
                if report.failureLayer == nil { report.failureLayer = .stopCommand; report.failureMessage = report.stopFailureMessage }
                if Self.isTimeout(error) { report.metrics.timeoutCount += 1 }
                record(.stop, .failed, "停止结果不确定；不自动重试：\(error)")
            }
        } else { record(.stop, .skipped, "开始未获成功确认；不猜状态、不自动重发。") }
        // Independent cleanup: ordinary Stop failure must not suppress authorized F1.
        if authorization.allowMonitorPair, (monitorAcknowledged || (monitorAttempted && !monitorExplicitlyRejected)), let info {
            do {
                try authorization.validate(recipe: Self.monitorStopRecipe, info: info)
                try await checkBinding(report.sessionBinding)
                let backend = self.backend
                let cleanup = Task.detached { try await backend.submitLiveView(Self.monitorStopRecipe, authorization: authorization) }
                let stopped = try await cleanup.value
                capture(stopped); try Self.checkResponse(stopped)
                record(.monitorStop, .completed, "9705/800500F1 独立清理一次；SDK真实排空才发送，不重发普通Stop。")
            } catch {
                report.monitorStopFailureMessage = String(describing: error)
                if report.failureLayer == nil { report.failureLayer = .monitorStopCommand; report.failureMessage = report.monitorStopFailureMessage }
                if Self.isTimeout(error) { report.metrics.timeoutCount += 1 }
                record(.monitorStop, .failed, "F1清理未确认；不重试：\(error)")
            }
        } else if authorization.allowMonitorPair {
            record(.monitorStop, .skipped, "F0未尝试或明确被拒，不猜测监看已启动。")
        }
        if authorization.allowVendorCleanup, (vendorAcknowledged || (vendorAttempted && !vendorExplicitlyRejected)), let info {
            do {
                try authorization.validate(recipe: Self.vendorCloseRecipe, info: info)
                try await checkBinding(report.sessionBinding)
                let backend = self.backend
                let cleanup = Task.detached { try await backend.submitLiveView(Self.vendorCloseRecipe, authorization: authorization) }
                let closed = try await cleanup.value
                capture(closed); try Self.checkResponse(closed)
                record(.vendorClose, .completed, "9103无参数独立清理一次；真实物理队列排空才发送，不重试。")
            } catch {
                report.vendorCloseFailureMessage = String(describing: error)
                if report.failureLayer == nil { report.failureLayer = .vendorCloseCommand; report.failureMessage = report.vendorCloseFailureMessage }
                if Self.isTimeout(error) { report.metrics.timeoutCount += 1 }
                record(.vendorClose, .failed, "厂商关闭结果不确定；不重发：\(error)")
            }
        } else if authorization.allowVendorCleanup {
            record(.vendorClose, .skipped, "厂商Open未尝试或明确拒绝，不猜测已打开。")
        }
        report.metrics.runElapsedSeconds = ProcessInfo.processInfo.systemUptime - runStart
        return report
    }

    private func checkStop() throws {
        try Task.checkCancellation()
        if stopRequested { throw GH7CameraError.cancelled }
    }
    private func checkBinding(_ expected: String?) async throws {
        guard let expected else { return }
        guard await backend.liveViewSessionBinding() == expected else { throw GH7CameraError.cancelled }
    }
    private static func checkResponse(_ exchange: LiveViewExperimentExchange) throws {
        let response = try PTPResponse.parse(exchange.responseData)
        guard response.isSuccess else { throw LiveViewExperimentError.rejectedResponse(response.code) }
    }
    private static func isTimeout(_ error: Error) -> Bool {
        if let error = error as? LiveViewExperimentError, case .timeout = error { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut
    }
}
