#if !SWIFT_PACKAGE && os(iOS) && !targetEnvironment(simulator)
import Foundation
@preconcurrency import ImageCaptureCore

@MainActor
private final class MobileUSBCallback<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var timeout: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, Error>, timeout seconds: TimeInterval) {
        self.continuation = continuation
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.finish(.failure(GH7CameraError.timeout))
        }
    }

    @discardableResult
    func finish(_ result: Result<Value, Error>) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        continuation.resume(with: result)
        return true
    }
}

@MainActor
final class MobileUSBDirectTransport: NSObject, MobileUSBPTPClient, ICDeviceBrowserDelegate {
    static let shared = MobileUSBDirectTransport()

    private struct Flight<Value> {
        let id = UUID()
        let camera: ICCameraDevice
        let callback: MobileUSBCallback<Value>
    }

    var onDiscoveryChanged: (([CameraDeviceDescriptor]) -> Void)?
    var onRemoval: (() -> Void)?
    var usesHardware: Bool { true }
    var usbProductID: UInt16? { selected.flatMap { UInt16(exactly: $0.usbProductID) } }
    // Logical timeout never releases an in-flight framework callback or an unconfirmed close.
    var isFrameworkClosePending: Bool { closing != nil || closeRequested }

    private var browser: ICDeviceBrowser?
    private var authorization: MobileUSBCallback<ICAuthorizationStatus>?
    private var devices: [ObjectIdentifier: (camera: ICCameraDevice, seen: ContinuousClock.Instant)] = [:]
    private var discovery: UUID?
    private var capabilityRefresh: Task<Void, Never>?
    private var lastPublishedDevices: [CameraDeviceDescriptor] = []
    private var selected: ICCameraDevice?
    private let eventInbox = PTPEventArrivalInbox()
    private var eventEpoch: UInt64 = 0
    private var ptpEvents: [PTPEventArrival] = []
    private var opening: Flight<Void>?
    private var closing: UUID?
    private var pending: Flight<PTPTransportReply>?
    private var closeRequested = false
    private var closeFailed = false
    private var desynchronized = false
    private var identified = false
    private var tailStopSubmitted = false
    private var tailMonitorOffSubmitted = false

    private override init() {
        super.init()
        GH7MobileUSBSession.countTransportInstance()
    }

    private func browserForDiscovery() -> ICDeviceBrowser {
        if let browser { return browser }
        let browser = ICDeviceBrowser()
        GH7MobileUSBSession.countDeviceBrowser()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        self.browser = browser
        return browser
    }

    private func authorize(_ browser: ICDeviceBrowser) async throws {
        guard authorization == nil else {
            throw GH7CameraError.transport("正在等待外接相机控制授权。")
        }
        let status = browser.controlAuthorizationStatus
        if status.rawValue == ICAuthorizationStatus.authorized.rawValue { return }
        guard status.rawValue == ICAuthorizationStatus.notDetermined.rawValue else {
            throw GH7CameraError.transport("未取得外接相机控制授权。请在系统设置中允许访问。")
        }

        let result: ICAuthorizationStatus = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let callback = MobileUSBCallback(continuation, timeout: 30)
                authorization = callback
                GH7MobileUSBSession.countHardwareRequest()
                browser.requestControlAuthorization { status in
                    Task { @MainActor in
                        guard self.authorization === callback else { return }
                        self.authorization = nil
                        callback.finish(.success(status))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.authorization?.finish(.failure(CancellationError())) }
        }
        guard result.rawValue == ICAuthorizationStatus.authorized.rawValue else {
            throw GH7CameraError.transport("外接相机控制授权未通过。")
        }
    }

    func discover() async throws -> [CameraDeviceDescriptor] {
        guard discovery == nil, selected == nil, opening == nil, pending == nil, !isFrameworkClosePending else {
            throw GH7CameraError.busy
        }
        try Task.checkCancellation()
        let browser = browserForDiscovery()
        try await authorize(browser)
        try Task.checkCancellation()

        let token = UUID()
        discovery = token
        startBrowsing(browser)
        let began = ContinuousClock.now
        let deadline = began.advanced(by: .seconds(7))
        var restarted = false
        repeat {
            try Task.checkCancellation()
            guard discovery == token else { throw GH7CameraError.cancelled }
            let candidates = publishDiscovery()
            if candidates.contains(where: \.canAcceptPTPCommands) {
                refreshCapabilities(token)
                return candidates
            }
            if !restarted, began.duration(to: .now) >= .milliseconds(3_500) {
                restarted = true
                // Reuse the same browser and retire the old enumeration before starting again.
                GH7MobileUSBSession.countHardwareRequest()
                browser.stop()
                devices.removeAll()
                try await Task.sleep(for: .milliseconds(450))
                guard discovery == token else { throw GH7CameraError.cancelled }
                startBrowsing(browser)
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        refreshCapabilities(token)
        return publishDiscovery()
    }

    private func startBrowsing(_ browser: ICDeviceBrowser) {
        guard !browser.isBrowsing else { return }
        GH7MobileUSBSession.countHardwareRequest()
        browser.start()
    }

    private func candidate(_ device: ICDevice) -> ICCameraDevice? {
        guard let camera = device as? ICCameraDevice,
              camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue,
              camera.usbVendorID == 0x04da || acceptsPTP(camera) else { return nil }
        return camera
    }

    private func acceptsPTP(_ camera: ICCameraDevice) -> Bool {
        camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue)
    }

    private func identifier(_ camera: ICCameraDevice) -> String {
        camera.uuidString ?? String(describing: ObjectIdentifier(camera))
    }

    private func scan() -> [ICCameraDevice] {
        if let snapshot = browser?.devices, browser?.isBrowsing == true {
            let now = ContinuousClock.now
            for device in snapshot {
                guard let camera = candidate(device) else { continue }
                devices[ObjectIdentifier(camera)] = (camera, now)
            }
            // A delegate notification can precede the framework snapshot by a frame.
            devices = devices.filter { $0.value.seen.duration(to: now) <= .milliseconds(350) }
        }
        return devices.values.map(\.camera)
    }

    @discardableResult
    private func publishDiscovery() -> [CameraDeviceDescriptor] {
        guard discovery != nil else { return [] }
        let descriptors = scan().map { camera in
            CameraDeviceDescriptor(id: identifier(camera), name: camera.name ?? "Panasonic USB 相机", transport: .usb,
                                   canAcceptPTPCommands: acceptsPTP(camera))
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if descriptors != lastPublishedDevices {
            lastPublishedDevices = descriptors
            onDiscoveryChanged?(descriptors)
        }
        return descriptors
    }

    private func refreshCapabilities(_ token: UUID) {
        capabilityRefresh?.cancel()
        capabilityRefresh = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.discovery == token else { return }
                self.publishDiscovery()
            }
        }
    }

    private func endDiscovery() {
        discovery = nil
        capabilityRefresh?.cancel()
        capabilityRefresh = nil
        lastPublishedDevices = []
    }

    func openSession(device: CameraDeviceDescriptor) async throws {
        guard discovery != nil, selected == nil, opening == nil, pending == nil, !isFrameworkClosePending else {
            throw GH7CameraError.busy
        }
        guard browser?.controlAuthorizationStatus.rawValue == ICAuthorizationStatus.authorized.rawValue,
              device.transport == .usb, let camera = scan().first(where: { identifier($0) == device.id }),
              acceptsPTP(camera) else {
            throw GH7CameraError.unsupported("该设备没有可用的 USB PTP 通道。")
        }
        try Task.checkCancellation()
        endDiscovery()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let flight = Flight<Void>(camera: camera, callback: MobileUSBCallback(continuation, timeout: 6))
            opening = flight
            GH7MobileUSBSession.countHardwareRequest()
            camera.requestOpenSession(options: nil) { error in
                Task { @MainActor in
                    guard self.opening?.id == flight.id else { return }
                    self.opening = nil
                    if camera.hasOpenSession {
                        self.selected = camera
                        self.installEventHandler(for: camera)
                    }
                    if let error {
                        flight.callback.finish(.failure(error))
                        if camera.hasOpenSession { self.closeRequested = true }
                    } else if camera.hasOpenSession {
                        let accepted = flight.callback.finish(.success(()))
                        if !accepted { self.closeRequested = true }
                    } else {
                        flight.callback.finish(.failure(GH7CameraError.disconnected))
                    }
                    self.closeIfDrained()
                }
            }
        }
    }

    private func installEventHandler(for camera: ICCameraDevice) {
        eventEpoch &+= 1
        let epoch = eventEpoch
        let inbox = eventInbox
        let deviceID = identifier(camera)
        camera.ptpEventHandler = { packet in
            inbox.receive(packet: packet, sessionEpoch: epoch, sourceDeviceIdentifier: deviceID,
                          receivedAt: Date(), receivedUptime: ProcessInfo.processInfo.systemUptime)
        }
    }

    func traceSnapshot() -> MobileUSBTraceSnapshot {
        let arrivals = eventInbox.drain().arrivals
        ptpEvents.append(contentsOf: arrivals.filter { $0.sessionEpoch == eventEpoch })
        if ptpEvents.count > 128 { ptpEvents.removeFirst(ptpEvents.count - 128) }
        return MobileUSBTraceSnapshot(ptpEvents: ptpEvents)
    }

    func send(command: Data, outData: Data?, timeout: TimeInterval, liveViewCleanup: Bool?) async throws -> PTPTransportReply {
        let opcode = try PTPCodec.uint16(command, at: 6)
        let transaction = try PTPCodec.uint32(command, at: 8)
        guard command.count >= 12, command.count <= 32, (command.count - 12).isMultiple(of: 4),
              try PTPCodec.uint32(command, at: 0) == UInt32(command.count),
              try PTPCodec.uint16(command, at: 4) == 1 else {
            throw GH7CameraError.malformed("无效的 PTP 命令容器。")
        }
        let parameters = try stride(from: 12, to: command.count, by: 4).map { try PTPCodec.uint32(command, at: $0) }
        let recipe = GH7CommandRecipe(opcode: opcode, parameters: parameters, outData: outData,
            isReadOnly: [0x1001, 0x1004, 0x1006, 0x1007, 0x1008, 0x100a, 0x101b, 0x9112,
                         0x9107, 0x9108, 0x9402, 0x9408, 0x9414, 0x9706, 0x9901, 0x9906, 0x9907].contains(opcode))
        let isStop = recipe == GH7CommandRecipes.liveView(start: false)
        let isMonitorOff = recipe == MobileUSBCommand.monitorOff
        let isTail = liveViewCleanup == true
        guard MobileUSBCommand.permitted(recipe), !isTail || isStop || isMonitorOff,
              identified || recipe == GH7CommandRecipes.deviceInfo else {
            throw GH7CameraError.unverified("有线命令未通过机身身份或协议校验。")
        }
        if isTail, pending != nil { await waitForDrain() }
        if !isTail { try Task.checkCancellation() }
        guard browser?.controlAuthorizationStatus.rawValue == ICAuthorizationStatus.authorized.rawValue,
              let camera = selected, camera.hasOpenSession, !closeRequested,
              pending == nil, opening == nil, closing == nil else { throw GH7CameraError.disconnected }
        guard !desynchronized || isTail else { throw GH7CameraError.drainTimeout }
        guard !isTail || !(isStop && tailStopSubmitted) && !(isMonitorOff && tailMonitorOffSubmitted) else {
            throw GH7CameraError.busy
        }
        if isTail && isStop { tailStopSubmitted = true }
        if isTail && isMonitorOff { tailMonitorOffSubmitted = true }
        if recipe == GH7CommandRecipes.liveView(start: true) {
            tailStopSubmitted = false
            tailMonitorOffSubmitted = false
        }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                let flight = Flight(camera: camera, callback: MobileUSBCallback(continuation, timeout: timeout))
                pending = flight
                GH7MobileUSBSession.countHardwareRequest()
                camera.requestSendPTPCommand(command, outData: outData) { data, response, error in
                    Task { @MainActor in
                        guard self.pending?.id == flight.id else { return }
                        self.pending = nil
                        if let error {
                            flight.callback.finish(.failure(error))
                        } else {
                            if recipe == GH7CommandRecipes.deviceInfo,
                               (try? PTPResponse.parse(response).isSuccess) == true,
                               (try? CameraDeviceInfo.parse(data).model.trimmingCharacters(in: .whitespacesAndNewlines)) == "DC-GH7" {
                                self.identified = true
                            }
                            flight.callback.finish(.success(PTPTransportReply(inData: data, responseData: response,
                                correlation: .frameworkCallback(requestTransactionID: transaction))))
                        }
                        self.closeIfDrained()
                    }
                }
            }
        } catch {
            if selected === camera { desynchronized = true }
            throw error
        }
    }

    private func waitForDrain() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while (opening != nil || pending != nil), ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    func closeSession() async {
        endDiscovery()
        closeRequested = true
        await waitForDrain()
        closeIfDrained()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while closing != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private func closeIfDrained() {
        guard closeRequested, opening == nil, pending == nil, closing == nil, !closeFailed else { return }
        guard let camera = selected, camera.hasOpenSession else { resetLease(); return }
        // The completion callback, rather than a logical timeout, releases the physical lease.
        let operation = UUID()
        closing = operation
        GH7MobileUSBSession.countHardwareRequest()
        camera.requestCloseSession(options: nil) { _ in
            Task { @MainActor in
                guard self.closing == operation else { return }
                self.closing = nil
                if camera.hasOpenSession {
                    self.closeFailed = true
                } else {
                    self.resetLease()
                }
            }
        }
    }

    private func resetLease() {
        selected?.ptpEventHandler = { _ in }
        selected = nil
        eventEpoch &+= 1
        _ = eventInbox.drain()
        ptpEvents.removeAll(keepingCapacity: true)
        closeRequested = false
        closeFailed = false
        desynchronized = false
        identified = false
        tailStopSubmitted = false
        tailMonitorOffSubmitted = false
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard self.browser === browser, let camera = self.candidate(device) else { return }
            self.devices[ObjectIdentifier(camera)] = (camera, .now)
            self.publishDiscovery()
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.devices.removeValue(forKey: ObjectIdentifier(device))
            self.publishDiscovery()
            guard self.selected === device || self.opening?.camera === device else { return }
            let open = self.opening
            let request = self.pending
            self.opening = nil
            self.pending = nil
            self.closing = nil
            self.resetLease()
            open?.callback.finish(.failure(GH7CameraError.disconnected))
            request?.callback.finish(.failure(GH7CameraError.disconnected))
            self.onRemoval?()
        }
    }

    nonisolated func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) {
        Task { @MainActor in
            guard self.browser === browser, self.selected != nil || self.opening != nil else { return }
            self.desynchronized = true
            self.pending?.callback.finish(.failure(GH7CameraError.cancelled))
            self.onRemoval?()
        }
    }
}
#endif
