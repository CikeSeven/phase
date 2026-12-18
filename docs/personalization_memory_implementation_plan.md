# Issue #48 实施方案：简化助手与个性化设置、长期记忆维护「关于你」、修复自动整理审批与记忆漏注入

> 关联 Issue：[CikeSeven/phase#48](https://github.com/CikeSeven/phase/issues/48)
> 基线版本：Drift `schemaVersion = 26`（基于已合入 `#45` 个性化记忆感知与 `#47` Chat/Agent 模式的 `main`）
> 更新日期：2026-12-18

本计划在新建工作树内按 **4 个可独立验证的递进 Phase** 单分支实施 `#48` 全部范围，Chat 与 Agent 共用个人信息和授权规则，遵循 [AGENTS.md](../AGENTS.md) 与 [DESIGN.md](../DESIGN.md)。数据库 Schema 统一执行一次保数据、幂等的 `v26 → v27` 升级。

---

## 1. 范围边界与已确认决策

| 编号 | 决策项 | 定稿方案 |
|---|---|---|
| **D1** | 向量检索（Embedding） | **本期一并实现完整的向量索引与混合语义检索**。在 `lib/providers/` 新增 `EmbeddingProvider`（支持 OpenAI 兼容 `/embeddings` 与 Google `embedContent` / `batchEmbedContents`，Anthropic 协议明确返回不支持降级）；在 `ModelRoutingRole` 新增「记忆向量」槽位（显式配置、不盲从聊天模型，支持测试连接）；写入/整理/导入后异步回填向量并记录模型键与维度防止换模型空间漂移；`LongTermMemorySource` 与 `read_memory` 共用 `MemoryRetrievalService`，带短期查询缓存、跨服务商隐私授权门控与有界超时降级，调试面板完整展示实际评分路径与降级原因。 |
| **D2** | 「关于你」编辑与事实源 | **结构化主题要点**：按主题分组展示绑定底层 `MemoryEntry` 的摘要要点与来源引用；在「关于你」中手改、锁定或删除直接操作底层记忆条目并增量刷新摘要，保证摘要与检索单一事实源，后台重归纳时跳过或保留已锁定事实。 |
| **D3** | 三项感知开关归位 | **按功能语义分散归位**且彻底独立于「暂停个性化」：项目资料感知放单项目页（[project_page.dart](../lib/features/projects/project_page.dart)）、设备环境感知（含常用时区覆盖）放「工作区 → 环境设置」（[workspaces_page.dart](../lib/features/workspace/workspaces_page.dart)）、界面状态感知随生成式 UI 能力放助手「工具与能力」与设置「扩展」区（[extensions_page.dart](../lib/features/settings/extensions_page.dart)）。 |
| **D4** | 交付节奏 | **单分支四阶段递进提交**（Phase 1 → Phase 4），每阶段完成后运行对应测试与静态检查并独立提交，最终统一全量验证与 Android Profile 真机安装验收。 |
| **D5** | 「放行」模式与主会话记忆写入 | 沿用现有规则：聊天底栏切「放行」时自动放行主会话 `ask`（仍严格遵守 `deny` 与显式工具权限规则）；后台自动更新策略与主会话写入策略完全解耦，互不锁死。 |
| **D6** | 跨会话历史回忆与长期记忆解耦 | 关闭「长期记忆」或设为 `none` 不再连带把历史聊天回忆悄悄收紧为仅同助手；跨会话概览与 `search_history`/`read_conversation` 独立遵循历史聊天策略 + 项目/助手隔离边界。 |
| **D7** | 助手简介与「帮我完善」 | 单字标识默认由名称生成；简介默认本地规则从「身份与人格」归纳并允许手改（仅用于展示）；「帮我完善」按需调用当前默认或主模型对「身份与人格」润色，保留原文可编辑。 |

---

## 2. 代码现状审查发现的隐藏缺陷（一并纳入修复）

除 `#48` 正文已列出的 6 类问题外，源码逐行核查确认了以下必须同步根治的真实缺陷：

1. **默认助手「相月」与新建助手均落入禁用记忆**：[assistant_repository.dart](../lib/data/repositories/assistant_repository.dart#L47-L60) `ensureDefault()`、`ChatController.createAssistant()` 与 [assistant_edit_page.dart](../lib/features/assistants/assistant_edit_page.dart#L66-L81) 均默认写入 `MemoryScope.disabled`；[assistant_context_policy_section.dart](../lib/features/assistants/assistant_context_policy_section.dart#L76-L113) 恢复默认覆盖会硬编码 `memoryWriteApproval: ask` 而非清空覆盖。
2. **生成式 UI 动作运行器残留旧字段判断**：[ui_tool_action_runner.dart](../lib/features/generative_ui/state/ui_tool_action_runner.dart#L150-L193) 未传 `effectivePolicy`，仅传旧字段 `memoryScope`，助手改用继承全局后会口径不一致。
3. **`isUserConfirmed` 语义倒挂且缺失独立 `locked` 字段**：主会话免审工具写入（`modelExplicitTool`）被标成 `isUserConfirmed = true`，而用户手动点击「批准写入」的 Dreaming 候选 `confirmedAt == null` 反而是 `false`，下次整理会被直接覆盖；`MemoryEntry` 缺少独立于置顶 `pinned` 的写保护锁 `locked`。
4. **遗忘抑制与变更日志缺口**：`findMatchingSuppression` 仅在 Dreaming `create` 生效，主会话写工具及 Dreaming 审批 `update/merge` 未复查；`MemoryChangeLogs` 仅存 80 字截断摘要，无变更前快照，无法实现「撤销只影响目标变更、不回滚后续手改」。
5. **Dreaming 并发、配额与临时会话边界缺陷**：`triggerManual` 绕过 `_draining` 互斥锁；`_idleTimer` 单槽位会丢失其他会话空闲整理；`updateRunningJobIfOwned` 未在 SQL 条件校验 `claimToken`；`estimateConsolidationCostUsd` 硬编码单价未对接 `ModelCostSpec`；失败任务无重试上限与退避；`setTemporary(false)` 未锚定检查点会倒灌临时会话消息进整理队列与跨会话回忆。
6. **近期会话提取恒丢最新 3 条与跨会话缺陷**：[cross_conversation_queries.dart](../lib/data/repositories/cross_conversation_queries.dart#L399-L410) 正向遍历末尾 6 条取前 3 条导致恒丢最后 3 条；`extractSearchHighlightTerms` 将连续中文整句并作单个超长词导致短追问打分 `0.0` 被过滤；`conversations.updatedAt` 在切分支、流式完成时不更新；N+1 全分支扫描易撞 `600ms` 超时；`search_history` 索引文案块/UI 但 `read_conversation` 用 `msg.text` 过滤导致命中后回读报错 `historyScope`；删除私有助手后将 `assistant_id` 置 `NULL` 导致历史对话意外对所有助手可见。
7. **工具晋升、同轮快照与裁剪链路缺口**：`t2MemoryManageTools`（`update_memory`/`delete_memory`）的 `memoryManagementCue` 全仓从未触发，hybrid 模式下「改成/忘掉」首轮不可见；`RunDynamicContextSession.invalidate()` 为死代码，Steer 插话切换目标不刷新快照；[model_turn_runner.dart](../lib/features/chat/runtime/model_turn_runner.dart#L785-L793) 收口漏传 `dynamicSession`；[tool_result_images.dart](../lib/providers/tool_result_images.dart#L125-L134) 重建 `ResolvedMessage` 漏传 `isDynamicContext` 与 `snapshotVersion`；[context_budget_governance.dart](../lib/features/chat/context/context_budget_governance.dart#L572-L599) `_shrinkDynamicMemory` 用 `substring(0, 420)` 硬切破坏闭合 XML 标签与 UTF-16 代理对；`ChatContextCoordinator` 在 `assistant == null` 时重建提示词可能重复拼接行为模板。
8. **调试面板与四协议边界**：`isOrdinaryQa` 未渲染；Tab 1 错位展示上一轮 live 诊断；Tab 2 缺少历史请求的个性化明细；OpenAI Completions 与 Gemini 在工具结果后追加 `role: user` 的 `memory_delta` 与连续 `user` 轮需逐协议核对消息顺序与工具配对。

---

## 3. 数据库 Schema v26 → v27 与数据模型迁移设计

新增幂等升级模块 `lib/data/datasources/local/memory_v27_schema_upgrade.dart`，并在 [app_database.dart](../lib/data/datasources/local/app_database.dart#L800-L815) 将 `schemaVersion` 升至 `27`（同步更新 `onUpgrade` 守卫 `from > 26 || to != 27`）。

### 3.1 表结构变更

| 表 / 列 | 变更内容 | 用途与约束 |
|---|---|---|
| `memory_entries` | 新增 `locked`（`BOOL DEFAULT 0`）、`topic`（`TEXT NOT NULL DEFAULT ''`）、`legacy_profile_field`（`TEXT NULL`）、`embedding_model_key`（`TEXT NULL`）、`embedding_dim`（`INT NULL`）、`embedding_updated_at`（`INT NULL`） | `locked` 独立控制防后台覆盖（与置顶 `pinned` 解耦）；`topic` 用于「关于你」主题分组与同维度消歧；`legacy_profile_field` 支持旧 `UserProfile` 幂等迁移与遗忘时同步清理兼容值；`embedding_model_key / embedding_dim / embedding_updated_at` 绑定已有 `embedding_json` 的向量空间版本，防止换模型后跨空间错算并驱动增量回填。 |
| `memory_change_logs` | 新增 `batch_id`（`TEXT NULL`）、`before_snapshot_json`（`TEXT NULL`）、`after_snapshot_json`（`TEXT NULL`）、`suppression_id`（`TEXT NULL`）、`undone_at`（`INT NULL`） | 完整记录变更前/后条目快照（含 `merge` 吸收的次级条目）与关联抑制记录，支持单条与批次精准撤销且不回滚后续手改。 |
| `memory_summaries` | 新增 `scope_key`（`TEXT NOT NULL DEFAULT ''`，唯一索引 `uq_memory_summaries_scope_key`）与 `structured_items_json`（`TEXT NULL`） | 根治 `owner_id NULL` 缺乏唯一约束导致的双行风险；存储按主题归纳的结构化条目（`topic`, `text`, `condition?`, `sourceEntryIds`, `sourceRevisions`, `locked`）。 |
| `conversation_digests`（新表） | `conversation_id`（PK, FK `CASCADE`）、`branch_head_id`、`last_completed_message_id`、`valid_summary_id`、`summary_covered_hash`、`title_hash`、`summary_excerpt`、`tail_verbatim_json`、`covered_until_label`、`updated_at` | 近期会话轻量概览持久化缓存，按分支头 + 末条已完成消息 + 有效摘要 + 标题哈希精确失效，消除每轮 N+1 全表扫描与 `600ms` 超时。 |
| `conversations` | 新增 `assistant_visibility_restricted`（`BOOL DEFAULT 0`） | 删除私有助手且将 `assistant_id` 置 `NULL` 时标为 `1`，防止原私有助手历史对话意外对所有助手开放。 |
| `assistants` | 复用现有 `persona` / `identity` / `style_override` / `context_policy_json` 列 | `style_override` 兼容解析结构化分项对象（`AssistantStyleOverride` JSON）与旧版纯文本；新保存统一将「身份与人格」写入 `persona` 并清空 `identity`，读取旧助手按 `identity + persona` 原顺序兼容展示，无丢数据迁移。 |

### 3.2 关键数据迁移规则（幂等、保守、不扩权）

1. **旧 `UserProfile` 迁移**：
   - 将 `GlobalPersonalizationSettings.userProfile` 中的非空项（称呼、职业、地区、常用时区、关于我、备注）幂等迁移为 `scopeType: global`、`sourceType: userExplicit`、`locked: true`、`pinned: (nickname || aboutUser)`、`legacyProfileField: <field>` 的 `MemoryEntry`。
   - **权限一致性**：若原全局记忆已关闭或读范围为 `none`，但旧档案原本启用且有内容，则保留原权限边界下的兼容读取标记，绝不扩大记忆读取范围，也不在「关于你」与兼容档案间重复注入；用户「忘掉」对应事实时同步清理记忆条目与旧档案兼容字段。
2. **后台整理与主会话审批策略拆分迁移**：
   - `DreamingConfig` 新增 `updateMode`（`MemoryUpdateMode`: `autoUpdate` / `confirmBeforeUpdate` / `explicitOnly`），`GlobalPersonalizationSettings` 新增独立写禁令边界以与主会话 `memoryWriteApproval`（`allow / ask / deny`）解耦。
   - **按原实际生效权限映射**：
     - 原 `dreaming.enabled == false` → `explicitOnly`；
     - 原 `dreaming.enabled == true` 且原 `writePolicy == reviewOnly` → `confirmBeforeUpdate`；
     - 原 `dreaming.enabled == true` 且原 `writePolicy != reviewOnly` 且原实际生效 `memoryWriteApproval == allow` → `autoUpdate`；
     - 原 `dreaming.enabled == true` 且原 `writePolicy != reviewOnly` 且原实际生效 `memoryWriteApproval != allow`（含原先选了 `autoWrite` 但主会话为 `ask` 实际仍需审批的用户）→ **`confirmBeforeUpdate`**，并记录迁移提示位允许一键切换至「自动更新」，**绝不静默提权或自动批准旧待审候选**。
3. **整理与向量模型纳入 `ModelRoutingConfig`**：
   - `ModelRoutingRole` 新增 `memoryConsolidation`（「记忆整理」）与 `memoryEmbedding`（「记忆向量」）。
   - 加载模型路由时，若 `ModelRoutingConfig.memoryConsolidation == null` 而旧 `DreamingConfig.modelSelection != null`，自动平滑迁移/回退读取；`memoryEmbedding` 默认未绑定（不跟随聊天主模型，避免向非向量模型误发 `/embeddings`），用户显式绑定支持向量的服务商与模型后启用；跨服务商安全授权 `allowCrossProvider` 留在个性化高级设置，由 `MemoryConsolidator` 与 `MemoryEmbeddingService` 统一执行模型可用性校验与跨服务商门控。
4. **助手「继承全局」保护**：
   - 保留旧助手 `contextPolicy == null` 走 `fromLegacyScope(memoryScope)` 的不扩权契约（旧助手明确关闭的记忆保持关闭）；
   - 新建助手与全新安装默认助手「相月」统一落库 `contextPolicyJson = '{}'`（全字段 `null` 继承全局）；
   - 「恢复继承」清空 `AssistantContextPolicy` 对应字段而非写死 `ask` 或 `none`。

---

## 4. 四阶段递进实施计划

### Phase 1：数据底座、迁移、审批拆解、记忆锁定与撤销

> 目标：夯实 Schema v27、策略模型、审批隔离、记忆锁定/撤销/遗忘抑制与 Dreaming 并发/费用底座。

- **Schema 与迁移**
  - 新增 `lib/data/datasources/local/memory_v27_schema_upgrade.dart`，更新 [app_database.dart](../lib/data/datasources/local/app_database.dart)、[row_mappers.dart](../lib/data/repositories/row_mappers.dart)，执行 `dart run build_runner build --delete-conflicting-outputs`。
  - 编写完整保数据迁移单测（v26 → v27：老 `UserProfile`、老助手禁用边界、原 `autoWrite+ask` 保守映射、重复运行幂等性）。
- **模型与策略解耦**
  - [personalization.dart](../lib/data/models/personalization.dart)：
    - 新增 `AssistantStyleOverride`（`language / verbosity / tone / notes / legacyFreeText`）及维度级合并方法；
    - 新增 `MemoryUpdateMode`（`autoUpdate / confirmBeforeUpdate / explicitOnly`）；
    - 解耦 `EffectiveContextPolicy` 中的 `mainSessionWriteApproval`（主会话工具审批：`allow / ask / deny`）与 `effectiveBackgroundUpdateMode`（后台整理：`autoUpdate / confirmBeforeUpdate / explicitOnly`）以及独立写禁令/受限来源诊断（`restrictionReasons`）；
    - 确保「主动注入」默认随记忆读取生效（高级设置保留独立关闭开关），「暂停个性化」不影响 `projectContextEnabled / environmentContextEnabled / uiPerceptionEnabled`。
  - [memory_entry.dart](../lib/data/models/memory_entry.dart)：增加 `locked`、`topic`、`legacyProfileField`、`embeddingModelKey`、`embeddingDim`、`embeddingUpdatedAt`；修正 `isUserConfirmed` 语义（`confirmedAt != null || sourceType == userExplicit || sourceType == userEdited`，用户审批通过的 Dreaming 条目显式写入 `confirmedAt`）；[model_request_record.dart](../lib/data/models/model_request_record.dart) 新增 `ModelRequestPurpose.memoryEmbedding`。
  - [assistant_repository.dart](../lib/data/repositories/assistant_repository.dart)：`ensureDefault()` 写入 `const AssistantContextPolicy()`；`delete()` 删除私有助手时将关联会话 `assistant_visibility_restricted = true`。
  - [ui_tool_action_runner.dart](../lib/features/generative_ui/state/ui_tool_action_runner.dart)：补齐 `effectivePolicy` 透传。
- **记忆锁定、撤销与遗忘抑制闭环**
  - [memory_repository.dart](../lib/data/repositories/memory_repository.dart) & [memory_governance.dart](../lib/data/repositories/memory_governance.dart)：
    - 写入/更新/合并/删除事务内完整落盘 `beforeSnapshotJson`、`afterSnapshotJson`、`batchId`、`suppressionId`；
    - 实现 `undoChangeLog(changeLogId)` 与 `undoBatch(batchId)`：基于乐观锁校验 `currentRevision == expectedAfterRevision`（后续已被手改的条目跳过并上报，绝不回滚后续手改）；恢复被删/合并条目时**递增 `revision`**、重建 FTS5、撤销关联 `MemorySuppression`、记录 `action = 'undo'`；
    - `delete(suppress: true)` 清理对应旧 `UserProfile` 兼容值、FTS 索引、摘要、未提交待审候选并去重写入 `MemorySuppression`；
    - `update()` 变更正文/锁定时同步失效命中该条目的待审候选，防止迟到结果覆盖新值。
  - [memory_tools.dart](../lib/features/memory/memory_tools.dart)：
    - 接入 `findMatchingSuppression` 检查（用户明确要求重新记住时支持显式解除抑制）；
    - `write_memory` / `update_memory` / `delete_memory` 尊重 `locked`（后台禁止覆盖锁定条目；主会话明确纠正时允许按新版本更新）；
    - 修复 `write_memory(mode: 'merge')` 行为并打通 `ToolPromotionContext.memoryManagementCue`（在 [chat_run_factory.dart](../lib/features/chat/runtime/chat_run_factory.dart) 注入），让「改成/忘掉」首轮即可见 `update_memory`/`delete_memory`。
- **Dreaming 审批拆解、摘要归纳与稳定性修复**
  - [memory_consolidator.dart](../lib/features/memory/dreaming/memory_consolidator.dart)、[dreaming_scheduler.dart](../lib/features/memory/dreaming/dreaming_scheduler.dart)、[memory_consolidation_repository.dart](../lib/data/repositories/memory_consolidation_repository.dart)：
    - 彻底解耦后台提交条件：`effectiveBackgroundUpdateMode == autoUpdate` 直接提交常规新增/纠正推断/去重合并/摘要更新，仅把**锁定条目冲突或无法安全消歧的显式事实冲突**留待处理；`confirmBeforeUpdate` 生成待确认建议；`explicitOnly` 不入队后台提取；
    - `approveCandidateOp` 写入时标记 `confirmedAt = now`，并复查 `findMatchingSuppression` 与 `locked`/`revision`；区分「执行失败」与「用户拒绝」状态；
    - 个人摘要按主题增量归纳（复用 Dreaming 模型与配额，产出结构化主题 JSON 并绑定 `sourceEntryIds + sourceRevisions`，失败自动回退本地确定性结构化摘要；保留全局/助手/项目三作用域独立生成与读时权限复核）；
    - 接入 `ModelRoutingRole.memoryConsolidation` 与 `ModelCostSpec` 真实费用估算；修复 `triggerManual` 串行互斥、多会话空闲计时器、SQL 级 `claimToken` 原子校验、失败退避与重试上限（单批连续失败 3 次暂停直至新消息到达）；
    - [conversation_repository.dart](../lib/data/repositories/conversation_repository.dart)：`setTemporary(false)` 时在当前消息头锚定检查点，杜绝临时聊天内容倒灌进整理队列。

### Phase 2：主动注入分层、消歧、统一检索、同轮快照与近期会话概览

> 目标：根治记忆漏注入、误删补充细节、同轮插话旧快照以及近期会话漏末尾/漏追问问题。

- **向量索引基础设施与统一记忆检索重构**
  - **协议适配层**（`lib/providers/`）：
    - 新增 `lib/providers/embedding_provider.dart`（`EmbeddingProvider` 接口、`EmbeddingRequest` / `EmbeddingBatchResult`、`EmbeddingTaskType.query / document`）并在 [provider_factory.dart](../lib/providers/provider_factory.dart) 提供工厂注入点；
    - 实现 OpenAI 兼容 `/embeddings`（`ApiProtocol.openaiCompletions` 与 `ApiProtocol.openaiResponses` 共用）与 Google Generative AI `embedContent` / `batchEmbedContents`（`ApiProtocol.googleGenerativeAi`），复用 `ProviderCredentialResolver`（多 Key、加密请求头、代理）与 `DioFailureMapper`；`ApiProtocol.anthropicMessages` 显式返回不支持状态，不隐式切协议。
  - **向量索引与回填服务**（`lib/features/memory/memory_embedding_service.dart`）：
    - 解析 `ModelRoutingRole.memoryEmbedding` 绑定并校验模型可用性与跨服务商隐私授权（临时会话、暂停个性化或未获跨服务商授权一律不发远端请求）；
    - 为主会话写入/更新、用户手改「关于你」/记忆条目、Dreaming 提交及导入条目提供**异步非阻塞向量化与分批回填**（按 `embeddingModelKey != activeModelKey || embedding == null` 增量补齐，失败退避不阻塞主流程；切换向量模型后自动识别并后台重建索引，绝不跨模型空间混算余弦）；
    - 提供按 `(activeModelKey, normalizedQuery)` 索引的有界内存 LRU 查询向量缓存，主动召回阶段带短超时保护（避免拖慢首字延迟）。
  - **统一检索服务**（`lib/features/memory/memory_retrieval_service.dart`，供 `LongTermMemorySource` 与 `MemoryTool(read)` 共用）：
    - 两条路径均调用 `MemoryRetrievalService.search(...)`，在向量可用且获准时传入匹配的 `queryEmbedding` 与 `expectedEmbeddingModelKey` 到 `MemoryRepository.searchScored`（严格校验 `entry.embeddingModelKey == expectedEmbeddingModelKey && entry.embeddingDim == queryEmbedding.length` 后才融合 `cosineSimilarity`）；否则无缝回退至 FTS5 + CJK 词元检索；
    - 返回完整结构化 `MemoryRetrievalResult`（命中列表、评分拆解、实际评分路径 `hybridVectorFts` / `ftsAndLexical`、向量降级原因 `disabledBySetting` / `unconfigured` / `unauthorized` / `unsupportedProtocol` / `modelUnavailable` / `noIndexedEntries` / `timeout` / `requestFailed`、早期过滤明细）；
    - 同步优化中文分词与自指/核心属性匹配（修复 `extractSearchHighlightTerms` 连续中文整句并词 Bug，增强短查询覆盖率）。
  - [context_query_builder.dart](../lib/features/chat/context/awareness/context_query_builder.dart)：
    - 废弃「≤14 字无工程词即判普通问答」的粗暴规则；拆分为 `isPureChitChat`（纯问候/纯算式/纯确认词）、`isSelfInfoQuery`（「我叫什么名字」「我是谁」「我住哪」「关于我」「怎么称呼我」等自指问句）、`explicitRecallCue`（修掉 `' earlier'` 前导空格）与 `hasTopicShift`；
    - 清理未使用的 `mentionsEnvironment`，统一与 `HostEnvironmentSource` 口径。
- **四层主动注入与可追踪消歧**
  - [context_sources.dart](../lib/features/chat/context/awareness/context_sources.dart) & [context_orchestrator.dart](../lib/features/chat/context/awareness/context_orchestrator.dart)：
    - 按 `#48` 第 4 节四层装配：
      1. **核心信息**：在开关和作用域允许时，优先保留称呼、稳定偏好与关键置顶约束（短问句与普通问答同样可用，按预算精炼；闲聊不要求模型反复称呼）；
      2. **个人摘要**：按当前助手/项目/全局和预算提供精简结构化主题摘要，自动去重已在核心信息中出现的条目；
      3. **近期会话概览**：开启近期会话开关后，短句与普通问答默认提供精简概览；
      4. **详细记忆与历史**：自指问句和常规对话低门槛命中详细记忆，纯闲聊减少额外详细检索；注入条目附简短引用标识（便于需要更正时定位）并按来源优先级排序。
    - **移除 `#47` 同分类相似度 ≥ 0.55 黑盒删除逻辑**：改为来源层/编排器可追踪消歧——仅对**高度同义重复**合并、对**明确同维度单值冲突**（如称呼、常住地、冲突默认设置）按来源优先级（手动/锁定 > 明确纠正 > 较新确认 > 推断）和版本号胜出，互补或带不同适用条件的条目（「通常简短」+「架构评审详细」）共存；所有早期过滤（未启用、未检索、低于阈值、作用域不符、冲突、去重）全部写入 `ContextTraceItem`（未授权数据只记策略原因，绝不暴露内容）。
- **同轮快照复用、Steer 重检与裁剪安全**
  - [run_dynamic_context_session.dart](../lib/features/chat/context/run_dynamic_context_session.dart)、[chat_context_coordinator.dart](../lib/features/chat/context/chat_context_coordinator.dart)、[chat_run_driver.dart](../lib/features/chat/runtime/chat_run_driver.dart)：
    - 普通工具循环保持冻结快照稳定；
    - `_deliverPendingSteers` 注入新插话并识别到目标/话题变化时触发受控重检（调用 `dynamicSession.invalidateForTopicShift()`），重锚定最新用户消息并召回新任务背景；
    - 普通记忆更新沿用 `memory_delta` 增量传递；遇到删除、撤权、锁定变更或来源失效时直接剔除旧内容并重建受影响部分；
    - 修复 [model_turn_runner.dart](../lib/features/chat/runtime/model_turn_runner.dart#L785-L793) `_settleAttempt` 漏传 `dynamicSession`；修复 [tool_result_images.dart](../lib/providers/tool_result_images.dart#L125-L134) 漏传 `isDynamicContext`/`snapshotVersion`；修复 [context_budget_governance.dart](../lib/features/chat/context/context_budget_governance.dart#L572-L599) `_shrinkDynamicMemory` 按 rune 与结构段落安全缩减、保留闭合标签。
- **近期会话概览与跨会话工具升级**
  - [cross_conversation_queries.dart](../lib/data/repositories/cross_conversation_queries.dart) & [cross_conversation_tools.dart](../lib/features/chat/context/cross_conversation_tools.dart)：
    - `ConversationRecallPolicy` 默认近期会话上限调整为 **10 条**（支持 1–20，覆盖 8～15 试测目标），预算紧张时优先压缩低相关旧摘要、保留最近更正与结论；
    - 实现 `ConversationDigestCache`（落 `conversation_digests` 表，SQL 递归仅查活跃分支末尾必要条数，避免全分支拉内存）：
      - 缓存键绑定 `(conversationId, activeBranchHeadId, lastCompletedMessageId, validSummaryId, titleHash)`；分支切换、编辑、删除或撤权自动失效；
      - **有有效摘要**：标明覆盖范围，提取结构化要点，并**追加覆盖边界之后的未压缩更正、决定、结果与待办**，摘要与原话重复去重，旧决定被纠正以新值为准；复用 `ContextBuilder` 同一指纹规则，不再误判多模态消息；
      - **无有效摘要**：从活跃分支末尾**逆序**选取已完成有效消息（跳过空文本），再按**时间正序**呈现，保留说话人（用户/助手），按可用预算动态分配长度，彻底修复恒丢末尾 3 条 Bug；
    - 无主题词短追问（如「那审批呢？」「继续上次的话题」）靠近期活跃度 + 同项目加权保底进入概览，不再因字面相似度 `0.0` 全被过滤；
    - 解耦跨会话权限与 `memoryEnabled`（独立遵循 `recentConversationsEnabled` / `crossConversationSearchEnabled` + 助手/项目隔离 + `assistant_visibility_restricted` 检查）；
    - 修复 `search_history` 与 `read_conversation` 可见内容口径一致（纳入文案块与生成式 UI 文本摘要），`read_conversation` 返回 `startIndex / endIndex / hasEarlier / hasLater` 并支持按方向/锚点继续翻页回读。

### Phase 3：助手编辑页、PromptAssembler、「关于你」与设置体系简化

> 目标：落地极简巧月交互，消除重复入口，打通「身份与人格」「分项风格」「关于你」与模型路由。

- **PromptAssembler 升级**
  - [prompt_assembly.dart](../lib/features/chat/context/prompt_assembly.dart)：
    - 保持装配顺序：`behavior_shared → behavior_chat/agent → assistant_identity → assistant_system_prompt → user_custom_instructions → user_style_preference`；
    - **名称始终进入助手身份段**（哪怕仅填写名称）；「身份与人格」原文只注入一次；
    - **分项风格覆盖**：解析 `AssistantStyleOverride`，仅覆盖指定维度（语言/详略/语气/补充风格），未指定维度继续继承全局 `UserPreferences`；旧版自由文本 `styleOverride` 保留原语义兼容装配，不猜测不静默改写；全局自定义指令始终生效；
    - 修复 `ChatContextCoordinator` 在 `assistant == null` 时重建提示词可能重复拼接行为模板的 Bug，并同步更新 `containsUserPersonalizationSections` / `stripUserPersonalizationSections`。
- **助手编辑页与选择器简化**
  - [assistant_edit_page.dart](../lib/features/assistants/assistant_edit_page.dart)、[assistant_context_policy_section.dart](../lib/features/assistants/assistant_context_policy_section.dart)、[assistant_picker_sheet.dart](../lib/features/assistants/assistant_picker_sheet.dart)：
    - 首屏收敛为：名称（唯一必填）、头像（单字标识默认由名称生成）、简介（可自动从身份与人格归纳并允许手改，仅展示用）、「身份与人格」单输入框（附可选「帮我完善」AI 润色）、默认模型，以及「工具与能力」「记忆与个性化」「高级设置」三个收口入口；
    - 「工具与能力」统一收纳生成式 UI、可编辑文案块、Skills、MCP；
    - 「记忆与个性化」：新建默认「继承全局」，显式展示最终生效读写范围、后台更新模式与限制来源；「恢复继承」真正清空覆盖；保留分项「交流风格覆盖」（旧自由文本提供预览转换引导）；
    - 「高级设置」收纳「自定义系统提示词」（原文编辑）与三套行为模板入口（保留继承/补充/替换/恢复及装配预览）；
    - 同步修复 `assistant_picker_sheet.dart` 展示 `avatar` 与 `bio`，清理 `chat_empty_state.dart` 硬编码名称。
- **个性化首页、「关于你」、管理记忆与设置合并**
  - [personalization_page.dart](../lib/features/settings/personalization_page.dart) & [personalization_sections.dart](../lib/features/settings/personalization_sections.dart)：
    - 移除称呼/职业/地区/时区/关于我/备注和逐项风格大表单；首屏仅保留：**总开关（暂停个性化）**、**自定义指令 + 可选基础风格**、**核心开关（参考已保存的记忆、参考历史聊天、记忆更新方式三档）**、**「关于你」卡片**（结构化主题要点、来源追溯、行内纠正/锁定/撤销）与**「管理记忆」入口**；
    - **高级设置**子页/折叠区收纳读写范围、主会话独立审批、近期会话与跨会话工具独立开关、跨服务商授权、每日费用/Token 上限、自动/手动注入预算与回溯参数；保留「关闭开关时取消在途 Dreaming 任务」钩子。
  - [memories_page.dart](../lib/features/memory/memories_page.dart) & [memory_governance_sheets.dart](../lib/features/memory/memory_governance_sheets.dart)：
    - 统一收纳记忆条目（支持锁定状态切换、来源追溯）、待确认建议（批量审批/忽略）、记忆历史与撤销（含差异对比与一键撤销）、不再记住的内容（遗忘抑制）、后台活动（整理记录）与导入导出；
    - 修复 `_toggleEnabled` 日志记错动作和 `_actionLabel` 缺失映射，补全全作用域（全局/助手/项目）摘要查看与重建；
    - 主会话显式写入/修改/忘记成功后给出轻提示（附快速撤销或查看入口）。
  - **设置首页、模型路由与感知开关归位**：
    - [settings_home_list.dart](../lib/features/settings/settings_home_list.dart) & [settings_search_results.dart](../lib/features/settings/settings_search_results.dart)：合并「记忆与个性化」重复入口（首页收口为单一入口，保留设置搜索与通知直达所有子功能）；
    - [model_routing.dart](../lib/data/models/model_routing.dart) & [model_routing_page.dart](../lib/features/settings/model_routing_page.dart)：新增 `ModelRoutingRole.memoryConsolidation`（「记忆整理」）与 `ModelRoutingRole.memoryEmbedding`（「记忆向量」，显式选择服务商与向量模型、支持自定义模型 ID 输入与一键连通/维度测试、展示当前索引覆盖进度与一键重建），不再在个性化页重复放整理模型选择器；个性化高级设置保留 `semanticHybridEnabled` 开关与跨服务商传输授权状态联动；
    - 感知开关分散归位（不受「暂停个性化」影响）：
      - 项目资料感知 → [project_page.dart](../lib/features/projects/project_page.dart)；
      - 设备环境感知（含常用时区覆盖）→ [workspaces_page.dart](../lib/features/workspace/workspaces_page.dart)；
      - 界面状态感知 → 助手「工具与能力」与 [extensions_page.dart](../lib/features/settings/extensions_page.dart) / 设置「扩展」区。
    - 同步更新 [DESIGN.md](../DESIGN.md) §9 设置信息架构描述，遵循无多余自明说明文案规范。

### Phase 4：上下文调试面板增强、四协议核对与验收评估

> 目标：让每一次漏选、裁剪、复用、降级都可解释，完成四协议与对比验收及 Android 真机检验。

- **调试面板全面升级**
  - [context_awareness_models.dart](../lib/features/chat/context/awareness/context_awareness_models.dart)、[context_debug_sheet.dart](../lib/features/chat/context/context_debug_sheet.dart)、[context_debug_tabs.dart](../lib/features/chat/context/context_debug_tabs.dart)：
    - 修复 Tab 1「下一轮预览」直接展示 `preview.personalizationDiagnostics`（不再错位展示上一轮 live）；
    - 扩展 Tab 2「本轮实际发送」：展示当前选中请求的完整 `personalization` 诊断明细，覆盖状态分类：**未启用、未检索、低于阈值、作用域不符、冲突、去重、超时、预算裁剪、快照复用、最终发送**；
    - 区分**近期会话概览**、**补充原话**与**工具回读**，记录来源、摘要覆盖范围、裁剪原因、分项 Token 与检索路径/降级原因；
    - 支持按已授权记忆定位排查（输入/选择已授权记忆 ID 查该轮入选或被过滤原因）；未授权条目只记策略原因，默认保持脱敏；修正 `RequestRedactor` 对 `next_page_token` 等非敏感字段的误脱敏；
    - 补齐 `conversation_action_menu.dart` 切换临时会话时通知 `requestDebugStoreProvider.onPermissionOrPrivacyRevoked`。
- **四协议消息序列与工具配对核对**
  - 核对 [openai_completions_provider.dart](../lib/providers/openai_completions/openai_completions_provider.dart)、[responses_decoder.dart](../lib/providers/openai_responses/responses_decoder.dart)、[anthropic_decoder.dart](../lib/providers/anthropic_messages/anthropic_decoder.dart)、[google_decoder.dart](../lib/providers/google_generative_ai/google_decoder.dart)：
    - 确保预览与发送共用组装规则，在 OpenAI Completions / OpenAI Responses / Anthropic / Gemini 四种协议下，动态快照、`memory_delta`、Steer 插话与多步工具调用均保持合法消息顺序与 `tool_call`/`tool_result` 配对。
- **固定对话集与 5 条 vs 8～15 条基准评估**
  - 编写可复现的自动化基准测试套件（归位于 `test/features/chat/context/`），对比改动前后与 5 条 vs 10 条（8～15 区间）近期概览在关键事实命中、无关记忆注入、审批次数、输入 Token、估算首字/组装开销与后台整理费用上的指标表现。

---

## 5. 验收与检查清单

每阶段及最终合入前须完成：

1. **代码与静态检查**（工作树根目录执行）：
   ```bash
   dart format --output=none --set-exit-if-changed lib test
   flutter analyze
   git diff --check
   ```
2. **自动化测试覆盖**（归位到对应模块测试文件，不建按轮次命名的测试文件）：
   - Schema v26→v27 保数据升级与幂等迁移测试（含旧 `UserProfile`、禁用记忆助手、旧审批策略保守映射）；
   - 助手创建/编辑/继承全局/分项风格覆盖/`PromptAssembler` 四协议测试；
   - 「关于你」结构化主题编辑/锁定/撤销/遗忘抑制/并发迟到结果不覆盖测试；
   - 后台自动更新 vs 更新前确认 vs 仅明确要求 + 主会话独立审批 + 临时会话隔离测试；
   - 向量索引与统一记忆检索测试（覆盖 OpenAI `/embeddings` 与 Google `embedContent` 协议适配、Anthropic 不支持降级、切换模型维度隔离与增量回填，以及主动召回与手动搜索在向量可用、不可用降级与未授权三种场景下的实际评分路径与调试信息）；
   - 主动注入四层装配（首次说「以后叫我小林」→ 新开会话问「我叫什么名字？」、互补偏好共存、Steer 切任务重检、普通工具循环快照稳定）测试；
   - 近期会话概览（末尾 6 条取最近有效正序、摘要后改选 B 接续、无词短追问、引用按需回读、分支/编辑/删消息/撤权失效、5 条 vs 10 条低预算取舍）测试；
   - UI 组件测试（浅色素绢 + 深色墨纸主题下核验助手编辑页、个性化首页、「关于你」、管理记忆、设置搜索与上下文调试面板）。
3. **Android 真机 Profile 验收**（若连接单台授权 USB 设备）：
   - 按 [AGENTS.md §7](../AGENTS.md) 构建 `app-profile.apk`、`adb -s "$DEVICE" install -r` 覆盖安装并启动，提供可复现浅/深色主题人工核验清单。
