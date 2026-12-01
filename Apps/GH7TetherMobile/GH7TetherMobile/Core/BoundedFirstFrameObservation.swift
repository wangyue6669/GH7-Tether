import Foundation

/// Experimental limits, not camera protocol constants. No vendor/monitor/quality lane.
public struct FirstFrameObservationPolicy: Codable, Equatable, Sendable {
    public let maximumRequests: Int
    public let observationSeconds: Double
    public let initialWaitSeconds: Double
    public let retryWaitSeconds: Double
    public let minimumSubmissionBudgetSeconds: Double
    public init(maximumRequests: Int = 8, observationSeconds: Double = 3,
                initialWaitSeconds: Double = 0.2, retryWaitSeconds: Double = 0.1,
                minimumSubmissionBudgetSeconds: Double = 0.4) throws {
        guard (1...8).contains(maximumRequests), observationSeconds.isFinite, observationSeconds > 0, observationSeconds <= 3,
              initialWaitSeconds == 0.2, retryWaitSeconds.isFinite, retryWaitSeconds >= 0.1,
              minimumSubmissionBudgetSeconds.isFinite, minimumSubmissionBudgetSeconds >= 0.4,
              minimumSubmissionBudgetSeconds < observationSeconds else { throw GH7CameraError.unverified("首帧观察配置超出待审批上限。") }
        self.maximumRequests = maximumRequests; self.observationSeconds = observationSeconds
        self.initialWaitSeconds = initialWaitSeconds; self.retryWaitSeconds = retryWaitSeconds
        self.minimumSubmissionBudgetSeconds = minimumSubmissionBudgetSeconds
    }
    public func validate() throws {
        _ = try Self(maximumRequests: maximumRequests, observationSeconds: observationSeconds,
            initialWaitSeconds: initialWaitSeconds, retryWaitSeconds: retryWaitSeconds,
            minimumSubmissionBudgetSeconds: minimumSubmissionBudgetSeconds)
    }
}
public struct FirstFrameObservationAuthorization: Sendable {
    public let id: UUID
    public let expectedModel: String
    public let expectedFirmware: String
    public let expectedSerialNumber: String
    public let humanAuthorizationNote: String
    public let expiresAt: Date
    public let policy: FirstFrameObservationPolicy
    public init(id: UUID = UUID(), expectedModel: String = "DC-GH7", expectedFirmware: String,
                expectedSerialNumber: String, humanAuthorizationNote: String, expiresAt: Date,
                policy: FirstFrameObservationPolicy) throws {
        guard !humanAuthorizationNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !expectedFirmware.isEmpty, !expectedSerialNumber.isEmpty, expiresAt > Date(),
              expiresAt.timeIntervalSinceNow <= 300 else { throw GH7CameraError.unverified("缺少本次独立、未过期的人类批准。") }
        try policy.validate(); self.id = id; self.expectedModel = expectedModel; self.expectedFirmware = expectedFirmware
        self.expectedSerialNumber = expectedSerialNumber; self.humanAuthorizationNote = humanAuthorizationNote
        self.expiresAt = expiresAt; self.policy = policy
    }
    public func validate(_ info: CameraDeviceInfo) throws {
        guard Date() <= expiresAt, info.isGH7, info.model == expectedModel,
              info.deviceVersion == expectedFirmware, info.serialNumber == expectedSerialNumber else {
            throw GH7CameraError.unverified("首帧观察授权已过期或相机身份不匹配。")
        }
    }
}
public struct FirstFrameObservationApprovalFile: Codable, Sendable {
    public let id: UUID
    public let status: String
    public let expectedPhoneProductType: String
    public let expectedOSVersion: String
    public let expectedModel: String
    public let expectedFirmware: String
    public let expectedSerialNumber: String
    public let humanAuthorizationNote: String
    public let expiresAt: Date
    public let policy: FirstFrameObservationPolicy
    public func authorization() throws -> FirstFrameObservationAuthorization {
        guard status == "HUMAN_APPROVED" else { throw GH7CameraError.unverified("此配置尚未独立批准，不能访问相机。") }
        return try FirstFrameObservationAuthorization(id: id, expectedModel: expectedModel, expectedFirmware: expectedFirmware,
            expectedSerialNumber: expectedSerialNumber, humanAuthorizationNote: humanAuthorizationNote,
            expiresAt: expiresAt, policy: policy)
    }
}
public protocol FirstFrameObservationTransport: PTPTransport {
    func observationSessionBinding() async -> String
    func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                         responseDeadlineUptime: Double?) async throws -> PTPTransportReply
}
public extension FirstFrameObservationTransport {
    func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                         responseDeadlineUptime: Double?) async throws -> PTPTransportReply {
        try await send(command: command, outData: nil, timeout: timeout)
    }
}
public enum FirstFrameObservationError: Error, Sendable { case windowClosed }
public protocol FirstFrameObservationClock: Sendable {
    func now() async -> Double
    func sleep(seconds: Double) async throws
}
public struct SystemFirstFrameObservationClock: FirstFrameObservationClock {
    public init() {}
    public func now() async -> Double { ProcessInfo.processInfo.systemUptime }
    public func sleep(seconds: Double) async throws { if seconds > 0 { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } }
}
public enum FirstFrameStep: String, Codable, Sendable {
    case identity, start, frame, stop
    var recipe: GH7CommandRecipe {
        switch self { case .identity: return GH7CommandRecipes.deviceInfo
        case .start: return GH7CommandRecipes.liveView(start: true)
        case .frame: return GH7CommandRecipes.liveViewFrame
        case .stop: return GH7CommandRecipes.liveView(start: false) }
    }
}
/// Logical serial lease plus the platform adapter's actual SDK-flight lease.
/// Raw negative PTP replies remain available for classified, read-only observation.
public actor FirstFrameObservationLane {
    private let transport: any FirstFrameObservationTransport
    private let origin: LiveViewEvidenceOrigin
    private let clock: any FirstFrameObservationClock
    private var responseDeadline: Double?
    private var flight = false
    private var binding: String?
    private var permitID: UUID?
    private var identityAttempted = false
    private var identityConfirmed = false
    private var startAttempted = false
    private var startConfirmed = false
    private var startRejected = false
    private var stopAttempted = false
    private var frames = 0
    private var nextID: UInt32 = 1
    private var verifiedIdentity: LiveViewExperimentExchange?
    public init(transport: any FirstFrameObservationTransport, origin: LiveViewEvidenceOrigin = .synthetic,
                clock: any FirstFrameObservationClock = SystemFirstFrameObservationClock()) {
        self.transport = transport; self.origin = origin; self.clock = clock
    }
    public func exchange(_ step: FirstFrameStep, authorization: FirstFrameObservationAuthorization,
                         timeout: TimeInterval) async throws -> LiveViewExperimentExchange {
        guard !flight, transport.kind == .usb, Date() <= authorization.expiresAt,
              timeout.isFinite, timeout > 0, timeout <= 10 else { throw GH7CameraError.unverified("观察请求忙碌、过期或超出范围。") }
        try Task.checkCancellation()
        flight = true; defer { flight = false }
        let currentBinding = await transport.observationSessionBinding()
        guard currentBinding != "UNKNOWN", !currentBinding.isEmpty else { throw GH7CameraError.disconnected }
        if permitID == nil { guard step == .identity else { throw GH7CameraError.unverified("必须先只读确认身份。") }; permitID = authorization.id; binding = currentBinding }
        guard permitID == authorization.id, binding == currentBinding else { throw GH7CameraError.cancelled }
        switch step {
        case .identity: guard !identityAttempted else { throw GH7CameraError.unverified("DeviceInfo不重放。") }; identityAttempted = true
        case .start: guard identityConfirmed, !startAttempted else { throw GH7CameraError.unverified("Start不重放或身份未确认。") }; startAttempted = true
        case .frame: guard startConfirmed, !stopAttempted, frames < authorization.policy.maximumRequests else { throw GH7CameraError.unverified("取帧未获准或已到次数上限。") }; frames += 1
        case .stop: guard startAttempted, !startRejected, !stopAttempted else { throw GH7CameraError.unverified("不猜测已拒绝的Start，也不重发Stop。") }; stopAttempted = true
        }
        var latestSubmission: Double?
        if step == .frame, let deadline = responseDeadline {
            latestSubmission = deadline - authorization.policy.minimumSubmissionBudgetSeconds
            guard await clock.now() <= latestSubmission! else { throw FirstFrameObservationError.windowClosed }
        }
        let tid = nextID; guard tid < UInt32.max else { throw GH7CameraError.unverified("事务计数耗尽。") }; nextID += 1
        let command = try PTPCodec.command(opcode: step.recipe.opcode, transactionID: tid, parameters: step.recipe.parameters)
        let began = ProcessInfo.processInfo.systemUptime
        // Exactly one call. A thrown timeout never authorizes another frame request.
        let reply = try await transport.sendObservation(command: command, timeout: timeout,
            latestSubmissionUptime: latestSubmission, responseDeadlineUptime: step == .frame ? responseDeadline : nil)
        guard await transport.observationSessionBinding() == binding else { throw GH7CameraError.cancelled }
        let response: PTPResponse
        switch reply.correlation {
        case .wireTransaction: response = try PTPResponse.parse(reply.responseData, expectedTransactionID: tid)
        case .frameworkCallback(let requestID):
            guard requestID == tid else { throw GH7CameraError.transactionMismatch(expected: tid, received: requestID) }
            response = try PTPResponse.parse(reply.responseData)
        }
        if step == .identity, response.isSuccess {
            let info = try CameraDeviceInfo.parse(reply.inData); try authorization.validate(info); identityConfirmed = true
        }
        if step == .start {
            startConfirmed = response.isSuccess; startRejected = !response.isSuccess
            if response.isSuccess { responseDeadline = await clock.now() + authorization.policy.observationSeconds }
        }
        let exchange = LiveViewExperimentExchange(commandData: command, inData: reply.inData, responseData: reply.responseData,
            requestTransactionID: tid, correlation: String(describing: reply.correlation),
            elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1000, origin: origin)
        if step == .identity, identityConfirmed { verifiedIdentity = exchange }
        return exchange
    }
    /// Reuses only this lane's actual verified response in its still-open session.
    /// Host-side approval can arrive after identity without reopening or another 1001.
    public func confirmedIdentity(authorization: FirstFrameObservationAuthorization) async throws -> LiveViewExperimentExchange {
        guard !flight, identityConfirmed, !startAttempted, permitID == authorization.id,
              let verifiedIdentity, await transport.observationSessionBinding() == binding else {
            throw GH7CameraError.unverified("没有同一会话已核验的DeviceInfo，禁止跳过身份请求。")
        }
        try authorization.validate(CameraDeviceInfo.parse(verifiedIdentity.inData))
        return verifiedIdentity
    }
}
public enum FirstFrameAttemptOutcome: String, Codable, Sendable {
    case busy, noImagePayload, decodedImage, unexpectedResponse, invalidData, decodeFailed, systemError, lateReply
}
public enum FirstFrameObservationEnd: String, Codable, Sendable {
    case imageCaptured, requestLimit, deadlineHeadroom, deadline, failure, cancelled
}
public struct FirstFrameObservationAttempt: Codable, Sendable {
    public let index: Int
    public let submittedUptime: Double
    public fileprivate(set) var completedUptime: Double?
    public fileprivate(set) var exchange: LiveViewExperimentExchange?
    public fileprivate(set) var outcome: FirstFrameAttemptOutcome?
    public fileprivate(set) var diagnostics: LiveViewParseDiagnostics?
    public fileprivate(set) var error: String?
}
public struct FirstFrameObservationReport: Codable, Sendable {
    public let experimentID: UUID
    public let policy: FirstFrameObservationPolicy
    public let authorizationNote: String
    public fileprivate(set) var model: String?
    public fileprivate(set) var firmware: String?
    public fileprivate(set) var serialNumber: String?
    public fileprivate(set) var identityExchange: LiveViewExperimentExchange?
    public fileprivate(set) var startExchange: LiveViewExperimentExchange?
    public fileprivate(set) var stopExchange: LiveViewExperimentExchange?
    public fileprivate(set) var startAcknowledgedUptime: Double?
    public fileprivate(set) var observationClosedUptime: Double?
    public fileprivate(set) var cleanupCompletedUptime: Double?
    public fileprivate(set) var attempts: [FirstFrameObservationAttempt] = []
    public fileprivate(set) var end: FirstFrameObservationEnd = .failure
    public fileprivate(set) var failure: String?
    public fileprivate(set) var stopFailure: String?
    public fileprivate(set) var decodedImage: LiveViewDecodedImage?
    public fileprivate(set) var decodedAfterWindow: Bool?
    public var decodedRealImage: Bool { decodedImage != nil && attempts.last?.exchange?.origin == .realCamera && decodedAfterWindow != true }
}
/// First image only. Events are recorded separately and cannot trigger or skip requests.
public actor BoundedFirstFrameObservation {
    private let lane: FirstFrameObservationLane
    private let decoder: any LiveViewImageDecoding
    private let clock: any FirstFrameObservationClock
    private var running = false
    private var consumed = Set<UUID>()
    public init(lane: FirstFrameObservationLane, decoder: any LiveViewImageDecoding,
                clock: any FirstFrameObservationClock = SystemFirstFrameObservationClock()) {
        self.lane = lane; self.decoder = decoder; self.clock = clock
    }
    public func run(authorization: FirstFrameObservationAuthorization,
                    reuseConfirmedIdentity: Bool = false,
                    onFrame: @Sendable (LiveViewDecodedImage) async -> Void = { _ in }) async -> FirstFrameObservationReport {
        var report = FirstFrameObservationReport(experimentID: authorization.id, policy: authorization.policy,
            authorizationNote: authorization.humanAuthorizationNote)
        guard !running, !consumed.contains(authorization.id), Date() <= authorization.expiresAt else { report.failure = "Permit consumed/expired or observer busy"; return report }
        running = true; consumed.insert(authorization.id); defer { running = false }
        var started = false; var startAttempted = false; var startRejected = false
        let policy = authorization.policy
        do {
            let identity: LiveViewExperimentExchange
            if reuseConfirmedIdentity { identity = try await lane.confirmedIdentity(authorization: authorization) }
            else { identity = try await lane.exchange(.identity, authorization: authorization, timeout: 10) }
            report.identityExchange = identity; let identityResponse = try PTPResponse.parse(identity.responseData)
            guard identityResponse.isSuccess else { throw GH7CameraError.responseCode(identityResponse.code) }
            let info = try CameraDeviceInfo.parse(identity.inData); try authorization.validate(info)
            report.model = info.model; report.firmware = info.deviceVersion; report.serialNumber = info.serialNumber
            try Task.checkCancellation(); startAttempted = true
            let start = try await lane.exchange(.start, authorization: authorization, timeout: 10)
            report.startExchange = start; let response = try PTPResponse.parse(start.responseData)
            startRejected = !response.isSuccess; guard response.isSuccess else { throw GH7CameraError.responseCode(response.code) }
            started = true; let ack = await clock.now(); report.startAcknowledgedUptime = ack
            let deadline = ack + policy.observationSeconds
            try await clock.sleep(seconds: policy.initialWaitSeconds)
            while report.attempts.count < policy.maximumRequests {
                try Task.checkCancellation()
                let submitted = await clock.now(); let remaining = deadline - submitted
                guard remaining >= policy.minimumSubmissionBudgetSeconds else { report.end = .deadlineHeadroom; break }
                var attempt = FirstFrameObservationAttempt(index: report.attempts.count + 1, submittedUptime: submitted)
                do {
                    // The complete SDK callback is awaited; no speculative next request.
                    let exchange = try await lane.exchange(.frame, authorization: authorization, timeout: remaining)
                    attempt.exchange = exchange; attempt.completedUptime = await clock.now()
                    if attempt.completedUptime! >= deadline {
                        attempt.outcome = .lateReply; report.end = .deadline; report.attempts.append(attempt); break
                    }
                    let response = try PTPResponse.parse(exchange.responseData)
                    if response.code == 0x2019, exchange.inData.isEmpty, response.parameters.isEmpty {
                        attempt.outcome = .busy
                    } else if response.isSuccess, !exchange.inData.isEmpty {
                        let parsed = LiveViewFrameParser.inspect(exchange.inData, receivedAt: exchange.observedAt)
                        attempt.diagnostics = parsed.diagnostics
                        if parsed.diagnostics.status == .metadataOnly, parsed.diagnostics.failureReason == .noImagePayload {
                            attempt.outcome = .noImagePayload // Observed structural absence, not a proven protocol ready state.
                        } else if let frame = parsed.frame {
                            do {
                                let image = try await decoder.decode(frame)
                                guard image.width > 0, image.height > 0, image.encodedImageData == frame.imageData, !image.pixelDigest.isEmpty else { throw GH7CameraError.malformed("Incomplete actual pixel decode") }
                                report.decodedImage = image
                                report.decodedAfterWindow = await clock.now() >= deadline
                                if report.decodedAfterWindow == true { attempt.outcome = .lateReply; report.end = .deadline }
                                else { attempt.outcome = .decodedImage; report.end = .imageCaptured; await onFrame(image) }
                            } catch { attempt.outcome = .decodeFailed; attempt.error = String(describing: error); report.end = .failure }
                            report.attempts.append(attempt); break
                        } else { attempt.outcome = .invalidData; report.end = .failure }
                    } else { attempt.outcome = .unexpectedResponse; report.end = .failure }
                } catch {
                    attempt.completedUptime = await clock.now()
                    if error is FirstFrameObservationError { attempt.outcome = .lateReply; report.end = .deadlineHeadroom }
                    else { attempt.outcome = .systemError }
                    attempt.error = String(describing: error); report.failure = attempt.error
                    if !(error is FirstFrameObservationError) {
                        report.end = (error is CancellationError || (error as? GH7CameraError) == .cancelled) ? .cancelled : .failure
                    }
                }
                report.attempts.append(attempt)
                guard attempt.outcome == .busy || attempt.outcome == .noImagePayload else { break }
                if report.attempts.count == policy.maximumRequests { report.end = .requestLimit; break }
                // Both soft observations wait >=100ms. SDK errors/timeouts never enter this branch.
                let next = await clock.now() + policy.retryWaitSeconds
                guard deadline - next >= policy.minimumSubmissionBudgetSeconds else { report.end = .deadlineHeadroom; break }
                try await clock.sleep(seconds: policy.retryWaitSeconds)
            }
        } catch {
            report.failure = String(describing: error)
            report.end = (error is CancellationError || (error as? GH7CameraError) == .cancelled) ? .cancelled : .failure
        }
        report.observationClosedUptime = await clock.now()
        if started || (startAttempted && !startRejected) {
            let lane = self.lane
            do {
                let task = Task.detached { try await lane.exchange(.stop, authorization: authorization, timeout: 10) }
                let stop = try await task.value; report.stopExchange = stop
                let response = try PTPResponse.parse(stop.responseData)
                if !response.isSuccess { report.stopFailure = "Stop response \(response.code); not retried" }
            } catch { report.stopFailure = String(describing: error) }
        }
        report.cleanupCompletedUptime = await clock.now()
        return report
    }
}
