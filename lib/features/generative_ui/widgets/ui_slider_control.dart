import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';

/// 巧月滑块控件（严格对齐设计稿规范 02 与场景 ①）：
/// - 2dp `dashed` 轨道 + 2dp `ink` 已选线
/// - 14dp 旋转 45° 菱形手柄（`2dp surface` 描边、圆角 3），按住以 240ms 回弹弹簧扩至 18dp + 4dp `track` 晕
/// - 44dp 可达触控高；调整过的字段在数值旁落 5dp 旋转 45° `ink` 菱点；点按数值可直输精确数字
class UiSliderControl extends StatefulWidget {
  const UiSliderControl({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.step,
    this.unit = '',
    this.adjusted = false,
    this.enabled = true,
    this.showTicks = false,
    super.key,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final double? step;
  final String unit;
  final bool adjusted;
  final bool enabled;
  final bool showTicks;
  final ValueChanged<double> onChanged;

  @override
  State<UiSliderControl> createState() => _UiSliderControlState();
}

class _UiSliderControlState extends State<UiSliderControl>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pressCtrl = AnimationController(
    vsync: this,
    duration: AppMotion.uiSliderKnob,
    reverseDuration: AppMotion.uiSliderKnob,
  );
  late final CurvedAnimation _knobAnim = CurvedAnimation(
    parent: _pressCtrl,
    curve: AppMotion.uiSliderKnobCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  bool _dragging = false;

  @override
  void dispose() {
    _knobAnim.dispose();
    _pressCtrl.dispose();
    super.dispose();
  }

  void _setPressed(bool pressed) {
    if (_dragging == pressed) return;
    _dragging = pressed;
    if (AppMotion.reduce(context)) {
      _pressCtrl.value = pressed ? 1 : 0;
    } else if (pressed) {
      _pressCtrl.forward();
    } else {
      _pressCtrl.reverse();
    }
  }

  double _snap(double raw) {
    var v = raw.clamp(widget.min, widget.max);
    final step = widget.step;
    if (step != null && step > 0) {
      final count = ((v - widget.min) / step).round();
      v = widget.min + count * step;
      v = double.parse(v.toStringAsPrecision(10)).clamp(widget.min, widget.max);
    }
    return v;
  }

  void _updateFromDx(double dx, double width) {
    if (!widget.enabled || width <= 0) return;
    const pad = 12.0;
    final usable = math.max(1.0, width - pad * 2);
    final t = ((dx - pad) / usable).clamp(0.0, 1.0);
    widget.onChanged(_snap(widget.min + t * (widget.max - widget.min)));
  }

  Future<void> _openNumericEntry() async {
    if (!widget.enabled) return;
    final ctrl = TextEditingController(text: _formatNumber(widget.value));
    final qy = context.qy;
    final result = await showAppDialog<double>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: qy.surface,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.panelAll,
          side: BorderSide(color: qy.line),
        ),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.label.isEmpty ? '输入数值' : widget.label,
                style: QiaoyueTypography.serif(
                  fontSize: 16,
                  height: 24,
                  color: qy.ink,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                ),
                style: QiaoyueTypography.mono(
                  fontSize: 15,
                  height: 22,
                  color: qy.ink,
                ),
                decoration: InputDecoration(
                  suffixText: widget.unit.isEmpty ? null : widget.unit,
                  helperText:
                      '${_formatNumber(widget.min)} – ${_formatNumber(widget.max)}',
                  filled: true,
                  fillColor: qy.bg,
                  border: OutlineInputBorder(
                    borderRadius: AppRadius.innerAll,
                    borderSide: BorderSide(color: qy.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: AppRadius.innerAll,
                    borderSide: BorderSide(color: qy.ink),
                  ),
                ),
                onSubmitted: (raw) {
                  final parsed = double.tryParse(raw.trim());
                  Navigator.of(ctx).pop(parsed);
                },
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text('取消', style: TextStyle(color: qy.ink2)),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: qy.inkBtn,
                      foregroundColor: qy.onInkBtn,
                      shape: RoundedRectangleBorder(
                        borderRadius: AppRadius.innerAll,
                      ),
                    ),
                    onPressed: () {
                      final parsed = double.tryParse(ctrl.text.trim());
                      Navigator.of(ctx).pop(parsed);
                    },
                    child: const Text('应用'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    ctrl.dispose();
    if (result != null && result.isFinite) {
      widget.onChanged(_snap(result));
    }
  }

  static String _formatNumber(double v) {
    if (!v.isFinite) return '0';
    if (v == v.truncateToDouble() && v.abs() < 1e12) {
      return v.truncate().toString();
    }
    return v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final span = math.max(1e-9, widget.max - widget.min);
    final fraction = ((widget.value - widget.min) / span).clamp(0.0, 1.0);
    final step = widget.step ?? (span / 20);
    final sep = widget.unit == '%' || widget.unit == '°' || widget.unit.isEmpty
        ? ''
        : ' ';
    final valueText = '${_formatNumber(widget.value)}$sep${widget.unit}';
    final incText =
        '${_formatNumber(_snap(widget.value + step))}$sep${widget.unit}';
    final decText =
        '${_formatNumber(_snap(widget.value - step))}$sep${widget.unit}';

    return Semantics(
      slider: true,
      enabled: widget.enabled,
      label: widget.label,
      value: valueText,
      increasedValue: widget.enabled ? incText : null,
      decreasedValue: widget.enabled ? decText : null,
      onIncrease: widget.enabled
          ? () => widget.onChanged(_snap(widget.value + step))
          : null,
      onDecrease: widget.enabled
          ? () => widget.onChanged(_snap(widget.value - step))
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w500,
                    color: widget.enabled ? qy.ink2 : qy.disFg,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: widget.enabled ? _openNumericEntry : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.adjusted) ...[
                        Transform.rotate(
                          angle: math.pi / 4,
                          child: Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: qy.ink,
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        valueText,
                        style: QiaoyueTypography.mono(
                          fontSize: 14,
                          height: 20,
                          fontWeight: FontWeight.w600,
                          color: widget.enabled ? qy.ink : qy.disFg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SizedBox(
            height: 44,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: widget.enabled
                      ? (d) {
                          _setPressed(true);
                          _updateFromDx(d.localPosition.dx, w);
                        }
                      : null,
                  onTapUp: widget.enabled ? (_) => _setPressed(false) : null,
                  onTapCancel: widget.enabled ? () => _setPressed(false) : null,
                  onHorizontalDragStart: widget.enabled
                      ? (d) {
                          _setPressed(true);
                          _updateFromDx(d.localPosition.dx, w);
                        }
                      : null,
                  onHorizontalDragUpdate: widget.enabled
                      ? (d) => _updateFromDx(d.localPosition.dx, w)
                      : null,
                  onHorizontalDragEnd: widget.enabled
                      ? (_) => _setPressed(false)
                      : null,
                  onHorizontalDragCancel: widget.enabled
                      ? () => _setPressed(false)
                      : null,
                  child: AnimatedBuilder(
                    animation: _knobAnim,
                    builder: (context, _) => CustomPaint(
                      size: Size(w, 44),
                      painter: _QiaoyueSliderPainter(
                        fraction: fraction,
                        pressProgress: _knobAnim.value,
                        enabled: widget.enabled,
                        qy: qy,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (widget.showTicks)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${_formatNumber(widget.min)}$sep${widget.unit}',
                  style: QiaoyueTypography.mono(
                    fontSize: 10,
                    height: 14,
                    color: qy.ink2,
                  ),
                ),
                Text(
                  '${_formatNumber(widget.max)}$sep${widget.unit}',
                  style: QiaoyueTypography.mono(
                    fontSize: 10,
                    height: 14,
                    color: qy.ink2,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _QiaoyueSliderPainter extends CustomPainter {
  const _QiaoyueSliderPainter({
    required this.fraction,
    required this.pressProgress,
    required this.enabled,
    required this.qy,
  });

  final double fraction;
  final double pressProgress;
  final bool enabled;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = 12.0;
    final cy = size.height / 2;
    final startX = pad;
    final endX = math.max(startX + 1, size.width - pad);
    final knobX = startX + (endX - startX) * fraction;

    // 1. 2dp dashed 未选轨道
    final dashedPaint = Paint()
      ..color = qy.dashed
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    var x = startX;
    while (x < endX) {
      canvas.drawLine(
        Offset(x, cy),
        Offset(math.min(x + 3, endX), cy),
        dashedPaint,
      );
      x += 6;
    }

    // 2. 2dp ink 已选线
    canvas.drawLine(
      Offset(startX, cy),
      Offset(knobX, cy),
      Paint()
        ..color = enabled ? qy.ink : qy.disFg
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );

    // 3. 14dp -> 18dp 旋转 45° 菱形手柄 + 按住 4dp track 晕
    final p = pressProgress.clamp(0.0, 1.25);
    final side = 14.0 + 4.0 * p;
    final haloExtra = 4.0 * p.clamp(0.0, 1.0);

    canvas.save();
    canvas.translate(knobX, cy);
    canvas.rotate(math.pi / 4);

    if (haloExtra > 0.1) {
      final haloRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset.zero,
          width: side + haloExtra * 2,
          height: side + haloExtra * 2,
        ),
        const Radius.circular(5),
      );
      canvas.drawRRect(haloRect, Paint()..color = qy.track);
    }

    final knobRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: side, height: side),
      const Radius.circular(3),
    );
    canvas.drawRRect(knobRect, Paint()..color = enabled ? qy.ink : qy.disFg);
    canvas.drawRRect(
      knobRect,
      Paint()
        ..color = qy.surface
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_QiaoyueSliderPainter old) =>
      old.fraction != fraction ||
      old.pressProgress != pressProgress ||
      old.enabled != enabled ||
      old.qy != qy;
}
