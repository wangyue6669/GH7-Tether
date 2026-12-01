# GH7FlowPlaybackProbe v3.3

独立 macOS 命令行工具，使用 ImageCaptureCore 验证 GH7 LUMIX Flow 的影片回放。在厂商指令前核对唯一 Panasonic USB 相机、Flow PID 0x2384 与 GH7 DeviceInfo。

## 构建与离线验收

    swift test --build-system native --disable-sandbox --scratch-path /private/tmp/gh7-playback-v3-tests
    ./build-and-sign.sh

构建脚本打印签名可执行文件的绝对路径。执行该文件的 --dry-run 可校验白名单及报告输出，四项硬件活动计数均为零。

## 验证入口

- **--verify-flow-playback** 在厂商会话打开后启用 FlowState，收尾时关闭。默认查询已有片段。可用元数据包含句柄、文件名及 Clip ID 后，工具才发送 Flow 播放控制，采集 JPEG 与音频，测试暂停、继续及回到开头。
- **--verify-flow-playback --allow-test-record [--record-seconds 秒数]** 额外允许启动测试录像，默认录制 2.5 秒。工具会尝试确认停录，并从本轮 PTP 事件优先选用 0xC217 句柄。若本轮新片段缺少有效事件或元数据，报告保留诊断回执。
- **--verify-flow-playback --clip-handle 0x…** 直接读取指定句柄。可同时传入 --clip-name 与 --clip-id，让 PlayStart 使用命令行字段，并保留一次指定句柄查询回执。片段直测与测试录像是独立入口。
- **--stage2** 保留标准回放入口的十轮对照采样。
- **--after-rec [秒数]** 与 **--passive-play [秒数]** 保留由机身操作触发的观察模式。

Ctrl+C 停止新查询。若已提交测试录像或 Flow 播放请求，收尾会等待在途回调并尝试确认停录、停播及关闭厂商和 ICC 会话。

使用 --output-dir 可指定 /private/tmp/GH7TetherMacControl/flow-playback-probe/ 下的新目录。报告记录命令、PTP 事件、原始信息样本、JPEG 尺寸、PTS 原始 hex、接收帧率和音频头。12 字节 PTS 当前取末尾 8 字节；录制信息未定型的尾部字段同时保留原始 hex 供核对。WAV 保持原声道数，支持 16、24、32 位 LPCM 和转换后的 16 位 μ-law。24-in-32 容器会解包为打包 24-bit PCM。PTS 差值按 45 kHz 换算为毫秒。各包的采样率、声道数和源位深须一致才能拼接为一个 WAV。
