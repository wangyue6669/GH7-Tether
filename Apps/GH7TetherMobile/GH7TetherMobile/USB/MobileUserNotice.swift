import Foundation
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

enum MobileUserNotice {
    static let unavailable = "当前无法完成该操作，请检查相机状态。"
    static func rejected(_ code: UInt16) -> String {
        switch code {
        case 0x2019: return "相机正忙，请稍后再试。"
        case 0x201D: return "当前拍摄模式下无法调整这项设置。"
        default: return unavailable
        }
    }
    static func plain(_ message: String, fallback: String = unavailable) -> String {
        let lower = message.lowercased()
        if lower.contains("0x2019") { return rejected(0x2019) }
        if lower.contains("0x201d") { return rejected(0x201d) }
        if ["ptp", "tlv", "icc", "0x", "白名单", "能力表", "句柄", "清理命令", "clip id"].contains(where: lower.contains) {
            return fallback
        }
        return message
    }
    static func camera(_ error: Error, fallback: String = unavailable) -> String {
        switch error as? GH7CameraError {
        case .responseCode(let code): return rejected(code)
        case .busy: return rejected(0x2019)
        case .disconnected: return "相机已断开，请检查数据线后重新连接。"
        case .timeout, .transactionMismatch: return "连接已超时，请重新连接相机。"
        case .drainTimeout: return "正在完成相机操作，请稍候再试。"
        case .unsupported(let text), .unverified(let text): return plain(text, fallback: fallback)
        default: return fallback
        }
    }
}
