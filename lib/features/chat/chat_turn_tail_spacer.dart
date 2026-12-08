import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 聊天消息列表中“新发轮次置顶动态留白”的布局测量与尾部占位原语。
///
/// 输入：当前锚定轮次的条目 key 列表、各条目布局后的实测高度，以及顶栏/底栏占位高度。
/// 输出：
/// - [TurnItemHeightTracker]：零重建追踪锚定轮次条目的布局高度；
/// - [TurnTailSpacerSliver]：在同一 layout pass 内按 `max(0, visibleHeight - turnHeight)`
///   计算动态尾部空白，消除 1 帧滞后与抖动。
/// 副作用：仅在布局阶段更新 [TurnTailMetrics] 高度表，不触发 `setState` 或子树重建。

/// 为 `SliverList` 外层包装提供与内部 `MessageBubble` 不重名的稳定值键。
@immutable
class TurnEntrySlotKey extends LocalKey {
  const TurnEntrySlotKey(this.entryKey);

  final Key entryKey;

  @override
  bool operator ==(Object other) =>
      other is TurnEntrySlotKey && other.entryKey == entryKey;

  @override
  int get hashCode => Object.hash(TurnEntrySlotKey, entryKey);

  @override
  String toString() => 'TurnEntrySlotKey($entryKey)';
}

/// 维护当前锚定轮次（新发用户消息及其后续回答）的条目高度与动态留白计算。
class TurnTailMetrics {
  List<Key> _activeKeys = const [];
  Set<Key> _activeKeySet = const {};
  bool _virtualized = false;
  final Map<Key, double> _heights = <Key, double>{};
  int _version = 0;

  /// 当前是否处于新发轮次的动态留白模式。
  bool get isActive => _activeKeys.isNotEmpty && !_virtualized;

  /// 结构变更版本号，用于驱动尾部占位 sliver 在仅 key 集合变化时重算布局。
  int get version => _version;

  bool isTracked(Key key) => !_virtualized && _activeKeySet.contains(key);

  /// 同步当前锚定轮次的条目 key 列表；仅在轮次切换或集合变化时更新版本号。
  void syncActiveKeys(List<Key> keys, {required bool virtualized}) {
    final sameLength = keys.length == _activeKeys.length;
    var sameKeys = sameLength && virtualized == _virtualized;
    if (sameKeys) {
      for (var i = 0; i < keys.length; i++) {
        if (keys[i] != _activeKeys[i]) {
          sameKeys = false;
          break;
        }
      }
    }
    if (sameKeys) return;

    _activeKeys = List<Key>.unmodifiable(keys);
    _activeKeySet = keys.isEmpty ? const {} : Set<Key>.of(keys);
    _virtualized = virtualized;
    if (_activeKeys.isEmpty || _virtualized) {
      _heights.clear();
    } else {
      _heights.removeWhere((key, _) => !_activeKeySet.contains(key));
    }
    _version++;
  }

  /// 清空当前轮次追踪（如切换会话时）。
  void clear() {
    if (_activeKeys.isEmpty && !_virtualized && _heights.isEmpty) return;
    _activeKeys = const [];
    _activeKeySet = const {};
    _virtualized = false;
    _heights.clear();
    _version++;
  }

  /// 记录已布局条目的最新高度；由渲染对象在 `performLayout` 同步写入。
  void recordHeight(Key key, double height) {
    if (!height.isFinite || height < 0) return;
    if (!_activeKeySet.contains(key)) return;
    _heights[key] = height;
  }

  /// 计算当前锚定轮次已知高度总和。
  double get measuredTurnHeight {
    if (!isActive) return 0;
    var total = 0.0;
    for (final key in _activeKeys) {
      final height = _heights[key];
      if (height != null) total += height;
    }
    return total;
  }

  /// 按视口可见阅读区高度计算需要补充的动态尾部空白高度。
  ///
  /// 当 `turnHeight < visibleHeight` 时补足差值，使新发用户消息可精确置顶、
  /// AI 输出在上半部分自上而下自然填充；超出一屏后归零，平滑过渡到贴底跟随。
  double computeExtraSpace(double visibleHeight) {
    if (!isActive || !visibleHeight.isFinite || visibleHeight <= 0) return 0;
    return math.max(0.0, visibleHeight - measuredTurnHeight);
  }
}

/// 包装 `SliverList` 单项，在需要时同步记录其布局高度与挂载渲染盒，不影响子组件身份与状态。
class TurnItemHeightTracker extends SingleChildRenderObjectWidget {
  const TurnItemHeightTracker({
    required this.metrics,
    required this.entryKey,
    required this.tracked,
    required super.child,
    this.entryRegistry,
    super.key,
  });

  final TurnTailMetrics metrics;
  final Key entryKey;
  final bool tracked;

  /// 可选注册表：记录当前已挂载条目的 [RenderBox]，供全文搜索跳转精准定位。
  final Map<Key, RenderBox>? entryRegistry;

  @override
  RenderTurnItemHeightTracker createRenderObject(BuildContext context) =>
      RenderTurnItemHeightTracker(metrics, entryKey, tracked, entryRegistry);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderTurnItemHeightTracker renderObject,
  ) {
    renderObject
      ..metrics = metrics
      ..entryRegistry = entryRegistry
      ..entryKey = entryKey
      ..tracked = tracked;
  }
}

/// 负责在布局阶段同步回报单项高度给 [TurnTailMetrics] 的代理渲染对象。
class RenderTurnItemHeightTracker extends RenderProxyBox {
  RenderTurnItemHeightTracker(
    this._metrics,
    this._entryKey,
    this._tracked,
    this._entryRegistry,
  );

  TurnTailMetrics _metrics;
  Key _entryKey;
  bool _tracked;
  Map<Key, RenderBox>? _entryRegistry;

  set metrics(TurnTailMetrics value) {
    if (identical(_metrics, value)) return;
    _metrics = value;
    if (_tracked && hasSize) {
      _metrics.recordHeight(_entryKey, size.height);
    }
  }

  set entryRegistry(Map<Key, RenderBox>? value) {
    if (identical(_entryRegistry, value)) return;
    if (attached && identical(_entryRegistry?[_entryKey], this)) {
      _entryRegistry?.remove(_entryKey);
    }
    _entryRegistry = value;
    if (attached) {
      _entryRegistry?[_entryKey] = this;
    }
  }

  set entryKey(Key value) {
    if (_entryKey == value) return;
    if (attached && identical(_entryRegistry?[_entryKey], this)) {
      _entryRegistry?.remove(_entryKey);
    }
    _entryKey = value;
    if (attached) {
      _entryRegistry?[_entryKey] = this;
    }
    if (_tracked && hasSize) {
      _metrics.recordHeight(_entryKey, size.height);
    }
  }

  set tracked(bool value) {
    if (_tracked == value) return;
    _tracked = value;
    if (_tracked && hasSize) {
      _metrics.recordHeight(_entryKey, size.height);
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _entryRegistry?[_entryKey] = this;
  }

  @override
  void detach() {
    if (identical(_entryRegistry?[_entryKey], this)) {
      _entryRegistry?.remove(_entryKey);
    }
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (_tracked) {
      _metrics.recordHeight(_entryKey, size.height);
    }
  }
}

/// 位于列表最底端的动态留白 sliver。
///
/// 依赖 `RenderViewport` 的顺序布局特性：前置消息列表布局完成并更新
/// [TurnTailMetrics] 之后，本 sliver 在同一帧内读取最新高度并输出精确的
/// `SliverGeometry`，实现新轮次置顶与 AI 增长消耗留白时的零帧差稳定。
class TurnTailSpacerSliver extends LeafRenderObjectWidget {
  const TurnTailSpacerSliver({
    required this.metrics,
    required this.version,
    required this.baseTopSpacerHeight,
    required this.baseBottomSpacerHeight,
    this.extraTopListenable,
    this.dynamicBottomListenable,
    this.bottomGap = 0,
    super.key,
  });

  final TurnTailMetrics metrics;
  final int version;
  final double baseTopSpacerHeight;
  final double baseBottomSpacerHeight;
  final ValueListenable<double>? extraTopListenable;
  final ValueListenable<double>? dynamicBottomListenable;
  final double bottomGap;

  @override
  RenderTurnTailSpacer createRenderObject(BuildContext context) =>
      RenderTurnTailSpacer(
        metrics,
        version,
        baseTopSpacerHeight,
        baseBottomSpacerHeight,
        extraTopListenable,
        dynamicBottomListenable,
        bottomGap,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderTurnTailSpacer renderObject,
  ) {
    renderObject
      ..metrics = metrics
      ..version = version
      ..baseTopSpacerHeight = baseTopSpacerHeight
      ..baseBottomSpacerHeight = baseBottomSpacerHeight
      ..extraTopListenable = extraTopListenable
      ..dynamicBottomListenable = dynamicBottomListenable
      ..bottomGap = bottomGap;
  }
}

/// 在同一 layout pass 内按当前视口高度与锚定轮次高度计算动态尾部留白的 sliver。
class RenderTurnTailSpacer extends RenderSliver {
  RenderTurnTailSpacer(
    this._metrics,
    this._version,
    this._baseTopSpacerHeight,
    this._baseBottomSpacerHeight,
    this._extraTopListenable,
    this._dynamicBottomListenable,
    this._bottomGap,
  );

  TurnTailMetrics _metrics;
  int _version;
  double _baseTopSpacerHeight;
  double _baseBottomSpacerHeight;
  ValueListenable<double>? _extraTopListenable;
  ValueListenable<double>? _dynamicBottomListenable;
  double _bottomGap;

  set metrics(TurnTailMetrics value) {
    if (identical(_metrics, value)) return;
    _metrics = value;
    markNeedsLayout();
  }

  set version(int value) {
    if (_version == value) return;
    _version = value;
    markNeedsLayout();
  }

  set baseTopSpacerHeight(double value) {
    if (_baseTopSpacerHeight == value) return;
    _baseTopSpacerHeight = value;
    markNeedsLayout();
  }

  set baseBottomSpacerHeight(double value) {
    if (_baseBottomSpacerHeight == value) return;
    _baseBottomSpacerHeight = value;
    markNeedsLayout();
  }

  set bottomGap(double value) {
    if (_bottomGap == value) return;
    _bottomGap = value;
    markNeedsLayout();
  }

  set extraTopListenable(ValueListenable<double>? value) {
    if (_extraTopListenable == value) return;
    if (attached) _extraTopListenable?.removeListener(_onPaddingChanged);
    _extraTopListenable = value;
    if (attached) _extraTopListenable?.addListener(_onPaddingChanged);
    markNeedsLayout();
  }

  set dynamicBottomListenable(ValueListenable<double>? value) {
    if (_dynamicBottomListenable == value) return;
    if (attached) _dynamicBottomListenable?.removeListener(_onPaddingChanged);
    _dynamicBottomListenable = value;
    if (attached) _dynamicBottomListenable?.addListener(_onPaddingChanged);
    markNeedsLayout();
  }

  void _onPaddingChanged() {
    if (attached) markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _extraTopListenable?.addListener(_onPaddingChanged);
    _dynamicBottomListenable?.addListener(_onPaddingChanged);
  }

  @override
  void detach() {
    _extraTopListenable?.removeListener(_onPaddingChanged);
    _dynamicBottomListenable?.removeListener(_onPaddingChanged);
    super.detach();
  }

  double get _effectiveTopSpacer =>
      _baseTopSpacerHeight + (_extraTopListenable?.value ?? 0.0);

  double get _effectiveBottomSpacer => _dynamicBottomListenable == null
      ? _baseBottomSpacerHeight
      : _bottomGap + _dynamicBottomListenable!.value;

  @override
  void performLayout() {
    final visibleHeight = math.max(
      0.0,
      constraints.viewportMainAxisExtent -
          _effectiveTopSpacer -
          _effectiveBottomSpacer,
    );
    final extent = _metrics.computeExtraSpace(visibleHeight);
    if (extent <= 0.0) {
      geometry = SliverGeometry.zero;
      return;
    }
    final painted = calculatePaintOffset(constraints, from: 0.0, to: extent);
    final cached = calculateCacheOffset(constraints, from: 0.0, to: extent);
    geometry = SliverGeometry(
      scrollExtent: extent,
      paintExtent: painted,
      maxPaintExtent: extent,
      cacheExtent: cached,
      hitTestExtent: painted,
    );
  }
}
