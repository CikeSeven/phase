# 调用级工具权限

更新：2026-12-09

## 1. 范围与定位

沿用会话级的 **审批（`basic`） / 放行（`fullAccess`）** 两档权限，以及 Android、SAF、Ubuntu 与 SSH 的原生执行边界。工具规则决定某次工具调用是否获准执行，不是操作系统级沙箱，也不约束已批准的 Shell / MCP 程序内部的文件、网络或子进程行为。不引入命令前缀永久批准、正则安全判定或模型风险评分。

## 2. 判定顺序

1. 先检查运行工具范围、宿主硬拒绝以及系统授权 / 服务来源可用性。
2. 宿主按实际调用识别动作与效果：`http_request` 按 HTTP 方法，`browser`、`shizuku_display` / `root_display`、`manage_skill`、`manage_mcp` 按 `action`；第三方 MCP 工具及 `mcp_call` 统一按未知效果（`ToolEffect.unknown`）处理，不信任第三方名称或只读 annotations。
3. 显式规则精确匹配来源种类（`builtIn` / `mcp`）、来源 ID、原始工具名与可选动作。多条匹配按 `deny > ask > allow` 合并；规则不能扩大运行快照的工具启用范围或绕过系统授权。
4. 放行模式仅将默认策略设为 `allow`，**不覆盖显式的「每次确认」或「禁止执行」规则**。MCP 的「直接允许」规则绑定工具定义修订，定义变更后不再自动放行；确认 / 拒绝规则继续限制同一来源与工具。
5. 模式与规则固定到运行快照；运行中途修改配置只能收紧活跃运行，放宽仅对新运行生效。规则存储失败不签发新授权，读取失败不默认放行。

审批档下，宿主明确实现的只读与低风险工具（`read_file`、`list_files`、`grep`、`find`、`read_skill`、`read_history`、`read_memory`、`system_info`、`list_apps`、`task_list`、`task_output`、`task_stop`、`web_search`、`web_fetch`、`mcp_search`、`mcp_resource`、`mcp_prompt`、`delegate_task`，以及 `browser` / `manage_skill` / `manage_mcp` 的只读/低风险动作）与用户交接工具（`wait_for_user`、`ask_question`）默认允许；其余写入、编辑、命令、依赖安装、设备交互、通用 HTTP、媒体生成及 MCP 调用默认询问。

## 3. 确认与临时授权

- 确认在参数校验与通道准备后触发，冻结实际参数并展示结构化预览、确认原因与批准范围（遵循 [工具卡片规范](./rules/tool_cards.md)）；保持 60 秒期限、拒绝、停止与关闭未决定语义。
- 普通工具调用及显式「每次确认」规则仅支持「仅本次」批准；默认询问的内置应用操作（`app_operations`）与浏览器操作（`browser_operations`）可选择「仅本次」或「本轮」。
- 决定成功落库后签发内存 `PermissionGrant`：单次授权绑定运行、调用 ID、参数摘要、来源、定义修订与通道；本轮授权覆盖同一连续运行驱动中同类别、同来源的工具定义。
- 临时授权仅存在于连续运行驱动内存中，正常结束、失败、停止、驱动切换或规则变化后失效；中断恢复不从历史记录重建授权。
- 每次执行前复检最新规则与来源撤权；MCP 在真正发出网络/进程请求前再次复检。沿用本轮授权记录批准来源，不为后续调用伪造用户决定。

## 4. 设置入口与持久化

- 入口：「设置 → 执行与权限 → 工具规则」。每项提供「跟随模式 / 直接允许 / 每次确认 / 禁止执行」四态。
- 分组覆盖：
  - **文件**：`read_file`、`list_files`、`grep`、`find`、`write_file`、`edit_file`
  - **命令与环境**：`shell`、`android_shell`、`task_list`、`task_output`、`task_stop`、`install_packages`
  - **网络**：`web_search`、`web_fetch`、`http_request`（按方法）、`browser`（按动作）
  - **应用操作**：主屏无障碍与手势工具、`shizuku_display` / `root_display`（按动作）
  - **记忆、技能与媒体**：`system_info`、`delegate_task`、`read_skill`、`manage_skill`、`manage_mcp`、`mcp_search`、`mcp_call`、`read_history`、`read_memory`、`write_memory`、`generate_image`、`generate_video`、`wait_for_user`、`ask_question`
  - **MCP**：按各已配置服务的已发现工具单独配置（独立于助手页按服务整体启用开关）
- 非敏感规则经 `SettingsStorage` 持久化；工具记录的 `permissionJson` 保存判定、效果、规则身份、授权范围与批准来源（不借用协议 `providerData`，不落盘授权对象本身）。复制会话重映射批准来源 ID，不继承执行授权。

## 5. 实现入口

- [tool_permission.dart](../lib/data/models/tool_permission.dart)：请求、规则、判定与临时授权模型。
- [tool_permission_policy.dart](../lib/features/tools/tool_permission_policy.dart)：模式默认策略、宿主效果识别与调用级规则解析。
- [tool_permission_grants.dart](../lib/features/tools/tool_permission_grants.dart)：本次 / 本轮授权匹配与失效。
- [tool_executor.dart](../lib/features/tools/tool_executor.dart)：确认、复检、派发与审计记录。
- [tool_permission_rules_controller.dart](../lib/features/tools/tool_permission_rules_controller.dart)、[tool_permission_rules_page.dart](../lib/features/tools/tool_permission_rules_page.dart)：规则状态与设置界面。
