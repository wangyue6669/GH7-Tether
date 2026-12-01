# GH7 Focus Transition Demo

独立的 macOS SwiftUI 实验台。当前构建为 Apple Silicon，最低运行版本为 macOS 14。

## 现场测量

1. 打开 [GH7FocusTransitionDemo.app](<dist/build.unfyf4/GH7FocusTransitionDemo.app>)。用 USB 接 GH7 并选择 PC(Tether) 或 LUMIX Flow，再点「连接 GH7」。如果要测试录像中表现，请在机身上控制录像。
2. 用机械对焦环或四个微调按钮分别取得前景、背景和第三个焦点。等标尺数值稳定后，点「设 A」「设 B」「设 C」。标尺按本次连接已观察到的最小和最大刻度绘制。
3. 选择慢速脉冲、中速慢档连续或快速逼近后慢档刹车，设置脉冲间隔和容差，再点箭头观察。急停按钮、空格和 Esc 都会停止当前操作。关闭窗口会先请求对焦 STOP，再退出取景和会话。
4. 「A ↔ B 往返 3 次测试」先到 A，再测六个单程。统计使用 STOP 已确认且到点的单程，偏差等于实际落位减目标。每次拉焦的时间戳、起点、目标、落位、偏差、耗时和采样轨迹追加到 `/private/tmp/GH7TetherMacControl/focus-demo/session.ndjson`。

## 构建与检查

运行 `./build-and-sign.sh` 重新构建，脚本输出签名包的绝对路径。默认使用本机 ad hoc 签名，可通过环境变量 `GH7_SIGN_IDENTITY` 指定钥匙串中的签名身份。当前签名通过 `codesign --verify --deep --strict`，并核对了 Hardened Runtime、`com.apple.security.app-sandbox` 和 `com.apple.security.device.usb`。

在 Codex 文件系统沙箱内，SwiftPM 的嵌套 manifest 沙箱无法启动。本次在 Demo 内指定模块缓存，以如下命令运行 native 测试，全部 13 项通过。签名应用的 App Sandbox 独立核验。

```sh
mkdir -p .build/module-cache
CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" \
swift test --build-system native --disable-sandbox \
  --cache-path "$PWD/.build/cache" --manifest-cache local
```

### 真机观测

签名包已打开。当前 GH7 的 LUMIX Flow（`0x2384`）会话已显示实时取景并返回 `focusBar=0`。该次会话中，镜头驱动和 STOP 均被相机以 `0x201D` 拒绝。交付版处理了这种拒绝后的停流断开。若有已确认或回包未明的镜头驱动，则仍要求确认 STOP 才继续停流。实机闭环落位、往返误差和录像中可用性待用接受镜头驱动的机身状态验证。PC(Tether) 闭环待真机验证。

### 三个受保护文件

| 文件 | SHA-256（前后均匹配） |
| --- | --- |
| GH7ICCControlTransport.swift | `778d159fb8afc71b39fb0c41cd1a612ab8aae330a88674e1c27fb5afd68f6675` |
| USBPTPTransport.swift | `512bb1e9db69df8e6629abc0df603da0d289f144dd27fd3ae2a8ff1f75cb711b` |
| LiveViewFrame.swift | `4ddb351bbcc022ded1114f539f17d78bbb7d1d7f6863143389b5c46974bb1f33` |

### Docs 完整性

开工前与交付前对 123,682 个普通文件逐一计算 SHA-256，并纳入 25,731 个目录路径与 19 个符号链接及其目标。两份清单逐字节一致。清单共同的 SHA-256 是 `25eecc6e326c8faab458db81b8b170e843e8643247bd41ef491969ac690cdf71`。
