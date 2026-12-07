# 动效实现规范

> 本文件是 [AGENTS.md](../../AGENTS.md) 的专题硬性约束（同等效力），动效档位、时长与视觉节奏以 [DESIGN.md §7](../../DESIGN.md) 为准。凡新增或修改 `AnimationController`、`CurvedAnimation`、`Hero`、`AnimatedSwitcher` 或路由 / 底板的动画曲线，改动前必须先读本文件。

## 1. 收起、关闭与退场起手即动

- 必须：收起、关闭、退场（值由 1 回到 0）与展开、打开一样起手即动、末尾缓停——曲线沿正向时间作用在「当前值 → 目标值」上，与原型 CSS transition 语义一致；高度、宽度、位移、缩放在点按后的首帧即开始变化，淡出同样起手即淡。
- 禁止：把减速曲线（`criticalCurve`、`criticalFastCurve`、`pageExitCurve`、`Curves.easeOut` 族与各类弹簧曲线）直接用作反向曲线。以下位置在反向时都按 `transform(t)`（`t` 由 1 到 0）倒放求值，减速曲线会被倒放成先慢后快——临界弹簧收起时前约 200ms 几乎不动，随后猛然合拢：
  - `CurvedAnimation.reverseCurve`，以及未设 `reverseCurve` 时的 `curve`；
  - `Hero.reverseCurve`、`AnimatedSwitcher.switchOutCurve`、`AnimationStyle.reverseCurve`（底板）；
  - 在 builder 中对由 `controller.reverse()` 驱动的控制器值直接调用 `curve.transform(value)`。
- 必须：上述反向位置传 `AppMotion` 的翻转令牌（`criticalReverseCurve`、`criticalFastReverseCurve`、`menuReverseCurve`、`sheetCloseReverseCurve`；双向都要回弹的图标互换用 `bounceReverseCurve`），淡出传 `Curves.easeIn` 或 `Interval(a, 1, curve: Curves.easeIn)`（倒放后即为起手即淡）。缺少合适令牌时在 `AppMotion` 新增，不在调用处临时拼装。
- 必须：翻转曲线在 `AppMotion` 以 `static final` 单例定义；禁止在 `build`、getter 或组件内临时调用 `.flipped`（底板 `didUpdateWidget` 会断言前后 `reverseCurve` 为同一实例）。
- 必须：按方向使用不同曲线时，二选一实现：
  - 用 `CurvedAnimation(curve:, reverseCurve:)` 持有，由它锁定本轮方向，中途反向不跳变；
  - 用 `animateTo` / `animateBack(target, curve:)` 让控制器值直接成为可见值，不经过反向曲线；频繁来回切换、要求中途反向也立即响应的折展（如消息列表 `QiaoyueCollapsible`）优先采用。
- 禁止：在 builder 中按 `status == AnimationStatus.reverse` 切换同一属性的曲线（中途反向时两条曲线取值不同，会跳变）。
- 例外：不会中途反向的进退场分支（如 `AnimatedSwitcher` 出场子项的 `transitionBuilder`）可按方向分别取视觉，但出场分支仍须正向时间求值（`curve.transform(1 - value)`）；按路由进度自行映射正向时间的页面转场（`PredictiveBackKinematics`）、手势跟手进度、物理模拟驱动（`animateWith` / `fling`）不经过反向曲线，不受本节约束；模态遮罩 `barrierCurve` 由框架双向共用，可不翻转。

## 2. 验证

- 必须：新增或修改收起 / 关闭动效时补充组件测试：反向开始后约 20% 时长内，主体位移或高度已完成 40% 以上，且中途反向后下一帧取值连续（参照 `test/features/chat/message_collapse_motion_test.dart`）。
