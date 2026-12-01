import SwiftUI

struct ControlPanel: View {
    @ObservedObject var model: TetherModel
    @State private var menuOpen = false
    var body: some View {
        VStack(spacing: 16) {
            PanelCard(title: "拍摄参数", subtitle: model.isDemo ? "模拟值" : "相机读取") {
                ForEach(CameraParameter.allCases) { parameter in
                    HStack {
                        Text(parameter.title).font(.subheadline).foregroundStyle(TetherTheme.muted)
                        Spacer()
                        Menu {
                            ForEach(options(parameter), id: \.0) { value, title in
                                Button(title) { Task { await model.act(.setParameter(parameter, rawValue: value)) } }
                            }
                        } label: {
                            HStack(spacing: 8) { Text(model.value(parameter)).font(.system(size: 16, weight: .medium, design: .monospaced)); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)) }
                                .frame(minWidth: 106, minHeight: 44, alignment: .trailing)
                        }.disabled(!model.isDemo || model.busy)
                    }
                    if parameter != .whiteBalance { Divider().overlay(.white.opacity(0.04)) }
                }
                if !model.isDemo {
                    Text("真实参数在读取与实机验收后开放；未把示例值发送到相机。").font(.caption).foregroundStyle(TetherTheme.muted)
                }
                Button { Task { await model.refresh() } } label: { Label("刷新状态", systemImage: "arrow.clockwise").frame(maxWidth: .infinity) }
                    .buttonStyle(TetherButtonStyle()).disabled(!model.isConnected || model.busy)
            }
            PanelCard(title: "镜头与对焦", subtitle: model.isDemo ? "模拟操作" : "待实机验收") {
                Button { Task { await model.act(.autofocus) } } label: { Label("单次自动对焦", systemImage: "viewfinder").frame(maxWidth: .infinity) }
                    .buttonStyle(TetherButtonStyle()).disabled(!model.canUse(.autofocus))
                HStack(spacing: 8) {
                    focusButton("近 · 快", .nearFast)
                    focusButton("近 · 慢", .nearSlow)
                    focusButton("远 · 慢", .farSlow)
                    focusButton("远 · 快", .farFast)
                }
                Button { Task { await model.act(.focus(.stop)) } } label: { Text("停止对焦驱动").frame(maxWidth: .infinity) }
                    .buttonStyle(TetherButtonStyle()).disabled(!model.canUse(.manualFocus))
                Text("电动变焦与真实焦点显示将在镜头能力与状态映射验收后接入。").font(.caption).foregroundStyle(TetherTheme.muted)
            }
            PanelCard(title: "取景与机身菜单") {
                HStack {
                    Button { Task { await model.act(.startLiveView) } } label: { Label("启动", systemImage: "play.fill") }
                    Button { Task { await model.act(.stopLiveView) } } label: { Label("停止", systemImage: "pause.fill") }
                }.buttonStyle(TetherButtonStyle()).disabled(!model.canUse(.liveView))
                if !model.isDemo { LiveViewExperimentStatus(model: model) }
                Toggle("三分网格", isOn: $model.showGrid)
                Toggle("宽银幕参考线", isOn: $model.showFrameGuide)
                Button {
                    Task { await model.act(menuOpen ? .closeMenu : .openMenu); if model.isDemo { menuOpen.toggle() } }
                } label: { Label(menuOpen ? "关闭模拟菜单" : "打开机身菜单", systemImage: "list.bullet.rectangle").frame(maxWidth: .infinity) }
                    .buttonStyle(TetherButtonStyle()).disabled(!model.canUse(.cameraMenu))
                if menuOpen && model.isDemo {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("模拟菜单").font(.caption).foregroundStyle(TetherTheme.accent)
                        Label("录制质量", systemImage: "video")
                        Label("白平衡", systemImage: "sun.max")
                        Text("仅展示导航层级，非 GH7 菜单画面").font(.caption2).foregroundStyle(TetherTheme.muted)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(TetherTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
    private func focusButton(_ title: String, _ direction: FocusDrive) -> some View {
        Button { Task { await model.act(.focus(direction)) } } label: {
            Text(title).font(.system(size: 10, weight: .medium)).frame(maxWidth: .infinity, minHeight: 44).background(TetherTheme.elevated, in: RoundedRectangle(cornerRadius: 9))
        }.disabled(!model.canUse(.manualFocus))
    }
    private func options(_ parameter: CameraParameter) -> [(UInt32, String)] {
        switch parameter {
        case .iso: return [(400, "400"), (800, "800"), (1600, "1600"), (3200, "3200")]
        case .shutter: return [(50, "1/50"), (60, "1/60"), (125, "1/125"), (250, "1/250")]
        case .aperture: return [(28, "f/2.8"), (40, "f/4.0"), (56, "f/5.6"), (80, "f/8.0")]
        case .whiteBalance: return [(3200, "3200 K"), (4300, "4300 K"), (5600, "5600 K"), (6500, "6500 K")]
        }
    }
}

struct ConnectionView: View {
    @ObservedObject var model: TetherModel
    @State private var transport = CameraTransportKind.usb
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 16) {
                        Image(systemName: "camera").font(.system(size: 36, weight: .ultraLight)).frame(width: 74, height: 74).background(TetherTheme.elevated, in: RoundedRectangle(cornerRadius: 18))
                        VStack(alignment: .leading, spacing: 5) { Text("Panasonic GH7").font(.title2); Text("单机型 · 单相机会话").font(.subheadline).foregroundStyle(TetherTheme.muted) }
                    }
                    Picker("连接方式", selection: $transport) { Text("USB").tag(CameraTransportKind.usb); Text("有线 LAN").tag(CameraTransportKind.lan) }.pickerStyle(.segmented)
                    if transport == .usb {
                        PanelCard(title: "USB 直连", subtitle: "真机必需") {
                            Text("用数据线连接 GH7，并在相机上选择 PC(Tether)。发现设备后，由你选择打开会话；不会自动发送拍摄指令。").font(.subheadline).foregroundStyle(TetherTheme.muted)
                            Button { Task { await model.discoverUSB() } } label: {
                                HStack { if model.scanning { ProgressView() }; Text(model.scanning ? "正在发现设备…" : "发现 USB 相机").frame(maxWidth: .infinity) }
                            }.buttonStyle(TetherButtonStyle(prominent: true)).disabled(model.scanning || model.busy || model.isConnected)
                            ForEach(model.devices) { device in
                                Button { Task { await model.connect(device) } } label: {
                                    HStack { Label(device.name, systemImage: "camera"); Spacer(); Text("连接"); Image(systemName: "chevron.right") }.frame(minHeight: 44)
                                }.disabled(model.busy || !device.canAcceptPTPCommands)
                            }
                            if model.devices.isEmpty && !model.scanning { Text("尚未发现设备").font(.caption).foregroundStyle(TetherTheme.muted) }
                        }
                    } else {
                        PanelCard(title: "GH7 有线 LAN", subtitle: "正式候选 · 尚未接通") {
                            Text("相机端使用 USB–Ethernet 适配器进入有线网络。iPhone/iPad 位于同一局域网；网络协议与取景流仍需实机验收。").font(.subheadline).foregroundStyle(TetherTheme.muted)
                            TextField("相机 IP 或主机名", text: $model.lanAddress).textInputAutocapitalization(.never).autocorrectionDisabled().padding(12).background(TetherTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
                            Button("保存 LAN 配置") { model.configureLAN() }.buttonStyle(TetherButtonStyle(prominent: true))
                            Text("本构建只保存配置，不发起未验证的 LAN 控制会话。").font(.caption).foregroundStyle(TetherTheme.muted)
                        }
                    }
                    PanelCard(title: "当前会话") {
                        StatusPill(text: model.sessionTitle, isDemo: model.isDemo, isActive: model.snapshot.connection.isRealConnection)
                        if model.snapshot.connection.isRealConnection {
                            Button("读取相机身份") { Task { await model.readIdentity() } }.buttonStyle(TetherButtonStyle()).disabled(model.busy)
                        }
                        if model.isConnected { Button("断开连接") { Task { await model.disconnect() } }.buttonStyle(TetherButtonStyle()).disabled(model.busy) }
                    }
                    Button { Task { await model.enterDemo() } } label: {
                        HStack { VStack(alignment: .leading, spacing: 5) { Text("探索模拟工作台").font(.headline); Text("本地测试信号与演示状态，不连接真实相机").font(.caption).foregroundStyle(TetherTheme.muted) }; Spacer(); Image(systemName: "arrow.right") }
                            .padding(18).background(TetherTheme.panel, in: RoundedRectangle(cornerRadius: 18))
                    }.disabled(model.busy || model.scanning)
                }.frame(maxWidth: 620).padding(24).frame(maxWidth: .infinity)
            }.background(TetherTheme.background).navigationTitle("连接 GH7")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { model.showConnection = false } } }
        }.preferredColorScheme(.dark)
    }
}
