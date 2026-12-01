import Foundation
import GH7TetherCore
@preconcurrency import ImageCaptureCore

enum MacSubmissionWindow {
    static func withBudget(at now: Double, latestSubmission: Double?, submissionDeadline: Double?,
                           responseDeadline: Double?, transportDeadline: Double?, timeout: Double,
                           submit: (Double) throws -> Void) throws {
        let budget = min(timeout, (responseDeadline ?? .infinity) - now, (transportDeadline ?? .infinity) - now)
        guard now <= (latestSubmission ?? .infinity), now < (submissionDeadline ?? .infinity), budget > 0 else {
            throw FirstFrameObservationError.windowClosed
        }
        try submit(budget)
    }
}
@MainActor private final class LabTicket<T> {
    var continuation: CheckedContinuation<T, Error>?
    private var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<T, Error>, seconds: Double, timeout: @escaping () -> Void = {}) {
        self.continuation = continuation
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.continuation != nil else { return }
            timeout(); self.finish(.failure(LabError.rejected("逻辑超时；真实SDK请求不会因此被释放。")))
        }
    }
    func finish(_ result: Result<T, Error>) { guard let c = continuation else { return }; continuation = nil; timer?.cancel(); timer = nil; c.resume(with: result) }
}
/// macOS implementation: no iOS-only authorization APIs, no automatic PTP on discovery.
/// Construct only after approved plan + durable nonce. Never created by offline UI/tests.
@MainActor public final class MacUSBTransport: NSObject, ContinuousLiveViewTransport, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    public private(set) static var constructionCount = 0
    public nonisolated let kind = CameraTransportKind.usb
    private let browser = ICDeviceBrowser()
    private let journal: EvidenceJournal
    private let plan: LabPlan
    private let deadline: Double
    private var cameras: [String: ICCameraDevice] = [:]
    private var selected: ICCameraDevice?
    private var opening: ICCameraDevice?
    private var closing = false, closeRequested = false, closeIntent = false, quarantined = false
    private var epoch: UInt64 = 0
    private let flight = PhysicalFlightLease()
    private var pending: LabTicket<PTPTransportReply>?
    private var discovery: LabTicket<[CameraDeviceDescriptor]>?
    private var gate: LabTransportGate
    private let previewPolicy: ContinuousLiveViewPolicy?
    private var previewEnabled: Bool { previewPolicy != nil }
    private var lastPreviewSubmission: Double?
    private var previewStartAcknowledgedUptime: Double?
    private let comparisonPlan: ComparisonPlan?
    private let recipePlan: RecipePlan?
    private var comparisonWindow: ComparisonFrameWindow?
    public private(set) var sessionClosedSDKUptime: Double?
    public private(set) var sessionOpenedSDKUptime: Double?
    private(set) var lastRequestCompletedSDKUptime: Double?
    private(set) var count = 0
    private(set) var ordinarySubmissionCount = 0
    private let inbox = PTPEventArrivalInbox()
    convenience init(plan: LabPlan, journal: EvidenceJournal) {
        self.init(plan:plan,journal:journal,previewPolicy:nil)
    }
    convenience init(previewPlan: PreviewPlan, journal: EvidenceJournal) {
        self.init(plan:previewPlan.identityPlan,journal:journal,previewPolicy:previewPlan.policy)
    }
    convenience init(comparisonPlan: ComparisonPlan, journal: EvidenceJournal) {
        self.init(plan:comparisonPlan.identityPlan,journal:journal,comparison:comparisonPlan)
    }
    convenience init(recipePlan: RecipePlan, journal: EvidenceJournal) {
        self.init(plan:recipePlan.transportIdentityPlan,journal:journal,recipePlan:recipePlan)
    }
    private init(plan: LabPlan, journal: EvidenceJournal, previewPolicy: ContinuousLiveViewPolicy? = nil,
                 comparison: ComparisonPlan? = nil, recipePlan: RecipePlan? = nil) {
        Self.constructionCount += 1
        self.plan = plan; self.journal = journal; self.previewPolicy = previewPolicy
        comparisonPlan=comparison; self.recipePlan=recipePlan; comparisonWindow=comparison == nil ? nil : ComparisonFrameWindow()
        if let recipePlan { gate = .recipe(RecipeCommandGate(plan: recipePlan)) }
        else if let previewPolicy { gate = .preview(PreviewCommandGate(m3ColdStart: plan.plan.hasPrefix("mac-m3-preview"), maximumFrames: previewPolicy.maximumRequests)) }
        else { gate = .baseline(BaselineCommandGate(plan: plan)) }
        deadline = ProcessInfo.processInfo.systemUptime + plan.totalSubmissionSeconds
        super.init(); browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
    }
    private func key(_ camera: ICCameraDevice) -> String { (camera.uuidString ?? "UNKNOWN") + "/" + String(describing: ObjectIdentifier(camera)) }
    private func descriptors() -> [CameraDeviceDescriptor] {
        cameras.map { key, camera in CameraDeviceDescriptor(id: key, name: camera.name ?? "USB camera", transport: .usb,
            canAcceptPTPCommands: camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue)) }
    }
    public func discover() async throws -> [CameraDeviceDescriptor] {
        guard !browser.isBrowsing, !closeIntent, selected == nil, opening == nil else { throw GH7CameraError.busy }
        journal.record("discovery.start", fields: ["platform": "macOS", "authorization": "system/entitlement checks; no iOS controlAuthorization API"])
        return try await withCheckedThrowingContinuation { c in
            discovery = LabTicket(c, seconds: 10); browser.start()
        }
    }
    public func openSession(device: CameraDeviceDescriptor) async throws {
        guard !closeIntent, !quarantined, selected == nil, opening == nil, flight.owner == nil,
              let camera = cameras[device.id], camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue,
              camera.usbVendorID == 0x04da else { throw GH7CameraError.disconnected }
        let readyUntil = ProcessInfo.processInfo.systemUptime + 3
        while !camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) {
            guard ProcessInfo.processInfo.systemUptime < readyUntil else { throw LabError.rejected("PTP能力未公布；不猜测通道。") }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw GH7CameraError.timeout }
        epoch &+= 1; let sourceEpoch = epoch; let sourceID = key(camera); let inbox = inbox
        camera.delegate = self
        camera.ptpEventHandler = { [weak self] packet in
            inbox.receive(packet: packet, sessionEpoch: sourceEpoch, sourceDeviceIdentifier: sourceID,
                receivedAt: Date(), receivedUptime: ProcessInfo.processInfo.systemUptime)
            Task { @MainActor in self?.flushEvents() }
        }
        opening = camera; journal.record("session.open.submit")
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let ticket = LabTicket(c, seconds: 10) { self.quarantined = true; self.closeIntent = true }
            camera.requestOpenSession(options: nil) { error in
                let arrival = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    self.opening = nil
                    guard self.epoch == sourceEpoch, !self.closeIntent, error == nil, camera.hasOpenSession else {
                        ticket.finish(.failure(error ?? GH7CameraError.disconnected))
                        if camera.hasOpenSession { self.selected = camera; self.requestFrameworkClose() }; return
                    }
                    self.selected = camera
                    self.sessionOpenedSDKUptime=arrival
                    self.journal.record("session.open.confirmed", fields: ["sdkEntryUptime": "\(arrival)"])
                    ticket.finish(.success(()))
                }
            }
        }
    }
    public var isFullyClosed: Bool { selected == nil && opening == nil && !closing && flight.owner == nil && !browser.isBrowsing }
    public func observationSessionBinding() async -> String {
        guard let camera = selected, camera.hasOpenSession, opening == nil, !closing, !closeIntent else { return "UNKNOWN" }
        return "MAC-USB/\(epoch)/\(key(camera))"
    }
    public func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?, responseDeadlineUptime: Double?) async throws -> PTPTransportReply {
        try await execute(command: command, outData: nil, timeout: timeout, latestSubmission: latestSubmissionUptime,
                          responseDeadline: responseDeadlineUptime)
    }
    public func sendContinuousObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                                          responseDeadlineUptime: Double?, cleanup: Bool) async throws -> PTPTransportReply {
        try await execute(command: command, outData: nil, timeout: timeout, latestSubmission: latestSubmissionUptime,
                          responseDeadline: responseDeadlineUptime, cleanup: cleanup)
    }
    func sendRecipe(command: Data, outData: Data?, timeout: TimeInterval, cleanup: Bool, deadline: Double?,
                    shouldStop: () -> Bool) async throws -> PTPTransportReply {
        if cleanup {
            return try await Task.detached {
                try await self.execute(command: command, outData: outData, timeout: timeout,
                                       latestSubmission: nil, responseDeadline: nil, cleanup: true)
            }.value
        }
        return try await execute(command: command, outData: outData, timeout: timeout,
                                 latestSubmission: nil, responseDeadline: nil, ordinaryDeadline: deadline, shouldStop: shouldStop)
    }
    public func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        try await execute(command: command, outData: outData, timeout: timeout, latestSubmission: nil, responseDeadline: nil)
    }
    private func execute(command: Data, outData: Data?, timeout: TimeInterval, latestSubmission: Double?,
                         responseDeadline: Double?, cleanup: Bool = false, ordinaryDeadline: Double? = nil,
                         shouldStop: () -> Bool = { false }) async throws -> PTPTransportReply {
        let opcode = try? PTPCodec.uint16(command, at: 6)
        let isStop = command.count == 16 && opcode == 0x9412 && (try? PTPCodec.uint32(command, at: 12)) == 0x0d000011
        let isCleanup = recipePlan != nil || previewEnabled ? cleanup : isStop
        if isCleanup { try await drain(seconds: 10) }
        let comparisonFrame = comparisonPlan != nil && opcode == 0x9706
        let comparisonTiming: ComparisonFrameWindow?
        if comparisonFrame {
            guard let window=comparisonWindow, let earliest=window.earliest else { throw LabError.rejected("没有本会话成功Start的SDK ACK，不提交Get。") }
            while ProcessInfo.processInfo.systemUptime < earliest {
                try await Task.sleep(for:.seconds(max(0,earliest-ProcessInfo.processInfo.systemUptime)))
            }
            comparisonTiming = window
        } else { comparisonTiming = nil }
        let previewFrame = previewEnabled && opcode == 0x9706
        if previewFrame, let last = lastPreviewSubmission {
            let wait = last+0.1-ProcessInfo.processInfo.systemUptime
            if wait > 0 { try await Task.sleep(for:.seconds(wait)) }
        }
        let cleanupEvidenceExemption = isCleanup && (previewEnabled || comparisonPlan != nil || recipePlan != nil)
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                do {
                    guard let camera = selected, camera.hasOpenSession, opening == nil, !closing, !closeIntent,
                          !quarantined || isCleanup, journal.failure == nil || isCleanup,
                          timeout.isFinite, timeout > 0, timeout <= 10 else {
                        throw LabError.rejected("会话/证据/物理状态不允许新提交。")
                    }
                    if !cleanupEvidenceExemption { try Task.checkCancellation() }
                    guard flight.owner == nil else { throw GH7CameraError.busy }
                    var proposedGate = gate
                    try proposedGate.admit(command: command, outData: outData, cleanup: isCleanup)
                    let tid = try PTPCodec.uint32(command, at: 8)
                    let wireOut = try outData.map { try outboundEvidenceContainer(command: command, payload: $0) }
                    let previewEnd = previewFrame ? previewStartAcknowledgedUptime.flatMap { ack in
                        previewPolicy.map { ack + $0.durationSeconds }
                    } : nil
                    let submissionDeadline = isCleanup ? nil : min(deadline, ordinaryDeadline ?? deadline, previewEnd ?? deadline)
                    if !isCleanup, shouldStop() { throw CancellationError() }
                    let actual = ProcessInfo.processInfo.systemUptime
                    if previewEnabled, !isCleanup, !previewFrame, Date() > plan.expiresAt {
                        throw GH7CameraError.unverified("启动准入授权已过期。")
                    }
                    if let comparisonTiming {
                        do { try comparisonTiming.validateSubmission(actual) }
                        catch {
                            journal.record("comparison.timingRejected", fields: ["actualUptime":"\(actual)", "physicalSubmitted":"false"])
                            throw FirstFrameObservationError.windowClosed
                        }
                    }
                    try MacSubmissionWindow.withBudget(at: actual, latestSubmission: latestSubmission,
                        submissionDeadline: submissionDeadline, responseDeadline: responseDeadline,
                        transportDeadline: isCleanup ? nil : deadline, timeout: timeout) { finalBudget in
                        let sourceEpoch = epoch
                        let index = count + 1
                        _ = try flight.acquire(id: id)
                        do { try journal.save(command, "request-\(index)-command.bin") }
                        catch {
                            guard cleanupEvidenceExemption else { throw error }
                            journal.record("cleanup.evidenceFailure", fields: ["error":String(describing:error), "authorizedStopStillAttempted":"true"])
                        }
                        if let wireOut { try journal.save(wireOut, "request-\(index)-outData.bin") }
                        journal.record("ptp.intent", fields: ["index":"\(index)", "localTID":"\(tid)", "sessionEpoch":"\(sourceEpoch)", "requestTicket":id.uuidString])
                        guard journal.failure == nil || cleanupEvidenceExemption else {
                            throw LabError.rejected("提交前证据写入失败；没有发送SDK请求。")
                        }
                        count = index
                        if !isCleanup { ordinarySubmissionCount += 1 }
                        gate = proposedGate
                        let submitted = actual
                        let submittedDate = Date()
                        if previewFrame { lastPreviewSubmission = submitted }
                        let ticket = LabTicket<PTPTransportReply>(c, seconds: finalBudget) { self.quarantined = true; self.journal.record("ptp.logicalTimeout", fields: ["index":"\(index)","physicalLeaseRetained":"true"]) }
                        pending = ticket
                        camera.requestSendPTPCommand(command, outData: outData) { data, response, error in
                            let received = ProcessInfo.processInfo.systemUptime; let receivedDate = Date()
                            Task { @MainActor in
                                guard self.flight.owner == id else { return }
                                let accepted = ticket.continuation != nil
                                self.flight.complete(id); self.pending = nil
                                var evidenceError: Error?
                                do {
                                    try self.journal.save(data, "request-\(index)-inData.bin")
                                    try self.journal.save(response, "request-\(index)-response.bin")
                                    let parsed = try? PTPResponse.parse(response)
                                    // Continuous parsing happens in the Core actor; avoid duplicating a large parse on MainActor.
                                    let metadata = self.previewEnabled ? nil : LiveViewFrameParser.inspect(data).diagnostics
                                    let log = RequestRecord(index: index, requestTicket: id, sessionEpoch: sourceEpoch, localTID: tid,
                                        rawTID: parsed?.transactionID, responseCode: parsed?.code, responseParameters: parsed?.parameters,
                                        submittedAt: submittedDate, submittedUptime: submitted, sdkEntryAt: receivedDate, sdkEntryUptime: received,
                                        processedAt: Date(), processedUptime: ProcessInfo.processInfo.systemUptime, inDataBytes: data.count,
                                        inDataSHA256: LabJSON.sha(data), responseSHA256: LabJSON.sha(response), logicalCallbackAccepted: accepted,
                                        sdkErrorDomain: error.map { ($0 as NSError).domain }, sdkErrorCode: error.map { ($0 as NSError).code }, sdkError: error?.localizedDescription,
                                        metadata: (try? PTPCodec.uint16(command, at: 6)) == 0x9706 ? metadata : nil, residentMemoryBytes: LabResources.residentBytes())
                                    try self.journal.save(log, "request-\(index).json")
                                } catch { evidenceError = error; self.quarantined = true }
                                if let error = error ?? evidenceError { self.quarantined = true; ticket.finish(.failure(error)) }
                                else if self.epoch != sourceEpoch || self.selected !== camera || !camera.hasOpenSession { ticket.finish(.failure(GH7CameraError.disconnected)) }
                                else {
                                    do {
                                        try self.gate.observe(command: command, response: response, inData: data, plan: self.plan, cleanup: isCleanup)
                                        if command.count == 16, opcode == 0x9412,
                                           (try PTPCodec.uint32(command,at:12)) == 0x0d000010,
                                           (try PTPResponse.parse(response)).isSuccess {
                                            if self.previewEnabled {
                                                guard receivedDate <= self.plan.expiresAt else {
                                                    throw GH7CameraError.unverified("正式Start确认时启动准入授权已过期。")
                                                }
                                                self.previewStartAcknowledgedUptime = received
                                            }
                                            if self.comparisonPlan != nil {
                                                try self.comparisonWindow?.observeStartACK(received)
                                                self.journal.record("comparison.startSDKACK",fields:["uptime":"\(received)","targetDelaySeconds":"0.229","latenessToleranceSeconds":"0.030"])
                                            }
                                        }
                                        self.lastRequestCompletedSDKUptime = received
                                        ticket.finish(.success(PTPTransportReply(inData: data, responseData: response, correlation: .frameworkCallback(requestTransactionID: tid))))
                                    } catch { self.quarantined = true; ticket.finish(.failure(error)) }
                                }
                                if self.closeIntent { self.requestFrameworkClose() }
                            }
                        }
                        if self.previewEnabled || self.comparisonPlan != nil || self.recipePlan != nil {
                            self.journal.record("ptp.sdk.submit",fields:["index":"\(index)","localTID":"\(tid)",
                                "requestTicket":id.uuidString,"sdkSubmitUptime":"\(submitted)",
                                "sdkSubmitUnixSeconds":"\(submittedDate.timeIntervalSince1970)"])
                        }
                    }
                } catch {
                    flight.complete(id)
                    c.resume(throwing: error)
                }
            }
        } onCancel: { Task { @MainActor in
            // Recipe cleanup commands are deliberately shielded from parent cancellation so cancellation
            // can never lock out Stop/monitor-off. Ordinary commands retain the old cancellation semantics.
            if isCleanup && (self.recipePlan != nil || self.previewEnabled) { return }
            guard self.flight.owner == id else { return }
            self.quarantined = true; self.pending?.finish(.failure(CancellationError()))
        } }
    }
    private struct RequestRecord: Codable {
        let index: Int; let requestTicket: UUID; let sessionEpoch: UInt64; let localTID: UInt32; let rawTID: UInt32?; let responseCode: UInt16?; let responseParameters: [UInt32]?
        let submittedAt: Date; let submittedUptime: Double; let sdkEntryAt: Date; let sdkEntryUptime: Double; let processedAt: Date; let processedUptime: Double
        let inDataBytes: Int; let inDataSHA256: String; let responseSHA256: String; let logicalCallbackAccepted: Bool
        let sdkErrorDomain: String?; let sdkErrorCode: Int?; let sdkError: String?; let metadata: LiveViewParseDiagnostics?; let residentMemoryBytes: UInt64?
    }
    private func drain(seconds: Double) async throws {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        while flight.owner != nil || opening != nil {
            guard ProcessInfo.processInfo.systemUptime < until else { throw GH7CameraError.drainTimeout }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    public func closeSession() async {
        closeIntent = true; discovery?.finish(.failure(CancellationError())); discovery = nil
        do { try await drain(seconds: 10); requestFrameworkClose() }
        catch { journal.record("session.close.deferred", fields: ["reason":"in-flight SDK; no parallel close or reset"]); return }
        let until = ProcessInfo.processInfo.systemUptime + 10
        while closing, ProcessInfo.processInfo.systemUptime < until { try? await Task.sleep(for: .milliseconds(50)) }
        flushEvents(); journal.record("terminal", fields: ["physicalPending":"\(flight.owner != nil)", "opening":"\(opening != nil)","closing":"\(closing)","frameworkClosed":"\(selected == nil && opening == nil && !closing)"])
    }
    private func requestFrameworkClose() {
        guard opening == nil, flight.owner == nil, !closeRequested else { return }
        guard let camera = selected else { browser.stop(); return }
        closeRequested = true; closing = true; journal.record("session.close.submit")
        camera.requestCloseSession(options: nil) { error in
            let received = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                if error == nil, !camera.hasOpenSession {
                    self.sessionClosedSDKUptime=received
                    self.selected = nil; self.closing = false; self.flushEvents(); camera.ptpEventHandler = { _ in }; self.browser.stop()
                    self.journal.record("session.close.confirmed", fields: ["sdkEntryUptime":"\(received)"])
                } else { self.journal.record("session.close.failed", fields: ["reason":error?.localizedDescription ?? "session remains open"] ) }
            }
        }
    }
    private func flushEvents() {
        let batch = inbox.drain()
        if batch.overflow > 0 {
            journal.record("event.overflow", fields:["dropped":"\(batch.overflow)"])
            if previewEnabled { quarantined = true }
        }
        for event in batch.arrivals {
            do {
                try journal.save(event.packet, "event-\(event.sequence).bin")
                let p = try? PTPEvent.parse(event.packet)
                journal.record("event", fields:["arrivalSequence":"\(event.sequence)","epoch":"\(event.sessionEpoch)","source":event.sourceDeviceIdentifier,
                    "sdkEntryDate":"\(event.receivedAt.timeIntervalSince1970)","sdkEntryUptime":"\(event.receivedUptime)","mainActorUptime":"\(ProcessInfo.processInfo.systemUptime)",
                    "eventCode":p.map { String(format:"%04X",$0.code) } ?? "UNKNOWN", "rawTID":p.map { "\($0.transactionID)" } ?? "UNKNOWN", "parameters":p.map { "\($0.parameters)" } ?? "UNKNOWN", "sha256":LabJSON.sha(event.packet)])
            } catch { quarantined = true; journal.record("event.exportError",fields:["error":String(describing:error)]) }
        }
    }
    public nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard !self.closeIntent, let c = device as? ICCameraDevice, c.usbVendorID == 0x04da,
                  c.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
            self.cameras[self.key(c)] = c; self.discovery?.finish(.success(self.descriptors())); self.discovery = nil
        }
    }
    public nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { didRemove(device) }
    public nonisolated func didRemove(_ device: ICDevice) {
        Task { @MainActor in
            self.cameras = self.cameras.filter { $0.value !== device }
            guard self.selected === device || self.opening === device else { return }
            self.epoch &+= 1; self.quarantined = true; self.selected = nil; self.opening = nil
            if let id = self.flight.owner { self.flight.complete(id) }
            self.pending?.finish(.failure(GH7CameraError.disconnected)); self.pending = nil; self.journal.record("device.removed")
        }
    }
    public nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {}
    public nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        Task { @MainActor in if self.selected === device, !self.closeIntent { self.quarantined = true; self.journal.record("session.unexpectedClose") } }
    }
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    public nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    public nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    public nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {} // handler is the sole consumer
    public nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
}
