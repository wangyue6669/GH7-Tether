import Foundation
import CoreGraphics
import GH7TetherCore

struct PreviewResourceSample: Codable {
    let uptime: Double
    let physicalFootprintBytes: UInt64?
    let processCPUSeconds: Double?
    let processCPUPercentOneCore: Double?
}
@MainActor final class PreviewResourceSampler {
    private(set) var samples: [PreviewResourceSample] = []
    private let maximumSamples: Int
    var isFull: Bool { samples.count >= maximumSamples }
    private var lastCPU: Double?, lastProcessUptime: Double?

    init(policy: ContinuousLiveViewPolicy) {
        maximumSamples = Int(policy.durationSeconds) + 60
    }
    func sample(at uptime: Double = ProcessInfo.processInfo.systemUptime, force: Bool = false) {
        guard !isFull,
              force || samples.last.map({ uptime - $0.uptime >= 1 }) != false else { return }
        let processUptime = ProcessInfo.processInfo.systemUptime
        let cpu = LabResources.cpuSeconds()
        let percent: Double?
        if let cpu, let lastCPU, let lastProcessUptime, processUptime > lastProcessUptime {
            percent = max(0, (cpu - lastCPU) / (processUptime - lastProcessUptime) * 100)
        } else { percent = nil }
        samples.append(PreviewResourceSample(uptime: uptime, physicalFootprintBytes: LabResources.residentBytes(),
            processCPUSeconds: cpu, processCPUPercentOneCore: percent))
        lastCPU = cpu
        lastProcessUptime = processUptime
    }
}

@MainActor enum ContinuousEvidence {
    static func save(_ report: ContinuousLiveViewReport, journal: EvidenceJournal, origin: String,
                     fullyClosed: Bool, requestAttempts: Int, ordinarySubmissions: Int,
                     sceneAcceptance: String) throws {
        let issues = [report.failure, report.stopFailure, report.monitorOffFailure, journal.failure].compactMap { $0 }
        let cleanupConfirmed = report.stopResponseCode == 0x2001 &&
            (report.startupSequence != .gh7ColdStartM3 || report.monitorOffResponseCode == 0x2001)
        let observation = RecipeRunResult(origin: origin, model: report.model ?? "UNKNOWN",
            firmware: report.firmware ?? "UNKNOWN", serialNumber: report.serialNumber ?? "UNKNOWN",
            coverageComplete: issues.isEmpty && cleanupConfirmed && fullyClosed,
            physicalDrainConfirmed: fullyClosed, fullyClosed: fullyClosed,
            stopConfirmed: report.stopResponseCode == 0x2001, requestAttempts: requestAttempts,
            ordinarySubmissions: ordinarySubmissions, firstFrameDetected: report.decodedFrames > 0,
            aborted: report.end == .cancelled || report.end == .failure,
            operatorSceneConfirmed: false, issues: issues)
        try journal.save(observation, "observation.json")
        try journal.save(report, "preview-observation.json")
        let summary: [String: String] = ["origin": origin, "end": report.end.rawValue,
            "decodedFrames": "\(report.decodedFrames)", "jpegCandidates": "\(report.jpegCandidates)",
            "averageDecodedFPS": "\(report.averageDecodedFPS)", "elapsedSeconds": "\(report.elapsedSeconds)",
            "submissionWindowSeconds": "\(report.submissionWindowSeconds)",
            "postWindowCallbackSeconds": "\(report.postWindowCallbackSeconds)",
            "decodedFrameIntervalsMs": "\(report.decodedFrameIntervalsMilliseconds)",
            "stopResponseCode": report.stopResponseCode.map(String.init) ?? "NONE",
            "monitorOffResponseCode": report.monitorOffResponseCode.map(String.init) ?? "NONE",
            "hardwareSceneChangeAcceptance": sceneAcceptance, "LUT": "none"]
        try journal.save(summary, "preview-summary.json")
    }

    static func saveFrame(_ record: ContinuousFrameRecord, journal: EvidenceJournal) throws {
        try journal.save(record, String(format: "preview-frame-%04d.json", record.index))
        if let failure = journal.failure { throw LabError.rejected(failure) }
    }
}

@MainActor public final class LabContinuousRunner {
    public private(set) var active = false
    public private(set) var pendingTransport: MacUSBTransport?
    private var controller: ContinuousLiveView?
    private var stopRequested = false
    private var previewStarted = false
    private let mailbox: PreviewMailbox
    private let admission: HardwareRunAdmission
    public convenience init(mailbox: PreviewMailbox) { self.init(mailbox: mailbox, admission: .process) }
    init(mailbox: PreviewMailbox, admission: HardwareRunAdmission) {
        self.mailbox = mailbox
        self.admission = admission
    }
    public func requestStop() async { stopRequested = true; await controller?.requestStop() }
    private func deliver(sequence: Int, raster: CGImage, onPreview: @MainActor ()->Void,
                         onStatus: @MainActor (String)->Void) {
        mailbox.offer(sequence:sequence,image:raster)
        if !previewStarted { previewStarted = true; onPreview() }
        onStatus("真实取景观察中：第\(sequence)次请求图像已解码；未添加LUT")
    }
    public func run(planURL: URL, outputDirectory: URL, onPreview: @escaping @MainActor ()->Void = {},
                    onStatus: @escaping @MainActor (String)->Void) async throws {
        try admission.check()
        guard !active, pendingTransport?.isFullyClosed != false else { throw GH7CameraError.busy }
        active = true; stopRequested = false; previewStarted = false; defer { active = false }
        let bytes = try Data(contentsOf:planURL)
        let plan = try LabJSON.decoder().decode(PreviewPlan.self,from:bytes)
        try plan.validate(hostID:LabMachine.id())
        guard Bundle.main.bundleIdentifier == "com.seven.gh7tether.maclab" else { throw LabError.rejected("连续硬件入口只允许已签名独立App。") }
        try SigningPreflight.validateOwnExecutable()
        let authorization = try plan.authorization()
        let filesystem = try FileManager.default.attributesOfFileSystem(forPath:outputDirectory.path)
        guard let free=(filesystem[.systemFreeSize] as? NSNumber)?.uint64Value, free >= 1_073_741_824 else {
            throw LabError.rejected("完整原包导出需要至少1GiB可用空间；未创建ICC。")
        }
        let support = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        try admission.consume(plan.id, directory: support.appendingPathComponent("GH7MacLab/consumed"))
        let journal = try EvidenceJournal(folder:outputDirectory.appendingPathComponent(plan.id.uuidString), bufferManifest: true)
        defer { self.controller = nil; journal.finish() }
        try journal.save(bytes,"approval.json")
        let transport = MacUSBTransport(previewPlan:plan,journal:journal); pendingTransport = transport
        let decoder = MacJPEGDecoder()
        let startup: ContinuousLiveViewStartupSequence = plan.plan.hasPrefix("mac-m3-preview") ? .gh7ColdStartM3 : .baseline
        let controller = ContinuousLiveView(transport: transport, decoder: decoder, origin: .realCamera,
                                            startupSequence: startup)
        self.controller = controller
        mailbox.begin(maximumSequences: plan.policy.maximumRequests)
        onStatus("独立\(Int(plan.policy.durationSeconds))秒观察：最高10Hz、\(plan.policy.maximumRequests)次请求；正在发现设备")
        let resources = PreviewResourceSampler(policy: plan.policy)
        resources.sample()
        let sampler = Task { @MainActor in
            while !Task.isCancelled, !resources.isFull {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                resources.sample()
            }
        }
        var report = ContinuousLiveViewReport(experimentID: plan.id, policy: plan.policy, origin: .realCamera)
        report.startupSequence = startup
        do {
            let devices = try await transport.discover()
            guard !stopRequested else { throw CancellationError() }
            guard devices.count == 1, let device = devices.first else { throw LabError.rejected("需要唯一Panasonic USB候选。") }
            try await transport.openSession(device: device)
            if stopRequested { await controller.requestStop() }
            report = await controller.run(authorization: authorization, onFrame: { sequence, image in
                try? await journal.saveFirstDeclaredImage(image.encodedImageData)
                if let raster = await decoder.image() {
                    await self.deliver(sequence: sequence, raster: raster, onPreview: onPreview, onStatus: onStatus)
                }
            }, onRecord: { record in
                try await ContinuousEvidence.saveFrame(record, journal: journal)
            })
        } catch {
            report.end = error is CancellationError ? .manualStop : .failure
            report.failure = String(describing: error)
            journal.record("preview.failure", fields: ["error": String(describing: error)])
        }
        await Task.detached { await transport.closeSession() }.value
        sampler.cancel()
        resources.sample(force: true)
        await mailbox.finish()
        journal.record("preview.finished", fields: ["frameworkClosed": "\(transport.isFullyClosed)", "automaticRerun": "false"])
        try ContinuousEvidence.save(report, journal: journal, origin: "REAL_USB",
            fullyClosed: transport.isFullyClosed, requestAttempts: transport.count,
            ordinarySubmissions: transport.ordinarySubmissionCount, sceneAcceptance: "operator confirmation required")
        try journal.save(resources.samples, "resource-samples.json")
        try journal.save(mailbox.metrics(observationSeconds: report.elapsedSeconds), "presentation.json")
        try await PreviewStatistics.save(report: report, journal: journal)
        try journal.flushManifest()
        onStatus("预览已结束：\(report.end.rawValue)，解码\(report.decodedFrames)帧；会话关闭=\(transport.isFullyClosed)，请查看证据")
    }
}
