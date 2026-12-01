import Foundation

/// Deterministic UI exercise mode. It never owns or calls a camera transport.
public actor DemoGH7CameraService: GH7CameraService {
    public static let device = CameraDeviceDescriptor(id: "demo-gh7", name: "GH7 模拟预览", transport: .demo)
    private var current = CameraSnapshot(features: GH7FeatureCatalog.foundationFeatures())
    private var assets: [CameraPhotoAsset] = []
    private let now: @Sendable () -> Date
    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }
    public func state() -> CameraConnectionState { current.connection }
    public func snapshot() -> CameraSnapshot { current }
    public func photoAssets() -> [CameraPhotoAsset] { assets }
    public func discover() -> [CameraDeviceDescriptor] { [Self.device] }
    public func connect(to device: CameraDeviceDescriptor) throws -> CameraSnapshot {
        guard device.id == Self.device.id, device.transport == .demo else {
            throw GH7CameraError.unsupported("模拟服务只接受模拟设备，不能代表真实 GH7 连接。")
        }
        current = CameraSnapshot(connection: .demo, observedAt: now(),
            parameters: [
                .iso: CameraParameterValue(rawValue: 800, displayValue: "800", isSimulated: true),
                .shutter: CameraParameterValue(rawValue: 50, displayValue: "1/50", isSimulated: true),
                .aperture: CameraParameterValue(rawValue: 28, displayValue: "f/2.8", isSimulated: true),
                .whiteBalance: CameraParameterValue(rawValue: 5600, displayValue: "5600 K", isSimulated: true)
            ], recording: .stopped, liveView: .demo, features: GH7Feature.allCases.map {
                FeatureAvailability($0, implementation: .demo, canUse: $0 != .nativeFocusPositions,
                    detail: "仅模拟交互；没有真实相机、命令、镜头运动或照片来源。")
            }, message: "模拟预览：所有参数与画面均为应用生成，不代表 GH7 数据。")
        return current
    }
    public func disconnect() {
        current = CameraSnapshot(features: GH7FeatureCatalog.foundationFeatures())
    }
    public func readDeviceInfo() throws -> CameraDeviceInfo {
        throw GH7CameraError.unsupported("模拟模式没有真实 DeviceInfo；请使用 USB 连接后主动读取。")
    }
    public func refreshSnapshot() throws -> CameraSnapshot {
        try requireDemo(); current.observedAt = now(); return current
    }
    public func perform(_ action: CameraAction) throws -> CameraSnapshot {
        try requireDemo()
        switch action {
        case .startRecording: current.recording = .recording; current.message = "模拟录制已开始；没有向相机发送命令。"
        case .stopRecording: current.recording = .stopped; current.message = "模拟录制已停止。"
        case .startLiveView: current.liveView = .demo
        case .stopLiveView: current.liveView = .stopped
        case .setParameter(let parameter, let value):
            guard value > 0 else { throw GH7CameraError.malformed("模拟参数值需大于 0。") }
            let display: String
            switch parameter {
            case .iso: display = String(value)
            case .shutter: display = "1/\(value)"
            case .aperture: display = String(format: "f/%.1f", Double(value) / 10)
            case .whiteBalance: display = "\(value) K"
            }
            current.parameters[parameter] = CameraParameterValue(rawValue: value, displayValue: display, isSimulated: true)
            current.message = "已更新模拟\(parameter.title)。模拟数值编码不用于真实 GH7。"
        case .focus(let direction): current.message = "模拟手动对焦：\(direction)。没有驱动真实镜头。"
        case .autofocus: current.message = "模拟自动对焦完成。"
        case .openMenu: current.message = "模拟菜单已展开；真实机身菜单通道尚未验收。"
        case .closeMenu: current.message = "模拟菜单已关闭。"
        case .capturePhoto:
            let index = assets.count + 1
            assets.insert(CameraPhotoAsset(id: "demo-photo-\(index)",
                filename: String(format: "SIMULATED_%04d.png", index), date: now(), isSimulated: true), at: 0)
            current.message = "已生成模拟照片条目；由界面生成测试图后才能保存，未下载真实相机照片。"
        }
        current.observedAt = now(); return current
    }
    public func fetchLiveViewFrame() throws -> LiveViewFrame {
        try requireDemo()
        guard current.liveView == .demo else { throw GH7CameraError.unsupported("模拟预览已停止。") }
        return LiveViewFrame(imageData: Data(), encoding: .simulated, receivedAt: now())
    }
    /// UI must call only after it has successfully written/exported its generated simulation image.
    public func markDemoAssetSaved(id: String) throws {
        try requireDemo()
        guard let index = assets.firstIndex(where: { $0.id == id }) else {
            throw GH7CameraError.unsupported("未找到模拟照片。")
        }
        let asset = assets[index]
        assets[index] = CameraPhotoAsset(id: asset.id, filename: asset.filename, date: asset.date,
                                        isSimulated: true, isSavedLocally: true)
    }
    private func requireDemo() throws {
        guard current.connection == .demo else { throw GH7CameraError.disconnected }
    }
}
