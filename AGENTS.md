# AGENTS 协作规范（phase）

## 1. 文档定位与适用范围

- 必须：本文件是协作规范主入口，适用于代码、文档、提交与评审；界面规范见 [DESIGN.md](./DESIGN.md)，具体功能契约以 `docs/` 下对应设计文档为准，不在此重复实现细节。优先级 `AGENTS.md > 口头约定 > 默认习惯`。
- 必须：与上层系统 / 平台硬性指令冲突时以上层为准，并在沟通中说明冲突点。
- 禁止：按个人偏好绕开本文件的硬性规则。
- 例外：紧急修复可先提交止血补丁，之后补齐规范项。

## 2. 项目目录结构（精简）

```text
.
├─ lib/
│  ├─ main.dart  # 应用入口
│  ├─ app.dart   # 应用根装配
│  ├─ core/      # 真正跨业务复用的基础能力（error/ media/ native/ router/ theme/ utils/ widgets/）
│  ├─ data/      # 共享数据契约与数据访问边界（models/ repositories/ datasources/）
│  ├─ providers/ # 模型协议适配层（OpenAI/Anthropic/Google/SSE/附件编码，不作为 Riverpod 状态目录）
│  └─ features/  # 按业务职责划分的功能模块
│     ├─ chat|projects|assistants|memory|content|generative_ui/
│     ├─ workspace|execution|commands|tasks|tools|subagent|mcp|skills|web_search|browser/
│     └─ providers_config|settings|media_generation|image_generation|video_generation/
├─ native/       # Rust 核心单二进制工作区（phase_core: phase-doc / phase-net / phase-tools / phase-ffi）
├─ pigeons/      # Dart ↔ Android 原生桥接定义（execution_api/ command_api/ process_api/ browser_api）
├─ android/      # Android 原生宿主（执行引擎、Root/Shizuku/App 通道、PRoot/chroot 桥接）
├─ tool/         # 代码生成与原生构建脚本（build_rust_core.sh、build_linux_native.sh、generate_execution_bridge.sh、generate_icons.dart 等）
├─ third_party/  # 第三方原生源码与依赖说明
├─ docs/         # 产品与技术设计文档（专题硬性约束按需放入 docs/rules/）
├─ test/         # 单元与组件测试
├─ AGENTS.md  CLAUDE.md（只导入 AGENTS.md）  DESIGN.md（巧月界面设计规范）
```

- 必须：按业务职责组织 `lib/features/`，只有真正跨业务复用的能力放入 `lib/core/`。
- 必须：共享数据契约放在 `lib/data/models/`，数据访问分别由 `lib/data/repositories/` 和 `lib/data/datasources/` 承担，避免无实际价值的重复抽象层。
- 必须：`lib/providers/` 仅用于模型协议适配，不作为 Riverpod 状态目录；状态定义放在所属业务职责附近。
- 必须：初始化、路由与依赖装配集中在应用装配边界；页面仅通过注入的状态对象和仓储访问业务。
- 禁止：页面层直接操作网络、数据库或存储插件，或单文件混杂“页面布局 + 业务编排 + 数据转换”；数据层与协议适配层反向依赖页面；共享组件因装配需要反向依赖具体 feature。
- 例外：极简静态页面可不拆控制器；短期 PoC 可临时放置，合并前归位。

## 3. 技术栈、编码与状态规范

- 必须：使用 `pubspec.yaml` 声明的 Flutter / Dart SDK 与依赖；解析版本以 `pubspec.lock` 为准，工具链以本机 `flutter --version` 为准。优先使用 SDK、标准库和已有依赖。
- 必须：新增或升级依赖前说明必要性与影响，并同步维护 `pubspec.yaml` 与 `pubspec.lock`。
- 必须：分析器规则以 `analysis_options.yaml` 为准；禁止通过关闭 lint 绕过问题。
- 必须：源码、配置、文档一律 UTF-8；文件名 `snake_case`、类型 `PascalCase`、成员与常量 `camelCase`。
- 必须：单文件超过约 300 行时评估拆分，职责混杂必须拆；优先复用已有组件与服务。
- 禁止：冗余实现、死代码、复制粘贴式重复逻辑。
- 禁止：过度防御性编程与面向臆想边界的冗余兜底——包括在调用链多层重复校验同一条件、为极低概率理论竞态或畸形输入堆砌多层状态机 / 巨型正则 / 迷你解析器 / 二次反序列化、在已有执行边界拦截后仍额外查库做冗余过滤，或为微小收益引入静态全局缓存与跨层透传钩子。
- 必须：对外部评审与 AI 审查（如 Codex 等）意见独立研判，只修复真实缺陷、数据一致性问题与明确契约违背；拒绝为迎合审查工具的极端假设层层打补丁、膨胀代码量或增加提示词复杂度，驳回项直接说明理由。
- 例外：涉及不可逆破坏、安全凭据存储或真实已复现的故障，仅在单一权威边界做必要防护，禁止多层重复铺设。
- 必须：共享业务状态使用 Riverpod 3 注解 API（`Notifier` / `AsyncNotifier`），路由使用 `go_router`；禁止使用 Riverpod legacy API。焦点、草稿、展开和动画等局部状态可由 Widget 持有。
- 必须：`build()` 不执行网络或存储副作用；优先使用 `async` / `await`，异步流程须处理重复提交、过期结果、生命周期、异常与资源释放。
- 必须：修改生成输入（Drift、Riverpod、JSON、Pigeon、FRB Rust 桥接、原生执行器等）后运行对应生成 / 构建命令，并将生成物与源码一并维护；禁止手改生成代码（如 `*.g.dart`、`*.g.kt`、`frb_generated*`）。
- 例外：生成文件不受 300 行拆分规则约束。

## 4. 注释、提示词与文案规范

- 必须：复杂逻辑写高价值注释，重点覆盖异步流程、状态切换、定时器 / 防抖、边界条件与平台差异；注释解释“为什么”，不只是“做了什么”；修改行为时同步清理失效注释。
- 必须：复杂文件顶部写职责边界（输入、输出、副作用）。
- 禁止：低价值复述注释。
- 例外：直白的 getter 与样板代码可不写注释。
- 必须：系统提示词、工具定义（`description`、`promptSnippet`、`promptGuidelines` 及入参说明）仅描述职责、输入输出语义与必要约束，保持客观极简。
- 禁止：在提示词中诱导模型偏向绝对路径或过度强调绝对路径（优先支持并引导工作区相对路径）、向模型暴露宿主底层实现细节或依赖工具（如提到底层已安装的 `ripgrep (rg)` 等），或要求模型进行多余的文件追踪与变动追踪总结。

## 5. 数据、错误与安全

- 必须：业务数据访问经仓储和数据源边界；模型、持久化结构（含数据库迁移）及生成代码保持一致，修改结构时同步更新相关定义与生成物。
- 必须：网络、存储和平台边界将异常映射为项目统一的 `Failure`；调用方明确处理失败，禁止吞异常或伪装成功。
- 必须：协议或平台差异隔离在适配层，对业务层提供明确的类型化接口；取消、错误和资源释放须沿调用链正确传递。
- 必须：敏感凭据只通过安全存储接口按用途存取；禁止放入普通模型、偏好设置、日志或面向模型的上下文。
- 必须：使用项目日志设施；禁止直接 `print`，禁止记录密钥、鉴权信息、用户对话或未经脱敏的请求 / 响应正文（URL 参数与异常内容同样按敏感信息处理）。

## 6. UI 与交互规范

- 必须：视觉原则、色彩令牌（`QiaoyueColors` / `ColorScheme`）、排版、线与结结构、工具卡片、动效、文案及设置信息架构以 [DESIGN.md](./DESIGN.md) 为准。
- 必须：浅色（素绢）与深色（墨纸）主题下均保证文字、图标与状态对比度可读；颜色取自主题令牌，禁止散写与语义脱节的硬编码颜色。
- 必须：所有内置工具均须按语义解析入参与回执并渲染巧月结构化工具卡片（含收起摘要、展开详情、待确认预览与失败诊断，展示前脱敏）；禁止落入通用兜底面板直接倾倒原始 JSON（细则见 [docs/rules/tool_cards.md](./docs/rules/tool_cards.md)）。
- 禁止：违背 [DESIGN.md](./DESIGN.md) 的渐变填充、常态毛玻璃模糊、按下缩放（`scale`）以及用 Emoji 或文字代替功能图标（功能图标统一来自 `QiaoyueIcons`；缺图时先补进数据源与设计稿，不临时引入其他图标库；编程语言文件的笔画字标只标类型，不在此列）。
- 禁止：在界面中堆砌不言自明的多余标签、副标题、说明文案或常识性解释（例如给语义自明的 `Chat / Agent` 滑块附加“对话模式”标题与解释文案），更不得为此占用列表或内容区纵向空间。
- 必须：收起、关闭与退场动效起手即动、末尾缓停；禁止把减速 / 弹簧曲线直接作为反向曲线倒放（细则见 [docs/rules/motion.md](./docs/rules/motion.md)）。
- 必须：UI 改动交付时给出可复现检查清单（步骤 + 预期），并在浅色与深色主题下确认。
- 例外：可访问性修复或平台组件约束导致偏离时，在代码注释中说明原因。

## 7. 命令、检查与 Android 真机安装

- 必须：与用户的沟通一律使用简体中文；标识符、命令、路径与报错保持原文。
- 必须：高耗时构建或代码生成前说明目的与预计耗时。
- 必须：Dart 改动完成后在当前工作区根目录执行与 CI 一致的静态检查并回报实际结果（`pigeons/` 改动须先重生成并确认无未提交差异；`native/phase_core/` 改动须在 `native/phase_core` 执行 `cargo test --workspace`；`android/` 改动须在 `android` 执行 `gradle :app:testDebugUnitTest`）：

  ```bash
  dart format --output=none --set-exit-if-changed lib test
  python3 tool/ci_analyze.py --no-pub
  git diff --check
  ```

- 禁止：静态分析只抽检改动文件或仅过滤 `error` 绕过 `python3 tool/ci_analyze.py --no-pub` 全库门禁。
- 例外：只改文档 / 注释 / 纯资源时可跳过 `dart format` 与 `tool/ci_analyze.py`，并说明原因。
- 必须：常用代码生成与原生构建命令按需在仓库根目录执行：
  - Drift / Riverpod / JSON：`dart run build_runner build --delete-conflicting-outputs`
  - Pigeon 原生桥接：`bash tool/generate_execution_bridge.sh`
  - FRB Dart ↔ Rust 桥接（`phase-ffi/src/api/` 改动）：`flutter_rust_bridge_codegen generate`
  - Rust 核心（`native/phase_core/` 改动或新工作树首次构建）：`bash tool/build_rust_core.sh --host-only` / `bash tool/build_rust_core.sh --all`
  - 原生执行器（`tool/native/` 改动或新工作树首次构建 Android 包）：`bash tool/build_linux_native.sh`
- 禁止：未经请求接管长生命周期任务并长时间阻塞终端。
- 例外：用户明确要求接管运行 / 调试时可执行，并持续同步状态。
- 必须：安装 Android 真机包前先用 `adb devices -l` 确认授权的 USB Android 设备，并将目标序列号明确传给 `adb -s`。代码修改完成、适用检查通过且设备目标明确时，直接构建 Profile 包、覆盖安装并启动，无需再次询问；纯文档修改除外：

  ```bash
  flutter build apk --profile
  adb -s "$DEVICE" install -r build/app/outputs/flutter-apk/app-profile.apk
  adb -s "$DEVICE" shell am start -W -n app.xiangyue.phase/.MainActivity
  ```

- 必须：在工作树本地构建 Android 包或运行依赖 Rust FFI 的宿主机测试时，若缺少未入库的 `build/linux-native/jniLibs`、`build/rust-core/jniLibs` 或 `build/rust-core/host/libphase_core.so`，先运行对应构建脚本（或软链接主目录构建产物）；若启用正式 release 签名，将主目录被忽略的 `android/key.properties` 与对应 keystore 软链接进工作树 `android/`（禁止复制提交或修改原文件），主目录也缺失时则按签名缺失停止。
- 禁止：更新已有安装时使用 `flutter install`、`adb uninstall`、`pm clear` 等破坏性或丢数据操作（只用 `adb install -r`）；禁止在多台 USB Android 设备时猜测目标，禁止通过修改应用 ID 或签名绕过安装错误。安装失败时保留设备数据并报告实际错误，不将构建成功当作安装成功；Debug 包仅用于调试，不作为真机 UI / 性能验收包。

## 8. 测试与验收规范

- 必须：功能改动至少覆盖“主流程 + 一个异常 / 边界路径”，并执行对应范围的 `flutter test` 回报实际结果。
- 必须：修改共享组件、全局 Provider、数据库或页面公共入口（如 `ChatInputBar`、`ChatPage`、`AppDatabase`、路由或默认设置项等）时，先用 `rg -l` 排查并回归所有依赖该符号的测试文件及受影响的 `test/ui/` 端到端用例；大范围公共改动须跑全量 `flutter test`（或全部 `tool/ci_test_shard.py` 分片）。
- 必须：涉及单行 / 折行排版或动态数字 / 文案宽度的 UI 改动，测试须覆盖极值宽度文案（如 4 位以上数值或长标签）与窄屏大字号组合，确认无 `RenderFlex` 溢出。
- 必须：测试按行为命名，文件遵循 `*_test.dart`。
- 禁止：按审查轮次堆砌测试文件（如 `*_round1_fixes_test.dart`）或为过度防御补丁编写低价值臆想边界测试；回归用例须归位至对应业务模块测试并保持精炼。
- 必须：验证结果只陈述实际执行过的内容；不把静态检查、构建或生成代码等同于运行时验收。
- 禁止：未验证核心路径就提交“看起来可用”的改动。
- 例外：纯文档 / 注释 / 配置改动可不补充或运行测试；紧急热修可先提交，之后补齐测试验证；依赖真机宿主能力（如 Root / Shizuku / PRoot / 相机等）的集成路径须实机验证并在说明中记录结果。

## 9. 提交与 Worktree 变更管理

- 必须：改动仓库内容前先新建工作树，改动、检查、测试、提交与推送都在工作树里完成；代理自带工作树工具（如 Claude Code 的 `EnterWorktree`）时使用该工具，没有该工具时用 `git worktree add` 创建在已忽略的 `.worktrees/` 下。
- 必须：工作树基于最新 `origin/main`：创建前先 `git fetch origin`，本地 `main` 落后时 `git merge --ff-only origin/main`；新工作树首次使用先执行 `flutter pub get`。
- 禁止：在主目录改文件、切分支或提交；代理自带工作树工具时手动 `git worktree add`，或把工作树建在未忽略路径；在工作树中读写主目录文件；使用不带标记的 `git stash` / `git stash pop`。
- 例外：只读工作不需要工作树；用户明确要求在主目录改动时照做；工作树本地构建 Android 包时允许软链接主目录被忽略的构建产物或签名文件（见 §7）。
- 必须：Conventional Commit（`feat:`、`fix:`、`refactor:`、`docs:`、`test:`、`chore:` 等），提交单一目的，说明写“改了什么 + 为什么 + 影响范围”。
- 禁止：提交说明添加 `Co-Authored-By` 等署名；夹带无关改动。
- 禁止：擅自回退用户改动、执行破坏性 git 操作（如 `git reset --hard`）或改写历史（如 `commit --amend`）。
- 例外：用户明确授权时可执行，并先说明影响。
- 必须：合入 `main` 或开 PR 前先 `git fetch origin`，有新提交时在工作树分支执行 `git merge origin/main`（已推送分支不 rebase），解决冲突并重跑全库 `python3 tool/ci_analyze.py --no-pub` 与受影响测试后再合并、推送或提交 PR（合并与推送均按用户要求执行）。

## 10. 维护机制

- 必须：新规则写进规范文档：全局规则写本文件，单个复杂功能或专题约束写 `docs/rules/` 对应文件，并在本文件通过“改动涉及 → 先读”索引表挂接（与本文件同等效力，按需查阅）。
- 必须：本文件只写规则（必须 / 禁止 / 例外），不写代码实现细节，保持在 30 KiB 以内（`wc -c AGENTS.md` ≤ 30720），细节放 `docs/rules/`。
- 必须：调整一级 / 二级目录时同步更新 §2。
- 必须：发现规则冲突或过期时收敛为单一条目，删除重复与矛盾描述。
- 例外：过渡期可短期并存，但须标注清理条件与截止时点。

### 改动涉及 → 先读

| 改动涉及 | 先读文档 |
|---|---|
| 新增或修改内置工具、工具入参 / 回执结构、工具卡片或确认底板展示 | [docs/rules/tool_cards.md](./docs/rules/tool_cards.md)、[DESIGN.md §5](./DESIGN.md) |
| 新增或修改动画控制器、折展 / 弹出 / 退场曲线（`reverseCurve`、`switchOutCurve`、`Hero` 曲线） | [docs/rules/motion.md](./docs/rules/motion.md)、[DESIGN.md §7](./DESIGN.md) |
| 新增或修改图标、动效图标、结的位置 | [docs/rules/icons.md](./docs/rules/icons.md)、[DESIGN.md §1](./DESIGN.md) |
