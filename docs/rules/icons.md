# 图标与动效图标规范

> 本文件是 [AGENTS.md](../../AGENTS.md) 的专题硬性约束（同等效力），视觉原则以 [DESIGN.md §1](../../DESIGN.md) 为准。凡新增或修改图标、动效图标、结的位置，或在界面里选用图标，改动前必须先读本文件。

## 1. 来源与流程

- 必须：功能图标统一来自 `QiaoyueIcons`（`lib/core/widgets/icons/`），静态图标用 `QiaoyueIcon`，动效图标用 `QiaoyueAnimatedIcon`；共享组件的图标参数收 `QiaoyueIconData`。
- 必须：数据源 `tool/icons/qiaoyue_icons.json` 是唯一来源（id、中文名、分组、24 网格路径、结坐标、替换说明、文件后缀、动效关键帧）；`lib/core/widgets/icons/qiaoyue_icons.g.dart` 由 `dart run tool/generate_icons.dart` 生成，禁止手改。
- 必须：新增图标按「先画进设计稿与数据源 → 生成 → golden」三步走：设计稿「图标全集」画板与数据源同步修改；生成后运行 `flutter test --update-goldens test/core/widgets/icons/qiaoyue_icons_golden_test.dart` 并目视检查 16 / 20 / 24dp × 素绢 / 墨纸六张 golden。
- 必须：原生悬浮虚拟屏窗口（Kotlin 自绘）的图标同样来自数据源：生成脚本按 `_nativeIcons` 清单输出 `android/app/src/main/kotlin/app/xiangyue/phase/display/QiaoyueNativeIcons.g.kt`，新增原生图标先登记清单再重新生成，禁止在 Kotlin 里手画图形。
- 必须：每个内置工具在 `ToolPresentation.icon` 有一枚专属图标，不落到 `QiaoyueIcons.tool` 兜底（`test/features/tools/tool_icon_coverage_test.dart` 校验）。
- 禁止：引入其他图标库、用 Material `Icons` / `Symbols` 或 Emoji、文字字符代替功能图标；缺图时先补进数据源与设计稿。
- 例外：编程语言文件的笔画字标（`fileDart`、`fileGo` 等）只标类型，不算以文字代替图标。

## 2. 构造

- 网格 `24`，活区 `20 × 20`（四周留 `2`）；结与路径不越出 `[1, 23]`（生成脚本校验）。
- 线宽 `1.5`，`16dp` 及以下补到 `1.75`（按网格单位，随尺寸等比缩放）；圆头端点、圆角连接；不填面，只有结与罗盘针实心。
- 光学尺寸：圆形构件直径 `17`，方形构件 `15 × 15`，文件 `14 × 18`；圆角容器 `3`、文件 `2.5`、小件 `2`。
- 间隙：平行线 `≥ 2`，线与结 `≥ 1`。

## 3. 结

- 结是 `3.5` 菱形（`M x y-1.75 l1.75 1.75-1.75 1.75-1.75-1.75Z`），常态与线同色；一图至多一颗，结本身就是物件时（列表符、滑块、省略点、结绳）可多颗。
- 位置：落在动作点——独立的点（感叹号与 i 的点、瞳孔、指示灯、终端光标）、交汇与中心（分叉、两段相接、停止的收结点、等你确认的靶心）、曲线或笔尖的线头。
- 禁止：在直线顺势的末端、箭头尾部或光标线之后打结（会被读成箭头或双向箭头）；纯符号（加、叉、勾、减、方向）不打结。
- 状态色：进行中只有结转茜（`QiaoyueIcon(active: true)` 或动效的 `accentKnot`），线条不变；其余一律跟随前景色。

## 4. 构件族与语义

- 同一容器承载同一类语义，字形放在容器中心区：圆＝状态与结果，盾＝权限与安全，气泡＝对话与提问，镜片＝搜索（镜片里放搜什么），文件＝文件类型与操作，文件夹＝目录与工作区，手机 / 窗口＝设备操控、网页与命令。
- 必须：按功能语义选图，一枚图标只表达一种意思，不跨语义复用（如刷新 `refresh` / 重试 `retry` / 重新生成 `regenerate` / 重启 `restart`，删除 `delete` / 移除 `remove` / 清除 `eraser` 各用各的）；每格的用途见数据源 `use` 与 `replaces`。
- 文件图标用 `qiaoyueFileIcon(fileName)`：完整文件名 → 最长后缀 → 通用 `file`；映射来自数据源的 `ext`，同一后缀只能归一枚图标。

## 5. 尺寸与颜色

| 场景 | 尺寸 | 线宽 | 颜色 |
|---|---|---|---|
| 聊天顶栏 | `22dp` | `1.5` | `ink` |
| 输入栏工具条、发送按钮 | `20dp` | `1.5` | `ink`；发送按钮 `onInkBtn` |
| 设置行图标框 | `18dp`（框 `36`） | `1.5` | `ink`；危险 `err` |
| 工具行与卡片 | `16dp` | `1.75` | `ink` / `ink2`；运行中结 `accent` |
| 标签、徽章、按钮内 | `14dp` | `1.75` | 跟随文字色 |

- 必须：颜色取主题令牌（`QiaoyueColors`），缺省继承 `IconTheme`；素绢与墨纸下都要可读。

## 6. 动效

- 动效在数据源 `motions` 中以图层 + 关键帧定义，生成为 `QiaoyueMotions.*`；曲线档位：利落（临界弹簧 ζ1.0 ω52，160ms）、轻弹（ζ0.55 ω44，240ms）、摆（ζ0.32 ω38，440ms）、描线（easeOutQuint）、离场（easeOutCubic）。
- 触发型（`QiaoyueAnimatedIcon.trigger`）：点按首帧即动，主体 `160–280ms`，整段不超过 `450ms`（复制回执含 `1s` 停留共 `1.48s`）。`trigger` 变为新的非空值时播放一次，变为 `null` 只复位；首次构建不播放，结果提示这类「出现即事件」的图标用 `playOnMount`。
- 循环型（`QiaoyueAnimatedIcon.loop`）：`0.8–1.6s` 一个周期，只在可见时运行，相位取帧时间戳，同屏多个实例同步。
- 禁止：在可能持续数分钟以上、常驻屏幕的入口（如输入栏后台任务胶囊）挂循环动效——循环期间逐帧出帧，长时间运行耗电；这类状态用茜色、计数或文字表达。
- 减少动态效果：不建动画，直接画静态图标（触发型的静态图标应表达终态，如复制回执期间传 `confirm`）。
- 动效不引入新颜色；只有结与等你确认的漾线在活跃时用茜。

| 动效 | 类型 | 时长 | 接入位置 |
|---|---|---|---|
| `send` / `steerSend` / `queueSend` | 触发 | 350 / 320 / 240ms | 输入栏发送按钮单击，按当前模式图标 |
| `copy` | 触发 | 1.48s | 用户消息与助手消息、代码块、图表、Diff、Mermaid、SVG、表格、文件预览面板与源码底板、后台任务终端的复制按钮 |
| `success` | 触发 | 450ms | 连接测试成功（服务商、MCP、搜索服务、SSH）、子代理步骤由运行中转完成 |
| `browser` | 触发 | 440ms | 工作台浏览器标签切到前台、浏览器工具成功 |
| `bell` | 触发 | 380ms | 设置「任务通知」授权开启 |
| `blink` | 触发 | 240ms | 密钥 / 密码显示与隐藏切换 |
| `pin` | 触发 | 380ms | 会话置顶后在置顶分组首次出现 |
| `delete` | 触发 | 310ms | 删除确认对话框弹出 |
| `memoryWrite` | 触发 | 240ms | `write_memory` 成功 |
| `ripple` | 触发 | 510ms | `click_node` 成功、工作台「接管操作」按钮出现 |
| `gesture` / `scroll` | 触发 | 280 / 360ms | `perform_gestures` / `scroll` 成功 |
| `running` | 循环 | 800ms | 后台任务停止中、子代理步骤运行中 |
| `pending` | 循环 | 1.6s | 后台任务启动中 |
| `awaitConfirm` | 循环 | 1.6s | 子任务待确认 |
| `testConnection` | 循环 | 800ms | 连接测试进行中 |
| `terminal` | 循环 | 1s | `shell` / `android_shell` 执行中的工具卡抬头 |
| `reasoning` | 循环 | 1.6s | 预留：思考状态现由丝线结与微光文字表达（DESIGN §4、§7） |

- 必须：新增接入在本表登记；触发型的触发值要在状态真正变化时改变（如以 `copied ? true : null`、点按计数驱动），不要每次重建都给新对象。
