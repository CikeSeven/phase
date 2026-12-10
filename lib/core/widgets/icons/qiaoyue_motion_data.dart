// 巧月动效图标的数据类型与关键帧求值。
//
// 输入：生成文件里的 `QiaoyueMotion` 常量（图层 + 关键帧轨道，时间单位毫秒）；
// 输出：任意时刻每个图层的位移、缩放、旋转、透明度与描线区间，供动效绘制使用。
// 曲线取自设计稿「动效」画板的五个图标档位：利落 / 轻弹 / 摆三档是阻尼弹簧，
// 描线、离场与少量缓入缓出是三次贝塞尔；弹簧按段时长求解，末端做线性补偿，
// 保证每段准确落在终值、不留残余抖动。
import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';

import 'qiaoyue_icon_data.dart';

/// 触发型在事件发生时播放一次；循环型在可见期间按周期重复。
enum QiaoyueMotionKind { trigger, loop }

/// 关键帧可驱动的图层属性；未声明的属性取默认值（位移 0、缩放 1、透明 1、描线全段）。
enum QiaoyueTrackProperty {
  tx,
  ty,
  scale,
  scaleY,
  rotate,
  opacity,
  trimStart,
  trimEnd,
}

/// 关键帧到下一帧之间使用的曲线。
enum QiaoyueCurveKind {
  linear,

  /// 离场：easeOutCubic，起手即动。
  out,

  /// 描线：easeOutQuint，起笔快、收笔稳。
  stroke,

  /// 盘线、划线：标准缓动。
  standard,

  /// 摇铃、穿梭、翻转：对称缓入缓出。
  inOut,

  /// 眨眼合上的一瞬。
  blink,

  /// 等你确认的漾线外扩。
  halo,

  /// 利落：临界阻尼 ζ1.0 ω52。
  snap,

  /// 轻弹：ζ0.55 ω44，过冲约 12%。
  pop,

  /// 摆：ζ0.32 ω38，过冲两下再定。
  swing,
}

@immutable
class QiaoyueKeyframe {
  const QiaoyueKeyframe(
    this.ms,
    this.value, [
    this.curve = QiaoyueCurveKind.linear,
  ]);

  final int ms;
  final double value;

  /// 从本帧到下一帧的曲线；最后一帧上的曲线不生效。
  final QiaoyueCurveKind curve;
}

@immutable
class QiaoyueTrack {
  const QiaoyueTrack(this.property, this.keys);

  final QiaoyueTrackProperty property;
  final List<QiaoyueKeyframe> keys;

  /// 第一帧之前保持首值、最后一帧之后保持末值（等同 CSS `fill-mode: both`）。
  double valueAt(double ms) {
    final first = keys.first;
    if (ms <= first.ms) return first.value;
    for (var i = 0; i < keys.length - 1; i++) {
      final a = keys[i];
      final b = keys[i + 1];
      if (ms < b.ms) {
        final span = (b.ms - a.ms).toDouble();
        final u = (ms - a.ms) / span;
        final eased = qiaoyueEase(a.curve, u, span / 1000);
        return a.value + (b.value - a.value) * eased;
      }
    }
    return keys.last.value;
  }
}

/// 动效的一个图层：自带路径，或以 `base` 复用调用方当前显示的静态图标。
@immutable
class QiaoyueMotionLayer {
  const QiaoyueMotionLayer({
    this.stroke = const <double>[],
    this.knot = const <double>[],
    this.fill = const <double>[],
    this.base = false,
    this.pivotX = 12,
    this.pivotY = 12,
    this.strokeWidth,
    this.accent = false,
    this.tracks = const <QiaoyueTrack>[],
  });

  final List<double> stroke;
  final List<double> knot;
  final List<double> fill;

  /// 为真时绘制调用方的静态图标（眨眼、涟漪底图），忽略自身路径。
  final bool base;

  /// 缩放与旋转的中心（24 网格坐标）。
  final double pivotX;
  final double pivotY;

  /// 覆盖默认线宽（网格单位），如等你确认的漾线取 1.2。
  final double? strokeWidth;

  /// 为真时整层取茜色（漾线）。
  final bool accent;

  final List<QiaoyueTrack> tracks;

  double valueOf(QiaoyueTrackProperty property, double ms) {
    for (final track in tracks) {
      if (track.property == property) return track.valueAt(ms);
    }
    return _defaults[property]!;
  }

  static const Map<QiaoyueTrackProperty, double> _defaults = {
    QiaoyueTrackProperty.tx: 0,
    QiaoyueTrackProperty.ty: 0,
    QiaoyueTrackProperty.scale: 1,
    QiaoyueTrackProperty.scaleY: 1,
    QiaoyueTrackProperty.rotate: 0,
    QiaoyueTrackProperty.opacity: 1,
    QiaoyueTrackProperty.trimStart: 0,
    QiaoyueTrackProperty.trimEnd: 1,
  };
}

/// 一组动效：静态图标 [icon] 是减少动态效果与未播放时的画面。
@immutable
class QiaoyueMotion {
  const QiaoyueMotion(
    this.name,
    this.kind,
    this.durationMs,
    this.layers, {
    required this.icon,
    this.accentKnot = false,
  });

  final String name;
  final QiaoyueMotionKind kind;

  /// 触发型的整段时长，或循环型的周期。
  final int durationMs;
  final List<QiaoyueMotionLayer> layers;
  final QiaoyueIconData icon;

  /// 为真时结固定取茜色（运行中的绕线）。
  final bool accentKnot;

  Duration get duration => Duration(milliseconds: durationMs);

  @override
  String toString() => 'QiaoyueMotion($name)';
}

const Cubic _out = Cubic(0.33, 1, 0.68, 1);
const Cubic _stroke = Cubic(0.22, 1, 0.36, 1);
const Cubic _standard = Cubic(0.4, 0, 0.2, 1);
const Cubic _inOut = Cubic(0.45, 0, 0.55, 1);
const Cubic _blink = Cubic(0.4, 0, 0.6, 1);
const Cubic _halo = Cubic(0.2, 0.6, 0.35, 1);

/// 求段内进度 [u]（0–1）经曲线后的值；[seconds] 是该段时长，弹簧据此求解。
double qiaoyueEase(QiaoyueCurveKind curve, double u, double seconds) {
  final t = u.clamp(0.0, 1.0);
  return switch (curve) {
    QiaoyueCurveKind.linear => t,
    QiaoyueCurveKind.out => _out.transform(t),
    QiaoyueCurveKind.stroke => _stroke.transform(t),
    QiaoyueCurveKind.standard => _standard.transform(t),
    QiaoyueCurveKind.inOut => _inOut.transform(t),
    QiaoyueCurveKind.blink => _blink.transform(t),
    QiaoyueCurveKind.halo => _halo.transform(t),
    QiaoyueCurveKind.snap => _spring(1, 52, t, seconds),
    QiaoyueCurveKind.pop => _spring(0.55, 44, t, seconds),
    QiaoyueCurveKind.swing => _spring(0.32, 38, t, seconds),
  };
}

/// 单位阶跃的阻尼弹簧响应；末端残差按进度线性摊回，保证 `t = 1` 时恰为 1。
double _spring(double zeta, double omega, double t, double seconds) {
  double response(double time) {
    if (zeta >= 1) return 1 - (1 + omega * time) * math.exp(-omega * time);
    final damped = omega * math.sqrt(1 - zeta * zeta);
    final decay = math.exp(-zeta * omega * time);
    return 1 -
        decay *
            (math.cos(damped * time) +
                zeta * omega / damped * math.sin(damped * time));
  }

  final residual = 1 - response(seconds);
  return response(t * seconds) + residual * t;
}
