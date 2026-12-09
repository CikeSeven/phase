# Ubuntu 工作区、文件系统与进程桥设计

更新：2026-12-09｜平台：Android（内置 Ubuntu 24.04 ARM64 / 远端 SSH）

本文记录相月工作区文件系统布局、Ubuntu 运行后端（PRoot / Root 原生 chroot）、交互式 PTY 终端、远端 SSH/SFTP 工作区、Android SAF 文件暴露与进程桥的现行契约。项目模式共享目录细节见 [项目模式与共享工作区](./projects.md)，后台命令生命周期见 [后台命令任务](./background_tasks.md)，系统宿主机命令通道见 [Android 系统命令通道与虚拟屏](./system_command_channels_design.md)。

## 1. 核心方向与边界

| 事项 | 现行契约 |
|---|---|
| Ubuntu 环境 | 所有本地会话与项目共用一套固定 rootfs、系统目录与已安装运行时依赖 |
| 工作区目录 | 普通会话位于 `/sessions/<conversationId>`，项目会话共享 `/projects/<projectId>`，无 `/workspace` bind 层 |
| Skills 与 MCP | Skills 扁平存放于 `/skills/<slug>`；本地 MCP stdio 服务目录位于 `/services/mcp/<serverId>` |
| 跨端公共目录 | `$PHASE_SHARED` 在文件工具、Ubuntu 与 Android Shell 间同路径直通 |
| 执行后端 | 本地默认 PRoot（应用 UID）；已授权 Root 且开启开关时可切换 Root 原生 chroot；项目与工作区另支持绑定远端 SSH/SFTP |
| 交互与后台 | `shell` 每次为独立非交互进程，支持 `background` / `yieldMs` 转交后台任务；右侧工作台另提供独立交互式 PTY 终端（`libphase_pty.so` + `xterm2`） |
| 权限定位 | 沿用会话审批（`basic`）/ 放行（`fullAccess`）两档与显式工具规则；目录归属不构成操作系统级沙箱 |

PRoot 进程运行在应用 UID 下，guest root 身份不等同于 Android Root；开启 Root 原生 chroot 需显式 Root 授权。宿主不将业务数据库、安全存储或凭据自动挂入 guest 文件树。

## 2. 文件系统布局

`<app noBackupFilesDir>` 由 Android 平台返回，业务代码不硬编码设备路径：

```text
<app noBackupFilesDir>/linux/
├── environments/ubuntu/rootfs/
│   ├── bin/、usr/、etc/、var/、root/、tmp/……
│   ├── sessions/
│   │   └── <conversationId>/
│   │       ├── imports/<attachment_id>/<原文件名>
│   │       └── 用户／Agent 生成的文件
│   ├── projects/
│   │   └── <projectId>/
│   ├── skills/
│   │   └── <slug>/
│   └── services/mcp/<serverId>/
├── staging/                         # 下载、校验、解包与暂存副本
└── processes/                       # 原生监督进程回执与 PRoot 临时数据
```

| 用途 | Ubuntu guest 路径 | 实际宿主位置 |
|---|---|---|
| 共享 Ubuntu 根目录 | `/` | `linux/environments/ubuntu/rootfs` |
| 普通会话工作区 | `/sessions/<conversationId>` | `<rootfs>/sessions/<conversationId>` |
| 项目共享工作区 | `/projects/<projectId>` | `<rootfs>/projects/<projectId>` |
| Skill 唯一真源目录 | `/skills/<slug>` | `<rootfs>/skills/<slug>` |
| 本地 MCP 默认目录 | `/services/mcp/<serverId>` | `<rootfs>/services/mcp/<serverId>` |
| 跨端公共交换目录 | `$PHASE_SHARED` | 应用受管跨端共享目录（Ubuntu 与 Android Shell 同路径互通） |

- `Workspace.id` 与所属普通会话 ID 或项目 ID 一致，路径拼接统一由同一布局入口（`UbuntuFilesystemLayout.kt` / Dart 工作区仓储）提供。
- rootfs 目录存在不代表 Ubuntu 可执行；是否注入 `shell` 与 `install_packages` 取决于环境 `ready` 状态（或已绑定就绪的 SSH 工作区）及模型工具能力。

## 3. `shell`、文件工具与本地搜索

### 3.1 `shell` 执行契约

工具签名：`shell(command, cwd?, timeout?, background?, yieldMs?)`。

- `command` 原样交给 `/bin/sh -c`；`cwd` 省略时取当前工作区根（`/sessions/<id>`、`/projects/<id>` 或远端 SSH 目录），显式指定时接受 guest 绝对路径，无效或不存在的目录直接失败，不回退重跑。
- 每次调用为独立非交互进程，不加载 rc，`cd` / 局部变量不跨调用保留；文件与已安装软件包持久保留。
- 同步调用保留尾部 2000 行 / 50 KiB 模型预览与 8 MiB 输出停止上限，超预览时保存完整日志附件；**本地前台 shell 不再扫描工作区自动复制文件为对话产物附件**，文件变化直接保留在工作区供文件工具或工作台访问。
- `background: true` 或 `yieldMs` 超出等待窗口后转交后台任务管理，详见 [后台命令任务](./background_tasks.md)。

### 3.2 文件工具与搜索

- `read_file`、`write_file`、`edit_file`、`list_files` 以当前工作区为相对路径根，同时支持当前环境的绝对路径与 `~`（Ubuntu 符号链接按 guest 解释，最多跟随 40 层）；文件管理页与会话复制/删除继续执行严格的工作区相对路径与符号链接防逃逸校验（`workspacePath`）。
- 附件原件只读保存在应用私有附件存储，按需导入工作区副本至 `imports/<attachment_id>/<原文件名>`（单文件上限 64 MiB）。
- `grep` / `find`：本地工作区由 Rust `phase-tools`（`PhaseToolsClient.workspaceSearch`）直接执行，无需等待 Ubuntu 安装；远端 SSH 工作区经远端命令执行。`grep` 默认上限 100 处匹配 / 50 KiB（单行截断 500 字符），`find` 默认上限 1000 项 / 50 KiB。

## 4. 环境生命周期与依赖管理

### 4.1 未安装、安装与卸载

- **未安装可用**：普通会话首次发送或创建项目时，可直接建立 `sessions/<id>` 或 `projects/<id>` 目录并使用本地文件与 Rust 搜索工具，不触发自动下载镜像。
- **安装提交**：沿用固定 Ubuntu 24.04 ARM64 镜像清单与 SHA-256 校验，经 Rust `phase-tools` 流式 `tar.gz` 解压到 `staging` 并执行探针验证，再独占提交系统内容至固定 rootfs；提交前拒绝镜像覆盖持久子树 `sessions/`、`projects/`、`skills/`、`services/`。
- **自动接续核心依赖**：Ubuntu 提交后自动安装 APT 核心包（`python3` / `pip` / `venv`、`git` / `ripgrep`）与托管预编译运行时（最新 Active LTS `Node.js`、`uv` / `uvx`）并按地区写入托管镜像配置；另提供可选办公依赖包，详见 [扩展设计 §5](./agent_extensions_design.md#extensions-runtime)。
- **卸载**：显式触发且与活跃任务/环境操作互斥，仅移除 Ubuntu 系统内容与依赖，**保留 `sessions/`、`projects/`、`skills/`、`services/` 持久子树**；任何失败或卸载流程严禁递归删除整个 rootfs。

### 4.2 会话复制、删除与恢复

- 普通会话复制独立复制所属目录、来源与附件；删除前先停止活动运行与后台任务，再清理 `sessions/<id>` 与托管产物，失败保留重试标记。
- 项目会话的共享目录生命周期与并发引用计数见 [项目模式与共享工作区](./projects.md)。
- 应用重启不恢复旧 OS PID，未收口命令按中断处理。

## 5. 进程桥、PTY 终端与远端 SSH

- **Pigeon 原始进程桥**（[pigeons/process_api.dart](../pigeons/process_api.dart) / `LinuxProcessHost.kt`）：按 `ownerId` 与 `processId` 隔离调用归属，仅接受正式固定 rootfs 或受管 staging rootfs，无 `/workspace` bind 参数，直接以 guest cwd 启动 PRoot 或 Root chroot 监督进程，同时同步 Android 辅助 GID 至 guest `/etc/group`（`GuestGroupSync.kt`）。
- **交互式 PTY 终端**：原生 `libphase_pty.so`（`PtyNative.kt`，支持 PRoot 与 `--root-chroot-pty`）配合 `xterm2` 提供完整终端体验；右侧工作台切换标签或收起抽屉保留活跃 PTY，退出终端显式终止进程组。
- **远端 SSH / SFTP**：配置独立保存于「环境设置」，连接采用 TOFU 主机指纹确认（`ssh_host_key_dialog.dart`），凭据仅存安全存储；文件读写（`SshWorkspaceFileAccess`）、`shell`、搜索与 PTY 终端（`SshPtyBackend`）无缝接入同一工作区接口。

## 6. Android SAF `PhaseWorkspaceDocumentsProvider`

`PhaseWorkspaceDocumentsProvider.kt` 与 `WorkspaceDocumentsResolver.kt` 向 Android 系统文件管理器暴露且仅暴露三个根目录：

- `phase_projects`（`projects/`）
- `phase_sessions`（`sessions/`）
- `phase_shared`（`$PHASE_SHARED` 跨端共享目录）

强制规范路径包含检查（带尾随分隔符防前缀混淆）、拒绝路径穿越段与空字节、删除不跟随符号链接，严禁暴露业务数据库、安全存储、Ubuntu 系统目录或 MCP/SSH 凭据。
