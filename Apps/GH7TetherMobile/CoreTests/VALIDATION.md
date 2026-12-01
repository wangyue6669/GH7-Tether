# Foundation 核心验收

2026-10-13：新的独立 `GH7TetherCore` 包构建成功，最终执行 **23 项 XCTest，0 失败**。Swift 6.4 工具链，Swift 5 语言模式；ARM64 macOS 本地运行 Foundation 测试。未连接相机，未启动任何 USB／LAN 真实通信。

测试覆盖：ISO wire fixture；参数长度；所有响应截断；generic transport 严格 TID；框架 callback 本地请求 ID 严格关联与 raw response ID 差异保留；错误 callback 请求 ID 拒绝；TLV 超长与未知 tag；DeviceInfo 全截断；Live View metadata offset／size及 UNKNOWN 编码；重叠、underflow及残缺图像；无自动 PTP 的连接；默认 vendor gate；标准能力表缺项由明确机型／固件验收记录补充，固件不匹配拒绝；并发 busy；断开后过期响应；协议成功不伪造真实录像状态；非幂等写失败不重放；模拟／真实区别；本地模拟照片保存语义；LAN 未实现状态。

实际命令（工作区根目录）：

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/gh7-tether-clang-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/gh7-tether-swift-module-cache \
swift test --package-path Apps/GH7TetherMobile \
  --scratch-path /private/tmp/gh7-tether-core-build \
  --cache-path /private/tmp/gh7-tether-core-cache --disable-sandbox
```

第一次未配置模块缓存时，编译器尝试访问不可写用户缓存导致构建失败。将模块缓存指向临时目录后构建和测试全部通过，无需更改用户权限。SwiftPM 提示用户级 configuration/security 缓存不可写而被禁用；不影响这次测试。

结果仅证明离线核心编码、解析和状态机行为。不能据此证明 GH7 在 iOS 17+ 可枚举、厂商命令被接受、JPEG 正常解码、持续 Live View 达标或照片传输完整。
