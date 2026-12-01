import SwiftUI

struct TetherLibraryView: View {
    @ObservedObject var model: TetherModel
    @State private var selected: CameraPhotoAsset?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) { Text("照片库").font(.title2); Text(model.isDemo ? "模拟资产 · 可保存原创测试图像" : "浏览与传输相机文件").font(.subheadline).foregroundStyle(TetherTheme.muted) }
                    Spacer()
                    Button { Task { await model.act(.capturePhoto) } } label: { Label("拍摄", systemImage: "camera") }.buttonStyle(TetherButtonStyle()).disabled(!model.canUse(.capturePhoto))
                }
                if model.photos.isEmpty {
                    ContentUnavailableView {
                        Label("尚无照片", systemImage: "photo.stack")
                    } description: {
                        Text(model.isDemo ? "拍摄一张模拟照片，体验浏览与本地保存流程。" : "真实照片列表与分块传输尚未接入。连接后不会用示例文件填充相机照片库。")
                    }.frame(minHeight: 290)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 18)], spacing: 18) {
                        ForEach(model.photos) { photo in
                            Button { selected = photo } label: {
                                VStack(alignment: .leading, spacing: 12) {
                                    DemoSignalView(moving: false).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 12))
                                    Text(photo.filename).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
                                    HStack { Text("模拟照片"); Spacer(); if model.savedFiles[photo.id] != nil { Label("已保存", systemImage: "checkmark.circle") } }
                                        .font(.caption2).foregroundStyle(TetherTheme.muted)
                                }.padding(14).background(TetherTheme.panel, in: RoundedRectangle(cornerRadius: 18))
                            }.buttonStyle(.plain).accessibilityLabel("预览模拟照片 \(photo.filename)")
                        }
                    }
                }
            }.frame(maxWidth: 1200).padding(24).frame(maxWidth: .infinity)
        }
        .sheet(item: $selected) { photo in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        DemoSignalView(moving: false).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 14))
                        Text(photo.filename).font(.headline)
                        Text("这是本地模拟资产。保存时生成带模拟标记的原创 PNG，不是 GH7 拍摄文件。").foregroundStyle(TetherTheme.muted)
                        Button("保存模拟图像到 App") { model.exportDemoPhoto(photo) }.buttonStyle(TetherButtonStyle(prominent: true))
                        if let url = model.savedFiles[photo.id] { ShareLink(item: url) { Label("分享已保存的模拟图像", systemImage: "square.and.arrow.up") }.buttonStyle(TetherButtonStyle()) }
                    }.padding(24)
                }.background(TetherTheme.background).navigationTitle("模拟照片")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { selected = nil } } }
            }.preferredColorScheme(.dark)
        }
    }
}

struct TetherStatusView: View {
    @ObservedObject var model: TetherModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("功能与会话状态").font(.title2)
                PanelCard(title: "数据来源") {
                    StatusPill(text: model.sessionTitle, isDemo: model.isDemo, isActive: model.snapshot.connection.isRealConnection)
                    Text(model.snapshot.message).font(.subheadline).foregroundStyle(TetherTheme.muted)
                    if let info = model.snapshot.deviceInfo {
                        LabeledContent("型号", value: info.model)
                        LabeledContent("固件", value: info.deviceVersion)
                        Text(model.isDemo ? "以上身份来自模拟服务。" : "以上身份来自相机的标准 PTP DeviceInfo。")
                            .font(.caption).foregroundStyle(TetherTheme.muted)
                    }
                    if let date = model.snapshot.observedAt { Text("更新时间  \(date.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(TetherTheme.muted) }
                }
                PanelCard(title: "功能覆盖", subtitle: "UI 完成 ≠ 实机完成") {
                    ForEach(model.snapshot.features.isEmpty ? GH7FeatureCatalog.foundationFeatures() : model.snapshot.features) { feature in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(feature.feature.title).font(.subheadline); Spacer(); Image(systemName: feature.canUse ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(feature.canUse ? TetherTheme.accent : TetherTheme.muted) }
                            Text(feature.implementation.label).font(.caption).foregroundStyle(feature.implementation == .demo ? .orange : TetherTheme.muted)
                            Text(feature.detail).font(.caption2).foregroundStyle(TetherTheme.muted)
                        }.padding(.vertical, 7)
                    }
                }
                PanelCard(title: "会话日志", subtitle: "最近 80 条") {
                    if model.journal.isEmpty { Text("等待操作").foregroundStyle(TetherTheme.muted) }
                    ForEach(Array(model.journal.enumerated()), id: \.offset) { _, entry in Text(entry).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).foregroundStyle(TetherTheme.muted) }
                }
            }.frame(maxWidth: 800).padding(24).frame(maxWidth: .infinity)
        }
    }
}
