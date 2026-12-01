import Foundation
import IOKit
import CoreGraphics
import GH7TetherCore

public enum LabMachine {
    public static func id() throws -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { throw LabError.rejected("无法读取Mac硬件身份。") }; defer { IOObjectRelease(service) }
        guard let raw = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else { throw LabError.rejected("缺少Mac硬件ID。") }
        return raw
    }
}
@MainActor public final class LabHardwareRunner {
    public private(set) var active = false
    public private(set) var pendingTransport: MacUSBTransport?
    private var stopRequested = false
    private let admission: HardwareRunAdmission
    public convenience init() { self.init(admission: .process) }
    init(admission: HardwareRunAdmission) { self.admission = admission }
    public func prepareForRun() { stopRequested=false }
    public func requestStop() { stopRequested=true }
    public func run(planURL: URL, outputDirectory: URL, onImage: @escaping @MainActor (CGImage) -> Void,
                    onStatus: @escaping @MainActor (String) -> Void) async throws {
        try admission.check()
        guard !active, pendingTransport?.isFullyClosed != false else { throw GH7CameraError.busy }
        active = true; defer { active = false }
        let planBytes = try Data(contentsOf: planURL)
        let header=try JSONSerialization.jsonObject(with:planBytes) as? [String:Any]
        let comparison: ComparisonPlan?
        let plan: LabPlan
        var idleStarted: Double?, idleEnded: Double?
        if ["mac-m2c2-aa2bc-single-frame-v1","mac-m2c3-a2r-single-frame-v1"].contains(header?["plan"] as? String ?? "") {
            let value=try LabJSON.decoder().decode(ComparisonPlan.self,from:planBytes)
            try value.validate(hostID:LabMachine.id(),bootID:LabMachine.bootSessionID())
            let checkedAt=ProcessInfo.processInfo.systemUptime
            if let until=try value.predecessor(in:outputDirectory,nowUptime:checkedAt) {
                onStatus("C2 \(value.stage.rawValue)：等待已关闭前阶段的预定空闲窗口，尚未创建ICC")
                if [.a2,.a2r].contains(value.stage) { idleStarted=checkedAt }
                while ProcessInfo.processInfo.systemUptime < until {
                    guard !stopRequested else { throw CancellationError() }
                    try await Task.sleep(for:.milliseconds(100))
                }
                if [.a2,.a2r].contains(value.stage) {
                    idleEnded=ProcessInfo.processInfo.systemUptime
                    guard idleEnded!-until <= 1 else { throw LabError.rejected("A2空闲等待超出30秒目标/+1秒调度容差；未创建ICC，不自动补试。") }
                }
            }
            try value.validate(hostID:LabMachine.id(),bootID:LabMachine.bootSessionID())
            comparison=value;plan=value.identityPlan
        } else { comparison=nil;plan=try LabJSON.decoder().decode(LabPlan.self, from: planBytes) }
        try plan.validate(hostID: LabMachine.id())
        guard !stopRequested else { throw CancellationError() }
        guard Bundle.main.bundleIdentifier == "com.seven.gh7tether.maclab" else { throw LabError.rejected("硬件入口仅在配置权限的独立Mac Lab .app内可用；SwiftPM CLI只做离线。") }
        try SigningPreflight.validateOwnExecutable()
        if let comparison {
            guard let executable=Bundle.main.executableURL,
                  LabJSON.sha(try Data(contentsOf:executable)) == comparison.expectedAppSHA256 else {
                throw LabError.rejected("C2实际App与本组冻结二进制不一致；未创建ICC。")
            }
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try admission.consume(plan.id, directory: support.appendingPathComponent("GH7MacLab/consumed", isDirectory: true))
        let auth = try plan.coreAuthorization()
        let journal = try EvidenceJournal(folder: outputDirectory.appendingPathComponent(plan.id.uuidString, isDirectory: true), bufferManifest: true)
        defer { journal.finish() }
        try journal.save(planBytes, "approval.json")
        if let idleStarted, let idleEnded {
            journal.record("comparison.idle",fields:["startUptime":"\(idleStarted)","endUptime":"\(idleEnded)","noICCConstructedDuringWait":"true"])
        }
        let transport: MacUSBTransport
        if let comparison { transport=MacUSBTransport(comparisonPlan:comparison,journal:journal) }
        else { transport=MacUSBTransport(plan:plan,journal:journal) }
        pendingTransport = transport
        let decoder = MacJPEGDecoder()
        var observation: FirstFrameObservationReport?
        onStatus("已批准首帧观察（最多\(plan.maximumFrameRequests)次/3秒）：设备发现；尚无相机画面")
        do {
            let devices = try await transport.discover()
            guard !stopRequested else { throw CancellationError() }
            guard devices.count == 1, let device = devices.first else { throw LabError.rejected("需要唯一Panasonic USB候选。") }
            try await transport.openSession(device: device)
            guard !stopRequested else { throw CancellationError() }
            let lane = FirstFrameObservationLane(transport: transport, origin: .realCamera)
            let observer = BoundedFirstFrameObservation(lane: lane, decoder: decoder)
            let report = await observer.run(authorization: auth) { image in
                if let cg = await decoder.image() { await onImage(cg) }
            }
            observation=report
            try journal.save(report, "observation.json")
            if let image = report.decodedImage { try journal.save(image.encodedImageData, "declared-image.jpg") }
            onStatus(report.decodedRealImage ? "真实USB JPEG已像素解码；等待操作者确认当前GH7场景，未启动连续预览" : "未获有效首帧：\(report.end.rawValue)，请查看完整证据")
        } catch { journal.record("run.failure", fields:["error":String(describing:error)]); onStatus("测试失败/已终止：\(error.localizedDescription)") }
        // Cleanup executes even if parent task was cancelled. Physical lease remains with transport.
        await Task.detached { await transport.closeSession() }.value
        if let comparison {
            let stopOK=observation?.stopExchange.flatMap{try? PTPResponse.parse($0.responseData).isSuccess} == true
            let outcome=observation?.attempts.first?.outcome
            let identityOK=observation?.model == plan.expectedModel && observation?.firmware == plan.expectedFirmware && observation?.serialNumber == plan.expectedSerial
            let normal=outcome == .decodedImage || outcome == .noImagePayload || outcome == .busy
            let summary=ComparisonSummary(runID:plan.id,groupID:comparison.groupID,stage:comparison.stage,source:"REAL_USB",
                hostID:plan.expectedHostID,hostBootSessionID:comparison.expectedHostBootSessionID,expectedCameraSerial:plan.expectedSerial,
                expectedLabAppSHA256:comparison.expectedAppSHA256,factoryAppSHA256:nil,
                fullyClosed:transport.isFullyClosed,sessionOpenedSDKUptime:transport.sessionOpenedSDKUptime,
                closureObservedUptime:transport.sessionClosedSDKUptime,
                closureTimeSource:"ICC_CLOSE_SDK_CALLBACK",controlledIdleStartedUptime:idleStarted,controlledIdleEndedUptime:idleEnded,
                safeToContinue:identityOK && normal && stopOK && transport.isFullyClosed && journal.failure == nil,
                result:outcome?.rawValue ?? "notRun",factoryDynamicConfirmed:false,factoryObservationSeconds:0,
                predecessorRunID:comparison.predecessorRunID,predecessorSHA256:comparison.predecessorSHA256)
            try journal.save(summary,"comparison-summary.json")
        }
        journal.record("run.finished", fields:["continuousPreview":"false", "hardwareAcceptance":"operator confirmation required"])
        try journal.flushManifest()
        // Retain quarantined adapter for late callbacks; no automatic retry/reopen.
    }

    /// M3 recipe hardware entry point.
    public func runRecipe(planURL: URL, outputDirectory: URL,
                          onStatus: @escaping @MainActor (String) -> Void) async throws {
        try admission.check()
        guard !active, pendingTransport?.isFullyClosed != false else { throw GH7CameraError.busy }
        active = true; defer { active = false }
        let planBytes = try Data(contentsOf: planURL)
        let plan = try LabJSON.decoder().decode(RecipePlan.self, from: planBytes)
        try plan.validateHardwareAuthorization(hostID: LabMachine.id())
        guard !stopRequested else { throw CancellationError() }
        guard Bundle.main.bundleIdentifier == "com.seven.gh7tether.maclab" else { throw LabError.rejected("硬件入口仅在配置权限的独立Mac Lab .app内可用；SwiftPM CLI只做离线。") }
        try SigningPreflight.validateOwnExecutable()
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try admission.consume(plan.id, directory: support.appendingPathComponent("GH7MacLab/consumed", isDirectory: true))
        let journal = try EvidenceJournal(folder: outputDirectory.appendingPathComponent(plan.id.uuidString, isDirectory: true), bufferManifest: true)
        defer { journal.finish() }
        try journal.save(planBytes, "approval.json")
        let transport = MacUSBTransport(recipePlan: plan, journal: journal)
        pendingTransport = transport
        var result = RecipeRunResult(origin: "REAL_MAC_RECIPE", model: "UNKNOWN", firmware: "UNKNOWN",
            serialNumber: "UNKNOWN", coverageComplete: false, physicalDrainConfirmed: false, fullyClosed: false,
            stopConfirmed: false, requestAttempts: 0, ordinarySubmissions: 0, firstFrameDetected: false,
            aborted: true, operatorSceneConfirmed: false, issues: [])
        onStatus("已批准配方\(plan.experiment)：设备发现；尚无相机画面")
        do {
            let devices = try await transport.discover()
            guard !stopRequested else { throw CancellationError() }
            guard devices.count == 1, let device = devices.first else { throw LabError.rejected("需要唯一Panasonic USB候选。") }
            try await transport.openSession(device: device)
            guard !stopRequested else { throw CancellationError() }
            result = try await RecipeRunner.runApprovedHardware(plan: plan, transport: transport, journal: journal,
                shouldStop: { self.stopRequested })
            onStatus("配方\(plan.experiment)完成：首帧=\(result.firstFrameDetected)，停流确认=\(result.stopConfirmed)；正在关闭ICC会话")
        } catch {
            result.issues.append(String(describing: error))
            journal.record("run.failure", fields: ["error": String(describing: error)])
            onStatus("配方\(plan.experiment)失败/已终止：\(error.localizedDescription)")
        }
        await Task.detached { await transport.closeSession() }.value
        result.physicalDrainConfirmed = transport.isFullyClosed
        result.fullyClosed = transport.isFullyClosed
        result.requestAttempts = transport.count
        result.ordinarySubmissions = transport.ordinarySubmissionCount
        journal.record("run.finished", fields: ["recipeExperiment": plan.experiment, "hardwareAcceptance": "operator confirmation required"])
        try journal.save(result, "observation.json")
        try journal.flushManifest()
        // Retain quarantined adapter for late callbacks; no automatic retry/reopen.
    }
}
public enum OfflineReplay {
    public static func inspect(rawURL: URL, output: URL) async throws -> (LiveViewParseDiagnostics, CGImage?) {
        let raw = try Data(contentsOf: rawURL); let result = LiveViewFrameParser.inspect(raw)
        let journal = try await EvidenceJournal(folder: output)
        try await journal.save(raw, "offline-inData.bin"); try await journal.save(result.diagnostics, "parse.json")
        try await journal.save(["origin":"OFFLINE_REPLAY_NOT_LIVE", "inputSHA256":LabJSON.sha(raw)], "source.json")
        guard let frame = result.frame else { return (result.diagnostics, nil) }
        let decoder = MacJPEGDecoder(); let decoded = try await decoder.decode(frame)
        try await journal.save(decoded, "decoded.json"); try await journal.save(decoded.encodedImageData, "offline-image.jpg")
        return (result.diagnostics, await decoder.image())
    }
}
