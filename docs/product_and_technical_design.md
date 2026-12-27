# 相月（Phase）产品与技术设计

更新：2026-12-09｜数据基线：Drift `schemaVersion = 22`｜平台：Android

相月是 Android 多模型聊天与设备执行 Agent 应用，工程名 `phase`，应用 ID `app.xiangyue.phase`。用户自带模型服务，整体采用三层分工：

- **Flutter / Dart 应用层**：巧月界面、Riverpod 3 状态、Agent 循环、工具编排与 Drift 加密持久化。
- **Rust 原生核心（`native/phase_core` → `libphase_core.so`）**：通过 `flutter_rust_bridge`（`phase-ffi`）向 Dart 提供统一高性能原语：
  - `phase-doc`：Markdown 块/行内解析、代码语法高亮、Diff 解析、Mermaid/图表 IR 与 SVG 净化（`RustPhaseDocEngine`）；
  - `phase-net`：基于 Android 平台 `X509TrustManagerExtensions`（JNI 桥接 + 离线 stapled OCSP 校验）与 `rustls` 的统一 HTTP/TLS 传输、连接池、代理/对冲与四协议 SSE 流式解析管线、思考标签提取与用量归一化（`PhaseNetClient`）；
  - `phase-tools`：本地工作区搜索（`grep` / `find`）、流式 `tar.gz` 解压（Ubuntu rootfs）、PDF/DOCX 文档抽取、行级 Diff 与分词器原语（`PhaseToolsClient`）。
- **Android 原生宿主（Kotlin / C，`pigeons/` + `android/`）**：无障碍与虚拟屏设备执行、Android Shell（App / Shizuku / Root）通道、内嵌 WebView 浏览器桥接、PRoot / Root chroot 进程监督与交互式 PTY 终端（`libphase_pty.so`），以及 Android SAF `PhaseWorkspaceDocumentsProvider`。

本文记录产品边界、现行实现入口、核心契约，以及剩余待建项与发行前验收清单。专题契约分别见：

- [Agent 与扩展设计](./agent_extensions_design.md)（MCP、Skills、Linux 依赖、子代理及未来扩展规划）
- [上下文管理、Token 用量与缓存统计](./context_management_and_usage_design.md)
- [Ubuntu 工作区、文件系统与进程桥](./ubuntu_session_filesystem_design.md)
- [Android 系统命令通道与虚拟屏](./system_command_channels_design.md)
- [调用级工具权限](./tool_permission_rules_design.md)
- [后台命令任务](./background_tasks.md)
- [项目模式与共享工作区](./projects.md)
- [网页搜索与读取](./web_search.md)

工程规则见 [AGENTS.md](../AGENTS.md)，界面规范见 [DESIGN.md](../DESIGN.md)，专题硬性约束见 [工具卡片规范](./rules/tool_cards.md) 与 [动效规范](./rules/motion.md)。

---

# 第一部分 产品设计

## 1. 产品方向与架构决策

| 事项 | 决策 |
|---|---|
| 主循环 | 单一 Dart `AgentLoop`：模型响应 → 结构化工具 → 结果回填 → 下一轮；`delegate_task` 复用同一引擎支持独立上下文子代理 |
| 模型接入 | 四协议 `AiProvider`（OpenAI Completions / Responses、Anthropic Messages、Google Generative AI），经 Rust `phase-net` 承载传输与 SSE；显式协议选择、多 Key 轮询、网关头/代理与按任务路由（`ModelRouting`） |
| 工具入口 | 文件/搜索、Shell/后台任务、浏览器、子代理、MCP、Skills、网页搜索、媒体生成、交互提问与 Android 通道统一进入 `ToolRegistry` / `ToolExecutor` |
| 扩展与 MCP | 支持 Streamable HTTP（`2025-11-25` / `2025-06-18` / `2025-03-26`）、Legacy HTTP+SSE（`2024-11-05`）、本地 stdio、OAuth 2.1（PKCE + RFC 9728/8414/7591/8707）、Resources / Prompts、直连与按需代理（`mcp_search` / `mcp_call`）、`manage_mcp` 与扁平目录 Skills（`read_skill` / `manage_skill`） |
| 重度工作区 | 按需安装 Ubuntu 24.04 ARM64（PRoot / 可选 Root 原生 chroot）与托管 Node.js LTS / `uv` / 办公依赖，支持交互式 PTY 终端（`libphase_pty.so` + `xterm2`）、远端 SSH/SFTP 工作区（TOFU 指纹校验）与 Android SAF `DocumentsProvider` |
| 右侧工作台 | 全屏多标签抽屉承载「浏览器 / 文件管理 / 终端 / 侧问」四类能力，切标签与收起抽屉保留活 PTY 进程 |
| 系统通道 | 无障碍、`shizuku_display` / `root_display` 虚拟屏与 `android_shell`（App / Shizuku / Root）各自声明能力与授权，不自动互换 |
| 平台与发行 | 仅 Android；首次发行使用 GitHub Releases，发行验收独立排期 |

内置 Linux、远端 SSH、扩展协议与 Agent 循环分别演进。普通聊天、本地文件/搜索工具、远程 MCP 与纯文本 Skill 不以 Linux 安装成功为前置条件。PRoot 提供用户态 Linux 兼容环境，不提供 Android Root 权限或强安全隔离。

## 2. 当前实现概况

路径均相对于仓库根目录（Drift `schemaVersion = 22`）：

| 已接入能力 | 主要代码入口 | 回归入口 |
|---|---|---|
| Rust 核心单二进制（Markdown 渲染、四协议传输/SSE、本地搜索/解压/文档抽取/Diff/分词） | [native/phase_core](../native/phase_core/)、[lib/core/native](../lib/core/native/) | [渲染与大上下文基准](../test/features/chat/)、[工具测试](../test/features/tools/) |
| 四协议、服务商/多 Key/代理网关、模型路由与推理参数 | [providers](../lib/providers/)、[providers_config](../lib/features/providers_config/)、[model_routing_page.dart](../lib/features/settings/model_routing_page.dart) | [协议测试](../test/providers/)、[设置与路由测试](../test/features/settings/) |
| 会话、项目、助手、全文 FTS5 搜索、同级分支切换与任意消息 Fork | [chat](../lib/features/chat/)、[projects](../lib/features/projects/)、[assistants](../lib/features/assistants/) | [聊天与分支测试](../test/features/chat/)、[FTS5 搜索](../test/data/datasources/local/conversation_search_fts_test.dart)、[项目测试](../test/features/projects/) |
| 图片、文本、PDF/DOCX 抽取与图像/视频生成工具（`generate_image` / `generate_video`） | [content](../lib/features/content/)、[image_generation](../lib/features/image_generation/)、[video_generation](../lib/features/video_generation/)、[media_generation](../lib/features/media_generation/) | [内容测试](../test/features/content/)、[生图](../test/features/image_generation/)、[生视频](../test/features/video_generation/)、[媒体设置](../test/features/media_generation/) |
| 单代理循环、子代理委派（`delegate_task`）、两档权限（审批/放行）、工具规则、`ask_question` 与中断恢复 | [tools](../lib/features/tools/)、[subagent](../lib/features/subagent/)、[chat_run_driver.dart](../lib/features/chat/runtime/chat_run_driver.dart) | [工具回归](../test/features/tools/)、[子代理测试](../test/features/subagent/) |
| MCP 完整协议（Streamable HTTP / Legacy SSE / stdio、OAuth 2.1、Resources/Prompts、代理模式、`manage_mcp`） | [mcp](../lib/features/mcp/)、[mcp_server_repository.dart](../lib/data/repositories/mcp_server_repository.dart) | [MCP 测试](../test/features/mcp/)、[M3 完整性测试](../test/features/mcp/mcp_m3_completeness_test.dart) |
| Skills 扁平目录（`/skills/<slug>/`）、本地导入、热扫描、内置 `skill-creator`、`read_skill` / `manage_skill` | [skills](../lib/features/skills/)、[skill_repository.dart](../lib/data/repositories/skill_repository.dart) | [Skills 测试](../test/features/skills/) |
| 网页搜索（11 提供方）与原文抓取（`web_search` / `web_fetch`） | [web_search](../lib/features/web_search/)、[web_search_repository.dart](../lib/data/repositories/web_search_repository.dart) | [网页工具测试](../test/features/web_search/) |
| Ubuntu 工作区（PRoot / Root chroot）、托管 Node LTS/`uv`、后台任务、PTY 终端、SSH/SFTP 与 SAF `DocumentsProvider` | [workspace](../lib/features/workspace/)、[tasks](../lib/features/tasks/)、[原生宿主](../android/app/src/main/kotlin/app/xiangyue/phase/workspace/) | [工作区/PTY/SSH 测试](../test/features/workspace/)、[后台任务测试](../test/features/tasks/)、[SAF JVM 测试](../android/app/src/test/kotlin/app/xiangyue/phase/workspace/WorkspaceDocumentsResolverTest.kt) |
| 右侧工作台（内置浏览器与 `browser` 工具 / 工作区文件管理 / 交互终端 / 独立侧问） | [browser](../lib/features/browser/)、[workbench](../lib/features/browser/workbench/) | [工作台与浏览器测试](../test/features/browser/) |
| 上下文预算、滚动压缩、用量计量与助手/全局长期记忆 | [context](../lib/features/chat/context/)、[memory](../lib/features/memory/) | [上下文与取消](../test/features/chat/context/)、[记忆测试](../test/features/memory/) |
| Android 无障碍、窗口截图/手势、`shizuku_display`/`root_display`、`android_shell` 与悬浮输入条 | [execution](../lib/features/execution/)、[commands](../lib/features/commands/)、[Android 宿主](../android/app/src/main/kotlin/app/xiangyue/phase/) | [执行测试](../test/features/execution/)、[命令通道测试](../test/features/commands/)、[JVM 测试](../android/app/src/test/kotlin/app/xiangyue/phase/) |
| 加密 Drift（v22）、结构化 Part、附件与产物归属 | [models](../lib/data/models/)、[local](../lib/data/datasources/local/)、[repositories](../lib/data/repositories/) | [数据与升级测试](../test/data/) |

## 3. 尚待建设的能力

| 批次 | 缺口 | 详细设计 |
|---|---|---|
| E7 扩展生态 | 声明式扩展包（manifest + Skills/MCP/resources）与可选受限钩子、Skill 网络导入 | [扩展设计 §10](./agent_extensions_design.md#extensions-plugins) |
| B2 数据与备份 | 口令加密全量备份与跨设备恢复（含范围预览、关联重映射与凭据隔离） | [扩展设计 §11](./agent_extensions_design.md#extensions-product) |
| B3 原生文档上传 | 按协议原生文档上传（Files API）、远程文件 ID 缓存与过期清理 | [扩展设计 §11](./agent_extensions_design.md#extensions-product) |
| R 发行与真机验收 | 四协议真实网关、真机 PTY/SSH/SAF/OAuth/虚拟屏联调、Profile 帧性能与正式签名发行 | 见本文 [第六部分 发行前验收清单](#release-checklist) |

注：计划模式（Plan Mode）已于 schema v17 移除；主动触发能力（Cron 定时任务、通知监听自动回复）暂缓且不在当前路线范围内。

## 4. 用户主线

- **聊天与侧问**：选择助手/模型 → 输入文本或附件 → 流式回答（支持巧月针脚分阶段收束与过程折叠）→ 阅读、复制、分支切换、Fork 或导出。
- **重度工作区与工作台**：通过对话或右侧工作台使用 Ubuntu / SSH 文件与终端、浏览与操控网页、查看后台任务输出，必要时经 SAF 在系统文件管理器互传文件。
- **设备执行**：提出需求 → 审批档首次应用操作确认 → 连续观察（无障碍控件 / 截图 / 虚拟屏）与执行 → 返回实际观察。
- **扩展任务**：配置 MCP 或导入/管理 Skill → 开放给助手 → 在同一工具循环内完成跨工具任务。

## 5. 权限与确认

### 5.1 授权来源

应用私有目录/SAF、主屏无障碍、`shizuku_display` / `root_display` 虚拟屏、`android_shell` 与 Ubuntu / SSH 工作区是不同的数据与执行边界，详见 [系统命令通道与虚拟屏](./system_command_channels_design.md)。通道可用、扩展在助手启用范围内、会话模式授权是相互独立的条件。

### 5.2 工具策略

`PermissionMode` 是会话持久化选择：`basic`（审批，默认）与 `fullAccess`（放行）；切换助手不改模式。助手保存 MCP 服务 ID、Skills 启用集合与记忆范围，不保存执行策略。MCP 按服务整体开放工具、资源与提示词；新发现目录进入下一运行，不扩大已有运行快照。模式提供默认 `allow / ask`，派发时再按实际动作、显式工具规则和有效临时授权判定；模式与规则固定到运行快照，最新配置只能收紧已有运行。

| 默认类别（显式规则另行判定） | 审批（`basic`） | 放行（`fullAccess`） |
|---|---|---|
| 宿主只读与低风险：时间、文件读取/列表、搜索（`grep`/`find`）、历史、Skill/记忆读取、列出应用、`task_list`/`task_output`/`task_stop`、`mcp_search`、`delegate_task`、`browser`/`manage_skill`/`manage_mcp` 只读或低风险动作 | allow | allow |
| 宿主网页搜索/读取（`web_search`/`web_fetch`）与 MCP 资源/提示词只读工具（`mcp_resource`/`mcp_prompt`） | allow | allow |
| 文件写入/编辑、`manage_skill` / `manage_mcp` 变更操作 | ask | allow |
| 命令与依赖安装（Ubuntu / SSH `shell`、`android_shell`、`install_packages`） | ask | allow |
| 控件读取、截图、打开应用、点击、滚动、输入、手势、虚拟屏（`shizuku_display`/`root_display`）、浏览器非单次审批操作 | ask（可批准一次或本轮） | allow |
| 通用 HTTP、显式记忆写入、MCP 工具调用（含 `mcp_call`）、媒体生成、未知效果工具 | ask | allow |

上表为执行默认值，执行器另行叠加显式规则。只读判断采用宿主白名单，不依赖第三方 annotations。`wait_for_user` 与 `ask_question` 默认直接开放，用于把控制权或决策交还给用户。放行模式不会自动启用扩展、绕过系统权限，也不会替代显式“每次确认”或“禁止执行”规则。

入口位于 [权限解析器](../lib/features/tools/tool_permission_policy.dart) 与「设置 → 执行与权限 → 工具规则」，详见 [调用级工具权限](./tool_permission_rules_design.md)。主屏无障碍和虚拟屏均不设应用黑白名单，已安装的第三方与系统应用统一受系统授权、会话模式、实际目标校验与敏感输入检查约束。

### 5.3 确认流程

确认绑定 `runId`、应用侧 `toolCallId`、固定参数、目标与执行通道，默认 60 秒期限。展示本次实际内容与批准范围，提供允许、拒绝、停止；关闭或返回不视为批准，也不重置期限。等待期间不占设备动作队列。

默认询问的内置应用操作（`app_operations`）与支持本轮授权的浏览器操作（`browser_operations`）可选择“仅本次”或“本轮”：本轮批准覆盖同一 `AgentRun` 连续驱动中的同类别后续操作；其他工具及显式“每次确认”规则只批准一次。执行器仅在决定成功落库后签发内存 `PermissionGrant`，绑定运行驱动、定义修订、通道及规则修订；正常结束、失败、停止、规则变化或中断恢复后失效。每次派发复检最新撤权、系统授权和实际目标，MCP 在真正发送前再次复检。实现入口为 [ToolExecutor](../lib/features/tools/tool_executor.dart)。

支付、密码、验证码交由用户手动处理；拒绝一个动作后不得换用等价工具重复同一效果。

## 6. 页面组织

聊天、助手、服务商、任务恢复、工具记录与设置体系遵循 [DESIGN.md](../DESIGN.md)。「设置 → 扩展」承载 MCP 服务与 Skills；「环境设置」管理 Ubuntu、托管运行时、办公依赖与 SSH 配置；工作区文件与终端从所属会话或右侧工作台进入。

## 7. 数据与安全边界

API Key、MCP 凭据、搜索密钥、SSH 凭据与环境机密只通过安全存储引用，不进入普通模型、日志、诊断或导出。用户主动提交的文件、命令与工具输出按业务数据管理，展示前按 [工具卡片规范](./rules/tool_cards.md) 对 URL、CLI 参数与凭据字段脱敏。

---

# 第二部分 聊天与 Agent Loop

## 1. 职责边界

`AgentLoop` 只推进轮次；`ChatController` 负责页面入口、操作互斥与展示投影，`ChatRunDriver` 实现 `AgentLoopHost` 并推进运行位置、工具结果与终态。`ModelTurnRunner` 持有模型流、请求计量与有限重试，`ChatToolRuntime` 装配执行器与通道资源，`ChatRunFactory` 为发送和空闲预览复用配置及目录规则。`ChatContextCoordinator` 接线历史解析、计量与滚动压缩。运行组件通过构造参数注入依赖，不持有页面或 `Ref`；Provider 不调工具，原生进程不调用模型。

## 2. 运行快照

一次发送创建 `AgentRun`，固定连接、网关配置、模型、参数、上下文窗口、会话权限模式、记忆范围、助手提示词、工具范围、权限规则、工作区与命令通道快照；后续编辑影响新运行。凭据按配置 ID 在需要时读取，快照不保存密钥。

## 3. 一轮执行

装配当前分支 → 发起模型请求 → 合并正文 / 公开思考 / 工具块 → 响应完整收口 → 依次执行工具 → 保存结果与结果消息 → 下一轮。模型无工具调用时结束。未正常收口或参数无效的调用不派发，不从普通文本猜测命令。

`turnCount` 在逻辑模型轮开始时增加；实际请求及其重试各增加 `modelAttemptCount`。结果回填不重复计算轮次。

## 4. 流式、展示与结果

按 Part ID 合并增量与完成快照，避免重复追加。正文与思考分开计时、累积与显示；思考仅取公开文本，不解读签名或加密字段。流式写库节流且串行收尾，终态不被迟到写入覆盖。

工具响应、错误和已有外部效果直接回填模型；图片/文件使用受控附件引用；工具输出只在构建模型上下文时限长，已保存的完整记录不被替换为摘要。

## 5. 工具状态机

`prepared → executing`，或 `prepared → awaitingConfirmation → executing / rejected / cancelled`；执行后收口为 `succeeded / failed / cancelled`。派发前保存 `executing`，结果与结果消息同事务提交。`ToolCallRecord` 是参数、决定与结果的唯一事实来源。

外部动作与数据库无法原子提交，保存失败必须如实报告并结束运行，不重发动作、不假定撤销。

## 6. 等待、停止与恢复

- **人工交接与提问**：`wait_for_user(prompt)` 用于登录、验证码等手动步骤，运行进入 `awaitingUser`，返回后清除旧界面快照由模型重新观察；`ask_question` 在消息列表渲染结构化提问卡片收集用户选择或补充答复。二者均在提交或取消后推进下一轮。
- **停止**：取消沿操作取消域传递到 Rust `phase-net` HTTP/SSE 连接、原生动作、MCP 与进程监督器，停止新调度并丢弃迟到增量；保留已收正文、公开思考与已知工具结果，半截思考不回传。
- **恢复**：重开应用读取运行与工具记录；`executing` 且无结果的调用按中断失败收口，未决确认保留原期限。从中断任务恢复只处理未派发调用或补齐结果消息，不重放已派发动作。

## 7. 结束与错误

默认不按固定轮数截断任务（`AgentRun.maxTurns = 0`）；显式指定正数轮次预算时耗尽即保存明确失败说明。临时模型错误每轮最多重试两次（默认退避 2/4 秒，尊重有效 `Retry-After`，超 60 秒结束本轮），每次失败尝试独立保存，新尝试使用原请求上下文，不拼接失败输出、不重放工具。永久错误、额度耗尽或未分类错误不盲目重试。

工具文件、临时副本、产物读取失败是工具错误；会话/运行/工具记录落库失败按 `StorageFailure` 结束。

## 8. 上下文与扩展

当前分支按完整工具组构建请求；跨配置/模型的签名与加密状态不回放。`model_requests` 独立记录每次聊天与摘要尝试，用量按请求、运行、会话汇总，缓存与推理不重复相加。累计滚动摘要只使用上一摘要与新增闭合只读组，支持单任务长工具循环和每逻辑轮一次超窗恢复；旧只读组退出窗口后可经有界 `read_history` 找回，历史事实与消耗不删除。独立长期记忆不自动吸收摘要。详细契约见 [上下文管理与用量设计](./context_management_and_usage_design.md)。

---

# 第三部分 Android 执行通道与工作区

## 1. 运行宿主

`PhaseApplication` 持有缓存 FlutterEngine，`ExecutionService` 提供执行期间的前台通知与停止入口，Activity 只负责挂接。普通聊天不依赖设备服务；服务不粘性重启，Kotlin 不另建业务数据库。

## 2. 桥接与线程

Pigeon 桥接按职责拆分在 [pigeons/](../pigeons/)：`execution_api.dart`（主屏无障碍与虚拟屏）、`command_api.dart`（Android Shell 通道）、`process_api.dart`（Ubuntu 原始进程与 PTY）、`browser_api.dart`（内置浏览器）。Dart/Kotlin 共用应用侧 `toolCallId`；进度带 `sequence`，终态只交付一次。IO、截图与动作不阻塞主线程或 Binder。

## 3. 设备控制、队列与悬浮输入条

设备动作共用一条串行队列，确认与用户等待不占队列。`TaskOverlay.kt` 以底部悬浮输入条呈现实时正文/思考预览、确认/继续、打断/发送与返回入口，与 Flutter 执行器共享状态与取消链路。任务结束释放执行服务；前台应用切换仅使旧控件观察失效，不取消整轮 Agent；停止、锁屏、授权失效与服务故障结束对应运行。

## 4. 文件、搜索与工作区契约

普通会话使用 Ubuntu rootfs 内 `/sessions/<conversationId>`，项目会话共享 `/projects/<projectId>`，Skills 位于 `/skills/<slug>`，本地 MCP stdio 位于 `/services/mcp/<serverId>`；跨端公共交换目录（`$PHASE_SHARED`）在文件工具、Ubuntu 与 Android Shell 间同路径互通。项目与工作区同时支持绑定远端 SSH/SFTP 环境。

- `read_file(path, offset?, limit?)`：按流读取 UTF-8 文本或抽取文档（最多 2000 行 / 50 KiB），支持 JPEG/PNG/GIF/WebP/BMP 图片多模态回填。
- `write_file(path, content, directory?)`：原样创建或覆盖，自动建父目录；工作区上限 2 MiB，SAF 上限 128 KiB。
- `edit_file(path, edits)`：校验同一原文件的唯一且不重叠区域后原子写入，保留 BOM 与 CRLF。
- `list_files(path?, offset?, limit?)`：默认最多 500 项 / 50 KiB，返回 `nextOffset` 续读。
- `grep` / `find`：本地工作区优先由 Rust `phase-tools`（`PhaseToolsClient.workspaceSearch`）直接执行，无需等待 Ubuntu 安装；远端 SSH 工作区通过远端命令执行。`grep` 默认最多 100 处匹配 / 50 KiB（单行截断 500 字符），`find` 默认最多 1000 项 / 50 KiB。
- `shell(command, cwd?, timeout?, background?, yieldMs?)`：支持同步与后台命令交接；本地前台 shell 产生的文件变化直接留在工作区，不再扫描工作区自动复制为对话产物附件，仅在输出超限时保存完整日志附件。

Android SAF `PhaseWorkspaceDocumentsProvider` 仅向系统文件管理器暴露 `projects`、`sessions`、`shared` 三个根目录，强制规范路径隔离与无符号链接跟随删除，严禁暴露数据库、密钥或系统目录。详细布局与生命周期见 [Ubuntu 工作区、文件系统与进程桥](./ubuntu_session_filesystem_design.md) 与 [项目模式](./projects.md)。

## 5. 控件、视觉与系统命令

- **主屏控件与手势**：动作携带包名与快照/节点标识，原生核对实际前台与窗口。`capture_screen()` 在 Android 14+ 截取目标前台窗口（最长边 1568px、PNG 上限 4 MiB）；`perform_gestures` 支持 1–10 步手势，支持屏幕像素与 `image_pixels` 换算，组内几何或前台变化时中断剩余步骤并回填已完成信息与 `observationError`。图片保留最近一个实际产图模型轮的全部视觉结果。
- **图片协议回填**：Responses 使用 `function_call_output.output` 数组；Anthropic 使用 `tool_result.content` 数组；Gemini 3+ 使用 `functionResponse.parts` 并保留调用 ID（2.x 等在工具结果组后追加图片观察）；Completions 在完整结果组后追加图片观察。
- **Android Shell 与虚拟屏**：`android_shell` 按设备授权通过 App / Shizuku / Root 执行 `/system/bin/sh -c`；`shizuku_display` 与 `root_display` 提供独立虚拟屏视觉闭环与 Unicode 节点输入。详见 [Android 系统命令通道与虚拟屏](./system_command_channels_design.md)。

---

# 第四部分 多代理与子代理委派

基于同一 `AgentLoop` 引擎实现单子代理委派（`delegate_task`），支持独立上下文、独立模型路由、父子权限交集与级联取消，通过巧月结构化子代理工具卡片流式展示进度、子工具调用与请求统计；入口见 [subagent](../lib/features/subagent/)，回归见 [subagent 测试](../test/features/subagent/)。

---

# 第五部分 数据与 Provider

## 1. 数据维护原则

模型、Drift schema（当前 `v22`）与生成物同步维护；字段详情以 [data/models](../lib/data/models/) 与 [app_database.dart](../lib/data/datasources/local/app_database.dart) 为准，不在文档重复维护完整字段表。

## 2. 共享模型

- **配置与模型目录**：`ProviderProfile.protocol` 显式选择协议；models.dev 模型目录按模型 ID 跨服务商匹配（仅用于本地预算窗口与输出预留，绝不写入聊天请求参数）；用户显式配置始终优先。
- **会话树与助手**：消息按 `parentId` 构成树，`currentMessageId` 指向当前分支，支持同级分支切换、任意 AI 消息 Fork 与重新生成；内置默认助手初始名称为「相月」（固定 ID，可编辑不可删除）。
- **结构化 Part**：`TextPart`、`ReasoningPart`、`ImagePart`、`DocumentPart`、`ToolCallPart`、`ToolResultPart`、`RuntimeContextPart` 等以封闭类型定义为准。`RuntimeContextPart` 承载 `tools / permissions / environment / skills` 动态状态分区，仅在变化时追加到当前分支，阅读区隐藏、JSON 导出与 `read_history` 保留。

## 3. 持久化与事务

Drift + SQLite3MultipleCiphers（`sqlite3mc`）加密保存业务库，密钥由安全存储持有；偏好使用 `SettingsStorage`；附件原文、提取文本与工具产物独立文件管理。数据库加密不等于附件已加密或加密全量备份已完成。

发送、响应收口、工具派发、结果提交与终态更新各自在仓储事务中完成；网络、进程与用户等待不进入数据库事务。

## 4. 协议边界与传输

- [AiProvider](../lib/providers/ai_provider.dart) 统一模型列表获取与类型化流式聊天，底层经 Rust `phase-net`（[PhaseNetClient](../lib/core/native/phase_net_client.dart)）发起 HTTP/TLS 与四协议 SSE 解析。
- [ChatRequest](../lib/data/models/chat_request.dart) 与 [ChatChunk](../lib/data/models/chat_chunk.dart) 承载统一请求与流式事件；配对、签名、图片与公开思考差异隔离在协议适配层与 `phase-net/proto`。
- OpenAI Responses 显式发送 `store: false` 与工具 `strict: false`；开启推理时发送 `reasoning.summary: auto` 与 `include: ["reasoning.encrypted_content"]`，加密内容仅作协议回放、不展示为公开思考。
- 错误分类统一经 [ProviderError](../lib/core/error/provider_error.dart) 与 [Failure](../lib/core/error/failure.dart) 映射，不按模糊文本猜测降级。

## 5. 输入与产物

- 图片处理与格式支持以 [attachment_processor.dart](../lib/features/chat/attachment_processor.dart) 为准；附件图片与设备截图使用各自契约。
- 文本 / PDF / DOCX 抽取由 Rust `phase-tools`（`PhaseToolsClient.extractDocument`）承担，不可读或扫描件返回实际原因。
- 工具产物登记为 `Attachment`，由消息分支共享引用；Markdown 用于阅读，JSON 导出业务结构且不读取安全存储。

---

# 第六部分 发行前验收清单

<a id="release-checklist"></a>

自动化测试、静态检查与构建成功均不等同于真机或真实服务验收。正式发行前需逐项实测并留档：

- [ ] **四协议真实网关**：OpenAI Completions / Responses、Anthropic Messages、Google Generative AI 的聊天、公开思考、工具调用、多模态图片、取消与错误分类实测。
- [ ] **核心闭环**：文档摘要保存闭环；固定测试 App 与真实目标 App 的主屏无障碍及虚拟屏操作闭环。
- [ ] **重度工作区与工作台联调**：真机 Ubuntu PRoot / Root chroot、交互式 PTY 终端、SSH/SFTP、Android SAF `DocumentsProvider` 与内置浏览器工作台联调。
- [ ] **扩展与外部服务**：外部真实 MCP OAuth 2.1 / Streamable HTTP / Legacy SSE / stdio 服务与真实网页搜索提供方联调。
- [ ] **Android 生命周期**：前后台切换、Activity 重建、前台服务通知停止、进程终止恢复、权限撤销、锁屏与目标应用失效。
- [ ] **巧月界面与无障碍**：320 / 360dp 窄屏、横屏、1.3x / 2x 字号、键盘避让、长文本与工具卡片、素绢/墨纸双主题、预测返回与读屏。
- [ ] **Profile 帧性能**：聊天阅读、长回复流式渲染（含 Mermaid / 代码块 / 针脚动画）、侧栏抽屉、工作台与终端面板的 UI / raster 帧数据。
- [ ] **数据与正式发行**：备份排除规则、合并 Manifest、正式 Release 签名、联网权限、覆盖升级保数据验证与 GitHub Releases 产物核对（Profile 包不作为正式发行包）。
