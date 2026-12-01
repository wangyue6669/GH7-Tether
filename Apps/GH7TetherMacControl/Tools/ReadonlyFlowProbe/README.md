# GH7ReadOnlyFlowProbe v2

独立 macOS 诊断工具，用于核对 GH7 在 LUMIX Flow 和 PC(Tether) 下的只读命令回执。已签名的轻量 App 包供 ImageCaptureCore 识别签名与相机用途声明。构建使用本地 Swift Package 依赖。

## 构建及离线演练

```sh
swift test --build-system native --disable-sandbox --scratch-path /private/tmp/gh7-flow-v2-tests
./build-and-sign.sh
```

脚本最后一行给出已签名的可执行文件路径。将该路径填入下例。

```sh
"/private/tmp/gh7-flow-build.XXXXXX/GH7ReadOnlyFlowProbe.app/Contents/MacOS/GH7ReadOnlyFlowProbe" --dry-run --profile extended
```

`extended` 是默认配置。`baseline` 保留原有 DeviceInfo、12 次 LiveView 取帧、兼容性和存储枚举流程。两种配置的离线演练均验证命令计划，四项硬件活动计数均应为零。

## 回执与中止

- 扩展配置依次涵盖视频流、图库、配置和 LUT、厂商参数表及标准 PTP 查询。视频流组记录出流与停流两个上下文。对象元数据查询限首个非空卡槽的前三个句柄，优先卡 1。
- 扩展请求串行发送，间隔至少 120 ms。同组连续三次超时或因在途回调未提交时，停止该组并检查回调排空。每个参数变体保留独立回执。
- JSON 和 Markdown 按操作码列出确认成功、需要上下文、明确不支持或超时／错误。载荷摘要保留前 64 字节，超过 64 字节的载荷另记 SHA-256。
- 硬件访问由显式 `--probe` 触发。探针只选择唯一的 Panasonic USB 相机，并在 DeviceInfo 确认 GH7 后发送厂商命令。预览生命周期沿用会话开启、取景启停和安全收尾顺序。探索命令均受无出站载荷的精确白名单约束。
- `Ctrl+C` 请求停止新探测并按 Stop、Monitor Off、厂商关闭、ICC 关闭的顺序收尾。收尾未获确认时返回退出码 1。

报告写入 `/private/tmp/GH7TetherMacControl/flow-probe/` 下的新目录。可使用 `--output-dir` 选择该根目录下的子目录。输出文件为 `flow-probe.json` 和 `flow-probe-report.md`，采用独占创建。
