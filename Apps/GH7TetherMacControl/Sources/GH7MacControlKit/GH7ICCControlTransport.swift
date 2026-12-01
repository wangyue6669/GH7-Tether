import Foundation
import GH7MacLabKit
import GH7TetherCore
@preconcurrency import ImageCaptureCore

@MainActor protocol GH7ControlTransport: AnyObject {
    var isFullyClosed: Bool { get }
    var canContinueAfterRejection: Bool { get }
    func open() async throws
    func drain() async throws
    func send(_ recipe: GH7CommandRecipe, transactionID: UInt32, cleanup: Bool,
              shouldStop: () -> Bool) async throws -> PTPTransportReply
    func close() async throws
}

@MainActor private final class ControlTicket<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var timeout: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, Error>, seconds: Double) {
        self.continuation = continuation
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.finish(.failure(GH7CameraError.timeout))
        }
    }

    func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        continuation.resume(with: result)
    }
}

struct GH7DiscoveryLease {
    private(set) var owner: UUID?
    private(set) var started = false
    private var restarted = false

    mutating func acquire(_ id: UUID) -> Bool {
        guard owner == nil else { return false }
        owner = id
        restarted = false
        return true
    }

    mutating func startIfNeeded() -> Bool {
        guard owner != nil, !started else { return false }
        started = true
        return true
    }

    mutating func needsRestart(_ id: UUID, elapsed: Double, hasReadyCamera: Bool) -> Bool {
        guard owner == id, elapsed >= 3.5, !hasReadyCamera, !restarted else { return false }
        restarted = true
        return true
    }

    mutating func release(_ id: UUID) {
        if owner == id { owner = nil }
    }
}

@MainActor private final class GH7USBDiscovery: NSObject, ICDeviceBrowserDelegate {
    private var browser: ICDeviceBrowser?
    private var devices: [ObjectIdentifier: (camera: ICCameraDevice, seen: Double)] = [:]
    private weak var transport: GH7ICCControlTransport?
    private var lease = GH7DiscoveryLease()
    private(set) var browserInstances = 0

    func acquire(_ id: UUID, transport: GH7ICCControlTransport) throws {
        guard lease.acquire(id) else { throw GH7CameraError.busy }
        self.transport = transport
        if lease.startIfNeeded() {
            let browser = ICDeviceBrowser()
            browserInstances += 1
            self.browser = browser
            browser.delegate = self
            browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
                ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
            browser.start()
        }
    }

    func holds(_ id: UUID) -> Bool { lease.owner == id }

    func release(_ id: UUID) {
        guard holds(id) else { return }
        lease.release(id)
        transport = nil
    }

    func scan() -> [ICCameraDevice] {
        if let snapshot = browser?.devices, browser?.isBrowsing == true {
            for device in snapshot { remember(device) }
            let cutoff = ProcessInfo.processInfo.systemUptime - 0.35
            // Allow didAdd to lead the SDK snapshot briefly, without retaining stale objects across reconnects.
            devices = devices.filter { $0.value.seen >= cutoff }
        }
        return devices.values.map(\.camera)
    }

    func shouldRestart(_ id: UUID, elapsed: Double) -> Bool {
        lease.needsRestart(id, elapsed: elapsed, hasReadyCamera: false)
    }

    func restart(_ id: UUID) async {
        guard holds(id), let browser else { return }
        browser.stop()
        devices.removeAll(keepingCapacity: true)
        // Leave the SDK time to retire the old scan before starting the same browser again.
        let clock = ContinuousClock()
        let until = clock.now.advanced(by: .milliseconds(450))
        try? await Task.sleep(for: .milliseconds(50))
        while browser.isBrowsing && clock.now < until && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
        browser.start()
    }

    func remember(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice, camera.usbVendorID == 0x04da,
              camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
        devices[ObjectIdentifier(camera)] = (camera, ProcessInfo.processInfo.systemUptime)
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.remember(device)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.devices.removeValue(forKey: ObjectIdentifier(device))
            self.transport?.handleDeviceRemoved(device)
        }
    }

    func forget(_ device: ICDevice) { devices.removeValue(forKey: ObjectIdentifier(device)) }
}

@MainActor final class GH7ICCControlTransport: NSObject, GH7ControlTransport, ICCameraDeviceDelegate {
    private(set) static var instanceCount = 0
    private(set) static var hardwareRequests = 0
    private static let discovery = GH7USBDiscovery()
    static var browserInstanceCount: Int { discovery.browserInstances }

    private struct Flight<Value> {
        let id = UUID()
        let camera: ICCameraDevice
        let ticket: ControlTicket<Value>
    }

    private let discoveryID = UUID()
    private var probes: [ObjectIdentifier: ICCameraDevice] = [:]
    private var selected: ICCameraDevice?
    var onPTPEvent: ((Data) -> Void)?
    private var opening: Flight<Void>?
    private var closing: Flight<Void>?
    private var pending: Flight<PTPTransportReply>?
    private var identified = false
    private var quarantined = false

    static func interactive() throws -> GH7ICCControlTransport {
        let flags = CommandLine.arguments
        guard !flags.contains("--offline"), !flags.contains("--offline-app-audit"),
              !flags.contains("--offline-ui-showcase") else {
            throw GH7CameraError.unsupported("离线模式禁用设备发现。")
        }
        try SigningPreflight.validateOwnExecutable()
        return GH7ICCControlTransport()
    }

    private override init() {
        super.init()
        Self.instanceCount += 1
    }

    var isFullyClosed: Bool {
        !Self.discovery.holds(discoveryID) && selected == nil && opening == nil && closing == nil && pending == nil
    }

    var canContinueAfterRejection: Bool {
        identified && !quarantined && selected?.hasOpenSession == true &&
            opening == nil && closing == nil && pending == nil
    }

    func open() async throws {
        guard isFullyClosed else { throw GH7CameraError.busy }
        try Self.discovery.acquire(discoveryID, transport: self)
        do { try await discoverAndOpen() }
        catch {
            // A timed-out open still owns the SDK callback and lease until drained.
            if opening == nil { try await close() }
            throw error
        }
    }

    private func discoverAndOpen() async throws {
        let clock = ContinuousClock()
        let began = clock.now
        let deadline = began.advanced(by: .seconds(12))
        var stable: (id: ObjectIdentifier, since: ContinuousClock.Instant)?
        while clock.now < deadline {
            let candidates = Self.discovery.scan()
            let ids = Set(candidates.map(ObjectIdentifier.init))
            for (id, camera) in probes where !ids.contains(id) {
                if camera.delegate === self { camera.delegate = nil }
                probes.removeValue(forKey: id)
            }
            for camera in candidates where probes[ObjectIdentifier(camera)] == nil {
                camera.delegate = self
                probes[ObjectIdentifier(camera)] = camera
            }
            let available = candidates.filter { $0.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) }
            guard available.count <= 1 else { throw GH7CameraError.unsupported("检测到多台 Panasonic USB PTP 相机，无法唯一选择。") }
            if let camera = available.first {
                let id = ObjectIdentifier(camera)
                if stable?.id != id { stable = (id, clock.now) }
                if let since = stable?.since, since.duration(to: clock.now) >= .milliseconds(150) {
                    detachProbes(keeping: camera)
                    try await openCamera(camera)
                    return
                }
            } else {
                stable = nil
                if began.duration(to: clock.now) >= .milliseconds(3500),
                   Self.discovery.shouldRestart(discoveryID, elapsed: 3.5) {
                    detachProbes()
                    await Self.discovery.restart(discoveryID)
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw GH7CameraError.unsupported("未发现唯一可用的 Panasonic USB PTP 相机。")
    }

    private func detachProbes(keeping selectedCamera: ICCameraDevice? = nil) {
        for camera in probes.values where camera !== selectedCamera {
            if camera.delegate === self { camera.delegate = nil }
        }
        probes.removeAll(keepingCapacity: true)
    }

    private func openCamera(_ camera: ICCameraDevice) async throws {
        camera.delegate = self
        try await withCheckedThrowingContinuation { continuation in
            let ticket = ControlTicket<Void>(continuation, seconds: 8)
            let flight = Flight(camera: camera, ticket: ticket)
            opening = flight
            camera.requestOpenSession(options: nil) { error in
                Task { @MainActor in
                    guard self.opening?.id == flight.id else { return }
                    self.opening = nil
                    if camera.hasOpenSession { self.selected = camera }
                    else if camera.delegate === self { camera.delegate = nil }
                    if let error { ticket.finish(.failure(error)) }
                    else if camera.hasOpenSession { ticket.finish(.success(())) }
                    else { ticket.finish(.failure(GH7CameraError.disconnected)) }
                }
            }
        }
    }

    func drain() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while opening != nil || pending != nil {
            guard clock.now < deadline else { throw GH7CameraError.drainTimeout }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    func send(_ recipe: GH7CommandRecipe, transactionID: UInt32, cleanup: Bool,
              shouldStop: () -> Bool) async throws -> PTPTransportReply {
        guard let camera = selected, camera.hasOpenSession, pending == nil, opening == nil, closing == nil else {
            throw GH7CameraError.disconnected
        }
        guard identified || recipe == GH7CommandRecipes.deviceInfo else {
            throw GH7CameraError.unverified("DeviceInfo 确认 DC-GH7 后才可提交厂商命令。")
        }
        if cleanup, try !Self.isSafeCleanup(recipe) { throw GH7CameraError.unverified("不允许将普通命令作为清理提交。") }
        guard !quarantined || cleanup else { throw GH7CameraError.drainTimeout }
        let command = try PTPCodec.command(opcode: recipe.opcode, transactionID: transactionID, parameters: recipe.parameters)
        do {
            return try await withCheckedThrowingContinuation { continuation in
                if !cleanup && (shouldStop() || Task.isCancelled) {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let ticket = ControlTicket<PTPTransportReply>(continuation, seconds: 5)
                let flight = Flight(camera: camera, ticket: ticket)
                pending = flight
                Self.hardwareRequests += 1
                camera.requestSendPTPCommand(command, outData: recipe.outData) { data, response, error in
                    Task { @MainActor in
                        guard self.pending?.id == flight.id, self.selected === camera else { return }
                        self.pending = nil
                        if let error {
                            ticket.finish(.failure(error))
                            return
                        }
                        if recipe == GH7CommandRecipes.deviceInfo,
                           (try? PTPResponse.parse(response).isSuccess) == true,
                           let info = try? CameraDeviceInfo.parse(data), info.model == "DC-GH7" {
                            self.identified = true
                        }
                        ticket.finish(.success(PTPTransportReply(inData: data, responseData: response,
                            correlation: .frameworkCallback(requestTransactionID: transactionID))))
                    }
                }
            }
        } catch {
            quarantined = true
            throw error
        }
    }

    static func isSafeCleanup(_ recipe: GH7CommandRecipe) throws -> Bool {
        if recipe == GH7CommandRecipes.liveView(start: false) ||
            (recipe.opcode == 0x9705 && recipe.parameters == [0x800500f1] && recipe.outData == nil) {
            return true
        }
        if recipe == (try GH7ControlCommandBuilder.focus(.stop)) { return true }
        if recipe == (try GH7ControlCommandBuilder.afAreaEnd()) { return true }
        guard recipe.opcode == 0x9416, recipe.parameters == [0x09000024],
              let payload = recipe.outData, payload.count == 12 else { return false }
        return try PTPCodec.uint32(payload, at: 0) == 0x09000024 && PTPCodec.uint32(payload, at: 4) == 4
    }

    func close() async throws {
        try await drain()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while closing != nil {
            guard clock.now < deadline else { throw GH7CameraError.timeout }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard let camera = selected else { releaseDiscovery(); return }
        try await withCheckedThrowingContinuation { continuation in
            let ticket = ControlTicket<Void>(continuation, seconds: 10)
            let flight = Flight(camera: camera, ticket: ticket)
            closing = flight
            camera.requestCloseSession(options: nil) { error in
                Task { @MainActor in
                    guard self.closing?.id == flight.id else { return }
                    self.closing = nil
                    if error == nil && !camera.hasOpenSession {
                        camera.delegate = nil
                        self.selected = nil
                        self.releaseDiscovery()
                        ticket.finish(.success(()))
                    } else {
                        ticket.finish(.failure(error ?? GH7CameraError.transport("ICC 尚未确认会话关闭。")))
                    }
                }
            }
        }
    }

    private func releaseDiscovery() {
        detachProbes()
        identified = false
        quarantined = false
        Self.discovery.release(discoveryID)
    }

    fileprivate func handleDeviceRemoved(_ device: ICDevice) {
        guard Self.discovery.holds(discoveryID) else { return }
        if let probe = probes.removeValue(forKey: ObjectIdentifier(device)), probe.delegate === self {
            probe.delegate = nil
        }
        guard selected === device || opening?.camera === device else { return }
        let open = opening
        let close = closing
        let request = pending
        opening = nil
        closing = nil
        pending = nil
        if let camera = device as? ICCameraDevice, camera.delegate === self { camera.delegate = nil }
        selected = nil
        releaseDiscovery()
        open?.ticket.finish(.failure(GH7CameraError.disconnected))
        request?.ticket.finish(.failure(GH7CameraError.disconnected))
        close?.ticket.finish(.success(()))
    }

    nonisolated func didRemove(_ device: ICDevice) {
        Task { @MainActor in
            guard Self.discovery.holds(self.discoveryID) else { return }
            Self.discovery.forget(device)
            self.handleDeviceRemoved(device)
        }
    }

    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {}
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        Task { @MainActor in
            guard Self.discovery.holds(self.discoveryID),
                  self.probes[ObjectIdentifier(camera)] === camera || self.selected === camera else { return }
            Self.discovery.remember(camera)
        }
    }
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        Task { @MainActor in
            guard self.selected === camera else { return }
            self.onPTPEvent?(eventData)
        }
    }
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
}
