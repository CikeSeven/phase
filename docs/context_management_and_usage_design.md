# 上下文管理、Token 用量与缓存统计设计

更新：2026-12-12｜数据基线：Drift `schemaVersion = 22`

本文记录相月上下文预算、Token 用量归一化、请求级统计、缓存命中率、models.dev 目录与滚动压缩的现行契约。总架构见 [产品与技术设计](./product_and_technical_design.md)，工程与界面规范见 [AGENTS.md](../AGENTS.md)、[DESIGN.md](../DESIGN.md)。

## 1. 范围与边界

- **覆盖能力**：四协议统一服务端用量归一化；基于实际请求投影与有效 usage 基准的下一请求占用估算；按请求 / 运行 / 会话汇总用量与缓存命中率；支持单次长任务的累计滚动压缩、超窗单次恢复与有界 `read_history` 回读。
- **边界**　目录单价只用于估算，不接入计费账单。缓存优化保留用户消息、工具权限和推理等级。摘要不会自动提升为长期记忆。
- **本地计量说明**：当前 `RequestPlan` 对未锚定或增量负载使用 UTF-8 字节保守估算（Rust `phase-tools` 已提供分词器原语，尚未替换主预算计量路径），不宣称本地估算等同于各服务商精确分词。

## 2. 主要实现入口

| 模块 | 代码入口 |
|---|---|
| 用量模型与请求仓储 | [token_usage.dart](../lib/data/models/token_usage.dart)、[model_request_record.dart](../lib/data/models/model_request_record.dart)、[model_request_repository.dart](../lib/data/repositories/model_request_repository.dart) |
| 请求投影与预算计量 | [request_plan.dart](../lib/providers/request_plan.dart)、[context_meter.dart](../lib/features/chat/context/context_meter.dart)、[context_configuration.dart](../lib/features/chat/context/context_configuration.dart) |
| 分组、压缩与历史回读 | [history_resolver.dart](../lib/features/chat/context/history_resolver.dart)、[context_builder.dart](../lib/features/chat/context/context_builder.dart)、[compaction_coordinator.dart](../lib/features/chat/context/compaction_coordinator.dart)、[summary_request.dart](../lib/features/chat/context/summary_request.dart)、[read_history_tool.dart](../lib/features/chat/context/read_history_tool.dart) |
| 摘要数据与目录缓存 | [context_summary.dart](../lib/data/models/context_summary.dart)、[agent_context_repository.dart](../lib/data/repositories/agent_context_repository.dart)、[model_catalog.dart](../lib/data/models/model_catalog.dart)、[model_catalog_cache.dart](../lib/data/datasources/local/model_catalog_cache.dart)、[models_dev_client.dart](../lib/data/datasources/remote/models_dev_client.dart) |
| 接线与界面展示 | [chat_context_coordinator.dart](../lib/features/chat/context/chat_context_coordinator.dart)、[context_usage_indicator.dart](../lib/features/chat/context/context_usage_indicator.dart)、[usage_panel.dart](../lib/features/chat/usage/usage_panel.dart) |

## 3. 三类数字严格分离

1. **API 用量**：服务端报告的一次请求输入、输出与缓存明细。多次请求的累计值包含重复发送的历史，不用于衡量当前窗口剩余容量；本地估算不得混入累计用量。
2. **上下文预计占用**：下一请求实际准备发送的系统提示、工具定义、消息与多模态内容占用，对应当前分支、模型配置与活动摘要检查点，是预算准入与压缩触发的输入。
3. **缓存命中率**：服务端已报告的缓存读取量占同一统计范围输入总量的比例。缓存命中减少重复计算，**不减少输入所占窗口**；不得凭响应速度或本地重复度推测命中。

设 `P` 为输入总量、`U` 为未缓存普通输入、`R` 为缓存读取、`Wc` 为缓存写入、`O` 为含推理的全部输出：

```text
P = U + R + Wc                 # 仅分桶完整且互斥时推导
T = P + O                     # 协议口径完整覆盖输入与输出时
cacheHitRate = R / P           # P > 0 且分子分母均有效
sessionCacheHitRate = ΣR / ΣP  # 仅对同时具备有效 P 与 R 的请求加权汇总
```

## 4. 统一用量契约与四协议归一化

### 4.1 `TokenUsage` 语义

`TokenUsage` 只保存服务端报告或由同一报告可靠推导的字段（本地估算保存在 `ContextMeasurement`）：

- `promptTokens`（输入总量，含缓存读写）、`uncachedInputTokens`（未缓存输入）、`cacheReadTokens`（缓存读）、`cacheWriteTokens`（缓存写）、`outputTokens`（含推理的全部输出）、`reasoningTokens`（`outputTokens` 子集，不重复相加）、`totalTokens`（完整请求总量）。
- 所有字段为可空非负整数，同时保留字段来源（`reported / derived`）与异常字段集合。
- **缺失、零与矛盾**：未返回或中断前未到达为 `null`（不写 0）；`P = 0` 时命中率不适用；分桶与总数矛盾、`R > P` 或 `reasoning > output` 时仅保留独立成立的指标并标记无效项，不静默裁剪，且不把已成功的正文判为聊天失败。
- **流式快照合并**：同一请求的 usage 事件按累计快照合并，只覆盖本事件明确出现的字段、保留先前已报告字段，终态后丢弃迟到事件。

### 4.2 四协议口径

四协议传输与 SSE 归一化位于 Rust `phase-net`（`native/phase_core/crates/phase-net/src/usage.rs` 与 `proto/`）及对应协议适配层：

| 协议 | 输入与缓存 | 输出与推理 | 总量与边界 |
|---|---|---|---|
| OpenAI Completions | `prompt_tokens` → `P`；`prompt_tokens_details.cached_tokens` → `R`；同一明细中的 `cache_write_tokens` → `Wc` | `completion_tokens` → `O`；`reasoning_tokens` 为子集 | 与 `P + O` 一致性校验；DeepSeek 兼容字段在适配层处理 |
| OpenAI Responses | `input_tokens` → `P`；`input_tokens_details.cached_tokens` → `R`，同一明细中的 `cache_write_tokens` → `Wc` | `output_tokens` → `O`；`output_tokens_details.reasoning_tokens` 为子集 | 优先有效 `total_tokens` 或 `P + O`；加密 reasoning 不转公开思考 |
| Anthropic Messages | `input_tokens` 为未缓存普通输入；`cache_read_input_tokens` / `cache_creation_input_tokens` 分别映射 `R` / `Wc` | `output_tokens` → `O`；无公开推理计数时 `reasoning` 为 `null` | `P` 依赖普通输入与缓存分桶完整口径，业务层不臆测补零 |
| Google Generative AI | `promptTokenCount` → `P`；`cachedContentTokenCount` → `R` | 归一化 candidates 与 thoughts，避免漏计或重复相加 | 优先 `totalTokenCount`；分项不足解释总量时标细分不完整 |

### 4.3 OpenAI 缓存读写与估算

- 读取与写入都包含在总输入里。已报告读写时，普通输入为 `U = P − R − Wc`。当读写两项单独合法、合计超过输入总量时，保留总输入，同时作废读取、写入、写入时长明细与普通输入推导。该快照不计入命中率或报告覆盖。后续事件可只修订一项，解码器按本次请求的最新计数重新校验。已知单独计费写入的模型漏报写入时，不把差值当普通输入估价。
- Responses 在 `input_tokens_details.cache_write_tokens_details` 下报告 `ttl_30m_tokens` 与 `ttl_12h_tokens`。仅在二者非负且合计等于写入总量时保留。按官方模型目录匹配的输入档位估算，两种写入分别按普通输入单价的 1.25 和 2.5 倍计算。缺必要分桶或单价时标记不完整。Chat Completions 沿用目录写入单价，Anthropic 的 1h 字段单独处理。
- 按报告有效输入与读取的实际请求计算覆盖率。明确报告 `0/0` 的请求计入覆盖，计算加权比例时只纳入 `P > 0` 的请求。全部为零分母时显示“不适用”，缺少报告显示“未提供”。

## 5. 请求级统计事实来源

`model_requests`（`ModelRequestRecord`）是 API 用量的唯一统计事实来源，记录身份（`conversationId` / `runId` / 逻辑轮 / `attemptIndex`）、用途（`chat` / `contextSummary` / `turnPrefixSummary`）、来源快照（`profileId` / `protocol` / `requestedModelId` / `responseModelId`）、状态机（`prepared` / `running` / `completed` / `failed` / `cancelled` / `interrupted`）、归一化用量、上下文基准指纹与复制归属（`originRequestId`）。

- 主请求每次重试均生成独立记录，不覆盖前次尝试；`AgentRun.turnCount` 计逻辑轮，`modelAttemptCount` 计主聊天尝试；摘要请求按用途独立分项计数。
- 请求在发起网络调用前先落盘 `prepared`，进入订阅边界转 `running`，流式节流更新快照，终态与助手消息或摘要阶段在同一仓储事务关联提交；应用重启把悬空请求收口为 `interrupted`。
- 即使响应在 usage 到达后失败，仍保留已报告数字；删除服务商配置不级联清空历史请求计量。
- 复制会话保留历史计量并标为继承记录，不计入副本的“本会话实际请求”；复制不复制活动摘要检查点与 usage 基准。

## 6. 上下文计量服务与稳定前缀

### 6.1 单一测量入口与 usage 基准

`ContextMeter` 为请求预算准入和界面上下文指示器提供统一测量（`ContextMeasurement`），输入直接复用 `RequestPlan` 实际发送的协议负载投影（系统提示、工具定义、回放消息、协议包络与图片预留）。

以成功完成且 `promptTokens` 有效的主聊天请求为锚点（摘要请求绝不作主聊天锚点）：

```text
P0 = 基准请求服务端输入总量
E0 = 同一基准请求输入投影的本地估算
E1 = 当前下一请求输入投影的本地估算
nextInputEstimate = max(0, P0 + E1 - E0)
```

仅在配置指纹一致、基准输入前缀未修改、算法版本一致时沿用锚点；更换模型/协议/端点/系统提示/工具定义、分支编辑、复制或激活新摘要检查点均使锚点失效（压缩后立即显示带约号的本地估算，待新请求返回有效 usage 后重新锚定）。设备视觉截图仅回放最新有图轮次的截图，校验锚点时按基准消息范围还原当时的最新观察指纹，避免正常截图轮换反复破坏锚点。

大工具结果由 [tool_result_projection.dart](../lib/features/tools/tool_result_projection.dart) 从原始记录统一投影，保留状态、错误、已知效果与产物引用，正文按字节预算截断并附 `sourceId` 供 `read_history` 续读。

### 6.2 稳定前缀与动态运行状态追加

- 固定 `systemPrompt` 保持稳定前缀；动态变化的工具说明、权限模式、工作区/通道环境与已启用 Skill 列表按 `tools` / `permissions` / `environment` / `skills` 分区形成 `RuntimeContextPart`，仅在内容与当前分支最近一次同类分区不同时作为历史消息追加落库，不改写旧消息。
- 宿主状态消息在聊天阅读区隐藏，在 JSON 导出与 `read_history` 中保留；压缩不得淘汰各分区最新一条状态原文。
- 协议投影上，OpenAI Completions 沿用 system/developer，Responses 使用原位 developer，Anthropic 与 Google 原位发送带明确宿主标记的 user 文本，不提升至顶层 system 字段以免破坏前缀缓存。

### 6.3 Responses 工具轮回放

[解码器](../lib/providers/openai_responses/responses_decoder.dart) 和 [Rust 实现](../native/phase_core/crates/phase-net/src/proto/openai_responses.rs) 在响应收口时以最终快照补齐块内容与索引。本地首现序号 `itemOrder` 与服务端索引 `outputIndex` 分开保存。只有同一助手消息的所有可回放输出项都有服务端索引时，才按索引重排。正文的来源信息随现有消息 JSON 写入，加密推理沿用原有协议状态。旧记录不做迁移。

[历史回放](../lib/providers/openai_responses/responses_replay.dart) 在相同来源和模型下按输出项与内容索引还原顺序，保留已识别的阶段和项目标识，排除仅用于界面分段的换行。推理、独立消息、工具调用各自保持边界。工具结果仍按真实历史追加并使用 `call_id` 配对。缺少可靠索引时沿用历史顺序，跨模型使用公开内容。工具参数仅在与实际参数编码的差别限于 JSON 结构符号旁的空白、且不超过 64 KiB 时保留排版。原串与规范编码共用一个参数列。

### 6.4 提示缓存路由与排查

在服务商编辑页的“高级连接”中设置“提示缓存路由”。[路由策略](../lib/providers/openai_cache_routing.dart) 仅在 OpenAI 两种聊天协议最终发送时应用，主聊天、子运行、浏览器侧问分开分组。标题、压缩和模型列表不自动附加。客户端保持 `store: false`，不自动延长缓存时长。

| 选项 | 实际行为 |
|---|---|
| 自动（已知端点） | 标准 HTTPS 路径下，列明的旧 OpenAI 模型与 xAI 使用 `prompt_cache_key`，OpenRouter 使用 `x-session-id`。官方 GPT-5.6 起沿用服务端默认路由。未识别的中转不增加字段。 |
| 会话键 / 会话头 | 按网关明确支持的方式选择一种。用户已设置的会话或路由字段优先。 |
| 不自动添加 | 停止自动注入，不影响手动字段及服务端默认缓存。 |

[路由标识](../lib/data/datasources/local/prompt_cache_key.dart) 用独立的本机随机密钥对配置 ID、端点与会话作用域做 HMAC。安全存储失败时跳过自动路由，不发送本地 ID。用户选择的密钥轮换和故障切换策略保持不变。

**验证方法**

1. 在同一服务商、模型和工具集上连续执行多轮相同类型的任务。分别记录首轮与后续各请求的输入、读取、写入和费用覆盖。对比整体 `ΣR/ΣP`、累计费用与耗时。压缩、截图淘汰和权限变更可能缩短可复用前缀。
2. 需要定位时用 `flutter run --dart-define=PHASE_CACHE_DIAGNOSTICS=true` 启动调试构建。[比较器](../lib/providers/openai_responses/cache_diagnostics.dart) 在同一次主运行中比较相邻请求的完整输入项、工具和参数。仅对受支持的官方 Responses 模型自动携带上次完成响应的比较 ID。切换身份或结束运行时清理基线。日志只输出差异类别和计数。
3. 调试关闭后不会自动发送比较 ID。出现网关兼容问题时选择“不自动添加”，再检查自定义字段。比较时以服务端 usage 为准，不能从本地前缀相同推断实际命中。

参考 [OpenAI 价格表](https://developers.openai.com/api/docs/pricing)、[OpenAI 提示缓存](https://developers.openai.com/api/docs/guides/prompt-caching)、[比较诊断](https://developers.openai.com/api/docs/guides/prompt-caching/diagnostics)、[前缀保持](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged)、[OpenRouter](https://openrouter.ai/docs/guides/best-practices/prompt-caching) 与 [xAI](https://docs.grok.com/developers/advanced-api-usage/prompt-caching/maximizing-cache-hits)。

## 7. 预算参数与 models.dev 模型目录

### 7.1 预算公式

设 `W` 为上下文窗口、`O` 为输出预留、`M` 为协议余量（固定 1024），可用输入预算 `C` 与压缩阈值由 `ContextPolicy` 集中定义并随 `RunConfiguration` 固定：

```text
C = W - O - M
自动压缩阈值   = floor(C × 0.8)
压缩后目标     = floor(C × 0.6)
最近原文软预算 = min(20000, floor(C × 0.5))
```

- `W` 解析优先级：**用户手填 > models.dev 目录 > 本地默认 `128000`**。
- `O` 解析优先级：**协议适配器最终实参（如 Anthropic `max_tokens` 与推理预算）> models.dev 目录输出上限 > 本地默认 `4096`**。目录输出上限**只参与本地预留，绝不写入聊天或摘要请求参数**。
- `C <= 0` 时明确报预算配置错误，不静默修改用户参数或裁小预留。

### 7.2 models.dev 模型目录机制

<a id="93-modelsdev-模型目录机制"></a>

- 目录仅保留有效 `limit.context` 与 `limit.output`，按模型 ID 跨服务商匹配（`custom` / `ollama` 同样生效）：精确 ID 优先于命名空间末段匹配，同级优先已选预设并按稳定序裁决；零、负数与非有限值视为缺失。
- 资产与缓存：内置快照 `assets/models_catalog.json`（由 `tool/generate_models_catalog.dart` 生成）+ 应用私有文件缓存（独立临时文件原子替换）。无自动后台联网，仅用户在服务商页手动刷新（支持 ETag / `304`，空或异常响应不覆盖有效缓存，退出页面取消网络请求）。
- 快照隔离：窗口、窗口来源与候选目录输出上限随 `RunConfiguration` 固定，中断恢复与运行后续轮次不重解析；刷新目录只影响空闲预览与新运行，编辑页不将目录值回写为用户配置。

## 8. 滚动压缩、`read_history` 与超窗恢复

### 8.1 活动窗口与交互分组

原始消息树、工具记录、产物与请求计量永不删除；摘要检查点（`ContextSummary`）只决定当前分支下一次请求的装配窗口：

- 历史按完整交互组切分：一条助手消息的多个调用与全部结果构成不可拆分的工具组；未收口组、当前用户任务、最新完整组、用户拒绝/失败、图片、MCP、shell、设备及其他外部动作组受完整原文保护。
- 首版压缩仅允许宿主白名单内的**闭合只读组**与较早的纯对话叙述退出原文窗口，并由累计摘要覆盖；支持单次用户任务内的长工具循环前缀摘要（当前用户请求原文始终保留）。
- 滚动更新仅将「上一有效摘要 + 新进入覆盖范围的闭合组」提交摘要请求，形成可追溯的 `parentSummaryId` 链；切分支时核对共享覆盖前缀与内容指纹，变更即失效。

### 8.2 `read_history` 按需回读

- `read_history(sourceId, cursor?, maxBytes?)` 为宿主只读工具，仅允许读取当前会话、当前分支及有效摘要覆盖内的历史消息或工具记录，拒绝跨会话与兄弟分支查询。
- 单次返回上限 8 KiB UTF-8（含元数据与续读提示），按行或 UTF-8 字符边界切分；`cursor` 绑定来源修订与位置，返回数据不暴露密钥、签名或加密推理载荷。

### 8.3 摘要分段、激活校验与超窗恢复

- 摘要请求使用当前模型与推理设置（输出目标取 `min(4096, 主请求输出预留)`，受适配器有效值约束），不开放工具、不写记忆、不递归触发摘要；超出摘要窗口时按完整组缩小覆盖分段生成，单次压缩最多 3 阶段，不自动重试暂态错误。
- 激活前必须全部通过：请求正常收口且未截断、分支与来源指纹未变、必要事实与工具配对完整、同算法本地估算体积确实下降且不超过 `C`；在事务中提交采用结果（`applied` / `noGain` / `tooLarge` / `stale`）后才更新活动代次。
- **超窗恢复**：仅当协议明确分类 `contextLimit` 时，每逻辑轮允许至多一次“构建有收益压缩 → 以原任务/原参数重新请求”的恢复；无材料可压或再次超限则明确失败收尾，不重放已派发工具。

## 9. 统计口径与界面交互

- **三层汇总**：单次请求（单 `requestId`）、本次运行（当前 `runId`，主聊天与摘要分项）、整个会话（本会话所有实际请求，排除复制继承记录）。部分请求缺少字段时明确显示已报告范围与覆盖数，缓存率仅统计同时有有效 `P` 与 `R` 的请求。
- **输入栏上下文圆环与浮层**：输入栏展示低强调百分比圆环（预计输入 / 总窗口；空白会话常驻 `0%`，非零不足 1% 显示 `<1%`），运行中在主请求前、请求收口后与工具结果回填后只读刷新。点击圆环展开约 240dp 宽的 tooltip 浮层，展示已占用上下文（带约号）、总上下文与本会话实际请求的缓存命中率（面板打开时才订阅缓存统计），外部点击与返回仅关闭浮层并保留草稿与焦点。
- **消息操作区**：仅保留复制与重新生成，不额外挂接消息级用量入口或独立上下文页；无障碍读屏完整播报“预计”、窗口来源与缓存覆盖语义。
