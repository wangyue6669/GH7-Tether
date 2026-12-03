import Foundation
import GH7TetherCore

public enum GH7UserNotice {
    public static let disconnected = "相机已断开，请检查数据线后重新连接。"
    public static let unavailable = "当前无法完成该操作，请检查相机状态。"
    public static let unavailableQuality = "相机当前模式不支持这个档位，请先刷新参数。"
    public static let playbackUnavailable = "当前回放操作不可用，请重试。"
    public static let missingPreview = "暂未收到相机画面，请确认相机未停留在菜单或回放界面。"
    static let connectionTimeout = "连接已超时，请重新连接相机。"
    static let playbackListUnavailable = "回放列表读取异常，请重新进入媒体页。"

    public static func rejected(_ code: UInt16) -> String {
        switch code {
        case 0x2019: return "相机正忙，请稍后再试。"
        case 0x201D: return "当前拍摄模式下无法调整这项设置。"
        default: return unavailable
        }
    }

    public static func camera(_ error: Error, fallback: String = unavailable) -> String {
        if let mediaError = error as? GH7CardStreamingError { return mediaError.localizedDescription }
        switch error as? GH7CameraError {
        case .responseCode(let code): return rejected(code)
        case .busy: return rejected(0x2019)
        case .disconnected: return disconnected
        case .timeout, .transactionMismatch: return connectionTimeout
        case .drainTimeout: return "正在完成相机操作，请稍候再试。"
        case .cancelled: return "连接状态已变化，请重试。"
        case .unverified(let reason), .unsupported(let reason): return plain(reason, fallback: fallback)
        case .malformed, .transport, nil: return fallback
        }
    }

    /// Older wireless peers and the shared playback engine can still supply technical text.
    public static func plain(_ message: String, fallback: String = unavailable) -> String {
        let text = message.lowercased()
        if text.contains("0x2019") { return rejected(0x2019) }
        if text.contains("0x201d") { return rejected(0x201d) }
        if text.contains("0x") && (text.contains("响应") || text.contains("拒绝")) { return unavailable }
        if text.contains("清理命令未获确认") { return disconnected }
        if text.contains("ptp 序号耗尽") { return connectionTimeout }
        if text.contains("flow 请求不符合白名单") || text.contains("无法安全提交 flow 收尾命令") {
            return playbackUnavailable
        }
        if text.contains("flow 片段句柄与查询不符") { return playbackListUnavailable }
        if text.contains("能力表") && text.contains("档位") { return unavailableQuality }
        if text.contains("未取得可解码的首帧") { return missingPreview }
        if text.contains("仅接受本机环回地址") { return "仅支持本机地址（如 127.0.0.1）" }
        let technical = ["0x", "ptp", "tlv", "icc", "句柄", "白名单", "能力表", "收尾命令", "清理命令",
                         "环回地址", "clip id", "握手", "handshake", "字节", "回读"]
        return technical.contains(where: text.contains) ? fallback : message
    }
}
