# GH7 Tether Mac Lab

Mac-first 独立开发入口；最终产品仍是完整iPhone/iPad GH7 Tether。本目录不替换移动工程或旧Probe。

当前可用：Swift Package共享原Core、离线原包回放、ImageIO真实像素解码、原生图像窗口、默认不连接的macOS App、受限首帧硬件runner及完整证据导出。**M2-B 已通过真实 GH7 USB 首帧验证；独立60秒预览已离线实现，未授权/未实测；5分钟及三次启停待后续。**

## 目录

- `Package.swift`：本地依赖 `../GH7TetherMobile` 的 `GH7TetherCore`，不复制/修改其源文件。
- `Sources/GH7MacLabKit`：macOS ICC适配、白名单/nonce/签名门禁、证据、解码与预览。
- `Sources/GH7MacLabCLI`：纯离线CLI，无硬件运行命令。
- `App/MacLabApp.swift`、`GH7TetherMacLab.xcodeproj`：原生macOS应用。
- `Plans/MAC_BASELINE_UNAPPROVED.json`：已过期且未批准的示例，不能执行硬件。
- `Tests/GH7MacLabKitTests`：模拟数据安全边界/像素解码测试。

## 纯离线构建与运行

从仓库根目录执行；不需要相机、手机、签名安装或真实授权：

```sh
swift build --package-path Apps/GH7TetherMacLab --scratch-path /private/tmp/gh7-maclab-build --disable-sandbox
swift test --package-path Apps/GH7TetherMacLab --scratch-path /private/tmp/gh7-maclab-build --disable-sandbox
/private/tmp/gh7-maclab-build/debug/gh7-mac-lab --replay RAW_9706.bin NEW_OUTPUT_DIR
/private/tmp/gh7-maclab-build/debug/gh7-mac-lab --offline-ui-smoke NEW_OUTPUT_DIR
```

回放正长度有效JPEG会打开 `OFFLINE REPLAY — NOT LIVE GH7` 窗口；308B/零图像只报告metadataOnly并导出诊断。合成渲染明确标为SYNTHETIC，不能作为相机验收。`--validate-plan`只验证文件，不构造传输。

构建独立原生App：

```sh
xcodebuild -project Apps/GH7TetherMacLab/GH7TetherMacLab.xcodeproj -scheme GH7TetherMacLab -configuration Debug -destination 'platform=macOS' -derivedDataPath /private/tmp/GH7MacLabFinalPreflight build
```

产物：`/private/tmp/GH7MacLabFinalPreflight/Build/Products/Debug/GH7TetherMacLab.app`。默认启动只显示未连接界面，无浏览器/相机会话。启动原厂或运行此App硬件入口仍需独立批准。

`project.yml`现为完整配置权威来源，可通过 `Tools/build-offline.sh` 重复生成**这个独立Mac工程**、编译和离线回归。不能用它覆盖其他工程。

## 2026-10-16权限离线验收

实际App签名已包含Sandbox、USB、Photos Library及用户选中文件读写能力；Hardened Runtime真实flags为0x10002。Photos能力依据Apple框架文档保留且已获用户批准，不等于已取得系统Photos TCC授权；代码未调用Photos库API。当前没有NSPhotoLibraryUsageDescription，也不再错误要求该键才能进行USB诊断。

签名App启动自检 `--offline-app-audit` 已通过：真实签名门禁通过、未批准方案被拒、ICC适配器实例0、硬件请求0、原生窗口及合成像素渲染成功。本参数只做离线自检，结束后正常退出；结果写自身沙盒临时目录并在stdout打印路径。

Xcode MCP原故障已定位到IDE能力编辑断言崩溃；当前聊天旧通道尚未重建，构建不依赖它。新的诊断客户端还遇到Xcode逐客户端确认，不能把工具等待确认当成Photos TCC。完整诊断、最终产物与原厂对照方案：[本轮最终离线验收](../../Docs/GH7_TETHER_MAC_PREFLIGHT_2026-10-16/PREFLIGHT_DELIVERY.md)。

## 后续受控硬件

原单帧方案 `mac-baseline-single-frame-v1`：固定Mac硬件ID、DC-GH7/1.8/完整serial、≤5分钟有效批准、持久一次性nonce、30秒新提交预算。唯一1001→普通9412 Start→名义200ms→唯一9706→最多一次普通Stop→正常ICC关闭；无9102、9705、质量/保存目标SET、未知Opcode、重开或reset。必须按文档重新批准，不沿用任何手机授权。

新增独立方案 `mac-m2b-bounded-first-frame-v1`：身份、签名及一次性nonce门槛相同，复用未修改共享Core的最多8次/3秒观察、初始200ms、Busy/NoImagePayload后至少100ms、400ms提交余量。收到首张有效JPEG立即停止；无其他新增Opcode。旧方案仍严格限制唯一一次9706，CLI仍不能运行硬件。

2026-10-16 M2-B 单会话已执行：1001确认DC-GH7/1.8/完整serial；普通Start→**第一次9706即收到162248B、图像161940B、960×544完整像素解码**→普通Stop→ICC关闭，均2001。操作者确认当前场景及灰片Log外观。显示的是已捕获静态单帧，未做LUT、未进行连续监看。批准UUID已消费；不能再次运行该批准文件。[M2-B完整证据](../../Docs/GH7_TETHER_M2_B_2026-10-16/M2_B_MAC_LAB_REPORT.md)。

逻辑timeout不会释放真实SDK lease；未排空只能保留隔离并等待回调，不能并发Stop/close。30秒是新提交调度上限，真实在途回调和清理可能超过；不能靠杀进程保证相机安全关闭。下轮若连接失败，保存错误而非自动扩大初始化。

Mac-first历史交付：[Mac-first交付报告](../../Docs/GH7_TETHER_MAC_FIRST_2026-10-16/MAC_FIRST_DELIVERY.md)。

## M2-C/D离线准备

M2-B实际执行App、源码及原始证据已归档；Git工作区状态不是独立M2-B提交，不要用reset回退。[基线/308B逐字段对照](../../Docs/GH7_TETHER_M2_CD_PREP_2026-10-16/BASELINE_AND_PREFIX.md)。

M2-C拟由操作者人工正常关机/开机、原厂不运行，再用原单帧方案重复实际四条命令。本轮没有执行该实验。已有两种首帧方案、配方和严格解析器保持不变。

连续入口只接受另行批准的 `mac-m2d-preview60-v1`：固定身份、短TTL/单次nonce、冷启动参照摘要，最多60秒新Get提交、最高10Hz/600次，第一帧8次/3秒，后续软失败10次/2秒上限，最后回调排空预算与Stop/close分别记录。UI一个待显示槽、一个当前帧；停止按钮/正常关窗/Quit会等待在途物理请求，隔离未解除不可正常退出。CLI仍没有硬件模式。

模板均为过期UNAPPROVED，不能改模板状态来冒充下一轮授权。M2-D只有M2-C成功且用户另行批准后才可执行；本轮只用合成数据验证流程。原始JPEG/像素摘要、每请求时序/事件、统计分布、前台可见draw及CPU/physical footprint导出已准备，不添加LUT。

[离线交付与回退](../../Docs/GH7_TETHER_M2_CD_PREP_2026-10-16/DELIVERY.md) · [M2-C计划](../../Docs/GH7_TETHER_M2_CD_PREP_2026-10-16/plans/M2C_COLD_START_PLAN.md) · [M2-D计划](../../Docs/GH7_TETHER_M2_CD_PREP_2026-10-16/plans/M2D_PREVIEW60_PLAN.md)。

## M2-C2原厂状态对照准备

M2-C已实际冷启动失败：同一M2B App/四条命令，但唯一Get为2001/308B/图像0B。原因仍未确定，不能据M2B一次成功直接进入60秒实机阶段。

独立 `mac-m2c2-aa2bc-single-frame-v1` 仅供未来逐段批准的A/A2/C：保持旧四条配方和Core解析器，每次唯一Get；新增SDK ACK后229ms目标、[229,259]ms提交窗口、固定组/主机开机ID/App SHA及前驱证据。A2方案核验后额外空闲30秒，C须本组原厂B动态成功和已释放记录、完整A2→A来源链。没有自动组执行或原厂启动器。

原厂B可能修改配置，其内部PTP数不能由正常GUI硬性限制；需单独审批一次有界正常流程。模板未批准/过期，未创建有效硬件令牌。只读CLI `--host-marker`用于记录统一主机时钟，不访问ICC。原M2B实际App、源码与所有证据保留。

[C2交付、B/C比较、原厂副作用、A/A2/B/C方案及决策树](../../Docs/GH7_TETHER_M2_C2_2026-10-16/DELIVERY.md)。本轮纯离线，未执行任何GH7实验。

## M3 配方 runner（2026-11-26）

新增 `Recipes/` 过期模板、`RecipePlan`、`RecipeRunner` 与 `RecipeCommandGate`。
它们只服务 E2-E6；E1 仍必须使用上方未修改的基线四命令路径，以保留严格对照组。
SwiftPM CLI 新增的是纯离线 `--simulate-recipe RECIPE.json ROUND3_EXTRACTED OUTPUT_NEW_DIR`，
不会创建 ICC、浏览器或相机通道。实机入口是独立 `.app` 内的
`LabHardwareRunner.runRecipe(...)`，仍要求单独短时效批准、固定身份、签名和一次性 nonce。

配方格式、清理预算不变量与仿真纪律见 [Recipes/README.md](Recipes/README.md)。
