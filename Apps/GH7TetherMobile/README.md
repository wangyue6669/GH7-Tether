# GH7 Tether Mobile

独立 Swift / SwiftUI iPhone与iPad App基础工程，目标是GH7完整Tether使用体验。现阶段完成导航、连接与取景工作台、控制模块、照片库、本地辅助和独立模拟服务；真实GH7连续取景与拍摄业务尚未完成验收。

**它不依赖Mac Helper，也没有链接或复制LUMIX Tether/Qt专有程序、源码或界面资源。** 现有GH7FocusRemote、Sources/LumixCore、旧Tests及根Package.swift保持不变。

## 打开与运行

打开 [GH7TetherMobile.xcodeproj](GH7TetherMobile.xcodeproj)，选择共享Scheme `GH7TetherMobile` 和iPhone/iPad模拟器后Run。部署目标iOS17+、设备族1/2，bundle ID为`com.seven.gh7tether.mobile`。

默认启动为未连接，参数—、录制未知。点击“进入模拟预览”即可体验本地工作台、参数切换、REC/STOP、AF/MF、模拟菜单、生成模拟照片及保存原创PNG。模拟不会持有或调用真实USB/LAN传输。launch argument `--demo`仅作为模拟器/界面验收快捷入口。

在iPhone中点击“展开拍摄控制”；iPad宽窗口直接显示侧边控制面板。照片页可预览模拟条目，点击保存后生成带“SIMULATED / NOT A CAMERA PHOTOGRAPH”标记的PNG，保存在App的`Demo Captures`目录，可用系统文件共享和ShareLink导出。真实相机照片列表/传输未接入时保持空。

真机安装需在新工程选择自己的开发团队签名。本轮只生成unsigned device产物，没有安装到真实手机或相机验收。勿将模拟器画面或离线测试当成GH7图像/控制完成证据。

## 当前真实路径

连接页包含真实ImageCaptureCore USB授权、GH7候选发现、选择和公开session开启/关闭、断线清理，以及用户主动标准DeviceInfo读取；模拟器明确返回“不能验收USB”。iOS不可用的序列号属性没有照搬，序列号来自后续标准DeviceInfo。

厂商读写、取景、录像、镜头、菜单和拍照均需要对应型号/固件验收记录。默认policy为空，不会为UI展示自动发送未知/未验证请求，也没有绕过验证开关。原始参数单位、录制枚举、取景初始化、质量和完整照片流程在相应任务中继续实现。

GH7有线LAN是官方支持的正式候选；本构建可以保存网络配置，但LAN transport不会伪装已连接或发出未验证请求。它与USB共用相机业务服务，不创建另一套UI。

## 工程组织

- `GH7TetherMobile/UI`：原生自适应工作台、控制/连接、照片/状态与会话模型。
- `GH7TetherMobile/Core`：统一GH7CameraService，PTP编码/解析、取景提取、状态、验证policy与独立Demo；同时由独立Foundation包编译。
- `GH7TetherMobile/Platform`：ImageCaptureCore、授权、框架回调、超时和epoch隔离。
- `CoreTests`：23项离线测试及[验收](CoreTests/VALIDATION.md)。
- `Scripts/generate_project.py`：从新App目录的Swift文件重建独立Xcode工程；不会修改旧工程。

## 构建与测试

从工作区根目录：

```sh
xcodebuild -project Apps/GH7TetherMobile/GH7TetherMobile.xcodeproj \
  -scheme GH7TetherMobile -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /private/tmp/GH7TetherMobile-Build CODE_SIGNING_ALLOWED=NO build

xcodebuild -project Apps/GH7TetherMobile/GH7TetherMobile.xcodeproj \
  -scheme GH7TetherMobile -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath /private/tmp/GH7TetherMobile-Device CODE_SIGNING_ALLOWED=NO build

CLANG_MODULE_CACHE_PATH=/private/tmp/gh7-tether-clang-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/gh7-tether-swift-module-cache \
swift test --package-path Apps/GH7TetherMobile \
  --scratch-path /private/tmp/gh7-tether-core-build \
  --cache-path /private/tmp/gh7-tether-core-cache --disable-sandbox
```

Core的generic transport保持wireTID严格检查；ImageCaptureCore使用不可变请求/设备/epoch的callback归属，保留rawresponseTID，不推断+1。已知vendor支持不会仅因标准OperationsSupported缺项被拒绝，但仍必须有明确机型/固件feature/operation验收记录。

## 当前产品路线

[产品路线](../../Docs/GH7_TETHER_PRODUCT_2026-10-13/PRODUCT_ROADMAP.md)、[手机/平板架构](../../Docs/GH7_TETHER_PRODUCT_2026-10-13/MOBILE_ARCHITECTURE.md)、[完整功能矩阵](../../Docs/GH7_TETHER_PRODUCT_2026-10-13/MAC_FEATURE_MATRIX.md)、[USB/LAN](../../Docs/GH7_TETHER_PRODUCT_2026-10-13/TRANSPORT_FEASIBILITY.md)、[构建验收](../../Docs/GH7_TETHER_PRODUCT_2026-10-13/BUILD_VALIDATION.md)。

下一产品瓶颈是可显示的真实首帧、稳定连续预览、参数能力与录像状态闭环；不会再把USB枚举本身当作最终产品。POS是后续候选。

## M1 实时取景准备（2026-10-13）

真实 USB 取景通过现有拍摄控制面板中的“验证真实首帧 / 连续预览”进入。仅用户勾选并记录本次授权后，才执行固定单帧路径；连续60秒需真实首帧解码、同会话人工现场辨认及新的明确授权。默认不发9102；不发9415，不扫描Opcode/tag，不重试状态改变命令。退后台终止实验，前台不重启。

尚无本轮新App实机首帧。模拟器与合成JPEG只验证代码，不能作为 GH7 画面证据。M1计划、解析结构、离线验证和基线边界见工作区 `Docs/GH7_TETHER_M1_2026-10-13/`。

离线解码工具（不访问相机）：

```sh
Scripts/offline_liveview.sh --self-test /private/tmp/gh7-decoder-check
Scripts/offline_liveview.sh /absolute/path/to/9706.bin /private/tmp/gh7-raw-check
```
