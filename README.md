# 相月（Phase）

相月是面向 Android 的多模型聊天、工作台与设备执行 Agent 应用，采用 Flutter / Dart + Rust 核心（`native/phase_core`）+ Android 原生宿主（Kotlin / C）三层架构，当前尚未正式发布。

## 项目文档

### 核心规范
- [工程协作规范](AGENTS.md)：目录边界、编码与状态规范、数据安全、构建测试与 Worktree 流程。
- [巧月界面设计规范](DESIGN.md)：巧月视觉原则、色彩令牌、线与结结构、工具卡片、动效与设置架构。
- [工具卡片规范](docs/rules/tool_cards.md)：内置工具卡片全链路登记、结构化四态展示与脱敏约束。
- [动效实现规范](docs/rules/motion.md)：收起、关闭与退场起手即动曲线规范与组件测试要求。

### 架构与专题设计
- [产品与技术设计](docs/product_and_technical_design.md)：整体架构（含 Rust `phase_core`）、能力现状、Agent Loop、数据与协议边界及发行前验收清单。
- [Agent 与扩展设计](docs/agent_extensions_design.md)：MCP、Skills、Ubuntu 依赖运行时、子代理及待建扩展设计。
- [上下文管理、Token 用量与缓存统计](docs/context_management_and_usage_design.md)：四协议用量归一化、请求计量、models.dev 目录与滚动压缩。
- [Ubuntu 工作区、文件系统与进程桥](docs/ubuntu_session_filesystem_design.md)：固定 rootfs 布局、PRoot / Root chroot、PTY 终端、SSH/SFTP 与 SAF 文档提供器。
- [Android 系统命令通道与虚拟屏](docs/system_command_channels_design.md)：`android_shell`（App / Shizuku / Root）与 `shizuku_display` / `root_display` 虚拟屏。
- [调用级工具权限](docs/tool_permission_rules_design.md)：审批 / 放行两档模式、细粒度规则与临时授权契约。
- [后台命令任务](docs/background_tasks.md)：异步 `shell` 交接、有界日志、生命周期与完成续答。
- [项目模式与共享工作区](docs/projects.md)：项目会话组织、共享目录与 SSH 工作区绑定。
- [网页搜索与读取](docs/web_search.md)：11 个搜索提供方、`web_search` / `web_fetch` 契约、凭据隔离与上限。

## 开发检查

项目使用 Flutter stable 与 Rust toolchain（原生构建与代码生成命令见 `AGENTS.md §7`）。Dart 代码改动后执行：

```bash
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
git diff --check
```

Android 真机安装、依赖变更、Rust / 原生构建与 Worktree 管理遵循 `AGENTS.md`。
