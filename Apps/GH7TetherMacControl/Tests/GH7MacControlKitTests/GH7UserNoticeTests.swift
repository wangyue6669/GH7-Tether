import GH7TetherCore
import XCTest
@testable import GH7MacControlKit

final class GH7UserNoticeTests: XCTestCase {
    func testCameraFailuresKeepActionableTextWithoutWireDetails() {
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.responseCode(0x2019)), "相机正忙，请稍后再试。")
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.responseCode(0x201d)), "当前拍摄模式下无法调整这项设置。")
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.responseCode(0x2002)), GH7UserNotice.unavailable)
        XCTAssertEqual(GH7UserNotice.camera(GH7CameraError.timeout), "连接已超时，请重新连接相机。")
        for detail in ["清理命令未获确认", "PTP 序号", "TLV 句柄", "Flow 请求不符合白名单", "能力表", "环回地址"] {
            XCTAssertEqual(GH7UserNotice.plain(detail), GH7UserNotice.unavailable)
        }
        XCTAssertEqual(GH7UserNotice.plain("相机拒绝带声回放操作（0x2002）。", fallback: GH7UserNotice.playbackUnavailable),
                       GH7UserNotice.playbackUnavailable)
    }
}
