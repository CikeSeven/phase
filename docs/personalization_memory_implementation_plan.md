# Issue #48 实施方案：简化助手与个性化设置、长期记忆维护「关于你」、修复自动整理审批与记忆漏注入

> 关联 Issue：[CikeSeven/phase#48](https://github.com/CikeSeven/phase/issues/48)
> 基线版本：Drift `schemaVersion = 26`（基于已合入 `#45` 个性化记忆感知与 `#47` Chat/Agent 模式的 `main`）
> 更新日期：2026-12-18

本计划在新建工作树内按 **4 个可独立验证的递进 Phase** 单分支实施 `#48` 全部范围，Chat 与 Agent 共用个人信息和授权规则，遵循 [AGENTS.md](../AGENTS.md) 与 [DESIGN.md](../DESIGN.md)。数据库 Schema 统一执行一次保数据、幂等的 `v26 → v27` 升级。

---

## 1. 范围边界与已确认决策

| 编号 | 决策项 | 定稿方案 |
|---|---|---|
| **D1** | 向量检索（Embedding） | 完成本地向量索引和混合检索。`memoryEmbedding` 独立绑定模型，支持 OpenAI 兼容与 Google。未配置、未授权或超时时保留本地全文和词元结果。主动召回与 `read_memory` 共用检索服务，预览不触发网络请求。 |
| **D2** | 「关于你」编辑与事实源 | `MemoryEntry` 是事实源，主题摘要可重建。单条可直接改，多来源先选具体事实。已锁定的内容保留原文与条件，后台无权改写。 |
| **D3** | 三项感知开关归位 | 三个能力开关独立于「暂停个性化」。项目资料感知放单项目页（[project_page.dart](../lib/features/projects/project_page.dart)）、设备环境感知（个人时区覆盖另受档案权限控制）放「工作区 → 环境设置」（[workspaces_page.dart](../lib/features/workspace/workspaces_page.dart)）、界面状态感知随生成式 UI 能力放助手「工具与能力」与设置「扩展」区（[extensions_page.dart](../lib/features/settings/extensions_page.dart)）。 |
| **D4** | 交付节奏 | **单分支四阶段递进提交**（Phase 1 → Phase 4），每阶段完成后运行对应测试与静态检查并独立提交，最终统一全量验证与 Android Profile 真机安装验收。 |
| **D5** | 「放行」与后台更新 | 「放行」仅跳过主会话中允许放行的 `ask`，保留 `deny` 与工具权限限制。后台按自己的三档策略运行，双方共用写入禁令和作用域限制。 |
| **D6** | 跨会话历史回忆与长期记忆解耦 | 关闭「长期记忆」或设为 `none` 不再连带把历史聊天回忆悄悄收紧为仅同助手；跨会话概览与 `search_history`/`read_conversation` 独立遵循历史聊天策略 + 项目/助手隔离边界。 |
| **D7** | 助手简介与「帮我完善」 | 单字标识默认由名称生成；简介默认本地规则从「身份与人格」归纳并允许手改（仅用于展示）；「帮我完善」按需调用当前默认或主模型对「身份与人格」润色，保留原文可编辑。 |

---

## 2. 现有实现与需要修复的问题

以下定位基于 v26。第 4 节按实施阶段列出改动，第 5 节列出可复现的验收场景。

1. **默认助手「相月」与新建助手均落入禁用记忆**：[assistant_repository.dart](../lib/data/repositories/assistant_repository.dart#L47-L60) `ensureDefault()`、`ChatController.createAssistant()` 与 [assistant_edit_page.dart](../lib/features/assistants/assistant_edit_page.dart#L66-L81) 均默认写入 `MemoryScope.disabled`；[assistant_context_policy_section.dart](../lib/features/assistants/assistant_context_policy_section.dart#L76-L113) 恢复默认覆盖会硬编码 `memoryWriteApproval: ask` 而非清空覆盖。
2. **生成式 UI 动作运行器残留旧字段判断**：[ui_tool_action_runner.dart](../lib/features/generative_ui/state/ui_tool_action_runner.dart#L150-L193) 未传 `effectivePolicy`，仅传旧字段 `memoryScope`，助手改用继承全局后会口径不一致。
3. **来源与确认混用**。`modelExplicitTool` 被 `isUserOrigin` 当作人工确认，仓储新增和工具更新还会直接写入 `confirmedAt`。手动批准的 Dreaming 候选反而可能没有确认时间。现有 `pinned` 只控制置顶，还缺独立写保护。
4. **遗忘抑制与变更日志缺口**：`findMatchingSuppression` 仅在 Dreaming `create` 生效，主会话写工具及 Dreaming 审批 `update/merge` 未复查；`MemoryChangeLogs` 仅存 80 字截断摘要，无变更前快照，无法实现「撤销只影响目标变更、不回滚后续手改」。
5. **Dreaming 并发、配额与临时会话边界缺陷**：`triggerManual` 绕过 `_draining` 互斥锁；`_idleTimer` 单槽位会丢失其他会话空闲整理；`updateRunningJobIfOwned` 未在 SQL 条件校验 `claimToken`；`estimateConsolidationCostUsd` 硬编码单价未对接 `ModelCostSpec`；失败任务无重试上限与退避；`setTemporary(false)` 未锚定检查点会倒灌临时会话消息进整理队列与跨会话回忆。
6. **近期会话漏掉最新结论**：[cross_conversation_queries.dart](../lib/data/repositories/cross_conversation_queries.dart#L399-L410) 正向遍历末尾 6 条取前 3 条，在 6 条均为有效文本时会漏掉最新 3 条；`extractSearchHighlightTerms` 将连续中文整句并作单个超长词导致短追问打分 `0.0` 被过滤；`conversations.updatedAt` 在切分支、流式完成时不更新；N+1 全分支扫描易撞 `600ms` 超时；`search_history` 索引文案块/UI 但 `read_conversation` 用 `msg.text` 过滤导致命中后回读报错 `historyScope`；删除私有助手后将 `assistant_id` 置 `NULL` 导致历史对话意外对所有助手可见。
7. **工具晋升、同轮快照与裁剪链路缺口**：`t2MemoryManageTools`（`update_memory`/`delete_memory`）的 `memoryManagementCue` 全仓从未触发，hybrid 模式下「改成/忘掉」首轮不可见；`RunDynamicContextSession.invalidate()` 为死代码，Steer 插话切换目标不刷新快照；[model_turn_runner.dart](../lib/features/chat/runtime/model_turn_runner.dart#L785-L793) 收口漏传 `dynamicSession`；[tool_result_images.dart](../lib/providers/tool_result_images.dart#L125-L134) 重建 `ResolvedMessage` 漏传 `isDynamicContext` 与 `snapshotVersion`；[context_budget_governance.dart](../lib/features/chat/context/context_budget_governance.dart#L572-L599) `_shrinkDynamicMemory` 用 `substring(0, 420)` 硬切破坏闭合 XML 标签与 UTF-16 代理对；`ChatContextCoordinator` 在 `assistant == null` 时重建提示词可能重复拼接行为模板。
8. **调试面板与四协议边界**：`isOrdinaryQa` 未渲染；Tab 1 错位展示上一轮 live 诊断；Tab 2 缺少历史请求的个性化明细；OpenAI Completions 与 Gemini 在工具结果后追加 `role: user` 的 `memory_delta` 与连续 `user` 轮需逐协议核对消息顺序与工具配对。
9. **正文更新后可能沿用旧向量**。[memory_repository.dart](../lib/data/repositories/memory_repository.dart) 的 `update()` 在未传向量时沿用 `existing.embedding`，合并路径也需要同步失效。`searchScored` 和 `findConflicts` 都要验证向量对应的模型、维度和正文。

---

## 3. 数据库 Schema v26 → v27 与数据模型迁移设计

在 `lib/data/datasources/local/memory_v27_schema_upgrade.dart` 实现幂等迁移。[app_database.dart](../lib/data/datasources/local/app_database.dart#L800-L815) 升至 `schemaVersion = 27`，保留最低版本检查，拒绝条件改为 `from < 10 || from > 26 || to != 27`。更早的受支持版本先执行原升级链，再执行 v27。新建库与升级库共用最终表定义和索引。

### 3.1 表结构变更

| 表 / 列 | 变更内容 | 用途与约束 |
|---|---|---|
| `memory_entries` | 新增 `locked`（默认 `false`）、`topic`（默认空串）、`legacy_profile_field`（可空）、`legacy_confirmation_unknown`（默认 `false`）和可空的 `embedding_blob`、`embedding_model_key`、`embedding_dim`、`embedding_content_hash`、`embedding_updated_at` | 锁定与置顶独立。向量用小端 Float32 存储，字节数须等于维度 × 4。原 `embedding_json` 仅作迁移兼容。 |
| `memory_change_logs` | 新增可空的 `batch_id`、`operation_id`、`before_snapshot_json`、`after_snapshot_json`、`suppression_id`、`undo_expires_at`、`undone_at` | 复用 `previous_revision` / `new_revision`，为一次操作触及的每个 ID 保存业务字段与版本。合并记录主次条目，快照不含向量和索引。对 `(memory_id, new_revision)` 建查询索引，删除事件也分配新版本。 |
| `memory_summaries` | 新增 `scope_key`（`TEXT NOT NULL DEFAULT ''`，应用写入必填）、`structured_items_json`（可空），创建唯一索引 `uq_memory_summaries_scope_key` | 每个作用域一份摘要。要点保存 `topic`、`text`、`condition`、`sourceEntryIds`、`sourceRevisions`，锁定状态取自当前来源。 |
| `conversation_digests`（新表） | `conversation_id`（主键，外键级联删除）、`branch_head_id`、`last_completed_message_id`、`valid_summary_id`、`summary_covered_hash`、`summary_hash`、`tail_hash`、`title_hash`、`source_version`、`summary_excerpt`、`tail_verbatim_json`、`covered_until_label`、`updated_at` | 只存可跨会话引用的来源片段和覆盖范围。每个会话缓存当前活跃分支，读时重新核验可见性。 |
| `conversations` | 新增 `assistant_visibility_restricted`（默认 `false`）、`digest_source_version`（默认 `0`） | 删除私有助手时先保留限制，再清空 `assistant_id`。影响概览内容或可见性的写入在同一事务递增版本。 |
| `messages`、`queued_chat_messages` | 新增 `was_temporary`（默认 `false`） | 按消息记录写入时的临时状态，已标记的消息不随会话恢复普通模式而解禁。 |
| `assistants` | 复用现有 `persona` / `identity` / `style_override` / `context_policy_json` 列 | `style_override` 兼容解析结构化分项对象（`AssistantStyleOverride` JSON）与旧版纯文本；新保存统一将「身份与人格」写入 `persona` 并清空 `identity`，读取旧助手按 `identity + persona` 原顺序兼容展示，无丢数据迁移。 |

### 3.2 升级顺序与数据一致性

1. **先加列，再建唯一索引**。在迁移事务内检查已有表、列与索引。仅迁移期间允许 `scope_key` 使用空串默认值，按固定格式 `jsonEncode([scopeType.name, ownerId])` 回填，全局统一为 `["global",null]`。助手、项目缺少所有者的异常摘要从派生表移除，禁止归入全局。
2. **按作用域去重**。优先保留来源、版本均有效的最新摘要，用 `version`、`updatedAt`、`id` 确定顺序。无可用记录则移除无效摘要，待升级完成后从已提交条目重建。验证无空键、无重复后再建 `uq_memory_summaries_scope_key`。新建、保存、导入及重建统一用同一函数生成键并按键更新。
3. **迁移来源与索引**。为升级时仍处于临时状态的会话标记现有消息和排队输入，清除相关检索索引和不可复用的摘要。v26 未记录已恢复普通模式的历史临时区间，能从现存元数据识别的部分补标，无法还原的区间列为迁移限制。仅将模型、维度和正文指纹均可核验的旧 JSON 转为 BLOB，其余按缺失处理，升级过程不发网络请求。
4. **写入配置迁移标记**。数据库内的配置和条目在同一事务提交，失败整体回滚。分开存储的模型路由按版本幂等迁移，确认新值持久化后再停用旧回退。重启和重复执行都不能重建已删除的档案或重置用户新设置。

### 3.3 旧设置与授权迁移

1. **档案字段只保留一个事实源**
   - 从 `GlobalPersonalizationSettings.profile`（持久化键 `profile`）读取非空的 `nickname / occupation / location / timezone / aboutUser / notes`。每个字段仅迁移一次，生成 `global`、`userExplicit`、`locked: true` 的条目，记录 `legacyProfileField`，仅称呼和「关于我」默认置顶。保留旧值直到校验成功。
   - 读取时先检查 `userProfileEnabled`，再看记忆范围。允许全局记忆时只注入一次。旧档案可用但记忆关闭、`none` 或 `assistantOnly` 时，仅沿原档案通道读取对应字段，不开放全局记忆搜索。`disableUserProfile`、临时会话或暂停个性化时，核心信息、摘要、检索工具与时区覆盖都不能绕过该限制。
   - 兼容通道按字段引用当前条目。纠正、停用或遗忘同步更新兼容状态，禁止从旧配置回填原文。新的普通记忆不继承档案豁免。
2. **按原实际生效权限拆分后台整理与主会话审批**
   - `DreamingConfig.updateMode` 使用 `autoUpdate / confirmBeforeUpdate / explicitOnly`。在 `GlobalPersonalizationSettings` 和 `AssistantContextPolicy` 中分别记录写入禁令。主会话工具继续使用 `allow / ask / deny`。迁移按下表从上到下匹配。

   | v26 有效条件 | v27 结果 |
   |---|---|
   | 原有全局或助手明确禁止写入（`deny`） | 对应层保留写禁令和工具拒绝，后台不可提交或生成待批操作。 |
   | 原 `dreaming.enabled == false` 或助手关闭自动整理 | 对应层采用 `explicitOnly` 或保留禁用覆盖。 |
   | 原 `reviewOnly`，或 `approvalRequired / autoWrite` 且实际为 `ask` | `confirmBeforeUpdate`，允许用户主动切换到自动更新。 |
   | 原 `approvalRequired / autoWrite` 且实际为 `allow` | `autoUpdate`，其余限制继续生效。 |

   - 先按全局配置迁移，再为原本更严格的助手保留覆盖。例如全局 `allow`、助手 `ask`，该助手仍需确认。会话暂停、临时状态和范围收窄只在运行时限制，不能写成全局配置。旧待审候选保持待审，切换模式不自动批准。
   - 在途任务取 `scopeSnapshot` 与当前策略的交集。旧快照缺失新字段时按旧权限保守映射，无法证明获准自动提交时不得自动写入。发送前和提交前均复查，收紧后立即生效，放宽只影响新任务。
3. **独立迁移整理与向量模型**
   - `ModelRoutingRole` 新增 `memoryConsolidation` 与 `memoryEmbedding`。仅在整理槽位尚未迁移且为空时读取旧 `DreamingConfig.modelSelection`，保留用户已有选择和主动清空行为。
   - `memoryEmbedding` 默认未绑定。`semanticHybridEnabled`、聊天模型选择和旧 Dreaming 的 `allowCrossProvider` 均不授权向量服务出站。旧授权继续仅服务于整理。向量服务按用途、目标服务商与端点、数据范围保存授权，区分查询文本、后续记忆和历史回填。切换目标或扩大范围需要重新授权，已授权范围内无需逐条批准。
4. **助手继承全局**
   - 保留旧助手 `contextPolicy == null` 走 `fromLegacyScope(memoryScope)` 的不扩权契约（旧助手明确关闭的记忆保持关闭）；
   - 新建助手与全新安装默认助手「相月」统一落库 `contextPolicyJson = '{}'`（全字段 `null` 继承全局）；
   - 「恢复继承」清空 `AssistantContextPolicy` 对应字段而非写死 `ask` 或 `none`。

---

## 4. 四阶段递进实施计划

### Phase 1：数据底座、迁移、审批拆解、记忆锁定与撤销

> 目标：夯实 Schema v27、策略模型、审批隔离、记忆锁定/撤销/遗忘抑制与 Dreaming 并发/费用底座。

- **Schema 与迁移**
  - 新增 `lib/data/datasources/local/memory_v27_schema_upgrade.dart`，更新 [app_database.dart](../lib/data/datasources/local/app_database.dart)、[row_mappers.dart](../lib/data/repositories/row_mappers.dart)，执行 `dart run build_runner build --delete-conflicting-outputs`。
  - 分别验证新建库、v26 升级和旧版连续升级。测试同时包含多作用域、重复全局摘要、空档案、旧助手及待审任务，比较升级前后原始条目与有效权限。
- **模型与策略解耦**
  - [personalization.dart](../lib/data/models/personalization.dart)：
    - 新增 `AssistantStyleOverride`（`language / verbosity / tone / notes / legacyFreeText`）及维度级合并方法；
    - 新增 `MemoryUpdateMode`，为助手提供可空的后台模式覆盖。默认继承，局部只允许收紧。
    - `EffectiveContextPolicy` 先求总开关、写禁令、作用域和会话限制的交集，再分别解析 `mainSessionWriteApproval`、`effectiveBackgroundUpdateMode` 与 `restrictionReasons`。拆开 `canWriteMemory` 的工具与后台判断，覆盖调度、手动整理、`_commitValidatedOp` 和候选审批，禁止后台再以主会话 `allow` 为提交条件。
    - 确保「主动注入」默认随记忆读取生效（高级设置保留独立关闭开关），「暂停个性化」不影响 `projectContextEnabled / environmentContextEnabled / uiPerceptionEnabled`。
  - [memory_entry.dart](../lib/data/models/memory_entry.dart) 与映射层补齐 §3.1 字段。[model_request_record.dart](../lib/data/models/model_request_record.dart) 新增 `ModelRequestPurpose.memoryEmbedding`。
  - **确认只属于当前事实版本**。`isUserConfirmed` 依据用户直接录入、手改或对具体内容的明确批准判定。`modelExplicitTool` 可表示来源，不能单独作为批准证据。同步修改 `MemoryRepository.add/update/merge` 和工具调用方，移除按 `isUserOrigin`、`actor` 或传入正文直接补当前时间的逻辑。
    - 人工确认的工具预览和 `approveCandidateOp` 将批准结果绑定到实际提交内容，写 `confirmedAt`。`allow`、自动放行和后台自动写入不补确认。仅改置顶等元数据保留确认，改写事实或合并出新正文时重新判定，不沿用旧确认时间。
    - v26 仅在审批记录能对应到该版本时回填确认。来源不明的旧工具时间戳保留原值并标记 `legacyConfirmationUnknown`，不计作人工确认，后台仍保护旧事实。明确批准或手改对应事实后清除该标记。
  - [assistant_repository.dart](../lib/data/repositories/assistant_repository.dart)：`ensureDefault()` 仅在新建时写入 `const AssistantContextPolicy()`；`delete()` 删除私有助手时将关联会话 `assistant_visibility_restricted = true`。
  - [ui_tool_action_runner.dart](../lib/features/generative_ui/state/ui_tool_action_runner.dart)：补齐 `effectivePolicy` 透传。
- **记忆锁定、撤销与遗忘抑制闭环**
  - [memory_repository.dart](../lib/data/repositories/memory_repository.dart) & [memory_governance.dart](../lib/data/repositories/memory_governance.dart)：
    - 一次业务操作使用一个 `operationId`，批次内可有多次操作。条目、日志、索引失效与抑制关系同事务提交。删除和被合并项用 `newRevision = previousRevision + 1` 记录删除事件，合并前后的所有 ID 归属同一操作。
    - `undoChangeLog` 按操作撤销。先验证当前权限、所有者和全部目标。存活条目须匹配提交后的 `revision`，已删除条目须仍缺失且该删除事件仍为该 ID 最近一次变更。ID 被复用、任一主次条目已变更或重复撤销时，整次操作跳过并给出原因。
    - `undoBatch` 逆序处理，涉及同一条目的连续操作先合并校验，互不相关的操作可分别成功。恢复后分配比历史最大值更大的 `revision`，重建 FTS、失效摘要与向量，记录 `undo` 和 `undoneAt`。仅解除本操作创建且仍独占的抑制，保留后续或共享抑制。缺少快照的旧日志仅供查看。
    - **遗忘与可撤销删除**。`delete(suppress: true)` 同步清理旧档案、FTS、向量、摘要、候选、概览、在途任务和动态快照，按作用域、来源及事实指纹抑制重建。对历史摘要、检索片段、原话回读应用同一过滤，无法安全拆分的片段不注入。用户仍可在原会话查看聊天记录。
    - 撤销所需的最小快照只存加密库，按统一的时间与容量上限设置 `undoExpiresAt`，不参与模型上下文、普通导出和调试。遗忘时清理含旧正文的其他历史快照与日志摘要。到期、达到容量上限或用户选择「彻底清除」时销毁对应可恢复副本，仅保留不含原文的必要抑制指纹、来源标识和审计元数据。界面说明可撤销期限和原会话保留范围。
    - 写入事务统一复查 `locked`、版本、作用域及 `findMatchingSuppression`，覆盖工具、后台新增、替换、合并、人工审批和导入。编辑、停用、上锁或删除使相关待审候选失效。后台不得通过新建同一事实、合并次项或改写摘要绕过锁定。
  - [memory_tools.dart](../lib/features/memory/memory_tools.dart)：
    - 只有用户明确要求重新记住该事实时才解除匹配的抑制，解除与新写入同事务完成。审批、放行或模型自行声明不能代替此意图。
    - `write_memory` / `update_memory` / `delete_memory` 遵守写禁令与工具审批。用户明确纠正或遗忘时定位目标并校验版本，纠正后保留原锁定状态。
    - 修复 `write_memory(mode: 'merge')` 行为并打通 `ToolPromotionContext.memoryManagementCue`（在 [chat_run_factory.dart](../lib/features/chat/runtime/chat_run_factory.dart) 注入），让「改成/忘掉」首轮即可见 `update_memory`/`delete_memory`。
- **Dreaming 审批拆解、摘要归纳与稳定性修复**
  - [memory_consolidator.dart](../lib/features/memory/dreaming/memory_consolidator.dart)、[dreaming_scheduler.dart](../lib/features/memory/dreaming/dreaming_scheduler.dart)、[memory_consolidation_repository.dart](../lib/data/repositories/memory_consolidation_repository.dart)：
    - `autoUpdate` 直接提交常规新增、纠正推断、去重合并和摘要更新。调整 `_conflictsWithUserConfirmed`，保留已确认的事实与条件，只把锁定冲突或无法消歧的显式事实冲突留待处理。`confirmBeforeUpdate` 只生成建议，批准前不得进入检索和摘要。`explicitOnly` 不触发后台提取。
    - `approveCandidateOp` 重新校验来源消息、作用域、抑制和目标版本，批准已过期的建议不能覆盖新值。区分过期、执行失败和用户拒绝。后台不得改写助手人格、全局指令、行为模板或权限。
    - 个人摘要仅从已提交、启用、未过期且获准的来源按全局、助手、项目分开生成。复用整理模型与配额，按主题增量更新。每条要点绑定来源 ID 和版本，提交及读取均复核。锁定事实保留原文与条件，主题预算优先保留稳定偏好，避免无关新条目挤出核心事实。模型失败时使用仍有效的旧要点，其余按本地规则生成。
    - **多来源编辑**。单来源直接写对应条目。多来源先展示各条事实与适用条件，由用户选择要修改、锁定或删除的对象。一次提交校验所选版本并原子更新，冲突时刷新差异，未选项保持不变。只重建受影响主题，不能把整段归纳写回所有来源。
    - `ModelRoutingRole.memoryConsolidation` 与 `ModelCostSpec` 统一费用口径。`triggerManual` 和调度共用互斥逻辑，空闲计时按会话管理。SQL 更新同时匹配任务 ID、运行状态和 `claimToken`，失去所有权时回滚提交及检查点。失败退避，单批连续失败 3 次后暂停至新消息到达。
- **临时消息在恢复普通模式后仍保持隔离**
  - [conversation_repository.dart](../lib/data/repositories/conversation_repository.dart) 开启临时模式时取消任务，失效历史索引、概览和快照。会话处于临时模式期间整体禁止个人记忆与跨会话读写。恢复普通模式时在当前头部锚定整理检查点，保留原有临时标记。
  - 入队、插话、流式写入、工具结果、复制和分支派生均继承来源的临时标记。消息落库取入队、生成与保存期间临时状态的并集。编辑临时消息不会清除标记，含临时来源的派生摘要不得用于其他会话。
  - 整理、摘要、历史 FTS 的写入和查询、概览、`search_history`、`read_conversation` 共用来源过滤。旧检查点丢失、切换分支或重建索引时仍排除临时消息。原会话内保留正常可见的上下文。恢复后生成的聊天标题和跨会话摘要也只能引用合格来源，来源不明的自动标题用中性标题替代。

### Phase 2：主动注入分层、消歧、统一检索、同轮快照与近期会话概览

> 目标是让短句能接续最新决定，详细检索不过度消耗上下文。检索超时仍保留本地命中，预览与计量无外部副作用。

- **向量索引基础设施与统一记忆检索重构**
  - **协议适配层**（`lib/providers/`）：
    - 新增 `lib/providers/embedding_provider.dart`（`EmbeddingProvider` 接口、`EmbeddingRequest` / `EmbeddingBatchResult`、`EmbeddingTaskType.query / document`）并在 [provider_factory.dart](../lib/providers/provider_factory.dart) 提供工厂注入点。端侧实现可复用同一接口。
    - 实现 OpenAI 兼容 `/embeddings`（`ApiProtocol.openaiCompletions` 与 `ApiProtocol.openaiResponses` 共用）与 Google Generative AI `embedContent` / `batchEmbedContents`（`ApiProtocol.googleGenerativeAi`），复用 `ProviderCredentialResolver`（多 Key、加密请求头、代理）与 `DioFailureMapper`；`ApiProtocol.anthropicMessages` 显式返回不支持状态，不隐式切协议。
    - 校验响应数量、原始输入序号、维度、有限值及非零范数。按协议将每条向量对应回输入，不能确认映射的批次不写入。`modelKey` 由服务商配置标识、端点指纹、模型 ID / 版本、输出维度与配对的查询 / 文档编码配置生成，不含密钥。相同维度的不同模型也不得混算。
  - **向量索引与回填服务**（`lib/features/memory/memory_embedding_service.dart`）：
    - 发送前校验目标与 §3.3 的授权、来源范围、条目有效性和预算。临时会话、暂停个性化、未绑定或未获准时零远端请求。导入、来源不明和历史补索引须有覆盖该批数据的授权，不能套用当前聊天模型的权限。按批次估算 Token 和费用，超限暂停，失败退避，支持取消和断点续建。
    - **先失效，再异步补齐**。对规范化后的实际向量输入计算 `embeddingContentHash`。新增、替换、合并、手改、整理、导入和撤销共用写入逻辑。正文或编码输入变化时，同事务清空旧 BLOB、兼容 JSON 和向量元数据。有效向量缺失、模型键、维度或指纹不匹配时按批补齐，删除或停用时取消任务。重启可扫描缺口，不阻塞聊天写入。
    - **拒绝迟到写回**。任务记录条目 ID、`revision`、输入指纹、目标模型键与授权版本。在同一提交事务中复核模型、授权、来源、内容指纹、启用状态和有效期，按 ID 与版本做条件更新。路由切换与撤权同步递增配置版本，旧任务即使切回原模型也不能写回。影响行数为零即丢弃结果。仅写向量列，不触碰业务 `revision`、`updatedAt`、确认状态、摘要和撤销日志。元数据变化导致旧任务失效时按当前版本重新判断是否仍需回填。
    - 查询向量使用有条数、字节和 TTL 上限的内存 LRU。键包括模型键、查询任务类型、当前数据空间、助手 / 项目 / 会话权限范围、授权版本和规范化查询的摘要，不持久化查询原文。撤权、暂停、遗忘或换模型即失效，取消请求并阻止迟到结果重新填充。
  - **统一检索与超时处理**（`lib/features/memory/memory_retrieval_service.dart`）
    - `LongTermMemorySource` 和 `read_memory` 共用 `MemoryRetrievalService.search`。先过滤未授权、已过期、已停用或被抑制的来源，再并行执行本地 FTS5 / CJK 词元检索和获准的向量查询。没有同空间可用条目时跳过远端请求。远端只发送获准的最小查询文本，不直接发送拼入项目名和历史提示的 `retrievalQuery`。
    - `searchScored` 和 `findConflicts` 共用向量校验，核对 `expectedEmbeddingModelKey`、维度、指纹及数值有效性。只对有效行计算余弦，其余行保留本地评分。向量候选可独立进入结果，覆盖无共同关键词的同义问法。候选按批读取，避免全库 JSON 解码和主线程重复扫描，按实测将计算移至后台 isolate。
    - 从 `ContextOrchestrator` 传递剩余时间。当前来源上限为 `600 ms`，向量等待初始上限取 `min(450 ms, 剩余时间 − 合并预留)`，不足时直接走本地。核心信息和本地结果就绪后立即保留，超时或错误仅放弃向量分支，不能让外层 `.timeout` 丢掉整个记忆来源。迟到响应不得改变已冻结快照。
    - `MemoryRetrievalResult` 记录命中、分数构成、实际参与评分的路径 `hybridVectorFts / ftsAndLexical` 和过滤原因。区分 `disabledBySetting / unconfigured / unauthorized / unsupportedProtocol / modelUnavailable / noIndexedEntries / invalidVector / timeout / requestFailed / previewLocalOnly`。仅开启开关或发起请求不能标为混合命中。
    - **只读预览**。从 `ChatContextCoordinator` 经编排器、`ContextGatherRequest` 向检索和概览服务透传实际发送、工具调用、预览或 `measureOnly` 意图。预览和预算测量只能读取已授权本地数据与有效缓存，禁止出站、回填、建缓存、更新访问记录或写入真实请求诊断。未命中缓存时展示本地估算。发送前按实时权限重算。
    - 优化 `extractSearchHighlightTerms` 的中文分词、自指与核心属性匹配，避免连续中文整句被作为单个超长词。
  - [context_query_builder.dart](../lib/features/chat/context/awareness/context_query_builder.dart)：
    - 移除仅按短句长度跳过检索的规则。通过本地规则区分 `isPureChitChat`（问候、纯算式、确认词）、`isSelfInfoQuery`（「我叫什么名字」「我是谁」「我住哪」）、`explicitRecallCue`（修正 ` earlier` 前导空格）与 `hasTopicShift`，不为每句话额外调用分类模型。
    - 清理未使用的 `mentionsEnvironment`，统一与 `HostEnvironmentSource` 口径。
- **四层主动注入与可追踪消歧**
  - [context_sources.dart](../lib/features/chat/context/awareness/context_sources.dart) & [context_orchestrator.dart](../lib/features/chat/context/awareness/context_orchestrator.dart)：
    - 按 `#48` 第 4 节四层装配：
      1. **核心信息**：在开关和作用域允许时，优先保留称呼、稳定偏好与关键置顶约束（短问句与普通问答同样可用，按预算精炼；闲聊不要求模型反复称呼）；
      2. **个人摘要**：按当前助手/项目/全局和预算提供精简结构化主题摘要，自动去重已在核心信息中出现的条目；
      3. **近期会话概览**：开启近期会话开关后，短句与普通问答默认提供精简概览；
      4. **详细记忆与历史**：自指问句和常规对话低门槛命中详细记忆，纯闲聊减少额外详细检索；注入条目附简短引用标识（便于需要更正时定位）并按来源优先级排序。
    - **两次去重共用一套判断**。同时调整 `LongTermMemorySource` 同分类 `0.55` 过滤和编排器同来源 `0.85` 去重。相似度仅用于找候选，置顶只影响展示和预算优先级。相同 ID 或事实、条件和时效都一致时合并。单值冲突在同一适用范围内按手动 / 锁定、明确纠正、较新确认、推断的顺序处理。不同项目、时间或适用条件保留各自范围，例如「通常简短」和「架构评审详细」共存。
    - `ContextTraceItem` 记录未启用、未检索、低于阈值、范围不符、冲突和去重原因。冲突时可追溯获选版本。未授权数据只记策略原因。
- **同轮快照复用、Steer 重检与裁剪安全**
  - [run_dynamic_context_session.dart](../lib/features/chat/context/run_dynamic_context_session.dart)、[chat_context_coordinator.dart](../lib/features/chat/context/chat_context_coordinator.dart)、[chat_run_driver.dart](../lib/features/chat/runtime/chat_run_driver.dart)：
    - 普通工具循环保持冻结快照稳定；
    - `_deliverPendingSteers` 注入新插话并识别到目标/话题变化时触发受控重检（调用 `dynamicSession.invalidateForTopicShift()`），重锚定最新用户消息并召回新任务背景；
    - 普通更正通过 `memory_delta` 替换对应旧值。删除、撤权、锁定变化或来源失效优先于快照复用，下一次请求前移除旧条目、引用及已排队的增量，重建受影响部分。过期异步结果不得写回新快照。
    - 修复 [model_turn_runner.dart](../lib/features/chat/runtime/model_turn_runner.dart#L785-L793) `_settleAttempt` 漏传 `dynamicSession`；修复 [tool_result_images.dart](../lib/providers/tool_result_images.dart#L125-L134) 漏传 `isDynamicContext`/`snapshotVersion`；修复 [context_budget_governance.dart](../lib/features/chat/context/context_budget_governance.dart#L572-L599) `_shrinkDynamicMemory` 按 rune 与结构段落安全缩减、保留闭合标签。
- **近期会话概览与跨会话工具升级**
  - [cross_conversation_queries.dart](../lib/data/repositories/cross_conversation_queries.dart) & [cross_conversation_tools.dart](../lib/features/chat/context/cross_conversation_tools.dart)：
    - `ConversationRecallPolicy` 仅对新配置默认取最近 **10 个获准会话**（支持 1–20）。保留已有上限、回溯天数和动态预算。先排除当前、临时、无权访问的助手 / 项目 / 分支，再按活跃时间、同项目和话题相关性排序。数量不足不补齐，预算紧张先压缩低相关旧摘要，保留最近更正与结论。
    - 实现 `ConversationDigestCache`。批量读取候选会话元数据与缓存，冷启动时仅查询缺失会话活跃分支所需的消息。用统一的时间和 Token 预算限制扫描，优先返回已完成的概览，不额外调用模型。
      - 缓存校验覆盖分支头、末条已完成消息、有效摘要 ID / 正文 / 覆盖指纹、标题，以及末尾各条消息的 ID、角色、完成状态和可见内容指纹。文案块、界面文字和附件引用使用与 `ContextBuilder` 一致的表示。即使消息 ID 未变，原地编辑也会失效。
      - 消息完成、编辑、删除、切换分支、摘要变化及可见性变更在源事务内递增 `digest_source_version`。完成消息和切分支同时更新会话活跃时间，读取缓存不更新时间。命中时复核当前权限和版本。回填时按源版本、分支头与授权版本条件写入，防止撤权、删除后旧任务重新填回。按需对缓存片段做当前权限裁剪，禁止复用其他权限下的最终提示词。
      - **有有效摘要**时标注覆盖边界，追加之后的更正、决定、结果和待办。摘要与原话去重，决定由 A 改成 B 时优先保留 B。来源缺失、过期或混有未授权内容时弃用对应摘要，转向有效原话。
      - **无有效摘要**时从末尾向前选取已完成且有可见内容的消息，再按时间正序呈现，保留说话人。优先用户原话与必要的助手结果，按预算分配长度。每个概览附标题、最近更新时间和可校验的来源引用。
    - 「那审批呢？」等短追问即使字面得分为零，也可按近期活跃度和同项目接续。概览够用时直接回答，多个同等合理对象才简短确认。历史片段只作背景，不能触发旧操作重放。
    - `recentConversationsEnabled` 只控制概览，`crossConversationSearchEnabled` 控制搜索与回读。两者都受个性化总开关、会话限制、助手 / 项目边界和 `assistant_visibility_restricted` 约束，独立于 `memoryEnabled`。每次按引用回读都重新验证当前可见性及活跃分支，失效引用不能直接取旧文本。
    - `search_history` 与 `read_conversation` 使用相同的可见文本与临时来源过滤，覆盖文案块和生成式 UI 文本。已知引用可直接回读，返回 `startIndex / endIndex / hasEarlier / hasLater`，支持按方向或锚点继续翻页。

### Phase 3：助手编辑页、PromptAssembler、「关于你」与设置体系简化

> 目标：落地极简巧月交互，消除重复入口，打通「身份与人格」「分项风格」「关于你」与模型路由。

- **PromptAssembler 升级**
  - [prompt_assembly.dart](../lib/features/chat/context/prompt_assembly.dart)：
    - 保持 `behavior_shared → behavior_chat/agent → assistant_identity → assistant_system_prompt → user_custom_instructions → user_style_preference` 的顺序。各段可独立预览并组装为同一个 `systemPrompt`。动态记忆仍走消息快照。
    - **名称始终进入助手身份段**。身份与人格原文只出现一次，助手风格覆盖在同段内独立标记。头像和简介仅展示。自定义系统提示词保留原文、独立追加。
    - **分项风格覆盖**。`AssistantStyleOverride` 仅覆盖指定维度，旧自由文本原样保留。全局自定义指令和未覆盖的 `UserPreferences` 受 `userInstructionsEnabled` 控制，助手风格不得屏蔽已授权的全局指令。暂停或临时会话不拼入用户指令与个人偏好。助手自身的身份、风格与系统提示词仍按各自槽位装配。 用户本轮指定的语言、格式和读者优先于默认风格。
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
    - 移除称呼、职业、地区、时区、关于我、备注和逐项风格大表单。首页保留**暂停个性化**、**自定义指令与可选基础风格**、**已保存记忆、历史聊天和记忆更新方式**、**「关于你」卡片**与**「管理记忆」入口**。启用整理时推荐自动更新，旧用户按 §3.3 保留生效权限。正常自动更新不弹审批，冲突集中到管理页。
    - 「关于你」支持来源追溯、行内纠正、锁定与撤销。单来源直接编辑，多来源按 §4 Phase 1 选择目标，明确展示影响的条目和条件。重建后保留手改。
    - **高级设置**收纳读写范围、主会话独立审批、近期会话与跨会话工具独立开关、跨服务商授权、每日费用 / Token 上限、注入预算与回溯参数。检索策略、预算、回溯条数与整理时机默认自动管理，允许手动调整。关闭对应权限时取消在途整理、向量请求及回填，清理受影响的缓存和调试内容。
  - [memories_page.dart](../lib/features/memory/memories_page.dart) & [memory_governance_sheets.dart](../lib/features/memory/memory_governance_sheets.dart)：
    - 统一收纳记忆条目与来源、待确认建议（批量审批 / 忽略）、记忆历史（差异、单次和批次撤销、冲突明细）、不再记住的内容、后台活动和导入导出。展示撤销期限与彻底清除入口，历史记录无有效快照时不提供撤销。
    - 修复 `_toggleEnabled` 日志记错动作和 `_actionLabel` 缺失映射，补全全作用域（全局/助手/项目）摘要查看与重建；
    - 主会话显式写入/修改/忘记成功后给出轻提示（附快速撤销或查看入口）。
  - **设置首页、模型路由与感知开关归位**：
    - [settings_home_list.dart](../lib/features/settings/settings_home_list.dart) & [settings_search_results.dart](../lib/features/settings/settings_search_results.dart)：合并「记忆与个性化」重复入口（首页收口为单一入口，保留设置搜索与通知直达所有子功能）；
    - [model_routing.dart](../lib/data/models/model_routing.dart) 与 [model_routing_page.dart](../lib/features/settings/model_routing_page.dart) 新增「记忆整理」「记忆向量」，支持自定义模型 ID、连通性与维度测试、索引进度和一键重建。测试用固定的非个人样例。个性化页只保留 `semanticHybridEnabled` 和授权管理，不重复放模型选择器。
    - 首次允许远端向量服务时显示接收方、数据范围和用途。历史回填另列预计条数与成本，单独选择。授权撤销后停止发送，保留本地词元检索。
    - 感知开关分散归位（不受「暂停个性化」影响）：
      - 项目资料感知 → [project_page.dart](../lib/features/projects/project_page.dart)；
      - 设备环境感知 → [workspaces_page.dart](../lib/features/workspace/workspaces_page.dart)。设备时区遵循环境权限，用户指定的常用时区仅在档案授权有效时用于覆盖。个人时区只从受控来源读取，遗忘后同步移除覆盖。
      - 界面状态感知 → 助手「工具与能力」与 [extensions_page.dart](../lib/features/settings/extensions_page.dart) / 设置「扩展」区。
    - 同步更新 [DESIGN.md](../DESIGN.md) §9 设置信息架构描述，遵循无多余自明说明文案规范。

### Phase 4：上下文调试面板增强、四协议核对与验收评估

> 目标：让每一次漏选、裁剪、复用、降级都可解释，完成四协议与对比验收及 Android 真机检验。

- **调试面板全面升级**
  - [context_awareness_models.dart](../lib/features/chat/context/awareness/context_awareness_models.dart)、[context_debug_sheet.dart](../lib/features/chat/context/context_debug_sheet.dart)、[context_debug_tabs.dart](../lib/features/chat/context/context_debug_tabs.dart)：
    - Tab 1「下一轮预览」只读 `preview.personalizationDiagnostics`，标识本地估算与缓存命中，展示 `isOrdinaryQa`、自指和追问分类，避免错用上一轮实际结果。
    - Tab 2「本轮实际发送」按所选请求及快照版本读取 `personalization` 诊断，对照最终协议载荷区分**未启用、未检索、低于阈值、作用域不符、冲突、去重、超时、预算裁剪、快照复用、最终发送**。重试和插话分别记录，历史请求缺数据时显示未记录。
    - 区分**近期会话概览**、**补充原话**与**工具回读**，记录来源、摘要覆盖范围、裁剪原因、分项 Token 与检索路径/降级原因；
    - 允许按当前已授权的记忆 ID 排查该轮入选或过滤原因。未授权条目只记策略原因，日志不含原文、向量和密钥。`RequestRedactor` 按字段用途区分用量统计与敏感令牌，`next_page_token` 等不透明游标仅显示是否存在，不能按名称批量解除脱敏。
    - 补齐 `conversation_action_menu.dart` 切换临时会话时通知 `requestDebugStoreProvider.onPermissionOrPrivacyRevoked`。
- **四协议消息序列与工具配对核对**
  - 核对 [openai_completions_provider.dart](../lib/providers/openai_completions/openai_completions_provider.dart)、[responses_decoder.dart](../lib/providers/openai_responses/responses_decoder.dart)、[anthropic_decoder.dart](../lib/providers/anthropic_messages/anthropic_decoder.dart)、[google_decoder.dart](../lib/providers/google_generative_ai/google_decoder.dart)：
    - Chat / Agent × OpenAI Completions / OpenAI Responses / Anthropic / Gemini 分别断言最终序列化载荷。覆盖动态快照、连续 `user` 消息、`memory_delta`、Steer 和多步工具循环，验证调用 ID、结果配对、顺序与每段内容出现次数。预览与发送共用装配规则，允许因实时检索、权限或版本变化出现可解释差异。
- **固定对话集与 5 条 vs 8～15 条基准评估**
  - 在 `test/features/chat/context/` 保存固定对话集、预期事实、禁入事实和来源引用。固定模型、种子、预算和数据集，对比改动前后，以及最近 5、10 条，另测 8、15 条边界。记录关键事实命中率、短追问接续正确率、无关注入条数与 Token、审批次数、额外模型 / 工具调用、总输入 Token 和后台整理 / 向量费用。
  - 以 100、1,000、10,000 条记忆分别测冷启动、缓存命中、模型切换、慢网与离线。报告检索和装配耗时的 p50 / p95、峰值内存、库与索引大小、超时及降级率。端到端首字延迟用真实请求单列，离线估算不能替代实测。注明设备、样本数和测试条件。
  - 验收底线为未授权外发、临时内容跨会话命中、过期写回覆盖新值、预览新增请求均为 0。固定用例中必须命中最终更正，概览足够时额外回读为 0。对照 5 条基线逐项解释质量、延迟与成本变化，再确认默认概览条数和向量等待上限。

---

## 5. 验收与检查清单

每阶段验证涉及的场景，合入前执行完整矩阵。

1. **代码与静态检查**（工作树根目录执行）：
   ```bash
   dart format --output=none --set-exit-if-changed lib test
   flutter analyze
   git diff --check
   ```
2. **自动化测试覆盖**（归位到对应模块测试文件，不建按轮次命名的测试文件）：
   - **迁移**。在含同名助手 / 项目 ID、多条全局空所有者摘要、旧档案和旧向量的 v26 库上升级，模拟失败重试并重复运行。检查作用域键唯一、条目保留、旧向量不误用、新建与升级库一致。覆盖 `disableUserProfile`、`assistantOnly`、关闭记忆、遗忘后重启和用户时区覆盖。
   - **助手与提示词**。仅填名称即可新建并继承全局。恢复继承后修改全局设置应同步生效。旧禁用助手保持禁用，旧身份、人格、自由文本风格无损且仅出现一次。检查分项覆盖、全局指令、暂停和临时模式下的四协议载荷。
   - **确认与治理**。对比工具免审、放行、人工批准和自动整理写入的 `confirmedAt`。多来源要点只改其中一条，重新整理后其他条件不变。覆盖锁定次项、删除后重建同 ID、合并后手改、批次部分冲突、重复撤销、共享抑制、撤销过期及彻底清除后不再出现。
   - **后台策略**。三种模式分别组合主会话 `allow / ask / deny` 和独立写禁令。全局 `allow` 配旧助手 `ask` 仍待确认，旧 `deny` 不生成候选，旧待审不自动提交。新授权的后台自动更新搭配主会话 `ask` 时，常规整理零审批。并发手改、撤权、任务失去所有权和重试均不覆盖新值。
   - **临时会话**。普通消息 A → 临时消息 B → 恢复后普通消息 C。重复切换、重启、排队发送、复制分支及重建索引后，原聊天可见 B，整理、摘要、概览、搜索、按引用回读、向量请求及其他会话实际载荷均不含 B。
   - **向量与检索**。对主动召回和 `read_memory` 分别测试 OpenAI 兼容、Google 单条 / 批量、Anthropic 降级。覆盖纯语义命中、未配置、授权撤销、无索引、维度不符、同维换模型、零向量、非有限数和批响应错序。核对评分及冲突检测使用同一空间。
   - **异步与只读路径**。让正文 A 的向量晚于正文 B 返回，再测试删除、切模型、回填中撤权和导入未授权。旧结果不得落库，成功回填不改业务版本。模拟向量耗时超过 `600 ms`，本地命中仍进入实际请求。预览和 `measureOnly` 通过请求计数器、队列及数据库差异验证零出站、零写入。
   - **主动注入**。说「以后叫我小林」后新开会话问「我叫什么名字？」。新增无关记忆后仍保留稳定偏好，验证「平时简短，架构评审详细」不被两次去重误删。普通工具循环复用快照，Steer 换题重新检索，撤权后下一次发送不带原内容。
   - **近期会话**。末尾 6 条均有效，第 5 条用户改选 B、第 6 条助手确认。检查实际请求包含两条的关键信息、顺序与角色。摘要 A 后改为 B，用「那审批呢？」接续 B，追问原话才分页回读。覆盖 5 / 10 条低预算、冷 / 热缓存、同 ID 改文、删消息、切分支、删除私有助手、在途撤权和概览 / 工具开关四种组合。
   - UI 组件测试（浅色素绢 + 深色墨纸主题下核验助手编辑页、个性化首页、「关于你」、管理记忆、设置搜索与上下文调试面板）。
3. **Android 真机 Profile 验收**（若连接单台授权 USB 设备）：
   - 按 [AGENTS.md §7](../AGENTS.md) 构建 `app-profile.apk`、`adb -s "$DEVICE" install -r` 覆盖安装并启动，提供可复现浅/深色主题人工核验清单。
