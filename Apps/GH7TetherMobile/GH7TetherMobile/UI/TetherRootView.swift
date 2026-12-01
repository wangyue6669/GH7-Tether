import SwiftUI

enum TetherPage: String, CaseIterable {
    case monitor = "工作台", library = "照片库", status = "功能状态", settings = "设置"
    var icon: String {
        switch self { case .monitor: return "viewfinder"; case .library: return "photo.stack"; case .status: return "checklist"; case .settings: return "slider.horizontal.3" }
    }
}

struct TetherRootView: View {
    @ObservedObject var model: TetherModel
    @State private var page = TetherPage.monitor
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        GeometryReader { geometry in
            let wide = sizeClass == .regular && geometry.size.width >= 680
            VStack(spacing: 0) {
                header(wide: wide)
                HStack(spacing: 0) {
                    if wide { navigationRail }
                    Group {
                        switch page {
                        case .monitor: workspace(wide: wide)
                        case .library: TetherLibraryView(model: model)
                        case .status: TetherStatusView(model: model)
                        case .settings: settings
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !wide { phoneNavigation }
            }
            .background(TetherTheme.background)
        }
        .sheet(isPresented: $model.showConnection) { ConnectionView(model: model) }
        .sheet(isPresented: $model.showLiveViewExperiment) { LiveViewExperimentView(model: model) }
        .sheet(isPresented: $model.showControls, onDismiss: { model.presentPendingExperiment() }) {
            NavigationStack {
                ScrollView { ControlPanel(model: model).padding() }
                    .background(TetherTheme.background).navigationTitle("拍摄控制")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { model.showControls = false } } }
            }.presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $model.showCleanMonitor) {
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                LiveViewSurface(model: model, clean: true).padding(.horizontal, 8)
                Button { model.showCleanMonitor = false } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).background(.black.opacity(0.65), in: Circle())
                }.padding(20).accessibilityLabel("退出全屏监看")
            }.statusBarHidden(true)
        }
        .alert("操作状态", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("知道了") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }
    private func header(wide: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "viewfinder").foregroundStyle(TetherTheme.accent)
                Text("GH7 Tether").font(.system(size: wide ? 20 : 18, weight: .semibold))
            }
            Spacer()
            if wide || model.isDemo { StatusPill(text: model.sessionTitle, isDemo: model.isDemo, isActive: model.snapshot.connection.isRealConnection) }
            Button { model.showConnection = true } label: {
                Label(model.isConnected ? "设备" : "连接", systemImage: "cable.connector")
            }.buttonStyle(TetherButtonStyle())
        }.padding(.horizontal, 20).padding(.vertical, 12)
            .background(TetherTheme.panel.opacity(0.65))
    }
    private var navigationRail: some View {
        VStack(spacing: 14) {
            ForEach(TetherPage.allCases, id: \.self) { destination in
                Button { page = destination } label: {
                    VStack(spacing: 8) { Image(systemName: destination.icon).font(.system(size: 21)); Text(destination.rawValue).font(.system(size: 10)) }
                        .foregroundStyle(page == destination ? TetherTheme.accent : TetherTheme.muted)
                        .frame(width: 64, height: 64)
                        .background(page == destination ? TetherTheme.accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 14))
                }.accessibilityLabel(destination.rawValue)
            }
            Spacer()
            Text("GH7\nSINGLE").font(.system(size: 10, design: .monospaced)).multilineTextAlignment(.center).foregroundStyle(TetherTheme.muted)
        }.padding(.horizontal, 10).padding(.vertical, 22)
    }
    private var phoneNavigation: some View {
        HStack {
            ForEach(TetherPage.allCases, id: \.self) { destination in
                Button { page = destination } label: {
                    VStack(spacing: 4) { Image(systemName: destination.icon).font(.system(size: 18)); Text(destination.rawValue).font(.system(size: 10)) }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(page == destination ? TetherTheme.accent : TetherTheme.muted)
                }.accessibilityLabel(destination.rawValue)
            }
        }.padding(.horizontal, 8).background(TetherTheme.panel)
    }
    private func workspace(wide: Bool) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("取景工作台").font(.system(size: wide ? 24 : 21, weight: .medium))
                        Text(model.isDemo ? "本地模拟会话 · 不连接相机" : (model.isConnected ? "会话已打开 · 功能须逐项验收" : "连接你的 GH7，开始拍摄"))
                            .font(.caption).foregroundStyle(TetherTheme.muted)
                    }
                    Spacer()
                    Button { model.showCleanMonitor = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44) }
                        .foregroundStyle(TetherTheme.muted).accessibilityLabel("全屏监看")
                }
                LiveViewSurface(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black, in: RoundedRectangle(cornerRadius: 18))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                captureBar(wide: wide)
                if wide { filmstrip }
                else {
                    HStack(spacing: 8) {
                        ForEach(CameraParameter.allCases) { parameter in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(parameter.title).font(.system(size: 10)).foregroundStyle(TetherTheme.muted)
                                Text(model.value(parameter)).font(.system(size: 14, weight: .medium, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(TetherTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    Button { model.showControls = true } label: { Label("展开拍摄控制", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity) }
                        .buttonStyle(TetherButtonStyle())
                }
            }
            if wide { ScrollView { ControlPanel(model: model) }.frame(width: 286) }
        }.padding(wide ? 22 : 16)
    }
    private func captureBar(wide: Bool) -> some View {
        HStack(spacing: 12) {
            Button { Task { await model.act(model.recording ? .stopRecording : .startRecording) } } label: {
                HStack(spacing: 9) {
                    Image(systemName: model.recording ? "stop.fill" : "record.circle").foregroundStyle(TetherTheme.record)
                    Text(model.recording ? "STOP" : "REC").font(.system(size: 14, weight: .semibold, design: .monospaced))
                }.frame(minWidth: 92, minHeight: 48).background(TetherTheme.elevated, in: Capsule())
            }.disabled(!model.canUse(.recording)).accessibilityLabel(model.recording ? "停止模拟录制" : "开始录制")
            Button { Task { await model.act(.capturePhoto) } } label: { Image(systemName: "camera").frame(width: 48, height: 48).background(TetherTheme.elevated, in: Circle()) }
                .disabled(!model.canUse(.capturePhoto)).accessibilityLabel("拍摄照片")
            Spacer()
            if model.isDemo { Text(model.recording ? "模拟录制中" : "模拟 · 就绪").font(.caption).foregroundStyle(model.recording ? TetherTheme.record : TetherTheme.muted) }
            else { Text("录制状态：\(model.snapshot.recording == .unknown ? "未知" : model.snapshot.recording.rawValue)").font(.caption).foregroundStyle(TetherTheme.muted) }
            if wide { Button { Task { await model.act(.autofocus) } } label: { Text("AF").frame(width: 44, height: 44) }.disabled(!model.canUse(.autofocus)) }
        }
    }
    private var filmstrip: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("本次拍摄").font(.caption)
                Text(model.isDemo ? "模拟文件" : "照片传输待接入").font(.system(size: 10)).foregroundStyle(TetherTheme.muted)
            }.frame(width: 90, alignment: .leading)
            ForEach(model.photos.prefix(4)) { photo in
                Button { page = .library } label: {
                    DemoSignalView(moving: false).frame(width: 95, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                }.accessibilityLabel("查看模拟照片 \(photo.filename)")
            }
            Spacer()
            Button { page = .library } label: { Image(systemName: "arrow.right").frame(width: 44, height: 44) }.accessibilityLabel("打开照片库")
        }.padding(12).background(TetherTheme.panel, in: RoundedRectangle(cornerRadius: 14))
    }
    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("工作台设置").font(.title2).padding(.bottom, 4)
                PanelCard(title: "画面辅助", subtitle: "App 本地功能") {
                    Toggle("三分网格", isOn: $model.showGrid)
                    Toggle("2.39:1 构图参考线", isOn: $model.showFrameGuide)
                    Text("这些辅助线由 App 绘制，不修改相机设置。真实直方图、水平仪及取景质量协商仍需接入。").font(.caption).foregroundStyle(TetherTheme.muted)
                }
                PanelCard(title: "连接与会话") {
                    Button("选择 USB / LAN") { model.showConnection = true }.buttonStyle(TetherButtonStyle())
                    Button("退出当前会话") { Task { await model.disconnect() } }.buttonStyle(TetherButtonStyle()).disabled(!model.isConnected)
                }
                PanelCard(title: "关于本构建") {
                    Text("GH7 Tether Mobile · 0.1").font(.headline)
                    Text("独立 SwiftUI App 基础工程。真实相机功能按协议与实机证据逐项开放；没有把界面完成当作相机功能验收。模拟预览使用原创测试信号。").font(.subheadline).foregroundStyle(TetherTheme.muted)
                }
            }.frame(maxWidth: 760).padding(24).frame(maxWidth: .infinity)
        }
    }
}

struct LiveViewSurface: View {
    @ObservedObject var model: TetherModel
    var clean = false
    @State private var demoFocus = false
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if model.isDemo {
                    DemoSignalView(moving: model.snapshot.liveView != .stopped).aspectRatio(16 / 9, contentMode: .fit)
                } else if let image = model.image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    VStack(spacing: 18) {
                        Image(systemName: model.isConnected ? "viewfinder" : "camera.on.rectangle").font(.system(size: 38, weight: .ultraLight)).foregroundStyle(TetherTheme.muted)
                        Text(model.isConnected ? "等待真实取景" : "相机尚未连接").font(.system(size: 18, weight: .medium))
                        Text(model.isConnected ? model.liveViewLabel : "USB 直连或有线 LAN · 单台 GH7")
                            .font(.caption).foregroundStyle(TetherTheme.muted)
                        if !clean {
                            Button("连接 GH7") { model.showConnection = true }.buttonStyle(TetherButtonStyle(prominent: true))
                            Button("进入模拟预览") { Task { await model.enterDemo() } }.font(.caption).frame(minHeight: 44).foregroundStyle(TetherTheme.muted)
                        }
                    }.padding(20)
                }
                if (model.isDemo || model.image != nil), !clean {
                    if model.showGrid {
                        Path { path in
                            for f in [1.0 / 3, 2.0 / 3] {
                                path.move(to: CGPoint(x: geometry.size.width * f, y: 0)); path.addLine(to: CGPoint(x: geometry.size.width * f, y: geometry.size.height))
                                path.move(to: CGPoint(x: 0, y: geometry.size.height * f)); path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height * f))
                            }
                        }.stroke(.white.opacity(0.45), lineWidth: 0.5)
                    }
                    if model.showFrameGuide {
                        Rectangle().stroke(.white.opacity(0.65), lineWidth: 1).aspectRatio(2.39, contentMode: .fit).padding(.horizontal, 12)
                    }
                    if demoFocus { Image(systemName: "viewfinder").font(.system(size: 60, weight: .ultraLight)).foregroundStyle(TetherTheme.accent) }
                    VStack {
                        HStack { Text(model.liveViewLabel).font(.system(size: 10, weight: .medium, design: .monospaced)); Spacer(); if model.recording { Text("● 模拟 REC").font(.caption).foregroundStyle(TetherTheme.record) } }
                        Spacer()
                    }.padding(16).foregroundStyle(.white.opacity(0.8))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard model.isDemo else { return }
                demoFocus.toggle()
                model.log("模拟触摸取景：只更新本地选焦标记。")
            }
        }
        .accessibilityIdentifier(clean ? "cleanMonitor" : "liveViewSurface")
        .accessibilityLabel(model.isDemo ? "模拟取景测试信号，非相机画面" : "真实取景区域")
    }
}
