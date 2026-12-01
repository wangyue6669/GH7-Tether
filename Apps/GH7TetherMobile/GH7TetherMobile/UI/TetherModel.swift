import SwiftUI
import UIKit

@MainActor
final class TetherModel: ObservableObject {
    @Published var snapshot = CameraSnapshot()
    @Published var devices: [CameraDeviceDescriptor] = []
    @Published var photos: [CameraPhotoAsset] = []
    @Published var image: UIImage?
    @Published var busy = false
    @Published var scanning = false
    @Published var message: String?
    @Published var journal: [String] = []
    @Published var showGrid = false
    @Published var showFrameGuide = false
    @Published var showConnection = false
    @Published var showControls = false
    @Published var showCleanMonitor = false
    @Published var sharedFile: URL?
    @Published var savedFiles: [String: URL] = [:]
    @Published var lanAddress = UserDefaults.standard.string(forKey: "tether.lanAddress") ?? ""
    @Published var showLiveViewExperiment = false
    @Published var experimentRunning = false
    @Published var experimentSummary = "实机首帧未验证"
    @Published var experimentReport: LiveViewExperimentReport?
    @Published var firstFrameReceipt: LiveViewFirstFrameReceipt?
    @Published var evidenceFolder: URL?
    @Published var deliveredFrames = 0
    @Published private(set) var applicationInBackground = false
    private let decoder = AppleLiveViewDecoder()
    private var experimentController: ControlledLiveViewSession?
    private var experimentTask: Task<Void, Never>?
    private var experimentTrace: USBTransportTraceSnapshot?
    private var pendingExperimentPresentation = false
    private var authorizationRecord: LiveViewAuthorization?
    private let evidenceWriter = LiveViewEvidenceWriter()
    private let usb: USBPTPTransport
    private var service: any GH7CameraService
    private var authorizedFirstRoundID: UUID?
    private var firstRoundTask: Task<Void, Never>?
    private var frameTask: Task<Void, Never>?
    private var generation = 0
    private var activeTransport = CameraTransportKind.usb

    init() {
        let transport = USBPTPTransport()
        usb = transport
        service = TransportGH7CameraService(transport: transport, experimentEvidenceOrigin: .realCamera)
        transport.onDiscoveryChanged = { [weak self] candidates in
            guard let self, self.activeTransport == .usb, !self.isConnected else { return }
            self.devices = candidates
        }
        transport.onRemoval = { [weak self] in
            guard let self, self.activeTransport == .usb else { return }
            let lostEpoch = self.generation
            Task { [weak self] in
                guard let self, self.generation == lostEpoch, self.activeTransport == .usb else { return }
                await self.disconnect()
            }
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "--m1-ready-identity-preflight"), arguments.indices.contains(flag + 1),
           let approvalID = UUID(uuidString: arguments[flag + 1]) {
            authorizedFirstRoundID = approvalID
            firstRoundTask = Task { await runPreparedFirstFrameObservation(approvalID, identityBeforeApproval: true) }
        } else if let flag = arguments.firstIndex(of: "--m1-ready-approval-id"), arguments.indices.contains(flag + 1),
           let approvalID = UUID(uuidString: arguments[flag + 1]) {
            authorizedFirstRoundID = approvalID
            firstRoundTask = Task { await runPreparedFirstFrameObservation(approvalID) }
        } else if let flag = arguments.firstIndex(of: "--m1-approved-vendor-round"), arguments.indices.contains(flag + 1),
           let round = UUID(uuidString: arguments[flag + 1]) {
            authorizedFirstRoundID = round
            firstRoundTask = Task { await runApprovedFirstRound(round, vendorPair: true) }
        } else if let flag = arguments.firstIndex(of: "--m1-approved-monitor-round"), arguments.indices.contains(flag + 1),
           let round = UUID(uuidString: arguments[flag + 1]) {
            authorizedFirstRoundID = round
            firstRoundTask = Task { await runApprovedFirstRound(round, monitorPair: true) }
        } else if let flag = arguments.firstIndex(of: "--m1-approved-first-round"), arguments.indices.contains(flag + 1),
           let round = UUID(uuidString: arguments[flag + 1]) {
            authorizedFirstRoundID = round
            firstRoundTask = Task { await runApprovedFirstRound(round) }
        }
        #endif
        if authorizedFirstRoundID == nil, ProcessInfo.processInfo.arguments.contains("--demo") {
            Task { await enterDemo() }
        }
    }
    var isDemo: Bool { snapshot.isSimulated }
    var isConnected: Bool { snapshot.connection.isRealConnection || isDemo }
    var recording: Bool { snapshot.recording == .recording }
    var sessionTitle: String {
        switch snapshot.connection {
        case .demo: return "模拟预览"
        case .connected: return snapshot.deviceInfo?.isGH7 == true ? "GH7 · USB 会话" : "USB 会话 · 型号待核验"
        case .connecting: return "正在连接"
        case .discovering: return "正在发现设备"
        case .unsupported: return "连接不可用"
        case .disconnected: return "未连接"
        }
    }
    func canUse(_ feature: GH7Feature) -> Bool {
        snapshot.features.first(where: { $0.feature == feature })?.canUse == true && !busy
    }
    func value(_ parameter: CameraParameter) -> String { snapshot.parameters[parameter]?.displayValue ?? "—" }
    func log(_ text: String) {
        journal.insert(Date().formatted(date: .omitted, time: .standard) + "  " + text, at: 0)
        if journal.count > 80 { journal.removeLast() }
    }
    func enterDemo() async {
        guard authorizedFirstRoundID == nil else { return }
        await disconnect()
        service = DemoGH7CameraService()
        activeTransport = .demo
        let epoch = generation; let target = service
        do {
            let candidates = try await target.discover()
            if let first = candidates.first {
                let result = try await target.connect(to: first)
                guard epoch == generation else { return }; snapshot = result
            }
            let assets = await target.photoAssets()
            guard epoch == generation else { return }; photos = assets
            showConnection = false
            log("已进入模拟预览；所有状态来自本地演示服务。")
        } catch { report(error) }
    }
    func discoverUSB() async {
        guard authorizedFirstRoundID == nil else { return }
        if isDemo { await disconnect() }
        service = TransportGH7CameraService(transport: usb, experimentEvidenceOrigin: .realCamera); activeTransport = .usb
        let epoch = generation; let target = service
        devices = []; scanning = true; message = nil
        snapshot = CameraSnapshot(connection: .discovering)
        defer { if generation == epoch { scanning = false } }
        do {
            let found = try await target.discover()
            let result = await target.snapshot()
            guard generation == epoch else { return }; devices = found; snapshot = result
            log("USB 发现结束：\(devices.count) 个候选设备；未发送相机控制命令。")
            if devices.isEmpty { message = "尚未发现 GH7。请检查数据线、相机 PC(Tether) 模式和设备授权。" }
        } catch { guard generation == epoch else { return }; report(error); snapshot = CameraSnapshot(connection: .unsupported(error.localizedDescription)) }
    }
    func connect(_ device: CameraDeviceDescriptor) async {
        guard authorizedFirstRoundID == nil else { return }
        guard !busy else { return }
        let epoch = generation; let target = service
        busy = true; defer { if generation == epoch { busy = false } }
        snapshot = CameraSnapshot(connection: .connecting(device))
        do {
            let result = try await target.connect(to: device)
            guard generation == epoch else { return }; snapshot = result
            showConnection = false
            log("公开 USB 会话已打开；GH7 身份与业务功能尚未验收。")
        } catch { guard generation == epoch else { return }; report(error); snapshot = CameraSnapshot(connection: .unsupported(error.localizedDescription)) }
    }
    func disconnect() async {
        generation += 1; frameTask?.cancel(); frameTask = nil
        if experimentRunning { firstRoundTask?.cancel() }
        experimentTask?.cancel()
        if let controller = experimentController { await controller.requestStop() }
        // Let the bounded cleanup finish before closing the physical SDK session.
        if let task = experimentTask { await task.value }
        experimentTask = nil; experimentController = nil; experimentRunning = false
        firstFrameReceipt = nil; await decoder.clear()
        await service.disconnect()
        snapshot = CameraSnapshot(); image = nil; photos = []; devices = []
        savedFiles = [:]; sharedFile = nil; busy = false; scanning = false
        service = TransportGH7CameraService(transport: usb, experimentEvidenceOrigin: .realCamera); activeTransport = .usb
        experimentSummary = "已断开；保留的报告仅为历史证据"
        log("已断开并清空会话数据。")
    }
    func readIdentity() async {
        guard authorizedFirstRoundID == nil else { return }
        guard !busy else { return }; let epoch = generation; let target = service
        busy = true; defer { if generation == epoch { busy = false } }
        do {
            _ = try await target.readDeviceInfo()
            let result = await target.snapshot()
            guard generation == epoch else { return }; snapshot = result
            log("设备身份读取完成：\(snapshot.deviceInfo?.model ?? "未知")。")
        } catch {
            let result = await target.snapshot()
            guard generation == epoch else { return }; snapshot = result; report(error)
        }
    }
    func refresh() async {
        guard authorizedFirstRoundID == nil else { return }
        guard !busy else { return }; let epoch = generation; let target = service
        busy = true; defer { if generation == epoch { busy = false } }
        do { let result = try await target.refreshSnapshot(); guard generation == epoch else { return }; snapshot = result; log(isDemo ? "模拟状态已更新。" : "已刷新相机状态。") }
        catch { guard generation == epoch else { return }; report(error) }
    }
    func act(_ action: CameraAction) async {
        guard authorizedFirstRoundID == nil else { report(GH7CameraError.unverified("本次首轮授权仅允许固定一次流程。")); return }
        if !isDemo, action == .startLiveView { requestExperimentPresentation(); return }
        if !isDemo, action == .stopLiveView { await stopExperiment(); return }
        guard !busy else { return }; let epoch = generation; let target = service
        busy = true; defer { if generation == epoch { busy = false } }
        do {
            let result = try await target.perform(action)
            let assets = await target.photoAssets()
            guard generation == epoch else { return }; snapshot = result; photos = assets
            log((isDemo ? "模拟操作：" : "相机操作：") + String(describing: action))
            if action == .stopLiveView { frameTask?.cancel(); frameTask = nil; image = nil }
        } catch { guard generation == epoch else { return }; report(error) }
    }
    var liveViewLabel: String {
        if isDemo { return "DEMO" }
        switch snapshot.liveView {
        case .starting: return "取景启动中"
        case .streaming: return "实时预览 · 待验收"
        case .stopping: return "正在停止"
        case .failed: return "取景错误"
        default: return image == nil ? "等待真实取景" : "首帧 / 最后帧 · 取景已停止"
        }
    }
    var canRunExperiment: Bool { snapshot.connection.isRealConnection && !isDemo && !busy && activeTransport == .usb && !applicationInBackground && authorizedFirstRoundID == nil }
    func applicationPhaseChanged(background: Bool) {
        applicationInBackground = background
        if background, experimentRunning {
            snapshot.liveView = .stopping
            experimentTask?.cancel(); firstRoundTask?.cancel()
            if let controller = experimentController { Task { await controller.requestStop() } }
            log("退到后台：终止本次受控实验并尝试一次清理；返回前台不自动重启。")
        }
    }
    func requestExperimentPresentation() {
        if showControls { pendingExperimentPresentation = true; showControls = false }
        else { showLiveViewExperiment = true }
    }
    func presentPendingExperiment() {
        if pendingExperimentPresentation { pendingExperimentPresentation = false; showLiveViewExperiment = true }
    }
    func beginExperiment(scope: LiveViewAuthorizationScope, humanNote: String, vendorSession: Bool) {
        guard canRunExperiment, let backend = service as? TransportGH7CameraService else { return }
        guard let info = snapshot.deviceInfo else {
            report(GH7CameraError.unverified("请先读取相机身份信息（DeviceInfo）后再启动受控实验。")); return
        }
        guard scope == .singleFrame || firstFrameReceipt != nil else {
            report(GH7CameraError.unverified("先取得真实首帧并确认可辨认画面。")); return
        }
        do {
            let authorization = try LiveViewAuthorization(scope: scope, expectedFirmware: info.deviceVersion,
                expectedSerialNumber: info.serialNumber,
                allowVendorSession: vendorSession, humanAuthorizationNote: humanNote)
            authorizationRecord = authorization
            let controller = ControlledLiveViewSession(backend: backend, decoder: decoder)
            experimentController = controller
            let receipt = firstFrameReceipt; let epoch = generation; let decoder = self.decoder
            if scope == .singleFrame { firstFrameReceipt = nil }
            busy = true; experimentRunning = true; image = nil; deliveredFrames = 0
            experimentReport = nil; experimentTrace = nil; evidenceFolder = nil
            experimentSummary = scope == .singleFrame ? "读取身份 → 启动 → 一次取帧 → 解码 → 停止" : "首帧验收后受控预览，最长 60 秒"
            snapshot.liveView = .starting; showLiveViewExperiment = false
            usb.beginEvidenceCapture(experimentID: authorization.id)
            log("已记录本次明确授权；不重发状态改变命令。")
            experimentTask = Task { [weak self] in
                let result = await controller.run(authorization: authorization, continuousReceipt: receipt) { [weak self] frame in
                    guard let display = await decoder.displayImage(matching: frame.pixelDigest) else { return }
                    await self?.deliver(display, backend: backend, continuous: scope == .continuous60, epoch: epoch)
                }
                guard let self else { return }
                self.usb.endEvidenceCapture()
                self.experimentTrace = self.usb.traceSnapshot(); self.experimentReport = result
                let finalSnapshot = await backend.snapshot()
                guard self.generation == epoch else { return }
                self.snapshot = finalSnapshot
                if let failure = result.failureLayer {
                    self.snapshot.liveView = .failed
                    self.experimentSummary = "失败层级：\(failure.rawValue) · \(result.failureMessage ?? "UNKNOWN")"
                } else if result.decodedFirstFrame {
                    self.experimentSummary = scope == .singleFrame ? "已解码首帧并停止；请人工确认相机画面" : "预览结束：\(result.metrics.decodedFrames) 帧 / \(String(format: "%.1f", result.metrics.elapsedSeconds)) 秒；待画面变化验收"
                } else { self.experimentSummary = "没有可解码画面" }
                self.busy = false; self.experimentRunning = false
                self.log(self.experimentSummary)
            }
        } catch { report(error) }
    }
    private func deliver(_ display: LiveViewDisplayImage, backend: TransportGH7CameraService,
                         continuous: Bool, epoch: Int) async {
        guard generation == epoch, experimentRunning, !applicationInBackground, !Task.isCancelled else { return }
        image = UIImage(cgImage: display.image); deliveredFrames += 1
        await backend.markLiveViewImageDelivered(continuous: continuous)
        guard generation == epoch else { return }
        snapshot.liveView = continuous ? .streaming : .frameCaptured
    }
    func stopExperiment() async {
        if let controller = experimentController, experimentRunning {
            snapshot.liveView = .stopping; await controller.requestStop()
            log("请求受控停止；等待当前请求完成，不并发发送。")
        }
    }
    var canConfirmFirstFrame: Bool {
        guard snapshot.connection.isRealConnection, activeTransport == .usb, !busy, image != nil,
              let report = experimentReport else { return false }
        return report.scope == .singleFrame && report.origin == .realCamera && report.decodedFirstFrame && report.failureLayer == nil
    }
    func confirmFirstFrame(_ note: String) async {
        do {
            guard canConfirmFirstFrame, let report = experimentReport,
                  let backend = service as? TransportGH7CameraService else { return }
            let epoch = generation
            let binding = await backend.liveViewSessionBinding()
            guard generation == epoch, canConfirmFirstFrame, experimentReport?.experimentID == report.experimentID,
                  binding == report.sessionBinding else { throw GH7CameraError.unverified("此画面不属于当前相机会话。") }
            firstFrameReceipt = try report.confirmFirstFrameScene(humanNote: note)
            experimentSummary = "已记录人工首帧辨认；连续 60 秒仍需单独授权"
            log(experimentSummary)
        } catch { report(error) }
    }
    func exportExperimentEvidence() async {
        guard !experimentRunning, let result = experimentReport, let authorization = authorizationRecord,
              let trace = experimentTrace, trace.experimentID == result.experimentID else { return }
        do {
            let epoch = generation
            let folder = try await evidenceWriter.write(report: result,
                trace: trace, authorization: authorization, receipt: firstFrameReceipt)
            guard generation == epoch, experimentReport?.experimentID == result.experimentID else { return }
            evidenceFolder = folder
            log("已将原始数据与哈希保存到 App 私有证据目录；未上传。")
        } catch { report(error) }
    }
    func configureLAN() {
        UserDefaults.standard.set(lanAddress.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "tether.lanAddress")
        message = "LAN 配置已保存。GH7 有线 LAN 是正式候选路线；此构建尚未实现其配对与流会话，不会假装已连接。"
        log("已保存 LAN 地址；未发出网络请求。")
    }
    func exportDemoPhoto(_ asset: CameraPhotoAsset) {
        guard isDemo, asset.isSimulated else { return }
        do {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 720))
            let rendered = renderer.image { context in
                let colors: [UIColor] = [.systemGreen, .systemTeal, .systemCyan, .systemBlue, .systemIndigo, .systemOrange]
                for (i, color) in colors.enumerated() {
                    color.setFill(); context.fill(CGRect(x: CGFloat(i) * 1280 / 6, y: 0, width: 1280 / 6 + 1, height: 720))
                }
                UIColor.black.withAlphaComponent(0.85).setFill(); context.fill(CGRect(x: 0, y: 530, width: 1280, height: 190))
                ("SIMULATED GH7 TETHER PREVIEW\nNOT A CAMERA PHOTOGRAPH" as NSString).draw(at: CGPoint(x: 56, y: 575), withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 30, weight: .medium), .foregroundColor: UIColor.white])
            }
            let folder = URL.documentsDirectory.appending(path: "Demo Captures", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "DEMO_\(asset.id).png")
            guard let data = rendered.pngData() else { return }
            try data.write(to: url, options: .atomic)
            savedFiles[asset.id] = url; sharedFile = url
            message = "模拟图像已保存到 App 文件夹，可以分享。它不是 GH7 拍摄的照片。"
            log("保存原创模拟测试图像：\(url.lastPathComponent)")
        } catch { report(error) }
    }
    func report(_ error: Error) { message = error.localizedDescription; log(error.localizedDescription) }
}


extension TetherModel {
    /// DEBUG-only launch entry. The caller must pin the already-confirmed physical
    /// iPhone and launch this flag only after the human approved/connected GH7.
    /// Persistent consumption prevents launch/crash recovery from replaying the round.
    private func runApprovedFirstRound(_ round: UUID, monitorPair: Bool = false, vendorPair: Bool = false) async {
        guard !(monitorPair && vendorPair) else { return }
        let consumedKey = (vendorPair ? "m1.vendorRound.consumed." : monitorPair ? "m1.monitorRound.consumed." : "m1.firstRound.consumed.") + round.uuidString
        guard !UserDefaults.standard.bool(forKey: consumedKey) else {
            experimentSummary = "此首轮已消费；不会重试或重放。"; return
        }
        UserDefaults.standard.set(true, forKey: consumedKey)
        let note = (vendorPair ? "Human explicitly approved M1 third round VENDOR ONLY on 2026-10-14;" : monitorPair ? "Human explicitly authorized M1 second round MONITOR ONLY on 2026-10-13;" : "Human authorized M1 first round on 2026-10-13;") + " selected iPhone18Pro iOS27.0.1 UDID ending 0CA0000A; round " + round.uuidString + (vendorPair ? "; vendor9102/10001 once plus authorized9103 cleanup; no9705,noConfig,noContinuous;" : "; no9102,noConfig,noContinuous;") + " at most one Start/9706/ordinaryStop; monitorPair=" + String(monitorPair) + (vendorPair ? "; 9103 cleanup once after vendor success/uncertainty and SDK drain, even if ordinaryStop fails." : "; F1 cleanup once if monitor approved and F0 success/unknown, SDK drained.")
        busy = true; experimentRunning = true
        let backend = TransportGH7CameraService(transport: usb, experimentEvidenceOrigin: .realCamera)
        service = backend; activeTransport = .usb
        let epoch = generation
        var authorization: LiveViewAuthorization?
        var finalReport: LiveViewExperimentReport?
        func checkpoint(_ stage: String, _ detail: String) async {
            do { try await evidenceWriter.writeCheckpoint(roundID: round, stage: stage, detail: detail,
                    experimentID: authorization?.id, trace: usb.traceSnapshot()) }
            catch { log("证据保存错误：" + error.localizedDescription) }
        }
        await checkpoint("01-launched", "Approved single round; discovery not yet submitted.")
        do {
            #if targetEnvironment(simulator)
            throw GH7CameraError.unverified("本次实机首轮不接受模拟器。")
            #endif
            guard UIDevice.current.systemVersion == "27.0.1", !applicationInBackground else {
                throw GH7CameraError.unverified("已确认的系统版本/前景条件不匹配。")
            }
            var system = utsname(); uname(&system)
            let machineCapacity = MemoryLayout.size(ofValue: system.machine)
            let machine = withUnsafePointer(to: &system.machine) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: machineCapacity) { String(cString: $0) }
            }
            guard machine == "iPhone19,2" else { throw GH7CameraError.unverified("已确认机型不匹配；停止。") }
            snapshot.connection = .discovering; experimentSummary = "首轮：发现 GH7 USB"
            var candidates = try await backend.discover() // Exactly one browser discovery intent.
            try Task.checkCancellation()
            guard candidates.count == 1 else { throw GH7CameraError.unsupported("需唯一 Panasonic USB 候选，实际 \(candidates.count)；停止。") }
            // Capability publication is asynchronous; observe local properties, no new
            // browser intent, session or PTP. Do not discard or open an unready camera.
            let capabilityDeadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !candidates[0].canAcceptPTPCommands, ContinuousClock.now < capabilityDeadline {
                try await Task.sleep(for: .milliseconds(100))
                candidates = devices
                guard candidates.count == 1 else { throw GH7CameraError.disconnected }
            }
            guard candidates[0].canAcceptPTPCommands, generation == epoch else { throw GH7CameraError.unverified("PTP能力未就绪或设备已改变。") }
            await checkpoint("02-discovered", "Unique Panasonic USB candidate with published PTP capability.")
            snapshot = try await backend.connect(to: candidates[0])
            guard generation == epoch else { throw GH7CameraError.cancelled }
            await checkpoint("03-session", "ICC hasOpenSession confirmed; no camera control submitted.")
            let permit = try LiveViewAuthorization(scope: .singleFrame, expectedFirmware: (monitorPair || vendorPair) ? "1.8" : nil, expectedSerialNumber: (monitorPair || vendorPair) ? "000000000000000000XFR2409230005" : nil, allowVendorSession: vendorPair,
                allowStopAfterUncertainStart: true, allowMonitorPair: monitorPair, allowVendorCleanup: vendorPair, humanAuthorizationNote: note)
            authorization = permit; authorizationRecord = permit
            usb.beginEvidenceCapture(experimentID: permit.id, allCommands: true)
            let controller = ControlledLiveViewSession(backend: backend, decoder: decoder)
            experimentController = controller
            experimentSummary = vendorPair ? "第三轮：DeviceInfo → 9102 → Start → 一次9706 → Stop → 9103" : monitorPair ? "第二轮：DeviceInfo → Start → F0 → 一次9706 → Stop → F1；每步最多一次" : "首轮：DeviceInfo → Start一次 → 9706最多一次 → Stop最多一次"
            let result = await controller.run(authorization: permit) { [weak self] frame in
                guard let self, let display = await self.decoder.displayImage(matching: frame.pixelDigest) else { return }
                await self.deliver(display, backend: backend, continuous: false, epoch: epoch)
            }
            finalReport = result; experimentReport = result
            await checkpoint("04-flow-ended", result.failureLayer?.rawValue ?? "decoded; human scene confirmation pending")
        } catch {
            experimentSummary = "首轮失败：" + error.localizedDescription
            await checkpoint("04-preflight-failure", String(describing: error))
        }
        // One normal close intent, retaining physical flight quarantine if unresolved.
        await backend.disconnect()
        let closeDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while usb.traceSnapshot().sessionClosing || usb.traceSnapshot().sessionOpening || usb.traceSnapshot().physicalRequestPending {
            if ContinuousClock.now >= closeDeadline { break }
            await Task.detached { try? await Task.sleep(for: .milliseconds(100)) }.value
        }
        await checkpoint("05-session-closed-or-pending", "Close submitted at most once; see confirmed/pending framework trace.")
        usb.endEvidenceCapture()
        experimentTrace = usb.traceSnapshot()
        if let result = finalReport, let permit = authorization, let trace = experimentTrace {
            do { evidenceFolder = try await evidenceWriter.write(report: result, trace: trace, authorization: permit, receipt: nil) }
            catch { log("证据保存错误：" + error.localizedDescription) }
            experimentSummary = result.failureLayer.map { "首轮失败层级：" + $0.rawValue } ?? "单帧已解码并关闭会话；待人工辨认，未启动连续预览"
        }
        snapshot.connection = .disconnected
        snapshot.liveView = finalReport?.failureLayer == nil && finalReport?.decodedFirstFrame == true ? .stopped : .failed
        busy = false; experimentRunning = false
        log(experimentSummary)
        await checkpoint("06-complete", experimentSummary)
        print("M1_FIRST_ROUND_COMPLETE \(round.uuidString) \(experimentSummary)")
    }
}


extension TetherModel {
    /// No approvals are generated by this entry. Future host-side operation must
    /// obtain independent human authorization and provide its reviewed file.
    private func runPreparedFirstFrameObservation(_ id: UUID, identityBeforeApproval: Bool = false) async {
        let approvalURL = URL.documentsDirectory.appending(path: "M1 Ready Approvals", directoryHint: .isDirectory)
            .appending(path: id.uuidString + ".json")
        let consumedKey = "m1.readyObservation.consumed." + id.uuidString
        var permit: FirstFrameObservationAuthorization?
        var result: FirstFrameObservationReport?
        var sessionTouched = false
        do {
            let json = JSONDecoder(); json.dateDecodingStrategy = .iso8601
            var file: FirstFrameObservationApprovalFile?
            var authorization: FirstFrameObservationAuthorization
            guard !UserDefaults.standard.bool(forKey: consumedKey) else { throw GH7CameraError.unverified("一次性令牌已消费。") }
            if identityBeforeApproval {
                let onceKey = "m1.readyIdentity.attempted." + id.uuidString
                guard !UserDefaults.standard.bool(forKey: onceKey) else { throw GH7CameraError.unverified("只读身份前置请求不重复。") }
                // Explicit Round 4 human authorization covers exactly one DeviceInfo.
                // This in-memory read-only scope is not the later execution approval file.
                authorization = try FirstFrameObservationAuthorization(id: id, expectedFirmware: "1.8",
                    expectedSerialNumber: "000000000000000000XFR2409230005",
                    humanAuthorizationNote: "Round 4 explicitly authorized DeviceInfo only; Start waits for identity-matched host approval file.",
                    expiresAt: Date().addingTimeInterval(300), policy: FirstFrameObservationPolicy())
            } else {
                file = try json.decode(FirstFrameObservationApprovalFile.self, from: Data(contentsOf: approvalURL))
                guard file!.id == id else { throw GH7CameraError.unverified("批准文件ID不符。") }
                authorization = try file!.authorization()
            }
            #if targetEnvironment(simulator)
            throw GH7CameraError.unverified("模拟器不可执行真实首帧观察。")
            #endif
            var hardware = utsname(); uname(&hardware); let capacity = MemoryLayout.size(ofValue: hardware.machine)
            let machine = withUnsafePointer(to: &hardware.machine) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
            }
            guard machine == (file?.expectedPhoneProductType ?? "iPhone19,2"), UIDevice.current.systemVersion == (file?.expectedOSVersion ?? "27.0.1"),
                  !applicationInBackground else { throw GH7CameraError.unverified("待批准设备/系统/前景条件不符。") }
            if identityBeforeApproval { UserDefaults.standard.set(true, forKey: "m1.readyIdentity.attempted." + id.uuidString) }
            else { UserDefaults.standard.set(true, forKey: consumedKey); permit = authorization }
            busy = true; experimentRunning = true; image = nil; deliveredFrames = 0
            let epoch = generation
            let service = TransportGH7CameraService(transport: usb, experimentEvidenceOrigin: .realCamera)
            self.service = service; activeTransport = .usb
            sessionTouched = true
            snapshot.connection = .discovering; experimentSummary = "独立首帧观察：发现相机"
            var candidates = try await service.discover()
            guard candidates.count == 1 else { throw GH7CameraError.unverified("需唯一Panasonic USB候选。") }
            let readyDeadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !candidates[0].canAcceptPTPCommands, ContinuousClock.now < readyDeadline {
                try await Task.sleep(for: .milliseconds(100)); candidates = devices
                guard candidates.count == 1 else { throw GH7CameraError.disconnected }
            }
            guard candidates[0].canAcceptPTPCommands, generation == epoch else { throw GH7CameraError.disconnected }
            snapshot = try await service.connect(to: candidates[0])
            guard generation == epoch else { throw GH7CameraError.cancelled }
            usb.beginEvidenceCapture(experimentID: id, allCommands: true, maximumRawExchanges: 11, preserveCompleteRaw: true)
            let lane = FirstFrameObservationLane(transport: usb, origin: .realCamera)
            if identityBeforeApproval {
                let identity = try await lane.exchange(.identity, authorization: authorization, timeout: 10)
                let response = try PTPResponse.parse(identity.responseData)
                guard response.isSuccess else { throw GH7CameraError.responseCode(response.code) }
                let info = try CameraDeviceInfo.parse(identity.inData)
                try authorization.validate(info)
                try await evidenceWriter.writeCheckpoint(roundID: id, stage: "ready-identity-confirmed",
                    detail: "Same open session: \(info.model), firmware \(info.deviceVersion), serial \(info.redactedSerialNumber). Awaiting host-created short-lived approval; no Start sent.", experimentID: id, trace: usb.traceSnapshot())
                experimentSummary = "身份核验成功；同一会话等待主机审批文件，尚未Start"
                let approvalDeadline = ContinuousClock.now.advanced(by: .seconds(120))
                while !FileManager.default.fileExists(atPath: approvalURL.path), ContinuousClock.now < approvalDeadline {
                    try Task.checkCancellation()
                    guard generation == epoch, !applicationInBackground else { throw GH7CameraError.cancelled }
                    try await Task.sleep(for: .milliseconds(200))
                }
                file = try json.decode(FirstFrameObservationApprovalFile.self, from: Data(contentsOf: approvalURL))
                guard file!.id == id, file!.expectedPhoneProductType == machine,
                      file!.expectedOSVersion == UIDevice.current.systemVersion,
                      !UserDefaults.standard.bool(forKey: consumedKey), generation == epoch,
                      !applicationInBackground else { throw GH7CameraError.unverified("身份后审批文件或前景条件不符。") }
                authorization = try file!.authorization(); try authorization.validate(info)
                _ = try await lane.confirmedIdentity(authorization: authorization)
                UserDefaults.standard.set(true, forKey: consumedKey); permit = authorization
            }
            let observer = BoundedFirstFrameObservation(lane: lane, decoder: decoder)
            let report = await observer.run(authorization: authorization, reuseConfirmedIdentity: identityBeforeApproval) { [weak self] image in
                guard let self, let display = await self.decoder.displayImage(matching: image.pixelDigest) else { return }
                await self.deliver(display, backend: service, continuous: false, epoch: epoch)
            }
            result = report
            experimentSummary = "首帧观察结束：\(report.end.rawValue)，\(report.attempts.count)次意图；没有进入连续预览"
        } catch { experimentSummary = "首帧观察未执行/已终止：" + error.localizedDescription }
        if sessionTouched {
            await service.disconnect()
            let drainDeadline = ContinuousClock.now.advanced(by: .seconds(10))
            while usb.traceSnapshot().physicalRequestPending || usb.traceSnapshot().sessionOpening || usb.traceSnapshot().sessionClosing {
                if ContinuousClock.now >= drainDeadline { break }
                await Task.detached { try? await Task.sleep(for: .milliseconds(100)) }.value
            }
            usb.endEvidenceCapture()
            do {
                if let result, let permit { evidenceFolder = try await evidenceWriter.writeObservation(report: result, trace: usb.traceSnapshot(), authorization: permit) }
                else { try await evidenceWriter.writeCheckpoint(roundID: id, stage: "ready-preflight-failure", detail: experimentSummary, trace: usb.traceSnapshot()) }
            } catch { log("首帧证据保存失败：" + error.localizedDescription) }
        }
        snapshot.connection = .disconnected
        snapshot.liveView = result?.decodedRealImage == true ? .stopped : .failed
        experimentRunning = false; busy = false; log(experimentSummary)
    }
}
