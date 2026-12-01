# 当前配置已完成；MCP崩溃路径避免重放

2026-10-16最终离线验收已补齐新Mac Lab配置并核验实际产物。此文件保留原名称便于旧链接定位，不再表示权限待配置。

权威来源为project.yml与生成的Config/Info.plist、Config/GH7TetherMacLab.entitlements；只有此独立Mac项目可重新生成。Tools/build-offline.sh只生成/构建/离线测试，不运行相机。

已审阅能力：App Sandbox、USB、用户选中文件读写、Apple ImageCaptureCore文档列出的Photos Library entitlement（已获用户单独批准）。不调用Photos库API，不声明其TCC已授权。NSCameraUsageDescription记录外接相机用途；NSPhotoLibraryUsageDescription按当前无直接Photos API的范围省略，不再作为门禁前提。

实际Runtime起初在ad-hoc产物中未启用，现通过显式--options runtime和关闭Debug dylib trampoline得到0x10002(adhoc,runtime)，签名App自检通过；没有降低SIP/Gatekeeper或改签原厂。

Xcode27 beta的AddEntitlementAction曾在IDE沙盒能力编辑路径断言退出。不要反复重放同一工具动作来试错。现有Codex注册未改；本对话旧通道仍closed时使用已验证的声明式构建，不让它阻断工程。外部Agent开关已确认ON，Mac项目已打开；新诊断客户端的访问确认不是Photos TCC，未扩大授权。

所有真实GH7测试仍需另外批准，新plan/nonce/固定设备身份有效后才能运行；本次只有离线自检，适配器实例0/相机请求0。详见Docs/GH7_TETHER_MAC_PREFLIGHT_2026-10-16/PREFLIGHT_DELIVERY.md。
