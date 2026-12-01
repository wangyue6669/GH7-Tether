import Foundation
import CryptoKit
@preconcurrency import ImageCaptureCore

struct USBTransportTraceEvent: Codable, Sendable {
    let phase: String
    let time: Date
    let outcome: String
    let detail: String
}
struct USBRawFrameEvidence: Codable, Sendable {
    let experimentID: UUID
    let requestID: UUID
    let sessionEpoch: UInt64
    let transactionID: UInt32
    let submittedAt: Date
    let completedAt: Date
    let submittedUptimeSeconds: Double?
    let completedUptimeSeconds: Double?
    let sdkReceivedAt: Date?
    let sdkReceivedUptimeSeconds: Double?
    let commandLength: Int
    let inDataLength: Int
    let responseLength: Int
    let commandSHA256: String
    let inDataSHA256: String
    let responseSHA256: String
    /// Private evidence only. Never include these fields in a public diagnostic log.
    let command: Data?
    let inData: Data?
    let response: Data?
    let apiError: Bool
    let currentSession: Bool
    let logicalCompletionAccepted: Bool
    let sizeCapped: Bool
    let apiErrorDomain: String?
    let apiErrorCode: Int?
    let apiErrorDescription: String?
}
struct USBPTPEventEvidence: Codable, Sendable {
    let observedAt: Date
    let observedUptimeSeconds: Double
    let sessionEpoch: UInt64
    let experimentID: UUID?
    let currentSession: Bool
    let length: Int
    let sha256: String
    let packet: Data?
    let eventCode: UInt16?
    let transactionID: UInt32?
    let parameters: [UInt32]?
    let parseError: String?
    let sizeCapped: Bool
    let receivedAt: Date?
    let receivedUptimeSeconds: Double?
    let sourceDeviceIdentifier: String?
    let arrivalSequence: UInt64?
}
struct USBTransportTraceSnapshot: Codable, Sendable {
    let capturedAt: Date
    let sessionEpoch: UInt64
    let physicalRequestPending: Bool
    let sessionOpening: Bool
    let sessionClosing: Bool
    let desynchronized: Bool
    let experimentID: UUID?
    let evidenceCaptureEnabled: Bool
    let events: [USBTransportTraceEvent]
    let rawExchanges: [USBRawFrameEvidence]
    let rawFrames: [USBRawFrameEvidence]
    let ptpEvents: [USBPTPEventEvidence]?
    let droppedPTPEvents: Int?
    let stalePTPEventCallbacks: Int?
}

@MainActor
private final class CallbackTicket<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<Value, Error>, timeout: TimeInterval,
         timeoutResult: Result<Value, Error>? = nil, onTimeout: @escaping () -> Void = {}) {
        self.continuation = continuation
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.continuation != nil else { return }
            onTimeout(); _ = self.complete(timeoutResult ?? .failure(GH7CameraError.timeout))
        }
    }
    @discardableResult func complete(_ result: Result<Value, Error>) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil; timer?.cancel(); timer = nil
        continuation.resume(with: result); return true
    }
}

/// Logical timeout/cancellation NEVER releases an SDK request lease. Only its
/// exact SDK callback or a real device removal releases it. No retries or resets.
@MainActor
final class USBPTPTransport: NSObject, ContinuousLiveViewTransport, ICDeviceBrowserDelegate {
    nonisolated let kind = CameraTransportKind.usb
    var onRemoval: (() -> Void)?
    var onDiscoveryChanged: (([CameraDeviceDescriptor]) -> Void)?
    private let browser = ICDeviceBrowser()
    private var cameras: [String: ICCameraDevice] = [:]
    private var selected: ICCameraDevice?
    private var openingCamera: ICCameraDevice?
    private var closingCamera: ICCameraDevice?
    private var deferredClose: ICCameraDevice?
    private var openingID: UUID?
    private var closingID: UUID?
    private var cleanupStopSubmitted = false
    private var monitorCleanupStopSubmitted = false
    private var vendorCleanupSubmitted = false
    private var openTicket: CallbackTicket<Void>?
    private var desynchronized = false
    private var epoch: UInt64 = 0
    private var browsingActive = false
    private var capabilityRefreshTask: Task<Void, Never>?
    private var lastPublishedDevices: [CameraDeviceDescriptor] = []
    private var authorizing = false
    private var authorizationID: UUID?
    private var authorizationTicket: CallbackTicket<ICAuthorizationStatus>?
    private var discoveryTicket: CallbackTicket<[CameraDeviceDescriptor]>?
    private var discoveryID: UUID?
    private var events: [USBTransportTraceEvent] = []
    private var captureExperiment: UUID?
    private var lastExperiment: UUID?
    private var captureAllCommands = false
    private var preserveCompleteRawExchanges = false
    private var rawExchanges: [USBRawFrameEvidence] = []
    private var rawFrames: [USBRawFrameEvidence] = []
    private(set) var eventPackets: [Data] = []
    private var retainedPTPEvents: [USBPTPEventEvidence] = []
    private var droppedPTPEvents = 0
    private var eventCaptureEpoch: UInt64?
    private var retainedEventArchiveEpoch: UInt64?
    private static let maximumRetainedPTPEvents = 512
    private let eventArrivalInbox = PTPEventArrivalInbox(maximumPending: USBPTPTransport.maximumRetainedPTPEvents)
    private var captureBeganUptime: Double?
    private var stalePTPEventCallbacks = 0
    private var rawExchangeLimit = 8
    private struct Flight {
        let id: UUID
        let camera: ICCameraDevice
        let epoch: UInt64
        let ticket: CallbackTicket<PTPTransportReply>
    }
    private var flight: Flight?

    override init() {
        super.init(); browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
    }
    func beginEvidenceCapture(experimentID: UUID, allCommands: Bool = false, maximumRawExchanges: Int = 8, preserveCompleteRaw: Bool = false) {
        preserveCompleteRawExchanges = preserveCompleteRaw
        captureExperiment = experimentID; lastExperiment = experimentID; rawFrames = []; rawExchanges = []; captureAllCommands = allCommands; captureBeganUptime = ProcessInfo.processInfo.systemUptime; rawExchangeLimit = min(11, max(1, maximumRawExchanges))
        record("evidence", "enabled", "Bounded capture: first/latest plus up to \(rawExchangeLimit) complete exchanges; independent operator approval required.")
    }
    func endEvidenceCapture() {
        captureExperiment = nil
        record("evidence", "disabled", "No further raw capture. Existing private memory evidence retained for explicit local export.")
    }
    func traceSnapshot() -> USBTransportTraceSnapshot {
        flushEventArrivals()
        return USBTransportTraceSnapshot(capturedAt: Date(), sessionEpoch: epoch,
            physicalRequestPending: flight != nil, sessionOpening: openingCamera != nil,
            sessionClosing: closingCamera != nil || deferredClose != nil,
            desynchronized: desynchronized, experimentID: lastExperiment,
            evidenceCaptureEnabled: captureExperiment != nil, events: events, rawExchanges: rawExchanges, rawFrames: rawFrames, ptpEvents: retainedPTPEvents, droppedPTPEvents: droppedPTPEvents, stalePTPEventCallbacks: stalePTPEventCallbacks)
    }
    private func record(_ phase: String, _ outcome: String, _ detail: String) {
        events.append(USBTransportTraceEvent(phase: phase, time: Date(), outcome: outcome, detail: detail))
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }
    private func descriptors() -> [CameraDeviceDescriptor] {
        cameras.map { key, camera in
            CameraDeviceDescriptor(id: key, name: camera.name ?? "Panasonic USB 相机", transport: .usb,
                serialNumber: nil, canAcceptPTPCommands: camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue))
        }.sorted { $0.name < $1.name }
    }
    @discardableResult private func publishDiscovery(force: Bool = false) -> [CameraDeviceDescriptor] {
        let devices = descriptors()
        if force || devices != lastPublishedDevices {
            lastPublishedDevices = devices; onDiscoveryChanged?(devices)
        }
        return devices
    }
    private func startCapabilityRefresh() {
        capabilityRefreshTask?.cancel()
        capabilityRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self else { return }
                guard self.browsingActive, self.selected == nil, self.openingCamera == nil,
                      self.closingCamera == nil, self.deferredClose == nil else {
                    self.capabilityRefreshTask = nil; return
                }
                let before = self.lastPublishedDevices
                let devices = self.publishDiscovery()
                if devices != before {
                    self.record("discovery", "candidateUpdated", "Local device properties changed; no session or PTP request issued.")
                }
            }
        }
    }
    func discover() async throws -> [CameraDeviceDescriptor] {
        guard selected == nil, openingCamera == nil, closingCamera == nil, deferredClose == nil,
              flight == nil, !authorizing, discoveryTicket == nil else { throw GH7CameraError.busy }
        #if targetEnvironment(simulator)
        throw GH7CameraError.unsupported("模拟器不能验收 USB 相机；请使用真机或明确标注的模拟预览。")
        #else
        let authorizationEpoch = epoch
        if browser.controlAuthorizationStatus.rawValue != ICAuthorizationStatus.authorized.rawValue {
            guard browser.controlAuthorizationStatus.rawValue == ICAuthorizationStatus.notDetermined.rawValue else {
                record("authorization", "denied", "Control access unavailable; no browser/session/PTP started.")
                throw GH7CameraError.transport("未取得外接相机控制授权。请在系统设置中允许访问。")
            }
            authorizing = true; let authorizationID = UUID(); self.authorizationID = authorizationID
            let status = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ICAuthorizationStatus, Error>) in
                    let ticket = CallbackTicket(continuation, timeout: 30) { self.record("authorization", "timeout", "Framework authorization still pending; no repeated request.") }
                    authorizationTicket = ticket
                    browser.requestControlAuthorization { status in
                        Task { @MainActor in
                            guard self.authorizationID == authorizationID else { return }
                            self.authorizing = false; self.authorizationTicket = nil; self.authorizationID = nil
                            self.record("authorization", "callback", "Framework authorization completed.")
                            ticket.complete(.success(status))
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    guard self.authorizationID == authorizationID else { return }
                    self.authorizationTicket?.complete(.failure(GH7CameraError.cancelled))
                }
            }
            guard status.rawValue == ICAuthorizationStatus.authorized.rawValue else {
                throw GH7CameraError.transport("外接相机控制授权未通过。")
            }
        } else { record("authorization", "alreadyAuthorized", "No repeat authorization request.") }
        try Task.checkCancellation()
        guard epoch == authorizationEpoch else { throw GH7CameraError.cancelled }
        epoch &+= 1; let expectedEpoch = epoch; let id = UUID(); discoveryID = id
        browsingActive = true
        startCapabilityRefresh()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ticket = CallbackTicket<[CameraDeviceDescriptor]>(continuation, timeout: 15, timeoutResult: .success([])) {
                    self.record("discovery", "deadline", "No Panasonic USB candidate before 15s; browsing stays active for late device updates.")
                    self.discoveryTicket = nil; self.discoveryID = nil
                }
                discoveryTicket = ticket
                record("discovery", "started", "Event-driven Panasonic USB/PTP candidates; identity checked with standard DeviceInfo.")
                if !browser.isBrowsing { browser.start() }
                let existing = descriptors()
                if !existing.isEmpty, epoch == expectedEpoch {
                    ticket.complete(.success(existing)); discoveryTicket = nil; discoveryID = nil
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.discoveryID == id else { return }
                self.discoveryTicket?.complete(.failure(GH7CameraError.cancelled))
                self.discoveryTicket = nil; self.discoveryID = nil
                self.capabilityRefreshTask?.cancel(); self.capabilityRefreshTask = nil
                self.browsingActive = false; self.browser.stop(); self.cameras = [:]
                self.publishDiscovery(force: true); self.record("discovery", "cancelled", "No session or command started.")
            }
        }
        #endif
    }
    func openSession(device: CameraDeviceDescriptor) async throws {
        guard selected == nil, openingCamera == nil, closingCamera == nil, deferredClose == nil, flight == nil else { throw GH7CameraError.busy }
        guard browser.controlAuthorizationStatus.rawValue == ICAuthorizationStatus.authorized.rawValue,
              let camera = cameras[device.id], device.transport == .usb,
              camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else {
            throw GH7CameraError.unsupported("该设备没有可用的 USB PTP 通道。")
        }
        epoch &+= 1; let expectedEpoch = epoch; let openID = UUID(); openingID = openID
        flushEventArrivals()
        retainedPTPEvents = []; droppedPTPEvents = 0; stalePTPEventCallbacks = 0
        eventCaptureEpoch = expectedEpoch; retainedEventArchiveEpoch = expectedEpoch
        installEventHandler(camera, epoch: expectedEpoch)
        openingCamera = camera; record("session.open", "submitted", "Opening one framework session; no private command.")
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let ticket = CallbackTicket(continuation, timeout: 15) {
                    self.record("session.open", "timeout", "Actual opening remains pending; reopen blocked until SDK callback/removal.")
                }
                openTicket = ticket
                camera.requestOpenSession(options: nil) { error in
                    Task { @MainActor in
                        guard self.openingCamera === camera, self.openingID == openID else {
                            ticket.complete(.failure(GH7CameraError.cancelled)); return
                        }
                        self.openingCamera = nil; self.openingID = nil; self.openTicket = nil
                        let valid = self.epoch == expectedEpoch && self.cameras[device.id] === camera && self.deferredClose == nil
                        if valid, error == nil, camera.hasOpenSession {
                            self.selected = camera; self.desynchronized = false; self.cleanupStopSubmitted = false; self.monitorCleanupStopSubmitted = false; self.vendorCleanupSubmitted = false; self.eventPackets = []
                            self.record("session.open", "confirmed", "SDK completion and hasOpenSession=true.")
                            if !ticket.complete(.success(())) {
                                self.selected = nil; self.requestFrameworkClose(camera)
                            }
                        } else {
                            self.record("session.open", "failedOrStale", "Open result rejected by error/session/epoch/device checks.")
                            ticket.complete(.failure(error ?? (valid ? GH7CameraError.disconnected : GH7CameraError.cancelled)))
                            if camera.hasOpenSession { self.requestFrameworkClose(camera) }
                            else if self.deferredClose === camera { self.deferredClose = nil }
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.epoch == expectedEpoch, self.openingCamera === camera, self.openingID == openID else { return }
                self.openTicket?.complete(.failure(GH7CameraError.cancelled))
                self.deferredClose = camera
                self.record("session.open", "cancelled", "Actual opening retained; cleanup waits for SDK callback.")
            }
        }
    }
    private func installEventHandler(_ camera: ICCameraDevice, epoch expectedEpoch: UInt64) {
        let identifier = camera.uuidString ?? String(describing: ObjectIdentifier(camera))
        let inbox = eventArrivalInbox
        camera.ptpEventHandler = { [weak self] packet in
            let receivedAt = Date(); let receivedUptime = ProcessInfo.processInfo.systemUptime
            // Admission is synchronous, before the MainActor hop. Snapshot drains
            // every callback admitted before it; close cannot silently erase them.
            inbox.receive(packet: packet, sessionEpoch: expectedEpoch, sourceDeviceIdentifier: identifier,
                          receivedAt: receivedAt, receivedUptime: receivedUptime)
            Task { @MainActor in self?.flushEventArrivals() }
        }
    }
    private func flushEventArrivals() {
        let batch = eventArrivalInbox.drain(); droppedPTPEvents += batch.overflow
        for arrival in batch.arrivals {
            guard retainedEventArchiveEpoch == arrival.sessionEpoch else {
                stalePTPEventCallbacks += 1
                record("ptp.event", "staleCallbackDiscarded", "Source epoch differs from archive; never reassigned to new session.")
                continue
            }
            guard retainedPTPEvents.count < Self.maximumRetainedPTPEvents else { droppedPTPEvents += 1; continue }
            let packet = arrival.packet; let parsed = try? PTPEvent.parse(packet); let capped = packet.count > 4096
            let current = epoch == arrival.sessionEpoch && selected?.hasOpenSession == true
            let inExperiment = captureBeganUptime.map { arrival.receivedUptime >= $0 } ?? false
            retainedPTPEvents.append(USBPTPEventEvidence(observedAt: Date(), observedUptimeSeconds: ProcessInfo.processInfo.systemUptime,
                sessionEpoch: arrival.sessionEpoch, experimentID: inExperiment ? (captureExperiment ?? lastExperiment) : nil,
                currentSession: current, length: packet.count,
                sha256: SHA256.hash(data: packet).map { String(format: "%02x", $0) }.joined(), packet: capped ? nil : packet,
                eventCode: parsed?.code, transactionID: parsed?.transactionID, parameters: parsed?.parameters,
                parseError: parsed == nil ? "Unknown/malformed PTP event container; raw preserved" : nil, sizeCapped: capped,
                receivedAt: arrival.receivedAt, receivedUptimeSeconds: arrival.receivedUptime,
                sourceDeviceIdentifier: arrival.sourceDeviceIdentifier, arrivalSequence: arrival.sequence))
            if !capped { eventPackets.append(packet) }
            if eventPackets.count > 64 { eventPackets.removeFirst() }
        }
    }
    private func waitForPhysicalDrain(timeout: TimeInterval) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while flight != nil {
            guard ContinuousClock.now < deadline else { throw GH7CameraError.drainTimeout }
            // Physical drain barrier must not be short-circuited by parent Task cancellation.
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
        }
    }
    func closeSession() async {
        if closingCamera != nil { record("session.close", "alreadyPending", "Existing close remains pending; no repeat."); return }
        epoch &+= 1; browsingActive = false
        capabilityRefreshTask?.cancel(); capabilityRefreshTask = nil
        discoveryTicket?.complete(.failure(GH7CameraError.cancelled)); discoveryTicket = nil; discoveryID = nil
        openTicket?.complete(.failure(GH7CameraError.cancelled))
        let camera = selected ?? openingCamera ?? deferredClose
        selected = nil; eventPackets = []; cameras = [:]
        publishDiscovery(force: true)
        // Keep browser alive while SDK work drains; browser.stop is not used as cancellation.
        if let camera { deferredClose = camera }
        flight?.ticket.complete(.failure(GH7CameraError.cancelled))
        do { try await waitForPhysicalDrain(timeout: 10) }
        catch { record("session.close", "deferred", "SDK request still pending; close waits for its exact callback/removal."); return }
        if openingCamera != nil { record("session.close", "deferred", "Open callback still pending; cannot overlap framework close."); return }
        // The retained callback may already have closed or removed the device
        // while this method was waiting. Only a still-owned deferred lease may close.
        if let camera = deferredClose { requestFrameworkClose(camera) }
        else if closingCamera == nil { browser.stop(); desynchronized = false }
    }
    private func requestFrameworkClose(_ camera: ICCameraDevice) {
        guard closingCamera == nil else { return }
        guard openingCamera == nil, flight == nil else { deferredClose = camera; return }
        deferredClose = nil; closingCamera = camera; let closeID = UUID(); closingID = closeID
        record("session.close", "submitted", "No PTP/open request overlaps framework close.")
        camera.requestCloseSession(options: nil) { error in
            Task { @MainActor in
                guard self.closingCamera === camera, self.closingID == closeID else { return }
                if error == nil, !camera.hasOpenSession {
                    camera.ptpEventHandler = { _ in }; self.eventCaptureEpoch = nil
                    self.closingCamera = nil; self.closingID = nil; self.desynchronized = false
                    self.browsingActive = false; self.capabilityRefreshTask?.cancel(); self.capabilityRefreshTask = nil
                    self.browser.stop()
                    self.record("session.close", "confirmed", "Framework reports closed; future explicit discovery permitted.")
                } else {
                    self.record("session.close", "failed", "Session may remain open; no repeat close/reopen/reset.")
                    // Retain close quarantine until genuine removal. No automatic retry.
                }
            }
        }
    }
    func observationSessionBinding() async -> String {
        guard let selected, selected.hasOpenSession, openingCamera == nil, closingCamera == nil, deferredClose == nil else { return "UNKNOWN" }
        return "USB/\(epoch)/\(selected.uuidString ?? String(describing: ObjectIdentifier(selected)))"
    }
    func sendObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                         responseDeadlineUptime: Double?) async throws -> PTPTransportReply {
        try await submit(command: command, outData: nil, timeout: timeout, latestSubmissionUptime: latestSubmissionUptime,
                         responseDeadlineUptime: responseDeadlineUptime)
    }
    func sendContinuousObservation(command: Data, timeout: TimeInterval, latestSubmissionUptime: Double?,
                                   responseDeadlineUptime: Double?, cleanup: Bool) async throws -> PTPTransportReply {
        try await submit(command: command, outData: nil, timeout: timeout, latestSubmissionUptime: latestSubmissionUptime,
                         responseDeadlineUptime: responseDeadlineUptime, continuousCleanup: cleanup)
    }
    func send(command: Data, outData: Data?, timeout: TimeInterval) async throws -> PTPTransportReply {
        try await submit(command: command, outData: outData, timeout: timeout,
                         latestSubmissionUptime: nil, responseDeadlineUptime: nil)
    }
    private func submit(command: Data, outData: Data?, timeout: TimeInterval, latestSubmissionUptime: Double?,
                        responseDeadlineUptime: Double?, continuousCleanup: Bool? = nil) async throws -> PTPTransportReply {
        let opcode = try PTPCodec.uint16(command, at: 6)
        let selector = command.count == 16 ? try PTPCodec.uint32(command, at: 12) : nil
        let isStopCommand = opcode == 0x9412 && selector == 0x0D000011
        let isMonitorOffCommand = opcode == 0x9705 && selector == 0x800500f1
        guard continuousCleanup != true || isStopCommand || isMonitorOffCommand else {
            throw GH7CameraError.unsupported("连续监看仅允许 Stop 与 Monitor Off 作为尾段清理。")
        }
        // The legacy send paths have no role argument. In continuous monitoring
        // the same Stop and Monitor Off opcodes also appear in the ordinary prelude.
        let isCleanupStop = continuousCleanup != false && isStopCommand
        let isMonitorCleanup = continuousCleanup != false && isMonitorOffCommand
        let isVendorCleanup = continuousCleanup == nil && opcode == 0x9103 && command.count == 12
        let isCleanup = isCleanupStop || isMonitorCleanup || isVendorCleanup
        if !isCleanup { try Task.checkCancellation() }
        let transactionID = try PTPCodec.uint32(command, at: 8)
        let expectedEpoch = epoch
        if flight != nil {
            guard isCleanup else { throw GH7CameraError.busy }
            record("request.stop", "waiting", "Cleanup waits up to 10s for the actual SDK flight.")
            try await waitForPhysicalDrain(timeout: 10)
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard epoch == expectedEpoch, browser.controlAuthorizationStatus.rawValue == ICAuthorizationStatus.authorized.rawValue,
                      let camera = selected, camera.hasOpenSession, openingCamera == nil, closingCamera == nil, deferredClose == nil else {
                    continuation.resume(throwing: GH7CameraError.disconnected)
                    return
                }
                guard flight == nil, !(isCleanupStop && cleanupStopSubmitted),
                      !(isMonitorCleanup && monitorCleanupStopSubmitted), !(isVendorCleanup && vendorCleanupSubmitted) else {
                    continuation.resume(throwing: GH7CameraError.busy)
                    return
                }
                guard !desynchronized || isCleanup else {
                    continuation.resume(throwing: GH7CameraError.transport("USB 请求曾超时或取消；仅可在请求排空后尝试一次结束取景，请随后重新连接。"))
                    return
                }
                if !isCleanup, Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let submittedUptime = ProcessInfo.processInfo.systemUptime
                let budget = min(timeout, (responseDeadlineUptime ?? .infinity) - submittedUptime)
                guard submittedUptime <= (latestSubmissionUptime ?? .infinity), budget.isFinite, budget > 0 else {
                    continuation.resume(throwing: FirstFrameObservationError.windowClosed)
                    return
                }
                let submittedAt = Date()
                let experiment = captureExperiment
                let ticket = CallbackTicket<PTPTransportReply>(continuation, timeout: budget) {
                    guard self.flight?.id == id else { return }
                    self.desynchronized = true
                    self.record("request", "timeout", "Logical timeout; exact SDK flight lease retained. No resend.")
                }
                flight = Flight(id: id, camera: camera, epoch: expectedEpoch, ticket: ticket)
                if isVendorCleanup { vendorCleanupSubmitted = true }
                else if opcode == 0x9102 { vendorCleanupSubmitted = false }
                if isMonitorCleanup { monitorCleanupStopSubmitted = true }
                else if opcode == 0x9705, selector == 0x800500f0 { monitorCleanupStopSubmitted = false }
                if isCleanupStop { cleanupStopSubmitted = true }
                else if opcode == 0x9412, selector == 0x0D000010 {
                    cleanupStopSubmitted = false
                    monitorCleanupStopSubmitted = false
                }
                record("request", "submitted", String(format: "opcode=0x%04X tid=%u bytes=%d epoch=%llu", opcode, transactionID, command.count, epoch))
                camera.requestSendPTPCommand(command, outData: outData) { data, ptpResponse, error in
                    let sdkReceivedAt = Date(); let sdkReceivedUptime = ProcessInfo.processInfo.systemUptime
                    Task { @MainActor in
                        guard self.flight?.id == id, self.flight?.camera === camera else {
                            ticket.complete(.failure(GH7CameraError.cancelled)); return
                        }
                        self.flight = nil
                        let valid = self.epoch == expectedEpoch && self.selected === camera && camera.hasOpenSession
                        self.record("request", valid ? "callback" : "staleCallback", String(format: "opcode=0x%04X data=%d response=%d apiError=%@", opcode, data.count, ptpResponse.count, error == nil ? "false" : "true"))
                        let accepted: Bool
                        if !valid { accepted = ticket.complete(.failure(GH7CameraError.cancelled)) }
                        else if let error { accepted = ticket.complete(.failure(error)) }
                        else { accepted = ticket.complete(.success(PTPTransportReply(inData: data, responseData: ptpResponse,
                            correlation: .frameworkCallback(requestTransactionID: transactionID)))) }
                        if !accepted { self.record("request", "lateTerminalCallback", "Physical request drained; prior timeout/cancel terminal preserved.") }
                        if (opcode == 0x9706 || self.captureAllCommands), let experiment, self.lastExperiment == experiment {
                            self.captureFrame(experiment: experiment, id: id, epoch: expectedEpoch, tid: transactionID,
                                submittedAt: submittedAt, submittedUptime: submittedUptime, sdkReceivedAt: sdkReceivedAt, sdkReceivedUptime: sdkReceivedUptime, command: command, data: data, response: ptpResponse,
                                apiError: error, currentSession: valid, logicalCompletionAccepted: accepted)
                        }
                        if let camera = self.deferredClose { self.requestFrameworkClose(camera) }
                    }
                }
            }
        } onCancel: {
            guard !isCleanup else { return }
            Task { @MainActor in
                guard self.flight?.id == id else { return }
                self.desynchronized = true
                self.flight?.ticket.complete(.failure(GH7CameraError.cancelled))
                self.record("request", "cancelled", "Logical cancellation; actual SDK flight retained for drain/cleanup.")
            }
        }
    }
    private func captureFrame(experiment: UUID, id: UUID, epoch: UInt64, tid: UInt32, submittedAt: Date, submittedUptime: Double, sdkReceivedAt: Date, sdkReceivedUptime: Double,
                              command: Data, data: Data, response: Data, apiError: Error?, currentSession: Bool, logicalCompletionAccepted: Bool) {
        let cap = 1_048_576
        let capped = !preserveCompleteRawExchanges && (command.count > cap || data.count > cap || response.count > cap ||
            command.count + data.count + response.count > cap + 4096)
        func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
        let evidence = USBRawFrameEvidence(experimentID: experiment, requestID: id, sessionEpoch: epoch,
            transactionID: tid, submittedAt: submittedAt, completedAt: Date(), submittedUptimeSeconds: submittedUptime,
            completedUptimeSeconds: ProcessInfo.processInfo.systemUptime, sdkReceivedAt: sdkReceivedAt, sdkReceivedUptimeSeconds: sdkReceivedUptime, commandLength: command.count,
            inDataLength: data.count, responseLength: response.count, commandSHA256: hash(command),
            inDataSHA256: hash(data), responseSHA256: hash(response), command: capped ? nil : command,
            inData: capped ? nil : data, response: capped ? nil : response, apiError: apiError != nil,
            currentSession: currentSession, logicalCompletionAccepted: logicalCompletionAccepted, sizeCapped: capped,
            apiErrorDomain: apiError.map { ($0 as NSError).domain }, apiErrorCode: apiError.map { ($0 as NSError).code },
            apiErrorDescription: apiError?.localizedDescription)
        if captureAllCommands, rawExchanges.count < rawExchangeLimit { rawExchanges.append(evidence) }
        guard (try? PTPCodec.uint16(command, at: 6)) == 0x9706 else { return }
        if rawFrames.isEmpty { rawFrames = [evidence] }
        else if rawFrames.count == 1 { rawFrames.append(evidence) }
        else { rawFrames[1] = evidence }
    }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard browser === self.browser, self.browsingActive, let camera = device as? ICCameraDevice,
                  camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue, camera.usbVendorID == 0x04da else { return }
            let key = camera.uuidString ?? String(describing: ObjectIdentifier(camera))
            self.cameras[key] = camera
            let devices = self.publishDiscovery()
            self.record("discovery", "candidate", "Panasonic USB candidate retained even before PTP capability is published; identity requires DeviceInfo.")
            self.discoveryTicket?.complete(.success(devices)); self.discoveryTicket = nil; self.discoveryID = nil
        }
    }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            guard browser === self.browser else { return }
            self.cameras = self.cameras.filter { $0.value !== device }; self.publishDiscovery()
            if self.selected === device || self.openingCamera === device || self.closingCamera === device ||
                self.deferredClose === device || self.flight?.camera === device {
                self.epoch &+= 1
                self.flight?.ticket.complete(.failure(GH7CameraError.disconnected)); self.flight = nil
                self.openTicket?.complete(.failure(GH7CameraError.disconnected)); self.openTicket = nil
                self.selected = nil; self.openingCamera = nil; self.openingID = nil; self.closingCamera = nil; self.closingID = nil; self.deferredClose = nil
                self.desynchronized = false; self.eventPackets = []; self.captureExperiment = nil
                self.record("device", "removed", "Actual device removal releases pending SDK lease; old callbacks cannot finish new requests.")
                self.onRemoval?()
            }
        }
    }
    nonisolated func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) {
        Task { @MainActor in
            guard browser === self.browser else { return }
            self.capabilityRefreshTask?.cancel(); self.capabilityRefreshTask = nil
            self.desynchronized = true
            self.flight?.ticket.complete(.failure(GH7CameraError.cancelled))
            self.record("browser", "suspended", "SDK flight retained; suspension does not authorize reset or resend.")
            self.onRemoval?()
        }
    }
}
