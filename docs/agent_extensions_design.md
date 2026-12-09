# 相月 Agent 与扩展设计

更新：2026-12-09｜数据基线：Drift `schemaVersion = 22`

本文记录相月扩展体系的现行契约与待建能力设计：MCP、Skills、Linux 运行环境与依赖、进程桥与单子代理均已接入主链路；声明式扩展包/钩子、加密备份恢复与协议原生文档上传为待建设计。总架构与发行验收清单见 [产品与技术设计](./product_and_technical_design.md)。

## 1. 选型与信任边界

| 层次 | 选型 | 边界 |
|---|---|---|
| 主循环 | Dart `AgentLoop` + `ChatRunDriver` / Repository | 循环顺序、工具授权和运行终态各有唯一入口 |
| 工具接入 | `ToolRegistry` / `ToolExecutor` | 内置、文件/搜索、MCP、命令、浏览器与子代理共用权限与落库链路 |
| 通用生态 | MCP（Streamable HTTP / Legacy SSE / stdio + OAuth 2.1）；扁平目录 Skills | 标准通信与目录格式，不绑定特定外部 Agent 框架 |
| 本地环境 | 按需下载 Ubuntu 24.04 ARM64 rootfs（PRoot / 可选 Root 原生 chroot） | 程序运行环境，不承载另一套 Agent 内核 |
| 依赖运行时 | APT 系统包（Python/pip/venv、Git/ripgrep）+ 托管预编译 Node.js LTS 与 `uv`/`uvx` + 可选办公包 | 按需服务于脚本与本地 MCP，不成为普通聊天前置条件 |
| 远端环境 | SSH / SFTP 远程工作区（TOFU 指纹校验） | 与本机 Ubuntu 共用文件/搜索/命令/终端抽象 |
| 系统能力 | 无障碍、虚拟屏（`shizuku_display` / `root_display`）、`android_shell` | 独立授权、通道与目标校验，不在失败后静默切换 |
| 应用扩展（待建） | 声明式扩展包先行，受限程序化钩子后续 | 不承诺直接兼容第三方专有扩展运行时 |

### 1.1 信任边界

PRoot 进程运行在应用 UID 内，Root chroot / Root 通道运行在显式授权的 Root 权限下，仅用于用户明确启用与信任的程序；路径校验不构成对任意 Shell 脚本的操作系统级沙箱。宿主不把业务库、安全存储或设备凭据自动挂载进工作区，也不向模型或脚本提供通用读密钥接口。

## 2. 扩展契约与运行快照

### 2.1 模块位置

| 职责 | 代码位置 | 说明 |
|---|---|---|
| 循环顺序与工具授权 | `lib/features/tools/` | `AgentLoop`、`ToolExecutor`、权限策略与工具卡片 |
| 运行编排与取消收尾 | `lib/features/chat/runtime/`、`chat_operation.dart` | `ChatRunDriver`、`ModelTurnRunner`、`ChatToolRuntime`、`ChatRunFactory` |
| 上下文装配与滚动压缩 | `lib/features/chat/context/` | 计量、分组、摘要与 `read_history` |
| MCP 协议与配置 | `lib/features/mcp/` | HTTP / Legacy SSE / stdio、OAuth 2.1、Resources/Prompts、代理模式、`manage_mcp` |
| Skills 存储与工具 | `lib/features/skills/` | `/skills/<slug>/` 扫描导入、`read_skill`、`manage_skill` |
| 环境、工作区、SSH 与终端 | `lib/features/workspace/` | Ubuntu 安装/依赖、PTY 终端、SSH/SFTP、文件页与搜索 |
| 后台命令任务 | `lib/features/tasks/` | 任务生命周期、有界日志与完成续答 |
| 子代理委派 | `lib/features/subagent/` | `delegate_task`、子运行归因与流式卡片 |
| Android 原生桥与宿主 | `pigeons/`、`android/app/src/main/kotlin/app/xiangyue/phase/` | 类型化 Pigeon 桥接，Kotlin 不维护独立业务库 |

### 2.2 工具身份与快照

动态工具携带稳定来源字段：`sourceKind`、`sourceId`、`originalName`、`definitionRevision`、`effectClass`。

- MCP 直连工具的模型侧名称遵循四协议长度与字符约束，持久化映射回 `serverId` 与原名，不按显示名反解。
- 运行开始时固定工具定义、连接配置、环境/工作区与权限规则快照。后续配置更新用于新运行；运行中禁用或撤权即时阻止后续派发，新增许可不扩大已有快照。
- MCP 工具目录变更后，旧定义修订不再自动放行；MCP 显式允许规则绑定定义修订，变更后需重新确认或调整规则。

### 2.3 状态、结果与取消

所有扩展工具复用 `ToolCallRecord` 状态机。`ChatOperation` 集中管理运行互斥、取消域、终态提交与资源收尾 future；各项清理独立执行，单个清理失败不跳过其余资源释放。模型重试与工具执行分离，通道断连或超时绝不自动重发已派发调用。

## 3. MCP（远程与本地）

<a id="extensions-mcp"></a>

### 3.1 传输、协议与鉴权

入口位于「设置 → 扩展 → MCP 服务」，同时提供模型自管理工具 `manage_mcp`（涉及 API Key / Token 时通过 `request_secrets` 弹出应用安全输入卡，密钥不经对话明文落库）。

- **传输协议**：
  - Streamable HTTP（协商支持 `2025-11-25`、`2025-06-18`、`2025-03-26`）：支持 JSON / SSE 响应、会话 ID、分页列表、`tools/list_changed`、`notifications/cancelled` 与 `DELETE` 会话关闭；
  - Legacy HTTP+SSE（`2024-11-05`）：用户显式选择，建立 GET SSE 接收 endpoint 后通过 POST 交换消息；
  - 本地 stdio：直接连接 Ubuntu 原始进程管道，不经 shell 拼接命令。
- **鉴权**：支持无凭据、Bearer、自定义敏感请求头与 **OAuth 2.1**（PKCE + RFC 9728 资源发现 / RFC 8414 授权元数据 / RFC 7591 动态客户端注册 / RFC 8707 resource 指示器，经系统浏览器授权并安全存储令牌）。更换凭据创建新安全引用，旧运行保持原引用；请求不跟随 HTTP 重定向，禁止 URL 携带 userinfo/敏感查询参数。

### 3.2 暴露模式、Resources 与 Prompts

- **助手范围**：助手按服务 ID 整体启用或停用 MCP 服务；显式工具规则仍可按已发现工具单独配置审批策略。
- **直连与按需代理（`McpToolExposureMode`）**：
  - `auto`（默认）：已启用工具总数 ≤ 12（`mcpAutoProxyThreshold`）时直连暴露，超过 12 个时自动切换为 `mcp_search` + `mcp_call` 按需代理；
  - `proxy`：始终通过 `mcp_search` 检索定义、`mcp_call` 懒连接调用，节省上下文窗口；
  - `direct`：全部直连暴露。
- **Resources 与 Prompts**：支持按服务器声明能力列出与读取资源（`mcp_resource`）及获取/选择提示词模板（`mcp_prompt` 与界面选择器）。
- **结果与预算**：文本、`structuredContent`、图片与资源链接按类型投影；响应与目录总量上限 8 MiB，目录最多 100 页 / 1000 个工具；模型侧大结果保留结构化预览并落盘产物引用。关闭模型图片能力时不解码或回传图片。

### 3.3 本地 stdio 契约

- 启动参数为 `executable` + `argv` + 可选 guest `cwd`（默认 `/services/mcp/<serverId>`）；明文环境变量存配置，敏感变量存 `SecureKeyStorage` 引用，同名变量禁止明文与密文并存。
- stdout 专用于逐行 JSON-RPC 帧（8 MiB 帧/缓冲上限），stderr 独立保留 4 KiB 尾部用于失败诊断，不写应用日志；stdin 支持分块持续写入。
- 进程仅存活于活动运行或连接检查期间，结束后立即终止进程组并释放环境租约，不为闲置服务常驻保活。

## 4. Skills

<a id="extensions-skills"></a>

### 4.1 扁平目录与唯一真源

- 已安装 Skill 统一存放于固定 Ubuntu rootfs 内的扁平目录 `/skills/<slug>/`（宿主即 `<rootfs>/skills/<slug>/`），磁盘目录为唯一真源；应用启动或进入管理页时扫描同步数据库，清理孤儿记录。内置默认打包 `skill-creator`。
- 支持本地目录（Android SAF 复制）或未加密 ZIP 导入（ZIP ≤ 16 MiB、解压 ≤ 32 MiB、单文件 ≤ 4 MiB、最多 512 条目 / 16 层目录），校验 `SKILL.md` frontmatter（`name`、`description`）、路径穿越与符号链接逃逸，导入不执行脚本。

### 4.2 发现、读取与管理

- 上下文 `<available_skills>` 分区仅常驻当前助手已启用 Skill 的名称、slug、guest 路径与简述。
- `read_skill(name, relativePath?, offset?)`：实时读取当前助手已启用 Skill 的 `SKILL.md` 或目录内文本资源，按 `nextOffset` 分段续读（不做旧式哈希锁定，也不再需要复制工作区副本）。当 Ubuntu 就绪时，包内脚本可直接经 `shell` 在 `/skills/<slug>` 执行。
- `manage_skill`：提供列出、创建、更新、删除、启停与导入能力；只读或停用动作默认放行，变更类动作在审批模式需确认。

## 5. Linux 运行环境、依赖与工作区

<a id="extensions-runtime"></a>

Ubuntu 固定 rootfs 目录结构、会话/项目/服务布局、PRoot / Root chroot、PTY 终端与 SAF 暴露详见 [Ubuntu 工作区、文件系统与进程桥](./ubuntu_session_filesystem_design.md)。

### 5.1 核心依赖与托管运行时

Ubuntu 基础环境校验并提交后，自动接续安装核心依赖：

- **APT 系统包**：`python3` / `python3-pip` / `python3-venv`、`git` / `ripgrep`。
- **托管预编译运行时**：最新 Active LTS `Node.js`（含 `npm` / `npx`）与最新稳定版 `uv` / `uvx`，按地区镜像配置解析发布清单、校验 SHA-256 后解压至 `/usr/local/lib/` 并原子切换 `/usr/local/bin/` 软链；升级失败或取消保留原版本。
- **镜像配置**：按地区写入带托管标记的 APT / pip / uv / npm 镜像配置，不覆盖用户自定义配置。

基础环境 `ready` 仅表示 shell 与文件读写可用；全部核心依赖验证并记录版本后才视为完整安装。环境设置与软件包管理页提供“修复环境”、检查更新与一键更新核心环境入口，不重新下载 rootfs。模型侧 `install_packages` 为独立受权限控制工具，不在 MCP 调用内隐式执行。

### 5.2 可选办公与文档依赖包

办公依赖为环境设置中的独立可选包，不参与 Ubuntu 首装，用户确认后按 Ubuntu Noble ARM64 APT 白名单安装并逐组校验：

| 分组 | apt 软件包 | 能力范围 |
|---|---|---|
| 文档与格式转换 | `libreoffice-writer`、`libreoffice-calc`、`libreoffice-impress`、`libreoffice-draw`、`pandoc`、`fonts-noto-cjk`、`fontconfig`、`fonts-liberation`、`fonts-crosextra-carlito`、`fonts-crosextra-caladea` | 无界面转换 DOCX/XLSX/PPTX/ODF/Markdown/HTML，提供中英文字体 |
| 表格与 Office 脚本 | `python3-docx`、`python3-openpyxl`、`python3-xlsxwriter`、`python3-xlrd`、`python3-xlwt`、`python3-odf`、`python3-pandas`、`python3-pypdf`、`python3-matplotlib`、`python3-pil`、`csvkit` | Office / PDF / CSV 脚本读写、分析与绘图 |
| PDF 与文件元数据 | `poppler-utils`、`qpdf`、`ghostscript`、`libimage-exiftool-perl` | PDF 提取、合并拆分、渲染与元数据读取 |
| 扫描件与图像 | `ocrmypdf`、`tesseract-ocr`、`tesseract-ocr-eng`、`tesseract-ocr-chi-sim`、`tesseract-ocr-chi-tra`、`tesseract-ocr-osd`、`imagemagick` | 中英文 OCR、扫描 PDF 文字层与图像处理 |
| 旧版格式与归档 | `antiword`、`catdoc`、`unrtf`、`odt2txt`、`zip`、`unzip`、`7zip` | 旧版 Word/RTF/ODF 提取及 ZIP/7z 处理（按 `7z` 校验） |

文档分组在校验前原子写入 `/usr/local/bin/libreoffice` 与 `/usr/local/bin/soffice` 兼容入口，直接调用 `/usr/lib/libreoffice/program/soffice.bin --headless`，绕开 Android 禁止访问 `/proc/version` 导致的 `oosplash` 中止。

### 5.3 交互式 PTY 终端与远端 SSH

- 本地 Ubuntu 终端通过原生 `libphase_pty.so`（PRoot 或 `--root-chroot-pty`）与前端 `xterm2` 提供完整交互会话，支持防抖 `SIGWINCH`、移动端 `Ctrl`/`Alt`/`^C` 快捷栏、退出重连与右侧工作台切标签保活。交互终端不作为 MCP 传输通道。
- 远端 SSH/SFTP 工作区通过 `SshConnectionManager`、`SshWorkspaceFileAccess` 与 `SshPtyBackend` 接入，采用首次连接 TOFU 主机指纹校验，密钥/口令仅存安全存储。

## 6. 进程桥与命令工具

<a id="extensions-process"></a>

原始进程与 PTY 桥定义于 [pigeons/process_api.dart](../pigeons/process_api.dart)，由 `LinuxProcessHost.kt` 与原生监督进程执行：

- 按 `ownerId` / `processId` 隔离模型运行、后台任务、MCP 连接与用户终端；字节块携带 `sequence` 与背压确认，接收端执行流式 UTF-8 解码，退出事件在两路尾部输出消费完毕后交付一次。
- 取消或超时向受管理进程组发送终止信号并回收后代进程与 FD；应用重启不恢复旧 OS PID，未结束任务记为 `interrupted`。
- 同步 `shell` 保留尾部 2000 行 / 50 KiB 模型预览与 8 MiB 单次输出停止上限（超预览时落盘完整日志附件）；后台模式（`background: true` / `yieldMs`）交由 [后台命令任务](./background_tasks.md) 管理，保留每路最新 256 KiB 有界日志。
- `grep` / `find` 在本地工作区直接由 Rust `phase-tools` 执行，在远端 SSH 工作区经远端命令执行。

## 7. 系统命令通道与虚拟屏

<a id="extensions-channels"></a>

Android 原生宿主机命令（`android_shell`：App / Shizuku / Root）与独立虚拟屏（`shizuku_display` / `root_display`）契约统一见 [Android 系统命令通道与虚拟屏](./system_command_channels_design.md)。

## 8. 上下文、滚动压缩与长期记忆

<a id="extensions-planning"></a>

- **上下文预算与滚动压缩**：完整计量、四协议归一化、models.dev 目录、`ContextMeter`、滚动检查点与 `read_history` 契约见 [上下文管理、Token 用量与缓存统计](./context_management_and_usage_design.md)。
- **长期记忆（`MemoryEntry`）**：助手可配置记忆范围（关闭 / 仅当前助手 / 助手与全局）。`read_memory` 按关键字检索（最多 20 条，来源与正文合计不超过 4000 字），审批/放行均默认允许；`write_memory` 审批档默认询问、放行档默认允许，执行时复检当前范围。设置页支持新增、编辑、停用与删除；普通工具结果、摘要与复制会话均不自动写入记忆。

## 9. 单子代理委派（已实现）

<a id="extensions-subagent"></a>

`delegate_task` 在同一 `AgentLoop` 引擎上派生独立 `AgentRun`（记录 `parentRunId`、`agentId`、`parentToolCallId`）：

- 显式传入子任务目标与上下文，不复制父会话可变消息流；子运行模型按用户模型路由配置在创建时固定，失败不静默切模型或自动重委派。
- 父子权限模式与工具范围取交集，子代理不可继续委派；父运行等待期间让出设备队列，父运行停止时级联取消子模型请求、确认、命令与连接。
- 界面通过巧月结构化子代理工具卡片流式展示进度、子工具调用与请求统计，子结果（结论、产物与失败/取消状态）回填父运行。

## 10. 声明式扩展包与程序化钩子（待建：E7）

<a id="extensions-plugins"></a>

### 10.1 声明式扩展包

在现有 MCP 与 Skills 基础上，后续以 `manifest.json` + `skills/` + MCP 启动声明 + 可选 `resources/` 形成声明式扩展包：

- 清单仅声明 `id`、`name`、`version`、`apiVersion`、组件路径、运行时依赖与请求能力，不含用户凭据；组件只能指向包内已校验相对路径。
- 流程为「安装 → 校验 → 展示来源/能力/依赖 → 用户启用 → 加入助手范围」；安装不自动执行代码或放开工具，升级采用 staging 并展示能力差异，卸载停止所属进程且不删共享依赖或工作区。

### 10.2 可选受限钩子

仅在实际扩展场景明确后引入本地 Node 宿主钩子（复用进程管道，不内嵌第二套 Agent），首批限定于工具注册/调用、受限上下文补充与运行结束通知：

- 宿主固定顺序、输入投影、时限与输出预算；运行配置、权限、取消与密钥不可被钩子改写。
- 崩溃、超时或非法返回归属到对应扩展，不吞异常；UI 输出仅限既有 Part / 产物，不加载动态 Dart/Flutter 代码。

## 11. 其他待建扩展与远期立项

<a id="extensions-product"></a>
<a id="extensions-later"></a>

| 能力 | 定位 | 关键契约与完成门槛 |
|---|---|---|
| **B2 加密备份与恢复** | 待建 | 独立口令 + KDF + AEAD；版本化清单覆盖配置、助手、分支、运行/工具记录、附件与扩展配置；排除所有凭据、rootfs 与运行句柄；先认证预览，恢复时重映射 ID 并在 staging 事务提交，凭据标为需重新配置 |
| **B3 协议原生文档上传** | 待建 | 按模型/协议显式选择上传，缓存远程文件 ID、附件哈希与端点归属，支持进度/取消/过期清理；跨端点不复用 ID，无能力时不静默降级 |
| **网络 Skill 来源** | 远期 | 接入固定仓库版本/提交或校验地址，展示更新差异并复用 staging 校验，无自动执行安装脚本 |
| **多子代理并发与 Fork** | 远期 | 定义并发预算、工作区写冲突与设备队列仲裁，先从只读并发任务起步 |
| **Code Mode / 远程访问** | 远期 | 分别以工具宿主稳定与明确鉴权/可见范围为前置，默认不暴露命令或整个工作区 |
