import Foundation

/// Independent M2-D recipe. Existing single-frame recipes and the default app flow are unchanged.
public struct ContinuousLiveViewPolicy: Codable, Equatable, Sendable {
    public let durationSeconds: Double
    public let maximumRequests: Int
    public let minimumRequestInterval: Double
    public let maximumConsecutiveSoftFailures: Int
    public let maximumSoftFailureSeconds: Double
    public init(durationSeconds: Double = 60, maximumRequests: Int = 600,
                minimumRequestInterval: Double = 0.1, maximumConsecutiveSoftFailures: Int = 10,
                maximumSoftFailureSeconds: Double = 2) throws {
        let boundedShape = (durationSeconds == 60 && maximumRequests == 600) ||
            (durationSeconds == 300 && (maximumRequests == 1800 || maximumRequests == 3000))
        guard boundedShape, minimumRequestInterval == 0.1,
              maximumConsecutiveSoftFailures == 10, maximumSoftFailureSeconds == 2 else {
            throw GH7CameraError.unverified("仅支持60秒/600次或300秒/3000次的预览方案，兼容历史300秒/1800次批准，最高10Hz。")
        }
        self.durationSeconds = durationSeconds; self.maximumRequests = maximumRequests
        self.minimumRequestInterval = minimumRequestInterval
        self.maximumConsecutiveSoftFailures = maximumConsecutiveSoftFailures
        self.maximumSoftFailureSeconds = maximumSoftFailureSeconds
    }
    public func validate() throws {
        _ = try Self(durationSeconds: durationSeconds, maximumRequests: maximumRequests,
            minimumRequestInterval: minimumRequestInterval, maximumConsecutiveSoftFailures: maximumConsecutiveSoftFailures,
            maximumSoftFailureSeconds: maximumSoftFailureSeconds)
    }
}
public struct ContinuousLiveViewAuthorization: Sendable {
    public let identity: FirstFrameObservationAuthorization
    public let policy: ContinuousLiveViewPolicy
    public init(identity: FirstFrameObservationAuthorization, policy: ContinuousLiveViewPolicy) throws {
        try policy.validate()
        guard identity.expiresAt.timeIntervalSinceNow >= 90 else {
            throw GH7CameraError.unverified("连续实验启动前需至少90秒有效授权余量。")
        }
        self.identity = identity; self.policy = policy
    }
}
public enum ContinuousLiveViewState: String, Codable, Sendable {
    case idle, confirmingIdentity, starting, waitingFirstFrame, previewing, stopping, finished
}
public enum ContinuousLiveViewEnd: String, Codable, Sendable {
    case durationLimit, requestLimit, manualStop, firstFrameLimit, softFailureLimit, failure, cancelled
}
public enum ContinuousLiveViewStartupSequence: String, Codable, Sendable {
    case baseline, gh7ColdStartM3
}
public protocol ContinuousLiveViewTransport: FirstFrameObservationTransport {
    func sendContinuousObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                                   responseDeadlineUptime: Double?, cleanup: Bool) async throws -> PTPTransportReply
}
private enum ContinuousLiveViewInterruption: Error { case manualStop }
private struct ContinuousM3CleanupOutcome: Sendable {
    var stop: LiveViewExperimentExchange?
    var stopError: String?
    var monitorOff: LiveViewExperimentExchange?
    var monitorOffError: String?
}
/// Metadata only. The report holds up to the policy's request limit and retains no encoded images.
public struct ContinuousFrameRecord: Codable, Sendable {
    public let index: Int
    public let submittedUptime: Double
    public var completedUptime: Double?
    public var requestTID: UInt32?
    public var responseTID: UInt32?
    public var responseCode: UInt16?
    public var inDataBytes: Int = 0
    public var requestMilliseconds: Double?
    public var parseMilliseconds: Double?
    public var decodeMilliseconds: Double?
    public var decodedUptime: Double?
    public var pixelDigest: String?
    public var width: Int?
    public var height: Int?
    public var diagnostics: LiveViewParseDiagnostics?
    public var outcome: FirstFrameAttemptOutcome = .systemError
    public var error: String?
}
public struct ContinuousLiveViewReport: Codable, Sendable {
    public let experimentID: UUID
    public let policy: ContinuousLiveViewPolicy
    public let origin: LiveViewEvidenceOrigin
    public var model: String?
    public var firmware: String?
    public var serialNumber: String?
    public var startAcknowledgedUptime: Double?
    public var observationClosedUptime: Double?
    public var cleanupCompletedUptime: Double?
    public var end: ContinuousLiveViewEnd = .failure
    public var failure: String?
    public var stopResponseCode: UInt16?
    public var stopFailure: String?
    public var startupSequence: ContinuousLiveViewStartupSequence?
    public var monitorOffResponseCode: UInt16?
    public var monitorOffFailure: String?
    public var frames: [ContinuousFrameRecord] = []
    public var jpegCandidates: Int = 0
    public var decodedFrames: Int = 0
    public var busyCount: Int = 0
    public var noImageCount: Int = 0
    public var repeatedConsecutivePixels: Int = 0
    public var distinctPixelDigests: Int = 0
    public var firstFrameMilliseconds: Double?
    public var elapsedSeconds: Double {
        guard let a = startAcknowledgedUptime, let b = observationClosedUptime else { return 0 }
        return max(0, b-a)
    }
    public var averageDecodedFPS: Double { elapsedSeconds > 0 ? Double(decodedFrames)/elapsedSeconds : 0 }
    public var submissionWindowSeconds: Double { min(elapsedSeconds,policy.durationSeconds) }
    public var postWindowCallbackSeconds: Double { max(0,elapsedSeconds-policy.durationSeconds) }
    public var decodedFrameIntervalsMilliseconds: [Double] {
        let t = frames.compactMap(\.decodedUptime)
        return zip(t.dropFirst(),t).map { ($0-$1)*1000 }
    }
    public init(experimentID: UUID, policy: ContinuousLiveViewPolicy, origin: LiveViewEvidenceOrigin) {
        self.experimentID = experimentID
        self.policy = policy
        self.origin = origin
    }
}

/// One Start; strictly awaited transactions. Stop is cooperative, never cancels the physical request.
/// The platform adapter must retain its SDK lease on a logical timeout and drain before cleanup.
public actor ContinuousLiveView {
    private let transport: any FirstFrameObservationTransport
    private let decoder: any LiveViewImageDecoding
    private let clock: any FirstFrameObservationClock
    private let wallNow: @Sendable () async -> Date
    private let origin: LiveViewEvidenceOrigin
    private let startupSequence: ContinuousLiveViewStartupSequence
    public private(set) var state: ContinuousLiveViewState = .idle
    private var running = false, stopRequested = false
    private var consumed = Set<UUID>()
    private var binding: String?
    private var nextTID: UInt32 = 1
    public init(transport: any FirstFrameObservationTransport, decoder: any LiveViewImageDecoding,
                origin: LiveViewEvidenceOrigin = .synthetic,
                clock: any FirstFrameObservationClock = SystemFirstFrameObservationClock(),
                startupSequence: ContinuousLiveViewStartupSequence = .baseline,
                wallNow: @escaping @Sendable () async -> Date = { Date() }) {
        self.transport = transport; self.decoder = decoder; self.origin = origin; self.clock = clock
        self.startupSequence = startupSequence
        self.wallNow = wallNow
    }
    public func requestStop() { stopRequested = true }
    private func exchange(_ step: FirstFrameStep, authorization: FirstFrameObservationAuthorization,
                          timeout: Double, latestSubmission: Double? = nil,
                          responseDeadline: Double? = nil,
                          onSubmissionAttempt: () -> Void = {}) async throws -> LiveViewExperimentExchange {
        try await exchangeRaw(opcode: step.recipe.opcode, parameters: step.recipe.parameters,
            cleanup: step == .stop, authorization: authorization,
            firstStepMustBeIdentity: step == .identity, timeout: timeout,
            latestSubmission: latestSubmission, responseDeadline: responseDeadline, onSubmissionAttempt: onSubmissionAttempt)
    }
    private func exchangeRaw(opcode: UInt16, parameters: [UInt32], cleanup: Bool,
                             authorization: FirstFrameObservationAuthorization, firstStepMustBeIdentity: Bool,
                             timeout: Double, latestSubmission: Double? = nil,
                             responseDeadline: Double? = nil,
                             onSubmissionAttempt: () -> Void = {}) async throws -> LiveViewExperimentExchange {
        if !cleanup, stopRequested { throw ContinuousLiveViewInterruption.manualStop }
        let current = await transport.observationSessionBinding()
        guard transport.kind == .usb, current != "UNKNOWN", !current.isEmpty else { throw GH7CameraError.disconnected }
        if binding == nil { guard firstStepMustBeIdentity else { throw GH7CameraError.disconnected }; binding = current }
        guard current == binding, nextTID < UInt32.max else { throw GH7CameraError.cancelled }
        let tid = nextTID; nextTID += 1
        let command = try PTPCodec.command(opcode: opcode, transactionID: tid, parameters: parameters)
        let began = await clock.now()
        if !cleanup {
            if opcode != 0x9706 { try await checkAdmission(authorization) }
            try Task.checkCancellation()
            if stopRequested { throw ContinuousLiveViewInterruption.manualStop }
        }
        onSubmissionAttempt()
        let reply: PTPTransportReply
        if let continuousTransport = transport as? any ContinuousLiveViewTransport {
            reply = try await continuousTransport.sendContinuousObservation(command: command, timeout: timeout,
                latestSubmissionUptime: latestSubmission, responseDeadlineUptime: responseDeadline, cleanup: cleanup)
        } else {
            reply = try await transport.sendObservation(command: command, timeout: timeout,
                latestSubmissionUptime: latestSubmission, responseDeadlineUptime: responseDeadline)
        }
        guard await transport.observationSessionBinding() == binding else { throw GH7CameraError.cancelled }
        switch reply.correlation {
        case .wireTransaction: _ = try PTPResponse.parse(reply.responseData, expectedTransactionID: tid)
        case .frameworkCallback(let requestID):
            guard requestID == tid else { throw GH7CameraError.transactionMismatch(expected: tid, received: requestID) }
            _ = try PTPResponse.parse(reply.responseData)
        }
        return LiveViewExperimentExchange(commandData: command, inData: reply.inData, responseData: reply.responseData,
            requestTransactionID: tid, correlation: String(describing: reply.correlation),
            elapsedMilliseconds: (await clock.now()-began)*1000, origin: origin)
    }
    private func checkAdmission(_ authorization: FirstFrameObservationAuthorization) async throws {
        guard await wallNow() <= authorization.expiresAt else { throw GH7CameraError.unverified("启动准入授权已过期。") }
    }
    public func run(authorization: ContinuousLiveViewAuthorization,
                    onFrame: @Sendable (Int, LiveViewDecodedImage) async -> Void = { _,_ in },
                    onRecord: @Sendable (ContinuousFrameRecord) async throws -> Void = { _ in }) async -> ContinuousLiveViewReport {
        let auth = authorization.identity, policy = authorization.policy
        var report = ContinuousLiveViewReport(experimentID: auth.id, policy: policy, origin: origin)
        report.startupSequence = startupSequence
        guard !running, !consumed.contains(auth.id) else { report.failure = "Runner busy or permit consumed"; return report }
        do { try policy.validate(); guard auth.expiresAt.timeIntervalSince(await wallNow()) >= 90 else { throw GH7CameraError.unverified("授权余量不足。") } }
        catch { report.failure = String(describing:error); return report }
        running = true; consumed.insert(auth.id)
        defer { running = false; state = .finished }
        var startAttempted = false, startRejected = false
        var vendorInitAttempted = false, vendorInitRejected = false
        var uniquePixels = Set<String>(), previousPixel: String?
        var softCount = 0, softSince: Double?
        do {
            state = .confirmingIdentity
            let identity = try await exchange(.identity, authorization: auth, timeout: 10)
            let ir = try PTPResponse.parse(identity.responseData)
            guard ir.isSuccess else { throw GH7CameraError.responseCode(ir.code) }
            let info = try CameraDeviceInfo.parse(identity.inData); try auth.validate(info)
            report.model = info.model; report.firmware = info.deviceVersion; report.serialNumber = info.serialNumber
            if startupSequence == .gh7ColdStartM3 {
                let vendor = try await exchangeRaw(opcode: 0x9102, parameters: [0x00010001],
                    cleanup: false, authorization: auth, firstStepMustBeIdentity: false, timeout: 10,
                    onSubmissionAttempt: { vendorInitAttempted = true })
                let vendorResponse = try PTPResponse.parse(vendor.responseData)
                vendorInitRejected = !vendorResponse.isSuccess
                guard vendorResponse.isSuccess else { throw GH7CameraError.responseCode(vendorResponse.code) }
                let defensiveStop = try await exchangeRaw(opcode: 0x9412, parameters: [0x0d000011],
                    cleanup: false, authorization: auth, firstStepMustBeIdentity: false, timeout: 10)
                let defensiveStopResponse = try PTPResponse.parse(defensiveStop.responseData)
                guard defensiveStopResponse.isSuccess else { throw GH7CameraError.responseCode(defensiveStopResponse.code) }
                let monitorOff = try await exchangeRaw(opcode: 0x9705, parameters: [0x800500f1],
                    cleanup: false, authorization: auth, firstStepMustBeIdentity: false, timeout: 10)
                let monitorOffResponse = try PTPResponse.parse(monitorOff.responseData)
                guard monitorOffResponse.isSuccess else { throw GH7CameraError.responseCode(monitorOffResponse.code) }
                try await clock.sleep(seconds: 0.5)
            }
            state = .starting
            let start = try await exchange(.start, authorization: auth, timeout: 10,
                onSubmissionAttempt: { startAttempted = true })
            let sr = try PTPResponse.parse(start.responseData); startRejected = !sr.isSuccess
            guard sr.isSuccess else { throw GH7CameraError.responseCode(sr.code) }
            let ack = await clock.now()
            try await checkAdmission(auth)
            report.startAcknowledgedUptime = ack
            let deadline = ack+policy.durationSeconds
            state = .waitingFirstFrame
            var nextSubmission = ack+(startupSequence == .gh7ColdStartM3 ? 0.426 : 0.2)
            while report.frames.count < policy.maximumRequests {
                try Task.checkCancellation()
                if stopRequested { report.end = .manualStop; break }
                let firstFrame = report.decodedFrames == 0
                let frameDeadline = firstFrame ? min(deadline,ack+3) : deadline
                if firstFrame, report.frames.count >= 8 { report.end = .firstFrameLimit; break }
                let wait = min(nextSubmission, deadline) - (await clock.now())
                if wait > 0 { try await clock.sleep(seconds: wait) }
                if stopRequested { report.end = .manualStop; break }
                let now = await clock.now()
                // Preserve 400ms headroom for initial readiness. Steady preview has a separate,
                // bounded final callback budget.
                guard firstFrame ? frameDeadline-now >= 0.4 : now < deadline else {
                    report.end = firstFrame ? .firstFrameLimit : .durationLimit; break
                }
                if let softSince, now-softSince >= policy.maximumSoftFailureSeconds { report.end = .softFailureLimit; break }
                var row = ContinuousFrameRecord(index: report.frames.count+1, submittedUptime: now)
                do {
                    let responseBound = firstFrame ? frameDeadline : deadline+2
                    let reply = try await exchange(.frame, authorization: auth,
                        timeout: firstFrame ? min(2,frameDeadline-now) : 2,
                        latestSubmission: firstFrame ? frameDeadline-0.4 : deadline-0.000001,
                        responseDeadline:responseBound)
                    row.completedUptime = await clock.now(); row.requestTID = reply.requestTransactionID
                    row.requestMilliseconds = reply.elapsedMilliseconds; row.inDataBytes = reply.inData.count
                    let response = try PTPResponse.parse(reply.responseData)
                    row.responseTID = response.transactionID; row.responseCode = response.code
                    guard row.completedUptime! < responseBound else { throw GH7CameraError.timeout }
                    guard response.parameters.isEmpty else { throw GH7CameraError.malformed("Unexplained frame response parameters") }
                    if response.code == 0x2019, reply.inData.isEmpty {
                        row.outcome = .busy; report.busyCount += 1
                    } else if response.isSuccess, !reply.inData.isEmpty {
                        let beganParse = ProcessInfo.processInfo.systemUptime
                        let parsed = LiveViewFrameParser.inspect(reply.inData, receivedAt: reply.observedAt)
                        row.parseMilliseconds = (ProcessInfo.processInfo.systemUptime-beganParse)*1000
                        row.diagnostics = parsed.diagnostics
                        if parsed.diagnostics.status == .metadataOnly, parsed.diagnostics.failureReason == .noImagePayload {
                            row.outcome = .noImagePayload; report.noImageCount += 1
                        } else if let frame = parsed.frame {
                            report.jpegCandidates += 1
                            do {
                                let image = try await decoder.decode(frame)
                                guard image.width > 0, image.height > 0, !image.pixelDigest.isEmpty,
                                      image.encodedImageData == frame.imageData else { throw GH7CameraError.malformed("Incomplete raster decode") }
                                row.decodedUptime = await clock.now()
                                guard row.decodedUptime! < responseBound else { throw GH7CameraError.timeout }
                                row.outcome = .decodedImage; row.width = image.width; row.height = image.height
                                row.decodeMilliseconds = image.decodeMilliseconds; row.pixelDigest = image.pixelDigest
                                report.decodedFrames += 1
                                if report.firstFrameMilliseconds == nil { report.firstFrameMilliseconds = (row.decodedUptime!-ack)*1000 }
                                if previousPixel == image.pixelDigest { report.repeatedConsecutivePixels += 1 }
                                previousPixel = image.pixelDigest; uniquePixels.insert(image.pixelDigest)
                                state = .previewing
                                await onFrame(row.index,image)
                            } catch { row.outcome = .decodeFailed; throw error }
                        } else { row.outcome = .invalidData; throw GH7CameraError.malformed("Invalid declared image structure") }
                    } else { row.outcome = .unexpectedResponse; throw GH7CameraError.responseCode(response.code) }
                } catch ContinuousLiveViewInterruption.manualStop {
                    report.end = .manualStop
                    break
                } catch {
                    row.completedUptime = await clock.now(); row.error = String(describing:error)
                    if error is FirstFrameObservationError {
                        row.outcome = .lateReply; report.frames.append(row); try await onRecord(row)
                        report.end = firstFrame ? .firstFrameLimit : .durationLimit; break
                    }
                    report.frames.append(row); try await onRecord(row); throw error
                }
                report.frames.append(row); try await onRecord(row)
                if row.outcome == .busy || row.outcome == .noImagePayload {
                    softCount += 1; if softSince == nil { softSince = now }
                    let afterReply = await clock.now()
                    if softCount >= policy.maximumConsecutiveSoftFailures || afterReply - (softSince ?? now) >= policy.maximumSoftFailureSeconds {
                        report.end = .softFailureLimit; break
                    }
                    nextSubmission = max(now+policy.minimumRequestInterval, afterReply+0.1)
                } else {
                    softCount = 0; softSince = nil
                    nextSubmission = now+policy.minimumRequestInterval
                }
                if report.frames.count == policy.maximumRequests { report.end = .requestLimit }
            }
        } catch ContinuousLiveViewInterruption.manualStop {
            report.end = .manualStop
        } catch {
            report.failure = String(describing:error)
            report.end = (error is CancellationError || (error as? GH7CameraError) == .cancelled) ? .cancelled : .failure
        }
        report.distinctPixelDigests = uniquePixels.count
        report.observationClosedUptime = await clock.now(); state = .stopping
        if startAttempted ? !startRejected : vendorInitAttempted && !vendorInitRejected {
            if startupSequence == .gh7ColdStartM3 {
                // Stop and monitor-off are independent cleanup intents: a Stop failure must not suppress F1.
                let cleanup = Task.detached { () -> ContinuousM3CleanupOutcome in
                    var outcome = ContinuousM3CleanupOutcome()
                    do {
                        outcome.stop = try await self.exchangeRaw(opcode: 0x9412, parameters: [0x0d000011],
                            cleanup: true, authorization: auth,
                            firstStepMustBeIdentity: false, timeout: 10)
                    } catch { outcome.stopError = String(describing: error) }
                    do {
                        outcome.monitorOff = try await self.exchangeRaw(opcode: 0x9705, parameters: [0x800500f1],
                            cleanup: true, authorization: auth,
                            firstStepMustBeIdentity: false, timeout: 10)
                    } catch { outcome.monitorOffError = String(describing: error) }
                    return outcome
                }
                let outcome = await cleanup.value
                if let stop = outcome.stop {
                    let response = try? PTPResponse.parse(stop.responseData)
                    report.stopResponseCode = response?.code
                    if response?.isSuccess != true { report.stopFailure = "Stop rejected; not retried" }
                } else { report.stopFailure = outcome.stopError ?? "Stop unavailable; not retried" }
                if let monitorOff = outcome.monitorOff {
                    let response = try? PTPResponse.parse(monitorOff.responseData)
                    report.monitorOffResponseCode = response?.code
                    if response?.isSuccess != true { report.monitorOffFailure = "Monitor-off rejected; not retried" }
                } else { report.monitorOffFailure = outcome.monitorOffError ?? "Monitor-off unavailable; not retried" }
            } else {
                do {
                    // Independent cleanup task is not cancelled with the preview task.
                    let cleanup = Task.detached { try await self.exchange(.stop, authorization: auth, timeout: 10) }
                    let stop = try await cleanup.value
                    let response = try PTPResponse.parse(stop.responseData); report.stopResponseCode = response.code
                    if !response.isSuccess { report.stopFailure = "Stop rejected; not retried" }
                } catch { report.stopFailure = String(describing:error) }
            }
        }
        report.cleanupCompletedUptime = await clock.now()
        return report
    }
}
