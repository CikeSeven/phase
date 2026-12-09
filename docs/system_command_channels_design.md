# Android 系统命令通道与虚拟屏设计

更新：2026-12-09｜平台：Android

本文记录相月 Android 原生宿主机命令通道（`android_shell`）与独立虚拟屏控制（`shizuku_display` / `root_display`）的现行契约。Ubuntu 工作区 `shell` 与文件系统见 [Ubuntu 工作区、文件系统与进程桥](./ubuntu_session_filesystem_design.md)，权限规则见 [调用级工具权限](./tool_permission_rules_design.md)。

## 1. 通道分层与授权模型

相月将 Android 宿主机能力与 Ubuntu 工作区解耦，各自声明能力与授权，不在失败后静默跨通道重试：

| 通道 / 工具 | 底层能力 | 权限档默认值 | 适用场景 |
|---|---|---|---|
| `android_shell`（App / Shizuku / Root） | `/system/bin/sh -c`（[pigeons/command_api.dart](../pigeons/command_api.dart)、`AndroidShellHost.kt`） | 审批：ask；放行：allow | 操作 Android 系统、应用管理或宿主机路径 |
| `shizuku_display` / `root_display` | 独立 VirtualDisplay + ImageReader + UiAutomation 临时节点（[pigeons/execution_api.dart](../pigeons/execution_api.dart)、`shizuku/`） | 审批：ask（可按本轮应用操作批准）；放行：allow | 在不抢占主屏且无需开启应用无障碍服务的前提下操控 Android 应用 |
| 主屏无障碍工具 | AccessibilityService（`accessibility/`） | 审批：ask（`list_apps` 为 allow）；放行：allow | 主屏控件树检查、窗口截图与手势操作 |

### 1.1 特权开关与快照语义

- `CommandChannelSettings` 维护 `shizuku` 与 `root` 两个显式开关（均默认关闭）。App 通道始终可用；**Root 与 Shizuku 特权模式互斥**——开启 Root 后自动优先使用 Root 通道，不再同时激活 Shizuku 特权通道。
- 开启前须现场核对服务运行状态、系统授权与实际 UID；失去授权仍允许关闭开关，不因授权可用而自动开启。
- 运行创建时将激活的 `CommandChannelSnapshot`（通道、实际 UID 与契约修订）固定至 `RunConfiguration.commandChannels`。后续启用新通道不扩大已有运行；运行中关闭开关、系统撤权、UID 变更或服务死亡立即停止对应运行。

## 2. `android_shell` 宿主机命令通道

入口：[android_shell_tool.dart](../lib/features/commands/android_shell_tool.dart)、[command_channels_controller.dart](../lib/features/commands/command_channels_controller.dart)、`android/.../commands/`。

- **参数**：`android_shell(command, cwd?, timeout?)`，超时上限 300 秒；若会话手动选择了手机存储目录（`/storage/...`）作为默认目录，则自动同步为 `defaultCwd`。
- **与 Ubuntu 互通**：与内置 Ubuntu 交换文件使用 `$PHASE_SHARED` 或已挂载的手机共享存储目录（同路径直通）；Ubuntu 开发任务仍使用 `shell`，Android 系统任务使用 `android_shell`。
- **执行与取消**：原生侧通过受管监督进程执行并捕获双路输出，取消传递至底层进程组并回收后代；遵循两档会话权限与显式工具规则（显式“每次确认”或“禁止执行”在放行模式下仍生效）。

## 3. 独立虚拟屏视觉闭环（`shizuku_display` / `root_display`）

入口：[shizuku_display_tool.dart](../lib/features/execution/shizuku_display_tool.dart)、`android/.../shizuku/`（`ShizukuDeviceService.kt`、`RootDisplayConnection.kt`、`ShizukuDeviceHost.kt`、`DisplayTextConnection.kt`、`DisplayTextInput.kt`）。

### 3.1 工具范围与动作集

- 仅当对应特权通道（Root 或 Shizuku）已启用、已授权且模型支持工具与图片能力时开放 `root_display` 或 `shizuku_display`（二者不并存，共享完全相同的 7 个动作和权限策略键 `app_operations`）。
- 固定动作集：`launch`、`capture`、`tap`、`swipe`、`key`、`text`、`close`；应用发现复用宿主的 `list_apps`。不接受任意命令、文件路径或外部 `displayId`；主屏无障碍工具保持独立，不自动回退主屏。
- 不设应用黑白名单，第三方与系统应用统一受系统授权、实际目标核对与敏感输入检查约束。

### 3.2 显示屏、目标核对与截图令牌

- **专属显示屏**：首次 `launch` 创建本次运行专属的 720×1280、320 dpi `VirtualDisplay`，要求系统支持独立焦点与禁止抢占主屏焦点标志（缺失则明确失败）。应用启动通过显示屏 Context 的一次性不可变 `PendingIntent` 指定 `launchDisplayId`，不申请安全显示能力，不绕过受保护内容限制。
- **任务级包名核对**：输入前与截图前后均核对该 `displayId` 实际前台任务包名，无法读取或目标不符时拒绝派发。
- **截图令牌**：`tap` / `swipe` / `key` / `text` 必须引用本运行最近一次成功返回的 `screenshotId`；派发后令牌立即失效，取得新截图后再签发下一令牌。坐标使用返回图片的像素坐标。
- **截图回填**：`ImageReader` 生成限长 PNG 经单次 PFD 传回宿主，Dart 复用 4 MiB 上限、尺寸校验、附件登记与图片回填；超时不生成黑图冒充观察，动作已派发但观察失败时保留动作结果并附错误说明，不自动重发。
- **资源回收**：锁屏、系统撤权、服务死亡、用户停止、`close` 或运行结束释放本次 `VirtualDisplay`、`ImageReader` 与 FD；宿主 Binder 死亡由服务端自动收尾，重启不恢复旧显示屏或重放动作。

### 3.3 Unicode 节点文字输入

入口：`DisplayTextConnection.kt`、`DisplayTextInput.kt`。

- Android 14+ 在已授权的特权服务端按单次调用临时建立仅访问节点的 UiAutomation 连接（保留其他无障碍服务，不切换系统输入法、不用剪贴板、不把文本映射为硬件按键）。
- 仅在本次运行专属 `displayId` 中定位目标应用的已聚焦可编辑节点，每次写入前复核显示屏、包名、焦点、可编辑性、内容与选区；单次输入上限 500 UTF-16 单元，参与编辑字段上限 16384 单元。
- 使用 `ACTION_SET_TEXT` 写入中文、Emoji 等完整 Unicode，必要时配合 `ACTION_SET_SELECTION` 维护光标与选区，写入后有界回读核验一致性（节点原文不写入应用日志）。已标记密码或验证码特征的输入框拒绝自动写入。
- 无论成功、失败或取消均立即释放临时节点与连接（创建连接超时 3 秒），不常驻后台输入服务。

### 3.4 零拷贝实时预览与悬浮虚拟屏窗口

入口：[pigeons/virtual_display_api.dart](../pigeons/virtual_display_api.dart)、[virtual_display_preview_controller.dart](../lib/features/execution/virtual_display_preview_controller.dart)、[workbench_virtual_display_view.dart](../lib/features/browser/workbench/workbench_virtual_display_view.dart)、`android/.../display/`（`VirtualDisplayPreviewController.kt`、`FloatingVirtualDisplayOverlay.kt`、`VirtualDisplayPreviewPolicy.kt`）。

- **跨进程零拷贝硬件管线**：App 侧在工作台通过 Flutter `TextureRegistry.SurfaceProducer`（`Texture` widget）、在悬浮窗通过原生 `TextureView` 创建硬件 `Surface`，经 `IDeviceUserService.attachPreviewSurface` 直接挂载为 `VirtualDisplay.surface`，由 SurfaceFlinger 零拷贝直推帧缓冲；模型调用 `capture` 时仅在事件回调取帧的 1 帧窗口短暂切换捕获 Surface，取帧后先于 PNG 编码立即切回实时预览 Surface。
- **唯一消费端与不可见零能耗**：`VirtualDisplayPreviewPolicy.resolveSurfaceTarget` 仲裁唯一消费目标（`NONE` / `WORKBENCH` / `FLOATING`）；工作台抽屉收起、切换非虚拟屏标签、应用切后台或悬浮窗最小化为结扣/贴边小签时，立即将 `VirtualDisplay.surface` 切回单缓冲保活 `idleReader.surface`，避免不可见期间的纹理合成与帧唤醒开销。
- **工作台与悬浮窗无缝互转**：工作台「虚拟屏」标签支持跟随相月运行中虚拟屏（叠加实时操作落点与轨迹、锁止误触）或在空闲时一键启动独立互动虚拟屏，并可一键转为系统级悬浮虚拟屏窗口（支持拖动、边缘吸附小签、收起结扣、三档/自由缩放与异步 `oneway` 触控按键注入）或随时收回工作台。
