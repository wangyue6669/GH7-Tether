import GH7TetherCore
import XCTest
@testable import GH7MacControlKit

final class GH7UserNoticeTests: XCTestCase {
    func testCameraFailuresKeepActionableTextWithoutWireDetails() {
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.responseCode(0x2019)), "相机正忙，请稍后再试。")
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.responseCode(0x201d)), "当前拍摄模式下无法调整这项设置。")
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.responseCode(0x2002)), GH7UserNotice.unavailable)
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.timeout), "连接已超时，请重新连接相机。")
        for detail in ["PTP 事务", "TLV 句柄", "能力表", "环回地址"] {
            XCTAssertEqual(GH7UserNotice.plain(detail), GH7UserNotice.unavailable)
        }
        XCTAssertEqual(GH7UserNotice.plain("相机拒绝了操作（响应码 0x2019）。"), "相机正忙，请稍后再试。")
        XCTAssertEqual(GH7UserNotice.plain("相机拒绝了操作（响应码 0x201D）。"), "当前拍摄模式下无法调整这项设置。")
        XCTAssertEqual(GH7UserNotice.plain("相机拒绝带声回放操作（0x2002）。", fallback: GH7UserNotice.playbackUnavailable),
                       "当前无法完成该操作，请检查相机状态。")
    }

    func testLegacyTechnicalMessagesGiveActionableAdvice() {
        let examples = [
            ("清理命令未获确认：会话已关闭", "相机已断开，请检查数据线后重新连接。"),
            ("PTP 序号耗尽。", "连接已超时，请重新连接相机。"),
            ("Flow 请求不符合白名单", "当前回放操作不可用，请重试。"),
            ("无法安全提交 Flow 收尾命令", "当前回放操作不可用，请重试。"),
            ("Flow 片段句柄与查询不符", "回放列表读取异常，请重新进入媒体页。"),
            ("当前相机能力表未提供该图传档位", "相机当前模式不支持这个档位，请先刷新参数。"),
            ("当前能力表不允许该档位", "相机当前模式不支持这个档位，请先刷新参数。"),
            ("未取得可解码的首帧", "暂未收到相机画面，请确认相机未停留在菜单或回放界面。"),
            ("仅接受本机环回地址", "仅支持本机地址（如 127.0.0.1）")
        ]
        for (legacy, expected) in examples {
            XCTAssertEqual(GH7UserNotice.plain(legacy), expected, legacy)
        }
    }
}
