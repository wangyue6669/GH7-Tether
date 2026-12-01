import Foundation

public enum CameraTransportKind: String, CaseIterable, Sendable, Codable {
    case usb, lan, demo
}

public struct CameraDeviceDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let transport: CameraTransportKind
    public let serialNumber: String?
    public let canAcceptPTPCommands: Bool

    public init(id: String, name: String, transport: CameraTransportKind,
                serialNumber: String? = nil, canAcceptPTPCommands: Bool = false) {
        self.id = id; self.name = name; self.transport = transport
        self.serialNumber = serialNumber; self.canAcceptPTPCommands = canAcceptPTPCommands
    }
}

public enum CameraConnectionState: Equatable, Sendable {
    case disconnected
    case discovering
    case connecting(CameraDeviceDescriptor)
    /// Framework session open. Identity and per-feature acceptance require separate verification.
    case connected(CameraDeviceDescriptor)
    case demo
    case unsupported(String)

    public var isRealConnection: Bool {
        if case .connected = self { return true }; return false
    }
    public var label: String {
        switch self {
        case .disconnected: return "未连接"
        case .discovering: return "正在发现设备"
        case .connecting: return "正在建立会话"
        case .connected: return "USB 会话已连接"
        case .demo: return "模拟预览"
        case .unsupported(let reason): return reason
        }
    }
}

public enum GH7Feature: String, CaseIterable, Identifiable, Sendable, Codable {
    case deviceInfo, liveView, exposure, whiteBalance, recording, autofocus, manualFocus
    case zoom, touchAF, cameraMenu, capturePhoto, browsePhotos, transferPhotos, monitoring, nativeFocusPositions
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .deviceInfo: return "连接与设备信息"
        case .liveView: return "实时取景"
        case .exposure: return "ISO · 快门 · 光圈"
        case .whiteBalance: return "白平衡"
        case .recording: return "视频录制"
        case .autofocus: return "自动对焦"
        case .manualFocus: return "手动对焦"
        case .zoom: return "镜头变焦"
        case .touchAF: return "触摸对焦"
        case .cameraMenu: return "机身菜单"
        case .capturePhoto: return "照片拍摄"
        case .browsePhotos: return "照片浏览"
        case .transferPhotos: return "传输与保存"
        case .monitoring: return "全屏监看与辅助"
        case .nativeFocusPositions: return "原生预设焦点（后续）"
        }
    }
}

public enum FeatureImplementation: String, Sendable, Codable {
    case implemented, staticUnverified, partial, missing, demo
    public var label: String {
        switch self {
        case .implemented: return "基础实现 · 待实机验收"
        case .staticUnverified: return "协议静态还原 · 未实机验证"
        case .partial: return "部分还原 · 尚未实现"
        case .missing: return "尚未实现"
        case .demo: return "模拟预览"
        }
    }
}

public struct FeatureAvailability: Identifiable, Equatable, Sendable {
    public let feature: GH7Feature
    public let implementation: FeatureImplementation
    public let canUse: Bool
    public let detail: String
    public var id: GH7Feature { feature }
    public init(_ feature: GH7Feature, implementation: FeatureImplementation,
                canUse: Bool = false, detail: String) {
        self.feature = feature; self.implementation = implementation
        self.canUse = canUse; self.detail = detail
    }
}

public enum CameraParameter: String, CaseIterable, Identifiable, Sendable, Codable {
    case iso, shutter, aperture, whiteBalance
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .iso: return "ISO"
        case .shutter: return "快门"
        case .aperture: return "光圈"
        case .whiteBalance: return "白平衡"
        }
    }
}

public struct CameraParameterValue: Equatable, Sendable {
    public let rawValue: UInt32?
    public let displayValue: String
    public let isSimulated: Bool
    public init(rawValue: UInt32? = nil, displayValue: String, isSimulated: Bool = false) {
        self.rawValue = rawValue; self.displayValue = displayValue; self.isSimulated = isSimulated
    }
}

public enum CameraRecordingState: String, Sendable { case unknown, stopped, recording }
public enum CameraLiveViewState: String, Sendable { case unavailable, starting, frameCaptured, streaming, stopping, stopped, failed, demo }
public enum FocusDrive: UInt16, CaseIterable, Sendable {
    case stop = 0, farFast = 1, farSlow = 2, nearSlow = 3, nearFast = 4
}
public enum CameraAction: Equatable, Sendable {
    case startLiveView, stopLiveView, startRecording, stopRecording
    case setParameter(CameraParameter, rawValue: UInt32)
    case focus(FocusDrive), autofocus
    case openMenu, closeMenu
    case capturePhoto
}

public struct CameraPhotoAsset: Identifiable, Equatable, Sendable {
    public let id: String
    public let filename: String
    public let date: Date
    public let isSimulated: Bool
    public let isSavedLocally: Bool
    public init(id: String, filename: String, date: Date, isSimulated: Bool, isSavedLocally: Bool = false) {
        self.id = id; self.filename = filename; self.date = date
        self.isSimulated = isSimulated; self.isSavedLocally = isSavedLocally
    }
}

public struct CameraSnapshot: Equatable, Sendable {
    public var connection: CameraConnectionState
    public var observedAt: Date?
    public var deviceInfo: CameraDeviceInfo?
    public var parameters: [CameraParameter: CameraParameterValue]
    public var recording: CameraRecordingState
    public var liveView: CameraLiveViewState
    public var focusBarRawValue: UInt16?
    public var lastPTPExchange: PTPExchangeObservation?
    public var features: [FeatureAvailability]
    public var message: String
    public var isSimulated: Bool { connection == .demo }

    public init(connection: CameraConnectionState = .disconnected, observedAt: Date? = nil,
                deviceInfo: CameraDeviceInfo? = nil,
                parameters: [CameraParameter: CameraParameterValue] = [:],
                recording: CameraRecordingState = .unknown,
                liveView: CameraLiveViewState = .unavailable,
                focusBarRawValue: UInt16? = nil, lastPTPExchange: PTPExchangeObservation? = nil,
                features: [FeatureAvailability] = [],
                message: String = "连接 GH7 后读取相机状态；当前没有真实相机数据。") {
        self.connection = connection; self.observedAt = observedAt; self.deviceInfo = deviceInfo
        self.parameters = parameters; self.recording = recording; self.liveView = liveView
        self.focusBarRawValue = focusBarRawValue; self.lastPTPExchange = lastPTPExchange
        self.features = features; self.message = message
    }
}

public struct CameraDeviceInfo: Equatable, Sendable {
    public let standardVersion: UInt16
    public let vendorExtensionID: UInt32
    public let vendorExtensionVersion: UInt16
    public let vendorExtensionDescription: String
    public let functionalMode: UInt16
    public let operationsSupported: [UInt16]
    public let eventsSupported: [UInt16]
    public let propertiesSupported: [UInt16]
    public let captureFormats: [UInt16]
    public let imageFormats: [UInt16]
    public let manufacturer: String
    public let model: String
    public let deviceVersion: String
    public let serialNumber: String
    public var isGH7: Bool {
        ["DC-GH7", "GH7"].contains(model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }
    public var redactedSerialNumber: String {
        let trimmed = serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "UNKNOWN" }
        return trimmed.count <= 4 ? "***" : "***" + String(trimmed.suffix(4))
    }
}

public enum GH7CameraError: Error, Equatable, Sendable, LocalizedError {
    case disconnected, busy, cancelled, timeout, drainTimeout, unsupported(String), unverified(String)
    case malformed(String), transactionMismatch(expected: UInt32, received: UInt32)
    case responseCode(UInt16), transport(String)
    public var errorDescription: String? {
        switch self {
        case .disconnected: return "请先连接相机。"
        case .busy: return "上一条命令尚未完成；不会自动重发。"
        case .cancelled: return "会话已变化，丢弃过期结果。"
        case .timeout: return "请求等待超时；实际在途请求仍需释放，不会自动重发。"
        case .drainTimeout: return "实际在途请求尚未释放；没有并发发送停止或关闭操作。"
        case .unsupported(let reason), .unverified(let reason), .malformed(let reason), .transport(let reason): return reason
        case .transactionMismatch(let expected, let received): return "PTP 事务不匹配：预期 \(expected)，收到 \(received)。"
        case .responseCode(let code): return String(format: "PTP 响应 0x%04X", code)
        }
    }
}

public protocol GH7CameraService: Sendable {
    func state() async -> CameraConnectionState
    func snapshot() async -> CameraSnapshot
    func discover() async throws -> [CameraDeviceDescriptor]
    func connect(to device: CameraDeviceDescriptor) async throws -> CameraSnapshot
    func disconnect() async
    func readDeviceInfo() async throws -> CameraDeviceInfo
    func refreshSnapshot() async throws -> CameraSnapshot
    func perform(_ action: CameraAction) async throws -> CameraSnapshot
    func fetchLiveViewFrame() async throws -> LiveViewFrame
    func photoAssets() async -> [CameraPhotoAsset]
}
