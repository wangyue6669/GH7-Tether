import Foundation
import FocusDemoCore
@preconcurrency import ImageCaptureCore

@MainActor
final class ICCCameraLink: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    private var browser: ICDeviceBrowser?
    private var device: ICCameraDevice?
    private var identified = false
    private var transaction: UInt32 = 1
    private var pending: (id: UUID, removed: () -> Void)?
    private(set) var mode: GH7USBMode?

    var hasOpenSession: Bool { device?.hasOpenSession == true }
    var isClosed: Bool { browser == nil && device == nil && pending == nil }

    func open(shouldStop: () -> Bool) async throws {
        let browser = ICDeviceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(6)
        var candidate: (id: ObjectIdentifier, since: ContinuousClock.Instant)?
        while clock.now < deadline {
            if shouldStop() { throw CancellationError() }
            let candidates = (browser.devices ?? []).compactMap { $0 as? ICCameraDevice }.filter {
                $0.usbVendorID == 0x04da && GH7USBMode(rawValue: UInt32(truncatingIfNeeded: $0.usbProductID)) != nil
                    && $0.transportType == ICDeviceTransport.transportTypeUSB.rawValue
            }
            guard candidates.count < 2 else { throw CameraError.unavailable("检测到多台 GH7，请只接一台") }
            if let match = candidates.first,
               match.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) {
                let id = ObjectIdentifier(match)
                if candidate?.id != id { candidate = (id, clock.now) }
                if let since = candidate?.since, since.duration(to: clock.now) >= .milliseconds(160) {
                    device = match
                    mode = GH7USBMode(rawValue: UInt32(truncatingIfNeeded: match.usbProductID))
                    match.delegate = self
                    let _: Void = try await request(timeout: .seconds(2)) { finish in
                        match.requestOpenSession(options: nil) { error in
                            if let error { finish(.failure(error)) } else { finish(.success(())) }
                        }
                    }
                    guard device === match, match.hasOpenSession else { throw CameraError.disconnected }
                    if shouldStop() { throw CancellationError() }
                    let model = try await checked(.identify)
                    guard try GH7Wire.isGH7(model) else { throw CameraError.unavailable("DeviceInfo 型号不匹配") }
                    identified = true
                    return
                }
            } else {
                candidate = nil
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw CameraError.unavailable("ICC 未发现可用 GH7，请检查 USB 模式与线缆")
    }

    func exchange(_ operation: GH7Operation) async throws -> (code: UInt16, data: Data) {
        guard let device, device.hasOpenSession else { throw CameraError.disconnected }
        guard operation == .identify || identified else { throw CameraError.unavailable("GH7 型号尚未确认") }
        let packet = operation.packet(transaction: transaction)
        transaction &+= 1
        // ICC owns the physical transaction ID. Its callback correlates this one in-flight request.
        let reply: (Data, Data) = try await request(timeout: .milliseconds(625)) { finish in
            device.requestSendPTPCommand(packet.command, outData: packet.outbound) { data, response, error in
                if let error { finish(.failure(error)) } else { finish(.success((data, response))) }
            }
        }
        return (try GH7Wire.response(reply.1), reply.0)
    }

    @discardableResult
    func checked(_ operation: GH7Operation) async throws -> Data {
        let reply = try await exchange(operation)
        guard reply.code == 0x2001 else { throw CameraError.rejected(operation.opcode, reply.code) }
        return reply.data
    }

    func drain() async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while pending != nil && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        return pending == nil
    }

    func close() async throws {
        guard await drain() else { throw CameraError.busy }
        if let device, device.hasOpenSession {
            let _: Void = try await request(timeout: .seconds(2)) { finish in
                device.requestCloseSession(options: nil) { error in
                    if let error { finish(.failure(error)) } else { finish(.success(())) }
                }
            }
            guard !device.hasOpenSession else { throw CameraError.unavailable("ICC 会话仍报告打开") }
        }
        device?.delegate = nil
        device = nil
        mode = nil
        identified = false
        browser?.stop()
        browser?.delegate = nil
        browser = nil
    }

    private func request<T: Sendable>(
        timeout: Duration,
        start: (@escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        guard pending == nil else { throw CameraError.busy }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            let request = ICCRequest(continuation, timeout: timeout)
            pending = (id, { request.complete(.failure(CameraError.disconnected)) })
            start { result in
                Task { @MainActor in
                    guard self.pending?.id == id else { return }
                    self.pending = nil
                    request.complete(result)
                }
            }
        }
    }

    private func removed(_ removedDevice: ICDevice) {
        guard removedDevice === device else { return }
        device?.delegate = nil
        device = nil
        identified = false
        let request = pending
        pending = nil
        request?.removed()
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {}
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            if self.browser === browser { self.removed(device) }
        }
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
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
}

@MainActor
private final class ICCRequest<T: Sendable> {
    private var continuation: CheckedContinuation<T, Error>?
    private var timer: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<T, Error>, timeout: Duration) {
        self.continuation = continuation
        timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.complete(.failure(CameraError.timedOut))
        }
    }

    func complete(_ result: Result<T, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        timer?.cancel()
        timer = nil
    }
}
