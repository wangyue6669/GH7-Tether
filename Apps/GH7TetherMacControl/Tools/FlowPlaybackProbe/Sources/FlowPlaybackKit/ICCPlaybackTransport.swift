import Foundation
import GH7TetherCore
@preconcurrency import ImageCaptureCore

struct ICCDeviceSummary: Codable, Equatable {
    let name: String
    let vendorID: String
    let productID: String
    let locationID: String
    let ptpCommandsAvailable: Bool
}

struct PlaybackReply {
    let response: PTPResponse
    let data: Data
    let receivedAt: Double
}

enum PlaybackTransportError: LocalizedError {
    case awaitingCallback

    var errorDescription: String? {
        switch self {
        case .awaitingCallback: return "上一条 ICC 请求的物理回调尚未排空，本条未提交。"
        }
    }
}

@MainActor protocol PlaybackTransport: AnyObject {
    var discovered: [ICCDeviceSummary] { get }
    var attemptedDevice: ICCDeviceSummary? { get }
    var events: [FlowPTPEvent] { get }
    var closed: Bool { get }
    var closeAcknowledged: Bool { get }
    var pendingCallback: Bool { get }
    var submittedPTPCommands: Int { get }
    func open() async throws
    func send(_ command: PlaybackCommand) async throws -> PlaybackReply
    func drain(for time: Duration) async -> Bool
    func close() async throws
}

@MainActor private final class Callback<Value> {
    var continuation: CheckedContinuation<Value, Error>?
    var timer: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, Error>, timeout: Duration) {
        self.continuation = continuation
        timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish(.failure(GH7CameraError.timeout))
        }
    }

    func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel()
        timer = nil
        continuation.resume(with: result)
    }
}

@MainActor final class ICCPlaybackTransport: NSObject, PlaybackTransport, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    static private(set) var instances = 0
    static private(set) var browsers = 0
    static private(set) var requests = 0

    private var browser: ICDeviceBrowser?
    private var cameras: [ObjectIdentifier: ICCameraDevice] = [:]
    private var camera: ICCameraDevice?
    private var identified = false
    private let allowTestRecord: Bool
    private var physical: (id: UUID, removed: () -> Void)?
    private var tid: UInt32 = 1

    private(set) var events: [FlowPTPEvent] = []
    private(set) var discovered: [ICCDeviceSummary] = []
    private(set) var attemptedDevice: ICCDeviceSummary?
    private(set) var closeAcknowledged = false
    private(set) var submittedPTPCommands = 0

    init(allowTestRecord: Bool = false) {
        self.allowTestRecord = allowTestRecord
        super.init()
        Self.instances += 1
    }

    var closed: Bool { physical == nil && camera?.hasOpenSession != true && browser == nil }
    var pendingCallback: Bool { physical != nil }

    func open() async throws {
        guard browser == nil, camera == nil, physical == nil else { throw GH7CameraError.busy }
        let browser = ICDeviceBrowser()
        Self.browsers += 1
        self.browser = browser
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        var stable: (id: ObjectIdentifier, since: ContinuousClock.Instant)?
        while clock.now < deadline {
            for device in browser.devices ?? [] { remember(device) }
            guard cameras.count <= 1 else { throw GH7CameraError.unverified("发现多台 Panasonic USB 相机，避免选错设备。") }
            if let (id, candidate) = cameras.first, Self.summary(candidate).ptpCommandsAvailable {
                if stable?.id != id { stable = (id, clock.now) }
                if let since = stable?.since, since.duration(to: clock.now) >= .milliseconds(160) {
                    attemptedDevice = Self.summary(candidate)
                    guard candidate.usbProductID == 0x2384 else {
                        throw GH7CameraError.unverified("回放探针仅对 LUMIX Flow（0x2384）打开 ICC 会话。")
                    }
                    camera = candidate
                    candidate.delegate = self
                    let _: Void = try await awaitCallback(timeout: .seconds(2)) { done in
                        candidate.requestOpenSession(options: nil) { error in
                            if let error { done(.failure(error)) } else { done(.success(())) }
                        }
                    }
                    guard camera === candidate, candidate.hasOpenSession else { throw GH7CameraError.disconnected }
                    return
                }
            } else { stable = nil }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw GH7CameraError.unsupported(discovered.isEmpty
            ? "ICC 未枚举到 Panasonic USB 相机。"
            : "ICC 已枚举 Panasonic USB 相机，但未见可用的 PTP 命令能力。")
    }

    func send(_ command: PlaybackCommand) async throws -> PlaybackReply {
        try command.validate(allowTestRecord: allowTestRecord)
        guard await drain(for: .milliseconds(120)) else { throw PlaybackTransportError.awaitingCallback }
        guard let camera, camera.hasOpenSession, camera.usbProductID == 0x2384 else { throw GH7CameraError.disconnected }
        guard command == .identity || identified else { throw GH7CameraError.unverified("DeviceInfo 尚未确认 DC-GH7。") }
        let packet = try PTPCodec.command(opcode: command.opcode, transactionID: tid, parameters: command.parameters)
        tid += 1
        let timeout = Self.commandTimeout(for: command.opcode)
        let reply: PlaybackReply = try await awaitCallback(timeout: timeout) { done in
            self.submittedPTPCommands += 1
            camera.requestSendPTPCommand(packet, outData: command.outData) { data, response, error in
                if let error { done(.failure(error)); return }
                do {
                    // The dedicated ICC completion determines correlation; ICC may replace the wire TID.
                    done(.success(PlaybackReply(response: try PTPResponse.parse(response), data: data,
                                            receivedAt: ProcessInfo.processInfo.systemUptime)))
                } catch { done(.failure(error)) }
            }
        }
        if command == .identity, reply.response.isSuccess { identified = (try? CameraDeviceInfo.parse(reply.data)).map(isGH7) == true }
        return reply
    }

    nonisolated static func commandTimeout(for opcode: UInt16) -> Duration {
        switch opcode {
        case 0x940c: return .seconds(3)
        case 0x9905, 0x9901: return .seconds(2)
        case 0x1001: return .seconds(1)
        default: return .milliseconds(625)
        }
    }

    func drain(for time: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: time)
        while physical != nil && clock.now < deadline {
            // The signal handler marks the probe as interrupted without cancelling this task.
            do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
        }
        return physical == nil
    }

    func close() async throws {
        defer {
            if physical == nil && camera?.hasOpenSession != true {
                camera?.delegate = nil
                camera = nil
                identified = false
                browser?.stop()
                browser?.delegate = nil
                browser = nil
                cameras.removeAll()
            }
        }
        guard await drain(for: .seconds(2)) else { throw PlaybackTransportError.awaitingCallback }
        guard let camera, camera.hasOpenSession else { return }
        do {
            let _: Void = try await awaitCallback(timeout: .seconds(2)) { done in
                camera.requestCloseSession(options: nil) { error in
                    if let error { done(.failure(error)) } else { done(.success(())) }
                }
            }
        } catch GH7CameraError.timeout {
            let drained = await drain(for: .seconds(2))
            guard drained, self.camera === camera, !camera.hasOpenSession else { throw GH7CameraError.timeout }
        }
        guard !camera.hasOpenSession else { throw GH7CameraError.transport("ICC 会话仍报告打开。") }
        closeAcknowledged = self.camera === camera
    }

    private func awaitCallback<Value>(timeout: Duration,
                                      start: (@escaping (Result<Value, Error>) -> Void) -> Void) async throws -> Value {
        guard physical == nil else { throw GH7CameraError.busy }
        return try await withCheckedThrowingContinuation { continuation in
            let callback = Callback(continuation, timeout: timeout)
            let id = UUID()
            physical = (id, { callback.finish(.failure(GH7CameraError.disconnected)) })
            Self.requests += 1
            start { result in
                Task { @MainActor in
                    guard self.physical?.id == id else { return }
                    self.physical = nil
                    callback.finish(result)
                }
            }
        }
    }

    private static func summary(_ device: ICCameraDevice) -> ICCDeviceSummary {
        ICCDeviceSummary(name: device.name ?? "Panasonic USB", vendorID: hex(UInt16(truncatingIfNeeded: device.usbVendorID)),
                         productID: hex(UInt16(truncatingIfNeeded: device.usbProductID)),
                         locationID: hex(UInt32(truncatingIfNeeded: device.usbLocationID)),
                         ptpCommandsAvailable: device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue))
    }

    private func remember(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice, camera.usbVendorID == 0x04da,
              camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
        cameras[ObjectIdentifier(camera)] = camera
        let description = Self.summary(camera)
        if let index = discovered.firstIndex(where: { $0.locationID == description.locationID && $0.productID == description.productID }) {
            discovered[index] = description
        } else {
            discovered.append(description)
        }
    }

    private func removed(_ device: ICDevice) {
        cameras.removeValue(forKey: ObjectIdentifier(device))
        guard camera === device else { return }
        camera?.delegate = nil
        camera = nil
        identified = false
        let flight = physical
        physical = nil
        flight?.removed()
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in if self.browser === browser { self.remember(device) } }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in if self.browser === browser { self.removed(device) } }
    }

    nonisolated func didRemove(_ device: ICDevice) {
        Task { @MainActor in self.removed(device) }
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
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        let event = FlowPTPEvent.capture(eventData)
        Task { @MainActor in
            guard self.camera === camera else { return }
            self.events.append(event)
        }
    }
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
}
