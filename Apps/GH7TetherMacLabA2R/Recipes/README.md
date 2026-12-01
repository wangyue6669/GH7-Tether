# M3 / M4 配方格式与实验模板

2026-11-26 · 离线设计。本目录文件全部是**过期、UNAPPROVED 模板**；它们不是硬件授权，
不能通过编辑模板状态来冒充批准。每次实机实验必须由总策划单独签署短时效批准文件，
并通过固定 host、DC-GH7/1.8/完整 serial、一次性 nonce 与签名门禁。

## 实验范围

E1 有意没有配方文件。E1 是 M2-B/M2-C 历史对照组，必须使用未修改的既有
`LabHardwareRunner.run(...)` 四命令路径执行。若把 E1 也迁入新配方系统，失败后无法分辨
差异来自相机状态还是 runner 实现。M3 配方用于 E2–E6，M4 配方沿用 E4 的冷启动和尾段清理顺序。

## 顶层字段

| 字段 | 含义 |
|---|---|
| `id` | 本次批准的 UUID；硬件路径作为持久一次性 nonce 消费 |
| `status` | 实机必须且只能是 `HUMAN_APPROVED`；目录模板均不是该值 |
| `plan` | `mac-m3-` 或 `mac-m4-` 前缀 |
| `experiment` | M3 的 `E2` 至 `E6`，或 M4 的 `M4-字母数字`，如 `M4-C1` |
| `expectedHostID` / `expectedModel` / `expectedFirmware` / `expectedSerial` | 固定 Mac 与相机身份 |
| `authorizationNote` | 人工批准说明；模板为占位文本 |
| `expiresAt` | 短时效截止时间；硬件批准只允许未来 300 秒内 |
| `totalSubmissionSeconds` | transport 普通新提交调度上限，当前模板为 30 秒；清理命令与 ICC close 不受该上限锁死 |
| `maxOrdinaryExchanges` | 普通步骤预算；清理尾段不计入 |
| `timeWindowMs` | 配方普通步骤时间窗；清理尾段不计入 |
| `stopOnFirstFrame` | 为 true 时在首张可解析 JPEG 后进入清理。为 false 时继续普通步骤，为每张成功解码的 JPEG 保存对应的 `request-N-declared-image.jpg`，首帧另存 `declared-image.jpg` |
| `steps` | 有序步骤数组 |

## 步骤字段

| 字段 | 含义 |
|---|---|
| `opcodeHex` | 不带 `0x` 的十六进制 opcode，例如 `9412` |
| `parameters` | PTP 参数数组，JSON 十进制数； wire 编码为 little-endian u32 |
| `outPayloadHex` | OUT data payload 的 hex；空字符串表示无 payload |
| `delayBeforeMs` | 从锚点传输完成单调时间戳到本步骤提交的目标间隔；证据落盘耗时会被扣除，不额外计入 |
| `expectedResponseCodeHexes` | 可接受响应码集合，hex 字符串 |
| `failurePolicy` | `abort`、`skip` 或 `stop-and-cleanup` |
| `cleanupStep` | 是否属于末尾连续清理段 |

约束：

- `0x1002` 额外容忍 `0x201E SessionAlreadyOpen`；这是小米 round3 的热启动事实，
  不代表其他 opcode 可容忍非期望响应。
- `skip` 记录失败后继续普通序列；`abort` 与 `stop-and-cleanup` 都停止后续普通步骤。
  因清理不可剥夺，二者物理路径都必须进入清理尾段；区别是 `abort` 在结果中标记
  `aborted=true`，表示非正常终止。
- `0x9102` 的 16 字节响应容器和尾部 `01 00 01 00` 由原共享 `PTPResponse.parse` 保留；
  不会因为是 16B 而失败。
- `0x9705` 模板不得携带 OUT payload；小米证据中的配置值位于 PTP 参数字段。
- 清理步骤必须构成末尾连续段，且至少包含 `9412(0x0D000011)` 与 `9705(0x800500F1)`。
  Mac 的第三步清理由 ICC `closeSession` 执行，不是配方 PTP 步骤。
- 传输层按 `cleanupStep` 区分前置防御与尾段清理，两类步骤各自扣减配额。M4 尾段固定为依次一次 Stop 和一次 F1，所有厂商命令均在新的 DeviceInfo 身份确认后放行。
- M4 普通提交最多 45 秒、64 次请求，配方时间窗最多 30,000 ms。OUT 数据以原始 TLV 交给 ICC，证据文件另加 PTP Type=2 数据头。

## 当前模板语义

| 文件 | 序列摘要 | 目的 |
|---|---|---|
| `E2.json` | `1001 → 9412 Start → 426ms → 9706 → cleanup` | 只测小米实测时序，零新增 opcode |
| `E3.json` | `1001 → 防御停流对 → 9412 Start → 基线时序 → 9706 → cleanup` | 只测防御停流对 |
| `E4.json` | E3 前部 + `9102(0x00010001)` | 测厂商初始化与停流对组合 |
| `E5.json` | E4 + 正式 `9705(0x800500F0)` | 测监视器配置组合 |
| `E6.json` | `1002/1001/1004/9102 → 防御对 → 正式起流对 → 426ms → 9706 → cleanup` | 小米顺序骨架精简版，不复制 55+ 参数读 |
| `M4-R1-readonly-probe.json` | 首帧后读取参数、机身状态及参数能力 | 只读探针 |
| `M4-C1-menu-open-close.json` | 菜单开关，保留开前、开启时及关闭后的画面 | 菜单控制验收 |
| `M4-C2-focus-drive.json` | 慢速近焦、停驱动，保留前后 MFBar 与画面 | 对焦控制验收 |

E6 显式包含 `1002(1)` 以验证热启动 `0x201E` 容忍。Mac ICC 在底层已经打开会话，
所以该命令在真实路径上预期是状态探针而非新的逻辑会话。

## 清理预算不变量

普通步骤受 `maxOrdinaryExchanges` 与 `timeWindowMs` 限制；预算耗尽后：

1. 后续普通步骤跳过并记录 `recipe.stepSkipped` / `recipe.budgetExhausted`；
2. 尾部 `9412 Stop`、`9705 F1` 仍执行；
3. transport 最后执行 ICC close；
4. 证据记录每条 cleanup request/response 与 terminal 状态。

该不变量由 `RecipeSystemTests.testBudgetExhaustionRejectsOrdinaryButCleanupCompletes`
离线证明。任何改动若破坏该测试，不得用于实机。
