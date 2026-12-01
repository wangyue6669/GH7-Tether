import Foundation
import Security
public enum SigningPreflight {
    public static let required = ["com.apple.security.app-sandbox", "com.apple.security.device.usb",
        "com.apple.security.personal-information.photos-library", "com.apple.security.files.user-selected.read-write"]
    public static func require(entitlements: [String: Any], runtime: Bool) throws {
        let missing = required.filter { entitlements[$0] as? Bool != true }
        guard runtime, missing.isEmpty else { throw LabError.rejected("硬件入口已锁定：缺少已审阅签名能力 \(missing.joined(separator:", ")) 或Hardened Runtime。未创建相机浏览器。") }
    }
    public static func validateOwnExecutable() throws {
        guard let cameraText = Bundle.main.object(forInfoDictionaryKey:"NSCameraUsageDescription") as? String, !cameraText.isEmpty else {
            throw LabError.rejected("外接相机用途说明尚未配置，硬件入口不运行。")
        }
        guard let url = Bundle.main.executableURL else { throw LabError.rejected("缺少签名程序路径。") }
        var code: SecStaticCode?; var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue:kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any] else { throw LabError.rejected("无法只读核验自身签名，硬件入口不运行。") }
        let rights = values[kSecCodeInfoEntitlementsDict as String] as? [String:Any] ?? [:]
        let flags = (values[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        try require(entitlements:rights, runtime: flags & 0x10000 != 0)
    }
}
