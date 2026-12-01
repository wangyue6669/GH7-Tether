# GH7 Tether Mobile 控制核心

本目录为新的原生 iPhone／iPad Tether 应用提供独立 Foundation 核心，目标是完整拍摄工作台。未引用既有 GH7FocusRemote 或 LumixCore 工程，没有复制 LUMIX 专有二进制、资源或反编译源文件。

当前实现是可编译基础层，并非已完成真机 Tether。新 App 尚未实机验收；旧 Probe 已有 USB／DeviceInfo／取景请求 API 完成的用户硬件日志，但可显示首帧与连续预览尚未完成。默认配置只允许框架会话与用户主动触发的标准 `GetDeviceInfo`。连接时不自动发送 PTP、厂商初始化或拍摄控制命令。

## 通用业务边界

- `GH7CameraService` 统一连接、状态、参数、取景、拍摄动作和照片条目。UI 不依赖 USB 或 LAN 数据包。
- `PTPTransport` 提供发现、框架会话、一次 PTP 请求和关闭钩子。iOS ImageCaptureCore 适配器在 App 目录单独实现。
- `TransportGH7CameraService` 实现显式断开／发现／连接／会话已开／不支持状态；真实参数均为可选值，未观测时不填示例值。
- `DemoGH7CameraService` 独立模拟服务，不持有任何 transport。所有模拟参数、照片条目与取景都有模拟标记。照片条目只有在 UI 实际写入生成测试图成功后才标记本地保存。
- `LANPTPCandidateTransport` 是正式候选入口，当前明确返回尚未实现，不发起任何网络请求。没有猜测端口、认证或 PTP/IP 包结构。

## 已实现的离线协议模块

| 模块 | 已实现范围 | 仍未完成 |
|---|---|---|
| 标准 PTP | LE 12+4N 命令；响应与事件严格长度、类型、对齐；generic wire TID 验证／ICC callback 请求关联分开；DeviceInfo 数据集 | 新 App 的 GH7 USB 枚举、真实数据集兼容性 |
| 厂商 TLV | 安全 tag／length／value 解析；保留未知 tag；拒绝截断、超长、重复目标 tag | 能力表完整业务语义 |
| 曝光 | ISO／快门 u32、光圈 u16 的 0x9402／0x9403 读写字节构造；raw 值读取 | UI 数值映射、范围、Auto、机身模式约束 |
| 白平衡 | 0x02000050 读、0x02000051 u16 读写 | 枚举、Kelvin扩展、机身能力与实时反馈 |
| 录像 | 0x940c 开始与停止构造，已记录 Mac 调用者停止参数为 1 | GH7 接受性；状态 enum／elapsed 单位；完成事件 |
| 状态读取 | 0x9414 status／elapsed 查询配方及 raw TLV 解码 | 不把 raw enum 自动翻译为 recording／stopped |
| 对焦／菜单 | 方向型 MF drive 与菜单开／关 TLV 构造 | 自动对焦、触摸坐标映射、镜头物理行为 |
| 单张拍摄 | 0x9404／0x03000011 候选构造 | 完成事件、照片浏览／真实文件下载保存 |
| Live View | 0x9706；metadata tag 0x17000001 在记录+0x0c 读取图像偏移，tag 0x17000002 同偏移读取 declared size，图像长度为 size−12 | 真机实际编码、连续拉取节奏、绘制／掉帧、全部辅助字段 |

Live View 编码只根据实际 bytes 的 JPEG SOI `ff d8` 判定为 JPEG 候选。UIImage 解码、尺寸与完整帧可用性需上层再次验证。其他格式保留 `unknown`，不将数据误报为已支持取景。相比旧库的长度裁剪，基础层严格拒绝残缺图像，以免把截断帧当成正常帧。

保存证据来自 `Docs/LUMIX_TETHER_REA_2026-10-13/GH7_PTP_PROTOCOL_MAP.md`、`GH7_FOCUS_POS_EVIDENCE.md` 及本轮 `protocol-expansion` 新伪代码。代码按字段说明独立实现，不逐行移植反编译结果。

## 真实控制的验收门槛

`GH7ValidatedPolicy` 必须由实机验收记录构建，当前 App 使用空策略。非标准命令要求同时满足：实际身份为 GH7；型号与固件匹配验收记录；该功能已在策略中验证；DeviceInfo 报告该操作，或验收记录显式列出 `acceptedVendorOpcodes`；写参数额外要求 raw 值在已验证范围内。停止录像还要求明确接受的 selector。标准能力表缺项本身不等于私有操作不支持，仍不可用于授权未知命令扫描。

TID 在每个框架会话中递增，一次意图只产生一次传输调用。generic transport 默认要求原始响应 wire TID 与请求一致。ImageCaptureCore 适配器使用显式 `.frameworkCallback(requestTransactionID:)`：适配器先检查设备及其捕获的 session epoch，核心再验证本地请求 ID 及自身 session generation；原始响应 TID 保留在 `snapshot.lastPTPExchange.rawResponseTransactionID`，不会当作已确认的总线对应关系。没有编码任何固定加一规律。旧用户硬件日志已记录 callback 对应请求而 raw response ID 不同，系统是否重映射仍 UNKNOWN；见 `Docs/GH7_TETHER_PRODUCT_2026-10-13/EXISTING_HARDWARE_EVIDENCE.md`。

actor 内显式 busy 门控避免 async 重入导致并发发送；关闭会话期间禁止重新打开；断开先提升 session generation，晚到响应全部丢弃。不自动重试读写、重放非幂等操作、发送未知 opcode 或 USB reset。

返回 `0x2001` 仅代表协议成功响应。真实 recording／focus／Live View 状态不根据按钮意图更新。只有收到并验证真实帧后可将取景标记为 streaming。真实录像状态与拍摄完成等待后续实机事件／状态协议接入。

## 独立测试

在此目录运行 Foundation 单元测试，不连接真实相机，不构建现有工程：

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/gh7-tether-clang-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/gh7-tether-swift-module-cache \
swift test --package-path Apps/GH7TetherMobile \
  --scratch-path /private/tmp/gh7-tether-core-build \
  --cache-path /private/tmp/gh7-tether-core-cache --disable-sandbox
```

命令从工作区根目录执行。覆盖 byte fixture、所有截断长度、TLV溢出、TID不一致、取景偏移重叠／size underflow、默认 vendor 控制不分派、无 PTP 自动连接、并发命令 busy、断开后过期结果、模拟／真实隔离，以及模拟照片保存状态。
