import SwiftUI

/// A bounded hardware acceptance flow embedded in the existing product controls.
struct LiveViewExperimentView: View {
    @ObservedObject var model: TetherModel
    @State private var continuous = false
    @State private var vendorSession = false
    @State private var consent = false
    @State private var note = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("本次实机操作") {
                    Toggle("连续 60 秒预览", isOn: $continuous).disabled(model.firstFrameReceipt == nil)
                    Text(continuous ? "读取 0x1001 → Start 一次 → 串行获取 0x9706 并解码显示 → Stop 一次。需本会话已辨认首帧。" : "读取 0x1001 → Start 一次 → 0x9706 一次 → 解码并显示 → Stop 一次。不会自动重试。")
                    Text("Start：0x9412 / 0x0D000010；Stop：0x9412 / 0x0D000011。均无 outData。成功响应仅表示命令接受。")
                        .font(.caption)
                    Toggle("可选厂商会话 0x9102 / 0x10001", isOn: $vendorSession)
                    Text("默认关闭。Mac 静态调用已确认；GH7 是否需要此步骤仍 UNKNOWN，勾选才包含在本次授权中。")
                        .font(.caption)
                }
                Section("明确授权") {
                    TextField("记录本次授权及设备条件", text: $note, axis: .vertical)
                    Toggle("我授权上述本次取景流程", isOn: $consent)
                    Text("开始无确认时不会猜测停止；停止结果不确定时不会重发。无图像或解码失败会记录失败层级。实验原始画面只在主动导出时保存到 App 文件夹。")
                        .font(.caption)
                    Button(continuous ? "执行本次 60 秒预览" : "执行本次单帧验证") {
                        model.beginExperiment(scope: continuous ? .continuous60 : .singleFrame,
                            humanNote: note, vendorSession: vendorSession)
                    }.disabled(!consent || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canRunExperiment)
                }
            }.navigationTitle("真实取景验收")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { model.showLiveViewExperiment = false } } }
        }.preferredColorScheme(.dark)
    }
}

struct LiveViewExperimentStatus: View {
    @ObservedObject var model: TetherModel
    @State private var scene = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.experimentSummary).font(.caption)
            if model.experimentRunning {
                Text("已显示 \(model.deliveredFrames) 帧").font(.caption.monospaced())
                Button("停止受控取景") { Task { await model.stopExperiment() } }
                    .buttonStyle(TetherButtonStyle())
            } else {
                Button("验证真实首帧 / 连续预览") { model.requestExperimentPresentation() }
                    .buttonStyle(TetherButtonStyle()).disabled(!model.canRunExperiment)
                if let report = model.experimentReport {
                    Text("请求 \(report.metrics.requestedFrames) · 解码 \(report.metrics.decodedFrames) · 像素变化 \(report.metrics.uniquePixelDigests) · 超时 \(report.metrics.timeoutCount)")
                        .font(.caption2.monospaced())
                    if model.canConfirmFirstFrame, model.firstFrameReceipt == nil {
                        TextField("描述可辨认的当前相机画面", text: $scene, axis: .vertical)
                        Button("确认这是 GH7 当前画面") { Task { await model.confirmFirstFrame(scene) } }
                            .disabled(scene.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Button("保存本次原始证据") { Task { await model.exportExperimentEvidence() } }
                        .buttonStyle(TetherButtonStyle())
                    if let folder = model.evidenceFolder {
                        Text("已保存：M1 Evidence/\(folder.lastPathComponent)").font(.caption2).textSelection(.enabled)
                    }
                }
            }
        }
    }
}
