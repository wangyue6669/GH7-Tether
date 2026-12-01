import Foundation
import GH7TetherCore
@preconcurrency import ImageCaptureCore

@MainActor private final class CallbackTicket<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var deadline: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, Error>, timeout: Double) {
        self.continuation = continuation
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            self?.finish(.failure(GH7CameraError.timeout))
        }
    }

    func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel()
        deadline = nil
        continuation.resume(with: result)
    }
}

@MainActor public final class ICCReadOnlyTransport: NSObject, CardProbeTransport, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    public private(set) static var transportInstances = 0
    public private(set) static var browserInstances = 0
    public private(set) static var hardwareRequests = 0

    private struct Flight {
        let id: UUID
        let disconnected: () -> Void
    }

    private let qualityProbe: Bool
    private let recordingFormatProbe: Bool
    private var browser: ICDeviceBrowser?
    private var devices: [ObjectIdentifier: ICCameraDevice] = [:]
    private var camera: ICCameraDevice?
    private var flight: Flight?
    private var identified = false
    private var nextTransactionID: UInt32 = 1

    public init(qualityProbe: Bool = false, recordingFormatProbe: Bool = false) {
        self.qualityProbe = qualityProbe
        self.recordingFormatProbe = recordingFormatProbe
        super.init()
        Self.transportInstances += 1
    }

    public var mediaFilesCount: Int? { camera?.mediaFiles?.count }
    public private(set) var closeAcknowledged = false
    public var sessionClosed: Bool { flight == nil && camera?.hasOpenSession != true && browser == nil }

    public func open() async throws {
        guard browser == nil, camera == nil, flight == nil else { throw GH7CameraError.busy }
        closeAcknowledged = false
        let browser = ICDeviceBrowser()
        Self.browserInstances += 1
        self.browser = browser
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        var stable: (id: ObjectIdentifier, since: ContinuousClock.Instant)?
        while clock.now < deadline {
            for device in browser.devices ?? [] { remember(device) }
            guard devices.count <= 1 else { throw GH7CameraError.unverified("发现多台 Panasonic USB 相机。") }
            if let (id, candidate) = devices.first,
               candidate.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) {
                if stable?.id != id { stable = (id, clock.now) }
                if let since = stable?.since, since.duration(to: clock.now) >= .milliseconds(180) {
                    camera = candidate
                    candidate.delegate = self
                    let _: Void = try await waitForSDK(timeout: 8) { done in
                        candidate.requestOpenSession(options: nil) { error in
                            if let error { done(.failure(error)) }
                            else { done(.success(())) }
                        }
                    }
                    guard self.camera === candidate, candidate.hasOpenSession else { throw GH7CameraError.disconnected }
                    return
                }
            } else { stable = nil }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw GH7CameraError.unsupported("未发现唯一且具备 PTP 能力的 Panasonic USB 相机。")
    }

    public func request(_ command: CardCommand) async throws -> CardReply {
        try await request(command, latestFinishUptime: nil)
    }

    public func request(_ command: CardCommand, latestFinishUptime: Double?) async throws -> CardReply {
        let outData = try payload(for: command)
        guard let camera, camera.hasOpenSession, flight == nil else { throw GH7CameraError.disconnected }
        guard command == .deviceInfo || identified else {
            throw GH7CameraError.unverified("设备未通过 DC-GH7 / 1.8 身份门控。")
        }
        let wire = command.wire
        let tid = nextTransactionID
        nextTransactionID += 1
        let packet = try PTPCodec.command(opcode: wire.opcode, transactionID: tid, parameters: wire.parameters)
        let began = ProcessInfo.processInfo.systemUptime
        let timeout = latestFinishUptime.map { min(command.timeout, $0 - began) } ?? command.timeout
        guard timeout > 0 else { throw GH7CameraError.timeout }
        let reply: CardReply = try await waitForSDK(timeout: timeout) { done in
            camera.requestSendPTPCommand(packet, outData: outData) { data, response, error in
                let milliseconds = (ProcessInfo.processInfo.systemUptime - began) * 1_000
                if let error { done(.failure(error)); return }
                do { done(.success(try CardReply(data: data, wireResponse: response, milliseconds: milliseconds))) }
                catch { done(.failure(error)) }
            }
        }
        // ICC correlates by its completion block. The raw wire TID may be assigned by ICC.
        if command == .deviceInfo, reply.response.isSuccess {
            let info = try CameraDeviceInfo.parse(reply.data)
            identified = info.model == "DC-GH7" && info.deviceVersion == "1.8"
        }
        return reply
    }

    private func payload(for command: CardCommand) throws -> Data? {
        if recordingFormatProbe {
            switch command {
            case .deviceInfo, .prepare, .stop, .monitorOff, .resume, .frame,
                 .movieConfiguration, .recordingCapabilities, .movieFilterStart, .movieFilterSubmit,
                 .movieFilterEndBare, .movieFilterCancel, .movieFilterStatus:
                return nil
            case .recordingSet(let write): return write.tlv
            default: throw GH7CameraError.unverified("15A 请求不在录像规格白名单。")
            }
        }
        switch command {
        case .qualitySet(let write) where qualityProbe: return write.tlv
        case .deviceInfo, .prepare, .stop, .monitorOff, .resume, .frame, .qualityList, .qualityCurrent:
            return nil
        case .qualitySet, .recordingCapabilities, .recordingSet, .movieFilterStart, .movieFilterSubmit,
             .movieFilterEndBare, .movieFilterCancel, .movieFilterStatus:
            throw GH7CameraError.unverified("当前探针入口不允许该控制命令。")
        default:
            guard !qualityProbe else { throw GH7CameraError.unverified("画质探针不允许访问存储卡。") }
            return nil
        }
    }

    /// Keep the SDK lease until its callback (or actual device removal), even after a logical timeout.
    public func drain() async {
        while flight != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public func close() async throws {
        await drain()
        if let camera, camera.hasOpenSession {
            do {
                let _: Void = try await waitForSDK(timeout: 10) { done in
                    camera.requestCloseSession(options: nil) { error in
                        if let error { done(.failure(error)) }
                        else { done(.success(())) }
                    }
                }
                closeAcknowledged = !camera.hasOpenSession
            } catch {
                await drain()
                if self.camera === camera && camera.hasOpenSession { throw error }
            }
            guard self.camera !== camera || !camera.hasOpenSession else {
                throw GH7CameraError.transport("ICC 返回关闭回执，但会话仍报告打开。")
            }
        }
        camera?.delegate = nil
        camera = nil
        identified = false
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        devices.removeAll()
    }

    private func waitForSDK<Value>(timeout: Double,
                                   start: (@escaping (Result<Value, Error>) -> Void) -> Void) async throws -> Value {
        guard flight == nil else { throw GH7CameraError.busy }
        return try await withCheckedThrowingContinuation { continuation in
            let ticket = CallbackTicket(continuation, timeout: timeout)
            let id = UUID()
            flight = Flight(id: id, disconnected: { ticket.finish(.failure(GH7CameraError.disconnected)) })
            Self.hardwareRequests += 1
            start { result in
                Task { @MainActor in
                    guard self.flight?.id == id else { return }
                    self.flight = nil
                    ticket.finish(result)
                }
            }
        }
    }

    private func remember(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice,
              camera.usbVendorID == 0x04da,
              camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
        devices[ObjectIdentifier(camera)] = camera
    }

    nonisolated public func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.remember(device)
        }
    }

    nonisolated public func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.removed(device)
        }
    }

    nonisolated public func didRemove(_ device: ICDevice) {
        Task { @MainActor in self.removed(device) }
    }

    private func removed(_ device: ICDevice) {
        devices.removeValue(forKey: ObjectIdentifier(device))
        guard camera === device else { return }
        camera?.delegate = nil
        camera = nil
        identified = false
        let displaced = flight
        flight = nil
        displaced?.disconnected()
    }

    nonisolated public func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {}
    nonisolated public func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated public func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated public func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    nonisolated public func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated public func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
}
