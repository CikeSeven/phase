# Issue #46 实现计划：Chat / Agent 对话模式、上下文治理与工具协作体系升级

> 关联 Issue：[CikeSeven/phase#46](https://github.com/CikeSeven/phase/issues/46)
> 基线版本：Drift `schemaVersion = 24`（已合入 `#44` 生成式 UI 与 `#45` 个性化记忆感知）
> 更新日期：2026-12-18

本计划以接近 ChatGPT 的自然对话体验、高效上下文治理与完整工具协作能力为目标，基于当前分支真实源码与既有规范编制，完整覆盖 Issue `#46` 全部功能需求，并系统整合了信息冲突仲裁、运行中进度同步与插话调整、内置与 MCP 混合式统一工具发现、全局 10 类上下文预算治理及 7 项核心工程加固。

全方案按 **前置基建 + 8 个按依赖递进的 Phase** 组织，不削减任何既定能力，可在同一工作树内连续推进，也支持按 Phase 分批评审合入；数据库 Schema 统一执行一次 `v24 → v25` 升级。

---

## 1. 已确认设计决策与修订总表

> 完整保留此前已确认的全部 11 项决策，并按最新架构评审对 **D7**（升级为覆盖内置与 MCP 的混合式统一工具发现）及 **D11**（细化默认关闭正文捕获与总字节/后台清理边界）完成同步升级，同时将新增的 **D12–D15** 全部纳入正式定稿。

| 编号 | 决策主题 | 定稿方案 |
| --- | --- | --- |
| **D1** | 特殊会话默认模式 | 普通新会话默认 `Chat`；旧会话迁移保留 `Agent`；**项目会话（`projectId != null`）默认 `Agent`**；右侧工作台**侧问**保持独立轻量提示词；**子代理**固定 `Agent` 并严格继承父权限。 |
| **D2** | 模式切换 UI 位置与运行中交互 | 放置于**顶部标题栏（助手/模型旁）**紧凑胶囊菜单；运行中允许直接切换并弹出轻量提示「已切换，下次回复生效」（不改动进行中 `ChatRunDriver` 快照，不提权）。同步更新 [DESIGN.md](../DESIGN.md) §6 顶栏规格。 |
| **D3** | 文案与图标策略 | 模式显示名称采用 **`Chat / Agent`**；按 [icons.md](./rules/icons.md) 在 `tool/icons/qiaoyue_icons.json` 补齐缺失语义图标，重新生成 `qiaoyue_icons.g.dart` 并更新 6 张 golden。 |
| **D4** | `AGENTS.md §4` 文案冲突裁决 | **Issue 优先级最高**：完整保留 `#46` 自然对话行为 v0.5 原文，同步在 [AGENTS.md](../AGENTS.md) §4 移除与之冲突的对应禁令句子。 |
| **D5** | 行为模板槽位、顺序与存量助手 | 拆为 **3 个独立槽位（共享 / Chat / Agent）**，各自支持 `inherit / append / replace` 与独立恢复默认；拼接顺序为：`共享模板 → 当前模式模板 → 助手身份/人格/自定义 systemPrompt → 用户全局指令/风格`；存量助手一律默认 `inherit`。 |
| **D6** | Chat 下 `contextRuntimeParts` 去噪尺度 | **激进精简**（工具授权边界与 Agent 一致）：省略全部空壳占位；未绑定项目/自定义目录/SSH/活跃任务的空白默认工作区省略长段环境与 Ubuntu 说明；`tools` 分区不重复抄写全量工具 `promptSnippet`，只保留精简能力索引与必要跨工具规则；历史曾声明过而现已失效/撤权时补发最小失效声明。 |
| **D7（已升级）** | 统一工具发现、前缀缓存与 `include_usage` | 升级为**覆盖内置工具与 MCP 的混合式工具发现**（保留 `direct` / `mcpProxyOnly` / `hybrid` / `auto` 策略与回退，详见 Phase 8）；**同轮多步工具循环内冻结** `personalization_snapshot` 并接入精细失效/增量更新机制（见 Phase 3.3）；OpenAI Completions 在 `OpenAiCompat` 新增并**默认开启 `stream_options.include_usage = true`**（支持按服务商关闭及 400 降级）。 |
| **D8** | 分支内任务状态与压缩恢复 | **轻量方案**：不新建独立任务管理工具；复用 `context_summaries.checkpoint_json` + 升级 `CompactionCoordinator` 结构化压缩提示词 + 工具终态 `facts` 投影实现目标替换、约束修正、取消隔离与超时外部操作查证。 |
| **D9** | Writing Block 协议与追问草稿绑定 | 采用**独立 `<phase-draft>` 容器标签**（跳过代码围栏与行内反引号，解析失败降级为可读 Markdown）；自由文本追问（如手改后说“再短点”）复用 `#43` `UiPerceptionChip` 模式的**「关联草稿」芯片 + 纯规则自动勾选**，无关新话题默认不勾选、用户可一键 `×` 取消。 |
| **D10** | Writing Block 开关、润色入口与冲突交互 | 助手级 `writingBlockEnabled` 开关（默认开启，位于助手设置与 `+ → 扩展` 底板，**Chat / Agent 均支持**）；点击「继续润色」仅绑定目标身份并聚焦主输入框，**真正提交请求时**先刷防抖再冻结正文；并发编辑冲突时卡片主体**保留用户手改稿**，顶栏提供「对比 / 切到新版 / 保留」。 |
| **D11（已细化）** | 上下文调试正文生命周期与临时会话策略 | **默认关闭正文捕获**（零正文驻内存，仅记录脱敏元数据）；用户显式开启正文调试后才在内存临时缓存后续请求的脱敏正文，上限 **单会话 5 条 且 全局 ≤ 2 MiB**，关闭/切会话/删数据/撤权/退后台立即释放；普通会话脱敏元数据落 `model_requests.context_json`，**临时会话元数据与正文均仅驻内存不落盘**。 |
| **D12** | 低频内置工具发现后的执行形态 | 统一通过 `tool_search` 发现后，**内置低频工具走轮间原生激活（保留 100% 原生工具卡片、流式预览与细粒度权限规则），外部 MCP 走 `mcp_call` 代理（保持前缀稳定）**；混合模式下统一只暴露 `tool_search`（历史兼容旧 `mcp_search` 记录与卡片），详见 Phase 8。 |
| **D13** | 持久化分支身份模型 | 废弃基于动态分叉点哈希的 `branchScopeKey`，改为 `messages.branch_id` + `conversation_branches` 持久化血缘表 + Copy-on-Write 继承，保证新增/删除兄弟节点后标识绝对零漂移，详见 Phase 4.1。 |
| **D14** | 本地分项估算口径升级 | 保持本地估算与服务端 `TokenUsage` 严格分离，在 Phase 6 同步接入已有 Rust `tiktoken-rs`（或语言校准因子）替代 `RequestPlan` 现行 UTF-8 1 字节 = 1 Token 粗估算，并同步将 `ContextMeasurement.algorithmVersion` 升为 `2`。 |
| **D15** | 运行中暂停/取消识别与队列重启恢复 | 仅对纯短指令（如单独发送“暂停/先停一下/取消/算了”）由宿主规则直接触发暂停或硬取消，凡带长业务说明的消息一律走 Steer 通道交由模型承接；App 重启后持久化的未消费队列默认置为 `paused` 等待用户点击「继续」。 |

---

## 2. 总体架构与依赖关系

```mermaid
flowchart TD
    P0["前置基建: 规范同步、图标补全与 Drift v24→v25 统一迁移"]
    P1["Phase 1: ConversationMode、顶栏入口、冲突仲裁装配器与动态能力去噪"]
    P2["Phase 2: 助手 3 槽位行为模板预览、定制与版本管理"]
    P3["Phase 3: MCP 复核闭环、超大 Schema 分页引擎、四协议前缀缓存与动态快照失效"]
    P4["Phase 4: 持久化分支身份 (零漂移 branchScopeKey) 与轻量分支任务压缩恢复"]
    P5["Phase 5: Writing Block 可编辑文案块与统一 UI/文案块安全降级"]
    P6["Phase 6: 全局 10 类上下文预算治理、只读预览接口与上下文调试扩展"]
    P7["Phase 7: 运行中交流与任务动态调整 (中间进度消息 + 7 类插话 + 队列持久化)"]
    P8["Phase 8: 统一工具发现与动态能力装配 (内置+MCP 混合分层与基准评测)"]

    P0 --> P1
    P0 --> P4
    P1 --> P2
    P1 --> P3
    P4 --> P5
    P1 --> P6
    P3 --> P6
    P5 --> P6
    P1 --> P7
    P3 --> P7
    P4 --> P7
    P3 --> P8
    P6 --> P8
```

### 核心工程原则（贯穿全部 Phase）
- **宿主代码优先**：凡能由宿主代码确定性执行的权限控制、审批拦截、数据隔离、冲突排序、预算裁剪、去重幂等、降级提取，一律由代码强执，不依赖模型自觉。
- **提示词与工程规则严格分离**：常驻模型提示词保持精炼，仅保留 `#46` 自然对话行为 v0.5 模板与最小能力触发说明；工程条款、预算公式、场景示例与验收用例全部留在宿主与测试侧。
- **零额外模型意图分类请求**：不引入每轮前置意图分类器；所有模式装配、动态记忆召回、草稿关联、插话基础分流与工具自动分层均基于确定性状态与轻量规则完成。

---

## 3. 前置基建：规范同步、图标补全与 Drift `v24 → v25` 统一迁移

### 3.1 规范文档同步
- [AGENTS.md](../AGENTS.md) §4：移除与 `#46` 共享规范末句冲突的禁令条款，保留客观极简与工作区相对路径规则。
- [DESIGN.md](../DESIGN.md) §6：在聊天顶栏规格中补充 `Chat / Agent` 紧凑切换胶囊的排布、窄屏省略与运行中切换轻提示规范；在 §4 补充中间进度消息与最终回答的呈现口径。

### 3.2 图标数据源与 Golden 更新（遵守 [icons.md](./rules/icons.md)）
- 在 `tool/icons/qiaoyue_icons.json` 补齐缺失语义图标（`Chat` 模式、`Agent` 模式、`tool_search` 专属图标、Writing Block 编辑/润色/版本对比图标、暂停队列图标等）。
- 执行 `dart run tool/generate_icons.dart` 更新 `lib/core/widgets/icons/qiaoyue_icons.g.dart`。
- 执行 `flutter test --update-goldens test/core/widgets/icons/qiaoyue_icons_golden_test.dart` 并核验 16 / 20 / 24dp × 素绢 / 墨纸六张 golden。

### 3.3 数据库一次性迁移（Drift `schemaVersion: 24 → 25`）
在 [app_database.dart](../lib/data/datasources/local/app_database.dart) 与新增 `lib/data/datasources/local/chat_mode_schema_upgrade.dart` 中一次性完成全部表与列变更：

| 目标表 | 变更内容 | 旧数据兼容策略 |
| --- | --- | --- |
| `Conversations` | 新增 `conversation_mode TEXT NOT NULL DEFAULT 'agent'` | 全部既有旧会话自动保留 `agent`；新建会话由应用层显式传入（普通新会话读全局设置默认 `chat`，项目新会话默认 `agent`）。 |
| `Messages` | 新增 `branch_id TEXT NOT NULL DEFAULT ''` | 既有消息统一归属根分支 `''`，与既有 `generated_ui_states.branch_scope_key = ''` 零成本兼容。 |
| `Assistants` | 新增 `behavior_template_config_json TEXT`（可空）、`writing_block_enabled INTEGER NOT NULL DEFAULT 1` | 既有助手模板配置为 `null`（3 槽位均 `inherit`），文案块默认启用。 |
| **新增 `ConversationBranches`** | `id` (PK), `conversation_id` (FK cascade), `parent_branch_id` (TEXT NOT NULL DEFAULT `''`), `fork_after_message_id` (TEXT nullable), `root_message_id` (TEXT nullable), `created_at`；索引 `(conversation_id, parent_branch_id)` | 既有会话根分支隐式对应 `''`；仅首次及后续分叉时写入血缘记录，老数据无需回填迁移。 |
| **新增 `WritingBlockStates`** | `id` (PK: `'$conversationId::$branchId::$messageId::$blockId'`), `conversation_id` (FK cascade), `message_id` (FK cascade), `branch_id` (TEXT NOT NULL DEFAULT `''`), `draft_id`, `block_id`, `versions_json`, `active_version_id`, `local_draft_text` (nullable), `local_draft_base_version_id` (nullable), `conflict_pending_version_id` (nullable), `updated_at`；唯一约束 `(conversation_id, branch_id, message_id, block_id)` | 新能力表，空表起步；删除消息自动级联清理。 |
| **新增 `QueuedChatMessages`** | `id` (PK / 幂等 `clientMessageId`), `conversation_id` (FK cascade), `branch_id` (TEXT NOT NULL DEFAULT `''`), `kind` (`queue` / `steering`), `text`, `attachment_ids_json`, `frozen_draft_snapshot_json` (nullable), `ui_event_json` (nullable), `position` (INTEGER), `paused` (INTEGER NOT NULL DEFAULT 0), `created_at`；索引 `(conversation_id, kind, position)` | 替代纯内存队列实现重启可恢复；重启恢复后统一置 `paused = 1` 防误发。 |

执行 `dart run build_runner build --delete-conflicting-outputs` 更新生成代码并补齐 `v24 → v25` 迁移测试。

---

## 4. 分阶段详细实现方案

### Phase 1：`ConversationMode`、顶栏入口、冲突仲裁装配器与动态能力去噪

#### 1.1 信息冲突处理机制（6 层仲裁模型）
在 `PromptAssembler` 与 `ContextOrchestrator` 中显式落地统一的冲突优先级，且绝大部分仲裁由宿主代码在装配与排序阶段完成，不向模型倾倒长篇规则：

| 层级 | 信息来源 | 优先级与仲裁规则 | 落地位置 |
| --- | --- | --- | --- |
| **L0** | 宿主权限、审批与数据隔离 | 最高硬边界，任何模板、人格、记忆或外部资料均不可覆盖或绕过。 | `ToolExecutor`、`EffectiveContextPolicy`、`filterRevokedToolHistory` |
| **L1** | 当前轮次用户明确要求 | 覆盖历史偏好、旧任务约束与默认回答风格；**单次语气/格式要求不自动改写长期偏好**（由 Dreaming/记忆写入守卫检查）。 | 当前分支最新 `user` 消息 + 共享对话规范 v0.5 |
| **L2** | 显式配置（行为模板 / 助手人格 / 用户全局指令） | 固定继承与覆盖链（见下方装配规则）；**助手人格影响日常交流方式，正式交付内容按任务、目标读者与当前用户要求调整**（风格分离）。 | `PromptAssembler` |
| **L3** | 用户显式维护信息 > 模型推断信息 | 同主题记忆冲突时，用户手动创建/编辑/置顶/确认条目（`sourceType == manual` / `pinned` / `confirmedAt != null`）在召回排序与去重中严格覆盖或降权自动推断条目（Dreaming 派生）。 | `LongTermMemorySource`、`ContextOrchestrator` 冲突消解器 |
| **L4** | 当前分支对话历史与任务状态 | 仅限当前分支可见；近期修正覆盖冲突旧约束；已取消事项不复活。 | `HistoryResolver`、`ContextBuilder`、`CompactionCoordinator` |
| **L5** | 工具结果与外部资料 | 仅作事实观测与参考材料，与用户指令通过结构角色与边界标签（`<phase_reference_context>` / `tool_result`）严格隔离，不代替当前用户授权。 | 协议适配层与 `ContextOrchestrator` |

#### 1.2 模式模型、默认规则与顶栏 UI
- 新增 `lib/data/models/conversation_mode.dart`：`enum ConversationMode { chat, agent }` + 标签（`Chat` / `Agent`）。
- 更新 [conversation.dart](../lib/data/models/conversation.dart)、[agent_run.dart](../lib/data/models/agent_run.dart)（`RunConfiguration` 冻结 `conversationMode` 与 `promptAssemblyMetadata`）、[settings_storage.dart](../lib/data/datasources/local/settings_storage.dart)（`default_conversation_mode_v1`，默认 `chat`）。
- 新增 `lib/features/settings/default_conversation_mode_controller.dart` 与 `default_conversation_mode_sheet.dart`，接入设置首页与设置搜索。
- [active_conversation.dart](../lib/features/chat/active_conversation.dart)：普通新建会话跟随全局设置（默认 `chat`），**项目新建会话（`projectId != null`）默认 `agent`**，已有会话监听 DB。
- [chat_controller.dart](../lib/features/chat/chat_controller.dart)：`setConversationMode(ConversationMode mode)` 仅更新草稿或 `conversations.conversation_mode`，**不改动运行中的 `ChatRunDriver`，不修改 `PermissionMode`**。
- [subagent_runner.dart](../lib/features/subagent/subagent_runner.dart) 固定 `Agent`（权限继承父运行）；[side_ask_controller.dart](../lib/features/browser/workbench/side_ask/side_ask_controller.dart) 保持独立轻量侧问提示词。
- 新增 `lib/features/chat/conversation_mode_menu.dart` 挂载至 [chat_page.dart](../lib/features/chat/chat_page.dart) 顶栏助手/项目名旁：高 `32dp` 胶囊（外层 ≥ `44dp` 触控区），助手名 `Flexible + ellipsis` 防 `320dp` 窄屏与项目 3 图标场景溢出；运行中切换成功弹轻量提示「已切换为 Chat/Agent，下次回复生效」。

#### 1.3 统一提示词装配器（单源真相）
新增 `lib/features/chat/context/builtin_behavior_templates.dart` 与 `lib/features/chat/context/prompt_assembly.dart`：
- 完整保留 `#46` 自然对话行为 v0.5 模板（`BuiltinBehaviorTemplates.currentVersion = 'v0.5'`：`sharedDialoguePrompt`、`chatModePrompt`、`agentModePrompt`），绝不注入工程规则、场景示例或验收条件。
- **`PromptAssembler.assemble(...)` 固定顺序与覆盖/继承语义**：
  1. **共享对话规范**：按 `shared` 槽位（`inherit` 内置 v0.5 / `append` 内置后追加 / `replace` 仅替换共享段），只注入一次。
  2. **当前模式行为文案**：仅加载 `chat` 或 `agent` 其一，按对应槽位（`inherit` / `append` / `replace`），不重复共享段。
  3. **助手身份、人格与自定义提示词**：`name` / `identity` / `persona` / `styleOverride` / `systemPrompt`；存在时不隐式替换 1–2；人格影响日常交流，若助手配置了 `styleOverride`，仅覆盖用户全局交流风格，不屏蔽用户全局自定义指令。
  4. **用户全局指令与交流风格偏好**：仅 `effectivePolicy.userInstructionsEnabled == true` 时拼接；`styleOverride` 非空时抑制全局风格偏好；临时会话或关闭个性化自动剥离。
  - 产出 `AssembledSystemPrompt`（最终 `text` + 结构化 `List<PromptModuleTrace>`，含来源、版本、生效/覆盖状态、分项估算）。
- 收口现有重复代码：[context_sources.dart](../lib/features/chat/context/awareness/context_sources.dart) 的 `buildStablePersonalizationPrefix()` 委托给 `PromptAssembler`；[chat_run_factory.dart](../lib/features/chat/runtime/chat_run_factory.dart) 预览与建运行共用同一装配；修复 [chat_context_coordinator.dart](../lib/features/chat/context/chat_context_coordinator.dart) 临时会话每轮重读 DB 覆写冻结快照的缺陷；移除 [context_orchestrator.dart](../lib/features/chat/context/awareness/context_orchestrator.dart) 内部被丢弃的重复 `stableSystemPrompt` 计算。

#### 1.4 动态能力说明去噪与环境门控修复
改造 [context_configuration.dart](../lib/features/chat/context/context_configuration.dart)、[chat_run_driver.dart](../lib/features/chat/runtime/chat_run_driver.dart)、[chat_providers.dart](../lib/features/chat/chat_providers.dart) 与 [chat_tool_runtime.dart](../lib/features/chat/runtime/chat_tool_runtime.dart)：
- **先修 3 处现存源码环境门控缺口**（零额外复杂度，直接减少无效上下文与 Schema）：
  1. `chat_providers.dart:62-67`：仅在 Android 平台注入 `platform`（8 个手机操控工具），桌面端不再无条件注册 Android 设备工具；
  2. `chat_tool_runtime.dart:88`：将 `task_list` / `task_output` / `task_stop` 纳入 `_environmentTools`（仅在 `workspace?.executable == true` 或当前会话存在历史/活跃后台任务时可用）；
  3. `chat_tool_runtime.dart:618-619`：`!supportsImages` 时同步过滤 `perform_gestures`（2,556 B），不再仅过滤 `capture_screen` 与 `virtualDisplayTools`。
- **`contextRuntimeParts` 按实际状态按需增量发布**：
  - 引入 `previouslyEmittedSections` 扫描当前分支已有运行态分区：
    - **从未激活的能力彻底省略**（不落库空壳 `可用工具：`、`当前未启用任何 Skill。`、`未开放虚拟屏控制。`、`当前未启用生成式 UI...`、`{"tasks":[],"total":0}`）；
    - **曾经宣称可用、现已停用/撤权/切换模式失效时**，通过 `RuntimeContextPart.changes` 补发最小失效声明（如「当前无可调用工具。」「已停用所有 Skill。」），保证旧运行状态不再误导模型。
  - **Chat 模式激进精简**：
    - 未绑定项目、自定义目录、SSH 或活跃命令的空白默认工作区，省略冗长 `<cwd>`、Ubuntu/PRoot 与应用操控环境说明；
    - `tools` 分区不再重复抄写几十条 `promptSnippet`，只保留精简能力索引（配合 Phase 8）与必要跨工具规则；
    - 生成式 UI、Writing Block、Skills 仅在启用时常驻 1 句触发说明，详细规范通过 `read_ui_spec` / `read_skill` 按需加载。
  - **修复热刷新漏更新 `tools` 分区**：`ChatRunDriver.streamTurn()` 在 `refreshExtensionsIfNeeded()` 后同步发布 `tools`、`environment` 与 `skills` 的增量变更，保持前缀仅在真实配置变化时更新。

---

### Phase 2：助手 3 槽位行为模板预览、定制与版本管理

- 新增 `lib/data/models/behavior_template_config.dart`：`BehaviorTemplateMode { inherit, append, replace }`、`BehaviorTemplateSlot { mode, customText, baseBuiltinVersion, updatedAt }`、`AssistantBehaviorTemplateConfig { shared, chat, agent }`。
- 接入 [assistant.dart](../lib/data/models/assistant.dart) 与 [assistant_repository.dart](../lib/data/repositories/assistant_repository.dart)。
- 严格规则：
  - 内置版本升级（如 `v0.5 → v0.6`）自动作用于 `inherit` 槽位，**绝不覆盖 `append` / `replace` 用户副本**，UI 对比 `baseBuiltinVersion` 展示非侵入升级提示；
  - 仅修改 `identity` / `persona` / `styleOverride` / `systemPrompt` 绝不隐式切换为 `replace`；
  - 替换范围严格限于共享段与模式段文案，宿主规则、工具协议与实时权限不可替换；
  - 单槽位「恢复默认」仅重置所选槽位，保留其他槽位、助手人格、记忆策略与权限。
- 在 [assistant_edit_page.dart](../lib/features/assistants/assistant_edit_page.dart) 新增 `assistant_behavior_templates_section.dart` 与 `behavior_template_editor_sheet.dart`：支持只读查看内置原文、复制为自定义、切换补充/替换、单槽恢复默认及「Chat / Agent 装配预览」（展示各模块来源、版本与生效/覆盖状态，严禁把真实记忆或凭据复制进模板）。

---

### Phase 3：MCP 权限复核闭环、超大 Schema 安全分页、四协议前缀缓存与动态记忆快照失效

#### 3.1 通用目录检索与超大 Schema 安全分页引擎（为 Phase 8 复用铺路）
新增 `lib/features/tools/tool_catalog_search.dart`（供 `McpSearchTool` 与 Phase 8 的统一 `ToolSearchTool` 共用，避免返工）：
- 修正 [mcp_proxy_tools.dart](../lib/features/mcp/mcp_proxy_tools.dart) 默认 limit 描述（30）与实现（20）不一致，默认 `limit = 8`（上限 `20`），新增 `tool`（精确名称）、`offset`（默认 `0`）、`includeSchema`（默认 `false`）、`propertyPath`（可选顶层属性路径，用于超大条目按段受控展开）。
- 排序确定性：相关性分级（精确名 > 前缀 > 名称包含 > 描述包含）+ 稳定 tie-breaker `(sourceId, toolName)`。
- **超大 Schema（单条 > 24 KiB）完整处理策略**：
  1. 列表模式（`includeSchema: false`）只返精简摘要（`name`/`source`/`description`/`requiredParams`/`paramNames`/`definitionRevision`/`schemaBytes`），单条仅 ~200–400 B，绝无空页风险；
  2. 展开模式（`includeSchema: true`）单页软上限 `24 KiB`：
     - 本页已装入 ≥ 1 条且下一条超限时停页，返回 `hasMore: true, nextOffset: currentIndex`（游标严格前进）；
     - **单条本身 > 24 KiB 且本页为空时**：若该条体积 `≤ 64 KiB` 且 `≤ 25%` 当前可用剩余上下文预算，允许**单条独占本页完整返回**（保证合法完整 JSON，`oversizedSingleEntry: true`, `nextOffset = offset + 1`）；
     - **单条极端超大（> 64 KiB 或超出可用上下文预算）**：绝不返回空页、绝不中途截断产生非法 JSON！返回结构化降级项（`schemaStatus: 'oversized_requires_scoped_read'`、`schemaBytes`、`requiredParams`、全部顶层 `propertySummaries`、`nextOffset = offset + 1`），并支持通过 `propertyPath` 读取指定顶层属性的完整有效子 Schema；若连降级或受控读取也超出剩余上下文预算，返回明确错误 `schemaExceedsContextBudget` 阻止无限重复发现。
- 严格按 [tool_cards.md](./rules/tool_cards.md) 全链路同步工具卡片（`tool_presentation.dart`、`tool_call_display.dart`、`tool_output_presentation.dart`、`mcp_tool_presentation.dart`、`tool_mcp_proxy_panel.dart`、`streaming_tool_argument_scanner.dart`），不暴露 `offset`、`nextOffset`、`definitionRevision`、`schemaBytes` 等内部协议键名。

#### 3.2 `mcp_call` 执行前复核闭环（补齐 5 处现存缺口）
1. 扩展 [tool_executor.dart](../lib/features/tools/tool_executor.dart) 与 [chat_tool_runtime.dart](../lib/features/chat/runtime/chat_tool_runtime.dart) 的 `currentPolicy` 签名为 `(Tool tool, Map<String, dynamic> arguments)`：审批前即解析 `McpCallTool.resolveTarget(arguments)` 复核 `activeMcp.checkAvailable(snapshot)` 与 `activeMcp.currentPolicy(snapshot)`。
2. 覆写 `McpCallTool.validateArguments`：审批前校验目标 `(server, tool)` 存在并对目标 `inputSchema` 顶层 `required` 与基本类型做轻量预检。
3. [mcp_runtime.dart](../lib/features/mcp/mcp_runtime.dart) `_invokeSnapshot` 在 `_ensureConnectedClient` **之前**复核 `checkAvailable` + `currentPolicy(snapshot)`，撤权/解绑后零握手、零进程启动。
4. [tool_permission_grants.dart](../lib/features/tools/tool_permission_grants.dart) 与 `ToolExecutor` 对 `McpCallTool` 锁定目标 `ToolSnapshot.source`（含目标 `definitionRevision`），目标变更或重载后旧授权立即失效。
5. 补齐 `McpRunRuntime.readResource` / `getPrompt` 的助手绑定复核，并接入 `McpClient.catalogGeneration` 感知服务端 `notifications/*/list_changed` 目录过期。

#### 3.3 动态记忆快照失效机制与四协议前缀缓存治理
- **同轮工具循环冻结 + 精准失效/增量决策矩阵**（改造 [chat_context_coordinator.dart](../lib/features/chat/context/chat_context_coordinator.dart) 与 [memory_tools.dart](../lib/features/memory/memory_tools.dart)）：
  - 给 `MemoryTool(write: true)`、`UpdateMemoryTool`、`DeleteMemoryTool` 接入 `onMutated(MemoryMutationEvent)` 回调（复刻 `ManageSkillTool` 的 `onMutated` 模式），记录本轮修改/删除的记忆 ID 与受影响档案键。

| 触发事件 | 处理策略 | 原因与缓存影响 |
| --- | --- | --- |
| 同轮工具循环内无上述变动（仅剩余预算轻微波动、时钟走分、来源偶发超时） | **复用冻结的 `personalization_snapshot`** | 100% 守住多步工具循环前缀缓存。 |
| 同轮 `write_memory` / `update_memory` / `delete_memory` 成功，或用户资料/偏好被工具更正 | **尾部增量更新（不改写轮初快照）**：若命中冻结快照 `selectedIds` / 档案区，追加极简 `<phase_runtime_context section="memory_delta">` 标明「记忆 `#id` 已修改/删除，以最新工具结果为准」 | 消除旧快照与新工具结果冲突，同时保住前部前缀缓存。 |
| 同轮用户插话（Steer）修改约束或临时更正偏好 | **自然尾部覆盖**：新用户消息位于分支尾部，按 L1 > L3 优先级自然覆盖旧快照，不改写轮初快照 | 零前缀震荡。 |
| 权限收紧 / 撤权 / 切换临时会话（授权指纹变化） | **立即失效并重新装配 `personalization_snapshot`** | 安全红线优先于缓存，立即清除受限条目。 |
| 触发上下文压缩或历史重建（`generation` 变化） | **立即失效并重新装配** | 前缀已因摘要重构，同步刷新为最新记忆与新预算。 |
| 剩余上下文预算不足（冻结快照导致即将超窗） | **触发预算降级重算**（收缩动态快照或裁减低相关项） | 避免挤爆主窗口或误触发整轮压缩。 |
| 依赖来源失效（如绑定项目被删、关联 UI 块已过期） | 同轮涉及误导时追加尾部增量声明，跨轮重新装配 | 平衡准确性与缓存稳定性。 |

- **四协议前缀稳定性与 Usage 修复**：
  1. [anthropic_decoder.dart](../lib/providers/anthropic_messages/anthropic_decoder.dart) 与 [google_decoder.dart](../lib/providers/google_generative_ai/google_decoder.dart)：非运行态系统通知（如失败重试提示）不再提升拼入顶层 `system` / `systemInstruction`，留在消息流原位，守住顶层 `system` 与 `tools` 缓存断点；
  2. [openai_completions_provider.dart](../lib/providers/openai_completions/openai_completions_provider.dart)：工具参数回放改用 `encodeToolArguments(call.arguments, call.originalArgumentsJson)`；在 `OpenAiCompat` 新增 `supportsStreamIncludeUsage`（默认 `true`），流式默认附带 `stream_options: {'include_usage': true}`（支持按服务商关闭及遇 400 拒绝时自动降级重发）；
  3. [mcp_server_repository.dart](../lib/data/repositories/mcp_server_repository.dart) `list()` 固定 `ORDER BY id ASC`；`ToolSnapshot` / `ToolDefinition` 的 `inputSchema` 冻结前递归规范化键序（`canonicalizeJson`）。

---

### Phase 4：持久化分支身份（零漂移 `branchScopeKey`）与轻量分支任务恢复

#### 4.1 持久化分支身份与 Copy-on-Write 继承（解决标识漂移）
废弃动态分叉点哈希算法，引入**持久化分支血缘模型**（`lib/features/chat/branch_lineage.dart`）：
- **数据流与不变量**：
  - 根分支固定标识 `kRootBranchId = ''`（与全部既有历史消息及 `generated_ui_states.branch_scope_key = ''` 100% 兼容）。
  - **线性追加**：新消息继承 `parentMessage.branchId`（零新建分支记录）。
  - **首次或任意后续分叉**（`editAndResend`、`regenerate`、`retryFailedTurn` 发现 `parentId` 下已存在同级子节点）：
    - **已有旧分支及其全部消息保持原 `branchId` 纹丝不动**（旧草稿、旧 UI 状态 100% 原地命中，零迁移、零漂移！）；
    - **仅为新创建的兄弟分支**分配持久 UUID `newBranchId`，并在同一事务写入 `conversation_branches(id: newBranchId, conversationId, parentBranchId: parentBranchId, forkAfterMessageId: parentId, rootMessageId: newRootMsgId)`，新兄弟消息及后续子树统一携带 `branch_id = newBranchId`。
  - **新增或删除兄弟节点**：其他分支的 `branch_id` 与血缘记录不受任何影响，**绝对零漂移**。
- **状态读写与 Copy-on-Write（COW）**：
  - 读取某消息 `M` 上的 UI 状态或 Writing Block 草稿时：取当前活跃叶子的 `activeBranchId`，沿内存缓存的 `conversation_branches` 血缘表构建有序祖先链 `[activeBranchId, parentBranchId, ..., '']`，按链从近到远查表，首个命中即返回；
  - 写入/编辑时：始终写入 `(conversationId, activeBranchId, messageId, blockId)`。若修改的是共享祖先消息上的状态，则先从命中的祖先记录拷贝一份再写入 `activeBranchId`（**Copy-on-Write**），父/兄弟分支原状态完全不受干扰。
- **Fork、复制会话与清理一致性**：
  - **Fork（线性前缀截断为新会话）**：按活跃分支祖先链将每个保留消息上生效的最新状态扁平化写入新会话根分支 `''`，且**强制使用确定性主键 `recordId`**（同步修复 [conversation_repository.dart](../lib/data/repositories/conversation_repository.dart) 现存复制 `generated_ui_states` 随机 ID 冲突 Bug）；
  - **Duplicate（整树复制）**：按 `oldBranchId → newBranchId`（`'' → ''`）重映射复制 `conversation_branches`、`messages.branch_id`、`generated_ui_states` 与 `writing_block_states`，全部采用确定性主键；
  - 未来扩展单消息/单分支删除时，明确同步清理无外键级联的关联表（`tool_calls`、`agent_runs`、`model_requests`、`context_summaries`、FTS5 索引）并重算 `currentMessageId`，不改变其他分支 `branch_id`。
- 接通 [chat_page.dart](../lib/features/chat/chat_page.dart)、[chat_input_bar.dart](../lib/features/chat/chat_input_bar.dart)、[ui_perception_port.dart](../lib/features/chat/context/awareness/ui_perception_port.dart) 中硬编码 `''` 的 `branchScopeKey`，改为传入当前活跃分支 `activeBranchId` 与血缘解析器。

#### 4.2 轻量分支内任务恢复与结构化压缩增强
- 复用 `context_summaries.checkpoint_json` 与 [context_summary.dart](../lib/data/models/context_summary.dart)：
  - 升级 [compaction_coordinator.dart](../lib/features/chat/context/compaction_coordinator.dart) `summarySystem` 与检查点字段，明确区分：`当前目标`（A→B 替换后仅保留 B 为生效目标）、`当前对象与版本`（文件、Writing Block `draftId`/版本引用）、`已确认约束与最近修正`、`已完成与待办`、`已取消事项`（标注不因“继续”自动重启）、`状态不明的外部操作`（标注继续前先查证，防重复提交）。
  - 在 `_summaryEvidence` 与 [context_builder.dart](../lib/features/chat/context/context_builder.dart) `facts` 投影中显式区分终态类别（`completed` / `cancelled` / `failed` / `unknownOutcome`），且送摘要前先经 `filterRevokedToolHistory` 剥离已撤权回执；摘要不可授予权限，分支切换由 `ContextBuilder.coverage()` 自动隔离。

---

### Phase 5：Writing Block（原生可编辑文案块）与统一渲染安全降级

#### 5.1 前置渲染 Bug 修复与 `<phase-draft>` 协议
- 修复 [chat_transcript.dart](../lib/features/chat/chat_transcript.dart)（`L1701`）：`useUnifiedPlainSlivers` 增加 `!hasGeneratedUi && !hasWritingBlocks` 条件，避免无工具无思考的“正文 + 自定义块”消息漏渲染。
- 新增 `lib/features/writing_block/`：
  - 协议标签：`<phase-draft id="..." title="..." kind="issue|email|article|reply|doc" revision="1" base_revision="...">\n...纯 Markdown 成稿...\n</phase-draft>`。
  - `writing_block_parser.dart`：严格跳过围栏代码块（`` ``` `` / `~~~`）与行内反引号内示例；流式末尾缓冲半截起始标签防闪烁；块内只放成稿正文，复制默认纯净原始 Markdown。
  - [message_part.dart](../lib/data/models/message_part.dart) 新增 `WritingBlockPart('writingBlock')`，与 `GeneratedUiPart` 并行在 `ModelTurnRunner` 与 `splitMessageContentSegments` 中展开；助手级 `writingBlockEnabled` 开关（默认开启，位于助手设置与 `+ → 扩展` 底板，Chat / Agent 均支持）。

#### 5.2 主键隔离、草稿冻结时机与并发冲突闭环
- **主键唯一性**：`WritingBlockStates` 主键强制为 `'$conversationId::$branchId::$messageId::$blockId'`（带四列唯一约束），即使不同消息中出现重复 `blockId` 也不互相覆写；通过 `WritingBlockRepository` 走 Phase 4.1 的分支血缘查找 + Copy-on-Write 隔离草稿与版本链。
- **统一绑定与冻结时机（核心修正）**：
  1. **点击「继续润色」**：仅在输入栏绑定目标身份引用 `WritingBlockTargetRef(conversationId, branchId, messageId, blockId, draftId, selectedVersionId)` 并聚焦主输入框（附快捷润色预设），**此时不冻结正文**，用户仍可继续微调文案块；
  2. **自然语言追问（如手改版本号后直接输入“再短点”）**：由 `WritingBlockPerceptionEngine`（纯规则、不调模型）驱动复用 `UiPerceptionChip` 视觉的「关联草稿 · `<标题>`」芯片——唯一候选且命中改写/指代规则时自动勾选，无关新话题默认不勾选，多候选不明时提示选定，用户可一键 `×` 取消；
  3. **真正提交发送瞬间（含入队/Steer 瞬间）**：
     - 先调用 `writingBlockController.flushPendingDraft()` **同步刷盘所有未落库的 160ms 防抖编辑**；
     - 读取此刻最新选中版本/手改稿 `localDraftText`，生成不可变 `FrozenWritingDraftSnapshot(targetRef, baseVersionId, contentDigest, frozenContent)` 随当次发送或持久化排队项（`queued_chat_messages.frozen_draft_snapshot_json`）独立冻结；
     - 若提交前发现绑定目标已被删除、切离当前分支或原草稿被撤销清空：阻断误发并给出清晰提示，由用户重新选择；若已在排队中而目标随后切换/继续编辑，排队项仍按其独立冻结快照执行，产出作为新版本写入冲突区，绝不覆盖用户当前编辑。
  4. **发送后并发编辑保护**：生成期间用户继续编辑（或切去其他分支再返回），迟到的 AI 新版本按冻结的 `(branchId, messageId, blockId)` 写入 `versionsJson` 并标记 `conflictPendingVersionId = newVersionId`；卡片主体**始终停留在用户手改稿**，顶栏显示柔和提示条「有新的润色版本（`vN`）」配「对比差异 / 切到新版 / 保留手改」；取消或失败保留全部草稿。
  5. **「重新生成」与安全边界**：「重新生成」沿用原始写作锚点与要求，UI 与文案区别于「继续润色」；打字、复制、切版本零模型请求；任何编辑/复制/润色均不触发发布工具。
- 历史投影（[history_resolver.dart](../lib/features/chat/context/history_resolver.dart)）：复用 `#43` `UiHistoryProjector`，近期助手消息留原稿、更早投影为摘要并支持 `read_history` 回读；未关联普通请求绝不附带 `localDraftText`。
- 巧月卡片 `writing_block_card.dart` 遵循 [DESIGN.md](../DESIGN.md)（`surface` 底、`1dp line` 描边、圆角 `14`、阅读/编辑原位切换、浅深色 ≥ 4.5:1 对比度）。

#### 5.3 生成式 UI 与文案块的统一安全降级体系（修复 11 处现存漏洞）
同时覆盖 `<phase-ui>`（[ui_parser.dart](../lib/features/generative_ui/engine/ui_parser.dart)、[ui_validator.dart](../lib/features/generative_ui/engine/ui_validator.dart)、[ui_block_host.dart](../lib/features/generative_ui/widgets/ui_block_host.dart)、[ui_node_renderer.dart](../lib/features/generative_ui/widgets/ui_node_renderer.dart)）与 `<phase-draft>`：
1. **围栏代码保护**：围栏代码块与行内反引号内的任何 `<phase-ui>` / `<phase-draft>` 示例保持 100% 原样。
2. **解析层拦截裸露标记**：
   - 修复 `ui_parser.dart:119-136`：起始标签缺 `>` 且流结束时不再回落 `textBuf` 裸露源码，封装为降级块；
   - 修复 `_XmlBodyParser.parseChildren` 读到 EOF 误判 `closed = true`；
   - `generativeUiEnabled == false`（或 `writingBlockEnabled == false`）时，若模型仍输出协议标签，在 `ModelTurnRunner` 展开阶段提取 `<fallback>` 或可读正文替换，禁止向用户暴露原始 XML；
   - 修复 `#text` 内 `{expr}` 模板插值未求值裸露问题。
3. **校验与运行期异常彻底隔离（消除红屏隐患）**：
   - `UiExpressionEngine.validateSyntax` 补全函数白名单静态校验；
   - `UiNodeRenderer` 与 `UiBlockHost._buildBodyNodes` / `UiLayoutNodeWidget._expandVisible` 为全部表达式求值与子组件渲染包裹独立 `Builder` + `try/catch (UiExprException)`，单组件失败仅局部温和降级，绝不触发 Flutter `ErrorWidget`、不影响同消息其他正常正文；
   - 若 100% 有效组件报错，自动升级为整块柔和降级；面向用户的错误文案一律脱敏（不暴露 `${node.type}` 与词法错误原文，诊断细节仅留在「查看描述 → 诊断」）。
4. **分级兜底提取链（适用于解析失败、版本不兼容、流中断、嵌套错误、组件不可用）**：
   - **第 1 级**：渲染 `<fallback>` 纯文本 / Markdown（含 `incomplete`/`cancelled` 态已到达 `<fallback>` 时）；
   - **第 2 级**：无 `<fallback>` 时由 `_synthesizePlainFallback` 从 `title`、已解析 `Text`/`Markdown`/`Stat`/`KeyValue` 节点或剥离 XML 标签与 `{expr}` 后的自然语言合成可读 Markdown 正文，卡片以柔和纸面呈现并在尾部提供低干扰「内容未完整渲染 · 查看描述」；
   - **第 3 级（完全无法提取有效正文）**：渲染克制单行兜底卡「该交互内容未能完整生成」，提供「重新生成」与「查看原始描述」按钮；同步修复 [conversation_export.dart](../lib/features/chat/conversation_export.dart) 导出时不再裸露原始协议 XML。

---

### Phase 6：全局 10 类上下文预算治理、只读预览接口与上下文调试面板扩展

#### 6.1 全局 10 类上下文预算治理（升级 `RequestPlan` 与 `ContextMeter`）
在 [request_plan.dart](../lib/providers/request_plan.dart) 与 [context_meter.dart](../lib/features/chat/context/context_meter.dart) 引入 `ContextTokenBreakdown`，细化为 **10 类独立统计分项**（同时保持本地估算与服务端 `TokenUsage` 严格分离）：

| 分项字段 | 统计范围 | 动态预算与裁剪策略 |
| --- | --- | --- |
| 1. `behaviorPromptTokens` | 共享对话规范 + 当前模式文案 | 极简稳定（v0.5 约 250–350 Token），不裁剪。 |
| 2. `assistantPersonaTokens` | 助手身份、人格、`styleOverride` 与 `systemPrompt` | 显式用户配置，不自动裁剪，超占比时在调试页预警。 |
| 3. `userInstructionsTokens` | 用户全局指令与风格偏好 | 遵循个性化与临时会话策略，不自动裁剪。 |
| 4. `dynamicMemoryAndRecallTokens` | `personalization_snapshot`（4 桶：档案/摘要、长期记忆、近期会话、项目/环境/UI 感知） | 软上限 `min(clamp(C * 0.10, 2048, 32768), remaining)`，支持跨桶借用与高相关单条截断，超窗时优先收缩。 |
| 5. `toolDefinitionsAndDiscoveryTokens` | `ChatRequest.tools` Schema + 历史 `tool_search`/`mcp_search` 发现结果 | 按模型窗口与工具总量自动选型（Phase 8）；旧发现结果随压缩或版本失效归档。 |
| 6. `runtimeEnvironmentTokens` | `<phase_runtime_context>` 运行态分区 | 按需增量发射，去噪省略空壳，保留各分区最新一条。 |
| 7. `historyAndSummaryTokens` | 对话历史正文、进度消息投影与 `ContextSummary` | 未用模块额度自然归此模块；超限时先折叠旧进度消息、再触发增量摘要压缩。 |
| 8. `structuredBlocksTokens` | 生成式 UI 源码/摘要 + Writing Block 原稿/摘要与本次冻结草稿 | 近期 2 轮留原文、更早降级为摘要；**本次关联/正在编辑的冻结草稿受绝对保护**。 |
| 9. `attachmentsAndToolResultsTokens` | 图片、文档附件与普通 `tool_result` | 旧视觉截图阶梯降级（`stepped → minimal`），大回执按 `tool_result_projection` 有界预览。 |
| 10. `outputAndReasoningReserveTokens` | `outputReserveTokens` + 推理预留 + `marginTokens (1024)` | 预留硬保护，扣除后得有效输入窗口 `C = W - O - margin`。 |

- **窗口自适应与绝对保护清单**：
  - 预算作为资源护栏，**绝不强迫模型或编排器填满预设额度**；闲置额度自动借给对话历史与工具结果。
  - **绝对受保护内容**：① 当前用户请求与最新消息；② 最近关键修正与运行中插话；③ 当前生效任务目标与最新摘要；④ 协议必需的 `tool_call`/`tool_result` 闭合配对；⑤ 本轮显式关联的 Writing Block 冻结草稿与活跃 UI 感知快照。
  - **超限阶梯裁剪与重算顺序**：`① 旧视觉截图降级 → ② 历史进度消息投影折叠 → ③ 较早 UI/Writing Block 原文降摘要 → ④ 动态记忆快照收缩 → ⑤ 过期工具发现结果归档 → ⑥ 增量上下文压缩（CompactionCoordinator）→ ⑦ 仍超窗则明确拒绝发送并提示原因`；每步后重新测量预算并校验工具调用配对。
  - 评估在 `RequestPlan` 引入已有 Rust `phase-tools` 的 `tiktoken-rs`（或语言感知校准因子）提升 10 类估算精度，若变更算法同步将 `ContextMeasurement.algorithmVersion` 从 `1` 升至 `2` 自动淘汰旧锚点。

#### 6.2 真正只读的下一轮预览接口（对齐现有源码签名）
基于对 [chat_context_coordinator.dart](../lib/features/chat/context/chat_context_coordinator.dart) 的源码核查（现有 `prepare()` 无 `measureOnly` 参数，`measure()` 丢失 `personalizationDiagnostics` 且 `inputBudget <= 0` 会抛异常）：
- 扩展 `PreparedContext` 携带 `assembledPrompt`（含 `List<PromptModuleTrace>`）与 `personalizationDiagnostics`。
- 新增显式只读入口 **`ChatContextCoordinator.previewNextTurn(...)`** → 返回 `NextTurnContextPreview`（包含 `AssembledSystemPrompt`、`ContextTokenBreakdown`、`ContextAssemblyDiagnostics`、`ContextMeasurement?`、`budgetWarning` 与即将发送的模块顺序列表）：
  - 内部复用 `prepare(...)`（`recordDiagnostics: false`）+ `CompactionCoordinator.build(force: false, measureOnly: true)`，与真实 `buildForRun` 共享 100% 装配逻辑；
  - 将 `inputBudget <= 0` 转为非致命 `budgetWarning` 展示而不崩溃；
  - 强保证：**零模型调用、零记忆写入、零写 DB、零写 `ContextDiagnosticsStore`、零触发压缩**；
  - [context_preview.dart](../lib/features/chat/context/context_preview.dart) 补充监听 `personalization` 变更以保证圆环与调试预览同步更新。

#### 6.3 扩展 `#45` 上下文调试面板与正文生命周期治理
新增 `lib/features/chat/context/request_debug_snapshot.dart` 与 `request_debug_store.dart`，升级 [context_debug_sheet.dart](../lib/features/chat/context/context_debug_sheet.dart)：
- **四协议发送边界采样（`RequestDispatchObserver`）**：挂接于四协议 Provider 完成最终发包体组装（含 `routePromptCache` 与 `mergeExtraBody`）后、交 `PhaseNetClient` / `postSseStream` 之前。
- **元数据与正文严格分离**：
  - **默认态（正文调试关闭）**：**绝不在内存保存原始请求或正文**，仅产出 `DispatchedRequestMetadataView`（协议角色与模块顺序、10 类分项估算、入选/跳过/裁剪原因、模块前缀 SHA-256 与相邻请求**首个变化模块 Diff**、响应收口后的服务端真实 `TokenUsage` 与缓存命中率——缺失一律标「未知」）。普通会话随 `model_requests.context_json` 落盘，**临时会话连元数据也仅驻内存不落盘**。
  - **显式开启正文调试后**：仅对**开启之后发出的新请求**在纯内存 `RequestDebugPayloadStore` 临时保留脱敏正文（`RequestRedactor` 剥离 API Key、Authorization、MCP 凭据、URL 敏感参数及敏感附件原始内容），受双重硬上限约束：**单会话最多 5 条 且 全局总内存 ≤ 2 MiB**（超限 LRU 淘汰）。
  - **5 类强制清理钩子**：① 关闭正文调试开关 / 关闭单次查看底板；② 切换会话；③ 删除会话/消息；④ 撤销任意记忆/跨会话/MCP/临时会话权限；⑤ **应用进入后台**（直接接入 [app.dart](../lib/app.dart) `_PhaseAppState.didChangeAppLifecycleState` 的 `paused` / `hidden` / `detached`，同时为 `ContextDiagnosticsStore` 补齐 `clearAll()` 与容量上限）。
- **四标签页调试面板**（保留 Dreaming 统计）：①「下一轮预览」（调 `previewNextTurn`）；②「本轮实际发送」（历史切换，配置变更后保留当时快照）；③「预算与缓存对比」（10 类本地估算 vs 服务端 usage 分区 + 前缀首个变化模块高亮）；④「单次正文调试」（默认关闭，显式开关，重启或未开启时置灰说明不落盘）。

---

### Phase 7：运行中交流与任务动态调整

在现有 [chat_message_queue.dart](../lib/features/chat/chat_message_queue.dart)、[chat_run_driver.dart](../lib/features/chat/runtime/chat_run_driver.dart)、[model_turn_runner.dart](../lib/features/chat/runtime/model_turn_runner.dart) 与 [turn_choreography.dart](../lib/features/chat/turn_choreography.dart) 底座上全面增强长任务交互体验。

#### 7.1 中间进度消息（Progress Message）
- **独立数据建模**：在 [message_part.dart](../lib/data/models/message_part.dart) 为 `TextPart` 新增 `TextPartKind { answer, progress }`（旧数据缺省默认按原有位置推断，100% 向下兼容），与 `ReasoningPart`、`ToolCallPart`、最终回答 `answer` 清晰区分。
- **自然产出、零死板话术**：
  - 无需发明额外 XML 进度标签或定时轮询器；模型在多步工具循环的任一子轮中先输出自然语言再调用工具（即工具轮内的文本段，对齐 OpenAI Responses `commentary` 语义），由 `ModelTurnRunner` 在收口该工具子轮时自动标为 `TextPartKind.progress`；最终无工具收口轮标为 `TextPartKind.answer`。
  - 行为触发遵循 Agent 专属行为模板（复杂任务开篇简短交代方向、出现关键发现/阶段成果/阻塞/方向调整时主动同步；简单任务和普通闲聊零强制汇报、无机械定时汇报或重复总结）。
- **UI 展现**：运行中在丝线轨道实时外露为清晰的自然语言进度段（沿用并优化 `TurnStageTextRow`），与思考折叠行、工具卡片和最终回答视觉分层；整轮完成后收拢至顶部总针脚展开区，复制按钮默认仅复制最终回答（`finalAnswer`）。
- **独立历史投影策略**（[history_resolver.dart](../lib/features/chat/context/history_resolver.dart)）：
  - **当前运行内与最近 1 个已完成轮次**：保留完整进度文本（维持连贯性与同源 `providerData` 回放）；
  - **更早的历史轮次**：若该轮已产生最终回答，则将多条历史中间进度段折叠/剥离为精简占位（严格维持工具调用与结果配对完整性，不破坏 OpenAI Responses/Anthropic/Google 协议结构），防止多轮对话重复携带过程播报。

#### 7.2 用户运行中插话与 7 类语义处理
不引入额外模型意图分类请求，通过**显式操作 + 确定性本地路由 + 轻量运行时上下文提示**处理 7 类语义：

| 用户插话语义 | 触发与识别方式 | 执行边界与宿主行为 | 后续模型衔接 |
| --- | --- | --- | --- |
| **1. 补充信息**（如“对了，重点看上下文开销”） | 生成中发送（Steer 通道） | 模型流式输出中软打断（保留已产出可见内容）；工具执行中等待当前工具完成落库后跳过同批未执行工具，落库用户消息立刻重入下一子轮。 | 附带一次性轻量运行态标记 `interjection`，模型自然回应并在剩余步骤采纳补充。 |
| **2. 修改要求**（含与既有要求冲突） | Steer 通道 | 同上，按时间正序落库。 | 按 L1 优先级覆盖冲突旧要求，调整后续步骤并避免沿用旧要求继续产出。 |
| **3. 临时插话或询问进度** | Steer 通道 | 同上，不销毁当前 `AgentRun` 与已有任务上下文。 | 先简短自然回应进度/闲聊，随后在同一运行或下一轮衔接原任务。 |
| **4. 暂停任务** | 显式暂停动作或纯短暂停指令（如仅“暂停/先停一下”） | 协作取消当前流式或可安全中止步骤，当前运行收口为 `stopped(paused)`，关联队列置 `paused = true` 保留未执行待发项。 | 用户点「继续」或再发指示后恢复。 |
| **5. 取消任务** | 显式停止按钮或纯短取消指令（如仅“取消/算了/别做了”） | 立即触发 `RunCancellation` 终止运行，队列 `pauseAfterInterruption` 防连发，并在运行终态/检查点记录显式「已取消」。 | 后续用户仅说“继续”时绝不自动重启已取消任务。 |
| **6. 替换当前目标** | Steer 通道（业务文本表达转向新目标） | 软打断当前流式 / 跳过剩余未执行旧工具，落库新消息进入下一子轮。 | 新目标覆盖旧目标，后续步骤与压缩摘要仅围绕新目标推进。 |
| **7. 排队执行新独立任务** | 显式「排队（Queue）」动作 | 完全不中断当前流式与工具，写入持久化队列；仅当前运行正常完成且无待续答后台任务时 FIFO 启动全新独立 `AgentRun`。 | 与当前运行隔离，各自独立快照。 |

#### 7.3 并发、不可逆外部操作、持久化与防重设计
1. **不可逆外部操作状态显式化**：
   - 在 [tool_call_record.dart](../lib/data/models/tool_call_record.dart) 为工具回执补充执行确定性标记 `ToolExecutionCertainty { confirmed, uncertain }`（兼容落盘于 `errorCode` / 元数据：`cancelled_uncertain` / `interrupted_uncertain`）。
   - 对于已发出的非 `GET` `http_request`、已发出远端的 MCP 写调用、已触发的远程 SSH / Android 操控命令，若期间收到取消或崩溃中断，显式标记为 `uncertain` 并在结果与 UI 中如实说明「操作已发出但结果不明，未自动撤销；继续前须先查证状态」，绝不伪装撤销、绝不静默重放。
2. **队列持久化、页面切换与重启恢复**：
   - 将 [chat_message_queue.dart](../lib/features/chat/chat_message_queue.dart) 接入新增 Drift 表 `QueuedChatMessages`（附带 `branchId`、`clientMessageId` 幂等键、独立 `frozenDraftSnapshotJson`、`paused` 状态）。
   - **原子防重**：Steer 消费（`_deliverPendingSteers`）与 Queue 出队（`_drainQueuedMessage`）在同一 SQLite 事务内完成「插入 `messages` 行（幂等校验 `clientMessageId`）+ 删除 `queued_chat_messages` 行」，根除重复发送与重复执行。
   - **分支与页面隔离**：页面切换时运行继续在 `keepAlive` 控制器内推进；出队前校验 `queued.branchId == currentActiveBranchId`，切分支后迟到出队不会落入错误分支；重启后所有未消费队列自动保持 `paused = true` 并与 `RunRecoveryController` 协同等待用户确认恢复或放弃，绝不静默发包。
   - **运行快照一致性**：每次 Steer 落库新用户消息后，同步刷新 `agent_runs.current_message_id`；`ModelTurnRunner` 仅将最终归属当前 `turnToken` 的流式块写入目标消息，杜绝迟到流式片段覆盖新子轮。

---

### Phase 8：统一工具发现与动态能力装配（混合式工具发现）

基于源码实测数据（全部 46 个内置工具总计 **43,088 B**；默认 Android 28 工具即占 **28,567 B**，其中 `browser` 4,457 B、`manage_mcp` 2,730 B、`perform_gestures` 2,556 B、`delegate_task` 2,081 B、`manage_skill` 2,071 B 等 23 个低频/重 Schema 工具占 ~66%），设计覆盖内置工具与 MCP 的混合式统一发现体系。

#### 8.1 四层工具分层模型

| 层级 | 定义 | 典型工具范围 | 注册与调用方式 |
| --- | --- | --- | --- |
| **T1 常驻高频工具** | 当前模式高频核心，首轮直接可用，顺序固定（字典序） | **Chat 模式**：`web_search`/`web_fetch`（若启）、`read_history`、`read_memory`/`write_memory`（若授）、`search_history`/`read_conversation`（若授）、`read_ui_spec`（若启）、`read_skill`（若有）、`ask_question`、`tool_search`（及 MCP 代理开启时的 `mcp_call`）。<br>**Agent 模式**：上述 + `read_file`/`edit_file`/`write_file`/`list_files` + （若可执行环境）`grep`/`find`/`shell`、`system_info`。 | 始终在 `ChatRequest.tools` 原生直连。 |
| **T2 场景自动晋升工具** | 当前运行环境或任务状态明确需要，由宿主确定性自动加载（零额外发现轮次） | 有活跃/待续答后台任务 → `task_list`/`task_output`/`task_stop`；已有活跃浏览器标签或正在继续浏览器任务 → `browser`；已启用虚拟屏会话 → `root_display`/`shizuku_display` + `capture_screen`；`update_memory`/`delete_memory`（记忆已开且近期涉及记忆管理时）。 | 运行初始化或轮前按确定状态晋升进 `ChatRequest.tools`。 |
| **T3 按需发现低频工具** | 重 Schema 低频内置工具 + 代理模式下的外部 MCP 工具 | **内置**：`browser`、`manage_mcp`、`manage_skill`、`delegate_task`、`http_request`、`android_shell`、`install_packages`、`wait_for_user`、Android 设备操控 8 工具（仅 Android 且视觉类受 `supportsImages` 门控）、`generate_image`/`generate_video`、以及 Chat 模式下的文件/Shell 工具。<br>**外部**：已绑定活跃 MCP 服务工具与资源/提示词工具。 | 首轮不下发完整 Schema；仅在 `tools` 分区以 2–4 行极简域索引提示可经 `tool_search` 发现。 |
| **T4 本运行已发现工具** | 本次运行中经 `tool_search` 命中并激活的低频工具 | **内置 T3 命中项**：轮间热激活加入 `RunConfiguration.activatedDeferredTools`；<br>**MCP 命中项**：定义留在工具结果上下文中，经 `mcp_call` 调用。 | 内置走原生工具名直接调用；MCP 走 `mcp_call`（复核见 Phase 3.2）。 |

#### 8.2 架构权衡说明：为什么内置走「轮间原生激活」而 MCP 走 `mcp_call`？
- **保留原生内置路径（相比把 46 个内置工具全部套壳 `tool_call`）**：
  - 90% 的日常 Chat/常规编码对话永远不触发 T3 发现，常驻前缀 100% 稳定，Chat 模式首轮 `tools` Schema 体积从 ~28.6 KiB 降至 ~4.5–7.5 KiB（节省 ~75%），Agent 常规编码从 ~40 KiB 降至 ~14 KiB（节省 ~65%）；
  - 一旦在任务中触发 `tool_search` 发现某个内置重工具（如 `browser` 或 `perform_gestures`），复用已跑通生产链路的 `ChatToolRuntime.refreshExtensionsIfNeeded` 热激活机制将其加入本运行 `activatedDeferredTools`，后续整轮直接走原生调用，**100% 保留专属巧月卡片、流式代码/终端预览、按动作细粒度 `ToolPermissionRule`、`app_operations`/`browser_operations` 本轮授权与命令无超时审批**，无需为 46 个工具维护套壳拆封层，也避免模型填写嵌套 JSON `arguments` 降低成功率；
  - 外部 MCP 工具数量无上限且 Schema 归属第三方，继续保持 `mcp_call` 代理执行，完全不改变顶层 `ChatRequest.tools`，既保缓存又走 Phase 3.2 完整权限复核；
  - **严格权限隔离**：`tool_search` 仅检索当前会话/助手**实际已授权且设备支持**的能力目录，发现本身绝不授予新权限，执行时仍由 `ToolExecutor` 走既有审批与策略校验。

#### 8.3 统一发现工具 `tool_search` 与可配置策略回退
- 新增 `ToolSearchTool`（`tool_search`，复用 Phase 3.1 的 `ToolCatalogSearchEngine`）：
  - 入参：`query`、`category`（`all | builtin | mcp`）、`server`（限定 MCP 服务）、`tool`（精确展开单工具）、`limit`、`offset`、`includeSchema`、`propertyPath`、`activate`（对命中的内置低频工具直接标记激活供下轮原生调用）；
  - 精简能力索引：仅按实际可用域动态拼接 2–4 行短说明（桌面端不提设备控制，无 MCP 不提 MCP），不复制任何工具清单或参数进系统提示词；
  - 上下文压缩裁掉早期发现结果或 `definitionRevision` 变更后，模型可直接重新调用 `tool_search` 刷新定义；
  - 新运行混合模式下统一注册 `tool_search`（兼容层保留对历史 `mcp_search` 记录与卡片的渲染解析）。
- **三种暴露策略 + `auto` 自动路由**（扩展 `McpToolExposureMode` 为统一 `ToolDiscoveryStrategy`：`direct` / `mcpProxyOnly` / `hybrid` / `auto`）：
  - `auto` 依据模型有效输入窗口 `C` 与全量工具 Schema 体积占比动态决策：
    - 小/标准窗口（如 `C ≤ 128K`）或全量工具 Schema 超过 `C` 的 `8%`（或总工具数 > 16）：自动选 `hybrid`；
    - 极少量可用工具（如 ≤ 12 个）或弱发现兼容模型配置：自动回退 `direct`，避免为了省几百 Token 增加额外调用轮次；
    - 用户/服务商兼容层可随时手动覆写为 `direct` / `mcpProxyOnly` / `hybrid`。
- **三策略对比基准评测**：在离线评测套件中对同一组工具与任务集，分别跑 `direct`（全量直连）、`mcpProxyOnly`（仅 MCP 代理）与 `hybrid`（混合发现），跨四协议输出对比报表：常驻 Schema 体积、发现结果 Token、累计输入 Token、额外请求轮次、TTFT、端到端延迟、服务端缓存命中率（缺失标未知）与任务成功率。

---

## 5. 验证、测试与行为评测矩阵

### 5.1 静态与生成检查（每次代码改动必跑）
```bash
dart run tool/generate_icons.dart
dart run build_runner build --delete-conflicting-outputs
dart format --output=none --set-exit-if-changed lib test
flutter analyze
git diff --check
```

### 5.2 分阶段自动化测试矩阵

| Phase | 新增 / 扩展测试文件 | 核心覆盖点 |
| --- | --- | --- |
| **前置 & P1** | `test/core/widgets/icons/qiaoyue_icons_golden_test.dart`<br>`test/data/datasources/local/chat_mode_schema_v25_upgrade_test.dart`<br>`test/features/chat/context/prompt_assembly_test.dart`<br>`test/features/chat/context/runtime_context_parts_test.dart`<br>`test/features/chat/conversation_mode_flow_test.dart` | v24→v25 迁移（旧会话→`agent`、普通新会话→`chat`、项目新会话→`agent`、旧分支兼容 `''`）；6 层冲突仲裁（明确要求覆偏好、用户维护记忆覆推断记忆、人格与交付风格分离）；顶栏 `Chat / Agent` 窄屏与项目 3 图标零溢出、运行中切换下次生效且不提权；桌面端门控、`task_*` 与 `perform_gestures` 门控；Chat 激进精简不发空壳，撤权发最小失效声明。 |
| **P2** | `test/features/assistants/behavior_template_test.dart`<br>`test/features/assistants/behavior_template_ui_test.dart` | 3 槽位独立继承/补充/替换；顺序 `行为模板 → 人格/自定义提示词 → 用户全局指令`；替换 Chat 不影响 Agent；内置升级不覆盖副本；单槽恢复默认保留人格、记忆与权限；预览无真实记忆/凭据。 |
| **P3** | `test/features/tools/tool_catalog_search_test.dart`<br>`test/features/mcp/mcp_permission_recheck_test.dart`（扩展）<br>`test/features/tools/mcp_proxy_tool_cards_test.dart`<br>`test/features/chat/context/dynamic_snapshot_invalidation_test.dart`<br>`test/providers/prefix_cache_stability_test.dart` | 超大 Schema（>24 KiB、>64 KiB、超预算）无空页、游标必然前进、合法完整 JSON 与降级；`mcp_call` 审批前与建连前复核、授权锁目标修订；同轮修改/删除记忆追加 `memory_delta` 且保前缀缓存、撤权/压缩/超预算触发重装配；Anthropic/Google 顶层缓存不击穿、OpenAI Completions 原样参数与 `include_usage` 开关/400 降级。 |
| **P4** | `test/features/chat/branch_lineage_persistence_test.dart`<br>`test/features/chat/context/task_recovery_compaction_test.dart`<br>`test/data/repositories/conversation_fork_test.dart`（扩展） | 首次分叉、多层嵌套分叉、新增/删除兄弟节点后已有 `branch_id` 零漂移与旧草稿 100% 恢复；COW 继承不串分支；Fork/Duplicate 确定性主键无冲突；目标 A→B 替换+插话+压缩恢复 B；已取消任务不因“继续”重启；超时未知结果先查证。 |
| **P5** | `test/features/writing_block/writing_block_parser_test.dart`<br>`test/features/writing_block/writing_block_freeze_and_conflict_test.dart`<br>`test/features/writing_block/writing_block_ui_test.dart`<br>`test/features/generative_ui/ui_graceful_fallback_test.dart`<br>`test/ui/chat_flow_test.dart`（扩展） | 围栏示例保留原样；提交前同步刷防抖再冻结草稿；排队请求持有独立冻结快照；目标被删/切换/撤销安全处理；不同消息重复 `blockId` 主键隔离；润色期间并发编辑+切分支不覆写手改稿；`<phase-ui>` 起始未闭合、运行期 `UiExprException`、未知标签、关闭开关、无 `<fallback>` 与导出均优雅降级不露内部标记且零崩溃。 |
| **P6** | `test/features/chat/context/context_budget_governance_test.dart`<br>`test/features/chat/context/next_turn_preview_test.dart`<br>`test/features/chat/context/request_debug_lifecycle_test.dart`<br>`test/providers/four_protocol_debug_parity_test.dart` | 10 类分项估算、动态窗口借用与 7 级超限裁剪（受保护项不误裁）；`previewNextTurn` 零模型调用/零写库/零压缩且 `inputBudget <= 0` 不崩；默认关闭零正文驻内存、开启后 5 条 + 2 MiB 上限、关闭/切会话/删数据/撤权/退后台即时清理；临时会话元数据与正文均不落盘；四协议**原始载荷逐字节一致 + 脱敏结构一致 + 敏感字段 0 泄漏**三层校验。 |
| **P7** | `test/features/chat/progress_message_projection_test.dart`<br>`test/features/chat/runtime_interjection_flow_test.dart`<br>`test/features/chat/queued_messages_persistence_test.dart` | 中间进度消息独立建模、丝线展示与历史投影折叠；7 类运行中插话语义（补充/修改冲突/临时插话/暂停/取消/换目标/排队）；流式打断与工具执行边界处理；不可逆外部操作 `uncertain` 标注与防重放；队列持久化、重启 `paused` 恢复、切分支防迟到错落与幂等防重发。 |
| **P8** | `test/features/tools/hybrid_tool_discovery_test.dart`<br>`test/features/tools/tool_search_card_test.dart`<br>`test/features/tools/tool_discovery_benchmark_test.dart` | T1–T4 分层准确、闲聊不加载低频能力说明；`tool_search` 激活内置工具后原生调用完整走专属卡片与细粒度审批、发现不提权；压缩/版本失效后自动重发现；`direct` / `mcpProxyOnly` / `hybrid` 三策略跨四协议与不同上下文窗口的 Token/轮次/延迟/缓存命中/成功率对比基准。 |

### 5.3 完整行为与端到端验收清单（15 项核心验收 + `#46` 原有 13 示例 & 10 多轮对照）
除完整执行 `#46` 原有 13 个验收示例与 10 组多轮对照测试（同一模型、相同采样参数、固定历史对比原版与 Chat 版）外，必须逐项验收以下 15 项能力：

1. 闲聊、玩笑、技术讨论与任务执行之间自然切换，无机械模板腔。
2. 助手人格与正式交付内容（Issue/邮件/技术文档）风格分离，按目标读者与任务调整。
3. 本轮明确要求覆盖旧偏好（如要求“逐步证明”），且不自动改写长期偏好记忆。
4. 长任务运行中用户补充要求（如审查 PR 时补充“重点看上下文开销”），助手自然回应并调整剩余步骤。
5. 运行中临时插话或问进度后自然回应并恢复原任务，不丢失进度、不重头执行。
6. 同轮调用记忆增删改工具后，后续请求通过增量/刷新机制不再使用已失效旧记忆，且尽量保前缀缓存。
7. 首次分叉、嵌套分叉及删除兄弟分支后，原有分支标识零漂移，旧 Writing Block 草稿与 UI 状态均可恢复。
8. 超大工具 Schema（>24 KiB / >64 KiB / 超上下文预算）可完整发现、按属性受控读取或明确降级，无空页死循环。
9. 普通闲聊不加载低频能力与冗余工作区/设备/空 Skill 说明。
10. 生成式 UI 与文案块解析失败、流中断、版本不兼容或单组件报错时仍呈可读正文，绝不暴露内部协议标记或崩溃，围栏代码示例原样保留。
11. 长对话压缩后保留生效目标、最近修正、约束、待办、已取消项与未知结果外部操作。
12. 跨不同模型、不同上下文窗口（紧凑/标准/超大）及四种协议（OpenAI Completions / OpenAI Responses / Anthropic Messages / Google Generative AI）表现一致。
13. 工具调用期间取消、撤权与外部操作结果不明时如实反馈、不伪装撤销、不越权执行、不重复提交。
14. 正文调试默认关闭零留存；开启后受 5 条与 2 MiB 限制，关闭/切会话/删数据/撤权/退后台立即清零；临时会话零调试落盘。
15. 多轮自然对话中避免机械总结、过度迎合（含原答案正确/错误双样本反迎合）、重复解释与不必要追问。

UI 改动须在浅色（素绢）与深色（墨纸）主题下完成可复现核查；具备授权 USB Android 真机时按 [AGENTS.md](../AGENTS.md) §7 打 Profile 包覆盖安装实机验收。
