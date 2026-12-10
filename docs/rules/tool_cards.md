# 工具卡片展示与实现规范

> 本文件是 [AGENTS.md](../../AGENTS.md) 的专题硬性约束（同等效力），视觉细则以 [DESIGN.md §5](../../DESIGN.md) 为准。凡新增或修改内置工具、工具入参 / 回执结构或工具卡片展示，改动前必须先读本文件。

## 1. 禁止原始 JSON 兜底直出

- 必须：所有内置工具（`ToolSourceKind.builtIn`）的入参与输出回执均须经过语义解析与展示投影，按业务结构渲染巧月（Qiaoyue）专属面板。
- 禁止：让任何内置工具落入 `ToolCard` 通用详情兜底面板（上方「参数」原始 JSON 框 + 下方「结果」原始 JSON 框）。
- 禁止：在卡片标题、副标题、右侧摘要或正文中直接暴露原始英文枚举动作名（如 `create`、`set_enabled`、`import_json`）或内部协议封装键名（如 `action`、`boundToAssistant`、`totalMatches`、`inputSchema`、`revision`、`knownEffects`、`offset` / `nextOffset`）。
- 例外：未知第三方直连 MCP 工具（`ToolSourceKind.mcp`）保留服务自身业务参数键值与结构化结果；代理调用工具（`mcp_call`）仍须先拆封外层 `server` / `tool` / `arguments` 包装，再按 MCP 面板规格展示。

## 2. 新增 / 修改工具的全链路同步清单

新增内置工具或变更工具入参 / 回执字段时，必须同步完成以下全部登记项，缺一不可：

1. **展示元数据**（`lib/features/tools/tool_presentation.dart`）：登记 `QiaoyueIcons` 专属图标（每个内置工具一枚，不复用兜底）、中文工具名、按操作细分的动态记录标题（`recordLabel`，如「创建 Skill」「测试 MCP 连接」）、完整中文参数标签（`_parameterLabels`）及多行正文键（`_multilineKeys`）。
2. **语义展示模型**（`lib/features/tools/tool_call_display.dart`）：在 `detail()` 提供简洁单行中文目标（避免重复标题或输出原始英文 action），在 `ToolCallDisplay.fromRecord()` 显式分支处理，禁止回落至 `JsonEncoder` 参数序列化。
3. **纯文本回执解包**（`lib/features/tools/tool_output_presentation.dart`）：在 `presentToolOutput()` 解包 JSON 回执为可读中文文本，确保复制输出与纯文本回落也不倾倒原始 JSON。
4. **专属巧月面板与摘要**（`lib/features/tools/tool_card.dart` 及按职责拆分的 `tool_*_panel.dart` / `*_tool_presentation.dart`）：
   - 在 `ToolCard._rightStatusText()` 为已完成态提供精简等宽结果摘要（如 `3 个 Skill`、`12 个工具`、`42 行 · 未完`）；
   - 在 `ToolCard._buildExpandedPanel()` 挂载专属面板；新增视图模型与面板代码应按模块拆出独立文件，避免把 `tool_card.dart` 继续堆大。
5. **确认底板一致**（`lib/features/chat/tool_confirmation_sheet.dart`）：需要审批（`ToolPolicy.ask`）的工具须在 `_buildToolBody()` 复用同一结构化预览面板，保证点击「详情」与行内确认卡展示口径一致。
6. **编排与流式同步**（`turn_choreography.dart`、`turn_section_widgets.dart`、`streaming_tool_argument_scanner.dart`）：
   - 在 `stitchKindForTool()` 正确映射 `StitchKind.read` / `edit` / `act`；
   - 轻量只读工具同步登记 `InspectKind`、查阅明细图标、指标计数与聚合摘要；
   - 在 `StreamingToolArgumentScanner` 中对多动作工具做中文短标牌映射，避免流式阶段闪烁原始英文 action。

## 3. 生命周期四态与失败诊断

- 必须：专属面板完整覆盖 **收起单行**、**行内展开（完成）**、**抬升卡片（待确认 / 运行中）**、**失败态** 四种状态。
- 必须：待确认态（`awaitingConfirmation`）与运行中尚未返回结果时，依据 `record.arguments` 渲染结构化操作预览（例如 Markdown 正文、文件变更列表、脱敏后的服务端点或启动命令、拆封后的 MCP 业务参数），禁止把待确认态渲染成“正在执行”骨架或原始参数 JSON。
- 必须：仅在真正执行中（`prepared` / `executing`）且尚无内容可展示时使用微光文案 + 骨架条占位。
- 必须：若工具在失败态（`ToolCallStatus.failed`）返回了结构化诊断 JSON（如连接测试失败附带 `error`、`stderr`、`needsAuth`、`needsUbuntu`），须优先解析并渲染为结构化诊断面板，禁止将诊断 JSON 原文直接塞入错误提示条。

## 4. 视觉一致性与敏感信息脱敏

- 必须：严格复用 `DESIGN.md §5` 巧月视觉令牌——内层圆角 `10`（`AppRadius.innerAll`）、`1dp line` 描边、`code` 顶栏、`QiaoyueDashedDivider` 虚线分隔、`QiaoyueStatusPill` 状态胶囊、`QiaoyueTypography.mono` 等宽字体与 `QiaoyueIcons` 图标。
- 禁止：在抬升卡片内再嵌套多余卡片层、散写硬编码颜色、使用 Emoji 代替状态或功能图标。
- 必须：列表、代码正文、诊断日志均设置限高滚动容器（如 `maxHeight: 180–240`）并支持长文本单行省略或局部横滚，在 `320dp` 窄屏、浅色（素绢）与深色（墨纸）主题下均无布局溢出且对比度可读；可点击图标按钮保持合规触区。
- 必须：无论数据来自 `record.arguments` 还是 `record.result`，展示前均须完成脱敏——远程 URL 剥离查询参数与用户信息，CLI 参数中的敏感键/标志值掩码为 `***`，凭据仅展示键名（如 `Authorization (Bearer)`、`GITHUB_TOKEN`），严禁出现凭据值或内联密钥原文。

## 5. 测试与交付验收

- 必须：新增或重构工具卡片时补充独立组件测试，至少覆盖「收起单行（标题 + 副标题 + 右侧摘要）」「展开结构化内容」「待确认态预览」「失败态（含结构化诊断，若适用）」四类场景。
- 必须：测试在浅色（素绢）与深色（墨纸）主题下均无布局或渲染异常，并显式断言界面不出现内部 JSON 包装键名或原始未脱敏凭据。
