import AppKit
import SwiftUI
import GH7TetherCore

@MainActor public final class LabModel: ObservableObject {
    @Published public var status = "离线就绪 · 未连接 · 不会自动发现设备或发送命令"
    @Published public var image: NSImage?
    @Published public var source = "NONE / NOT CONNECTED"
    @Published public var running = false
    @Published public var previewMode = false
    @Published public private(set) var canRequestStop = false
    public let previewMailbox: PreviewMailbox
    private let previewRunner: LabContinuousRunner
    private let runner = LabHardwareRunner()
    public init() {
        let mailbox = PreviewMailbox(); previewMailbox = mailbox
        previewRunner = LabContinuousRunner(mailbox:mailbox)
    }
    public var canExitSafely: Bool {
        !running && runner.pendingTransport?.isFullyClosed != false && previewRunner.pendingTransport?.isFullyClosed != false
    }
    public func requestStop() {
        guard canRequestStop else { return }
        status = "停止请求已记录；等待在途SDK回调、尾段清理及会话释放，请勿强退。"
        if previewMode { Task { await previewRunner.requestStop() } }
        else { runner.requestStop() }
    }
    public func replay() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await load(raw: url) }
    }
    public func load(raw: URL) async {
        running = true; defer { running = false }; previewMode = false; image = nil; source = "OFFLINE_REPLAY / 历史或外部文件，非当前GH7画面"
        do {
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("gh7-lab-replay-" + UUID().uuidString)
            let (diag, raster) = try await OfflineReplay.inspect(rawURL: raw, output: output)
            if let raster { image = NSImage(cgImage: raster, size: .zero) }
            status = "离线解析：\(diag.status.rawValue)，图像\(diag.imageByteCount.map(String.init) ?? "UNKNOWN")B；\(output.path)"
        } catch { status = "离线解析失败：\(error.localizedDescription)" }
    }
    public func chooseRecipePlan() {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "只接受总策划单独签署的短寿命M3/M4配方批准文件；过期模板不能执行。"
        guard panel.runModal() == .OK, let plan = panel.url else { return }
        let directory = NSOpenPanel(); directory.canChooseFiles = false; directory.canChooseDirectories = true; directory.canCreateDirectories = true
        directory.message = "选择本轮完整证据输出目录"
        guard directory.runModal() == .OK, let output = directory.url else { return }
        running = true; previewMode = false; image = nil; runner.prepareForRun()
        canRequestStop = true
        source = "REAL_USB_RECIPE / 待身份确认与配方执行"
        Task {
            let planAccess = plan.startAccessingSecurityScopedResource(), outputAccess = output.startAccessingSecurityScopedResource()
            defer { if planAccess { plan.stopAccessingSecurityScopedResource() }; if outputAccess { output.stopAccessingSecurityScopedResource() }; canRequestStop = false; running = false }
            do { try await runner.runRecipe(planURL: plan, outputDirectory: output, onStatus: { self.status = $0 }) }
            catch { source = "NOT_CONNECTED / RECIPE_REJECTED"; status = error.localizedDescription }
        }
    }
    public func chooseHardwarePlan(continuous: Bool = false) {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = continuous ? "选择独立批准的连续监看方案。时长与请求上限由方案指定。" : "只接受独立批准的短寿命首帧方案。"
        guard panel.runModal() == .OK, let plan = panel.url else { return }
        let directory = NSOpenPanel(); directory.canChooseFiles = false; directory.canChooseDirectories = true; directory.canCreateDirectories = true
        directory.message = "选择本轮完整证据输出目录"
        guard directory.runModal() == .OK, let output = directory.url else { return }
        running = true; previewMode = continuous; image = nil
        canRequestStop = true
        if !continuous { runner.prepareForRun() }
        source = continuous ? "REAL_USB_PREVIEW / 待独立批准与实际画面" : "REAL_USB / 待身份确认与真实帧"
        Task {
            let planAccess = plan.startAccessingSecurityScopedResource(), outputAccess = output.startAccessingSecurityScopedResource()
            defer { if planAccess { plan.stopAccessingSecurityScopedResource() }; if outputAccess { output.stopAccessingSecurityScopedResource() }; canRequestStop = false; running = false }
            do {
                if continuous {
                    try await previewRunner.run(planURL:plan,outputDirectory:output,
                        onPreview:{ self.source = "REAL_USB_PREVIEW / 已收到真实帧，待现场动态验收" },onStatus:{ self.status = $0 })
                    self.source = "REAL_USB_PREVIEW / 测试已结束，当前保留最后画面"
                }
                else { try await runner.run(planURL: plan, outputDirectory: output, onImage: {
                    self.image = NSImage(cgImage:$0,size:.zero); self.source = "REAL_USB / 已捕获单帧，非连续预览"
                }, onStatus: { self.status = $0 }) }
            }
            catch { source = "NOT_CONNECTED / REJECTED"; status = error.localizedDescription }
        }
    }
}
public struct LabView: View {
    @ObservedObject var model: LabModel
    public init(model: LabModel) { self.model = model }
    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("GH7 Tether Mac Lab").font(.title).foregroundStyle(.white)
            Text(model.source).font(.system(.caption,design:.monospaced)).foregroundStyle(Color(white:0.75))
            ZStack {
                Color.black
                if model.previewMode { PreviewCanvas(mailbox:model.previewMailbox) }
                else if let image = model.image { Image(nsImage:image).resizable().scaledToFit() }
                else { Text("尚无真实相机图像").foregroundStyle(.gray) }
            }.frame(minWidth:640,minHeight:360)
            Text(model.status).foregroundStyle(.white).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            HStack {
                Button("打开原始9706包（离线）") { model.replay() }.disabled(model.running)
                Button("执行独立审批的首帧测试…") { model.chooseHardwarePlan() }.disabled(model.running)
                Button("执行独立审批的连续监看…") { model.chooseHardwarePlan(continuous:true) }.disabled(model.running)
                Button("执行独立审批的M3/M4配方…") { model.chooseRecipePlan() }.disabled(model.running)
                Button("停止") { model.requestStop() }.disabled(!model.canRequestStop)
            }
            Text("保留原始 PTP 与取景证据。").font(.caption).foregroundStyle(Color(white:0.75))
        }.padding(20).frame(minWidth:800,minHeight:560).background(Color(red:0.12,green:0.13,blue:0.15)).environment(\.colorScheme,.dark)
    }
}
/// CLI never has a hardware mode. File replay opens an actual raster preview window.
@MainActor private final class OfflinePreviewDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
public enum LabCLI {
    @MainActor public static func main() async {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--offline-ui-smoke" {
            do { try await OfflineUISmoke.run(output:URL(fileURLWithPath:args[2])) }
            catch { fputs("Offline UI error: \(error)\n",stderr); exit(1) }
        } else if args.count == 4, args[1] == "--replay" {
            do {
                let (diag,image) = try await OfflineReplay.inspect(rawURL: URL(fileURLWithPath:args[2]), output: URL(fileURLWithPath:args[3]))
                print("OFFLINE_REPLAY_NOT_LIVE: \(diag.status.rawValue), imageBytes=\(diag.imageByteCount.map(String.init) ?? "UNKNOWN")")
                if let image { show(image) }
            } catch { fputs("Offline error: \(error)\n",stderr); exit(1) }
        } else if args.count == 2, args[1] == "--host-marker" {
            do {
                let marker:[String:String]=["source":"READ_ONLY_MAC_HOST_MARKER_NOT_CAMERA", "hostID":try LabMachine.id(),
                    "hostBootSessionID":try LabMachine.bootSessionID(),"uptimeClock":"ProcessInfo.systemUptime",
                    "uptime":"\(ProcessInfo.processInfo.systemUptime)","unixSeconds":"\(Date().timeIntervalSince1970)",
                    "cameraRequests":"0"]
                print(String(decoding:try LabJSON.encoder().encode(marker),as:UTF8.self))
            } catch { fputs("HOST_MARKER_ERROR: \(error)\n",stderr);exit(1) }
        } else if args.count == 5, args[1] == "--simulate-recipe" {
            do {
                let plan = try LabJSON.decoder().decode(RecipePlan.self,from:Data(contentsOf:URL(fileURLWithPath:args[2])))
                let result = try await RecipeRunner.runSimulated(plan:plan,transport:SimulatedRecipeTransport(round3Root:URL(fileURLWithPath:args[3])),output:URL(fileURLWithPath:args[4]))
                print("SIMULATED_RECIPE_NOT_CAMERA: firstFrame=\(result.firstFrameDetected) requests=\(result.requestAttempts)")
            } catch { fputs("SIMULATION_ERROR: \(error)\n",stderr); exit(1) }
        } else if args.count == 5 || args.count == 6, args[1] == "--simulate-m3-preview" {
            do {
                let planBytes = try Data(contentsOf: URL(fileURLWithPath: args[2]))
                let plan = try LabJSON.decoder().decode(PreviewPlan.self, from: planBytes)
                let scenario = args.count == 6 ? SimulatedContinuousScenario(rawValue: args[5]) : .duration
                guard let scenario else { throw LabError.rejected("未知连续仿真场景。") }
                let report = try await ContinuousPreviewSimulation.run(plan: plan, planBytes: planBytes,
                    round3Root: URL(fileURLWithPath: args[3]), output: URL(fileURLWithPath: args[4]), scenario: scenario)
                print("SIMULATED_M3_PREVIEW_NOT_CAMERA: end=\(report.end.rawValue) decoded=\(report.decodedFrames) fps=\(report.averageDecodedFPS) stop=\(report.stopResponseCode.map(String.init) ?? "NONE") monitorOff=\(report.monitorOffResponseCode.map(String.init) ?? "NONE")")
            } catch { fputs("SIMULATION_ERROR: \(error)\n", stderr); exit(1) }
        } else if args.count == 3, args[1] == "--validate-plan" {
            do { let p = try LabJSON.decoder().decode(LabPlan.self,from:Data(contentsOf:URL(fileURLWithPath:args[2]))); try p.validate(hostID:LabMachine.id()); print("VALID_PLAN_ONLY: no transport created; no hardware executed") }
            catch { fputs("PLAN_REJECTED: \(error)\n",stderr); exit(2) }
        } else {
            print("Offline CLI: --replay RAW_9706 OUTPUT_NEW_DIR | --validate-plan PLAN.json | --simulate-recipe RECIPE.json ROUND3_EXTRACTED OUTPUT_NEW_DIR | --simulate-m3-preview PLAN.json ROUND3_EXTRACTED OUTPUT_NEW_DIR [duration|manual-stop|post-window]\nHardware is available only in independently entitled .app with fresh explicit authorization. No camera accessed.")
            if args.count > 1 { exit(2) }
        }
    }
    @MainActor private static func show(_ image: CGImage) {
        let app = NSApplication.shared; app.setActivationPolicy(.regular)
        let delegate = OfflinePreviewDelegate(); app.delegate = delegate
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:960,height:600),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        let view = NSImageView(); view.image = NSImage(cgImage:image,size:.zero); view.imageScaling = .scaleProportionallyUpOrDown
        window.contentView = view; window.title = "OFFLINE REPLAY — NOT LIVE GH7"; window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps:true); withExtendedLifetime(delegate) { app.run() }
    }
}
