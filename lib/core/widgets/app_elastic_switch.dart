import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../theme/app_motion.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月弹性开关（44×26 轨道，茜色激活态，回弹弹簧驱动）。
class AppElasticSwitch extends StatefulWidget {
  const AppElasticSwitch({
    required this.value,
    required this.onChanged,
    this.thumbColor,
    this.trackColor,
    this.trackOutlineColor,
    super.key,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final WidgetStateProperty<Color?>? thumbColor, trackColor, trackOutlineColor;

  @override
  State<AppElasticSwitch> createState() => _AppElasticSwitchState();
}

class _AppElasticSwitchState extends State<AppElasticSwitch>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.value ? 1 : 0,
  );
  bool _reduced = false;

  void _settle() {
    final target = widget.value ? 1.0 : 0.0;
    if (_reduced) {
      _position.value = target;
    } else {
      _position.animateWith(
        SpringSimulation(
          AppMotion.bounceSpring,
          _position.value,
          target,
          _position.velocity,
          snapToEnd: true,
        ),
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) _settle();
  }

  @override
  void didUpdateWidget(AppElasticSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value ||
        widget.onChanged == null && oldWidget.onChanged != null) {
      _settle();
    }
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final disabled = widget.onChanged == null;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final off = {if (disabled) WidgetState.disabled};
    final on = {...off, WidgetState.selected};

    Color tone(
      WidgetStateProperty<Color?>? property,
      Color a,
      Color b,
      double t,
    ) =>
        Color.lerp(property?.resolve(off) ?? a, property?.resolve(on) ?? b, t)!;

    return Semantics(
      toggled: widget.value,
      enabled: !disabled,
      child: GestureDetector(
        excludeFromSemantics: true,
        onHorizontalDragStart: disabled ? null : (_) => _position.stop(),
        onHorizontalDragUpdate: disabled
            ? null
            : (details) {
                _position.value =
                    (_position.value + details.delta.dx * (rtl ? -1 : 1) / 18)
                        .clamp(0, 1);
              },
        onHorizontalDragCancel: disabled ? null : _settle,
        onHorizontalDragEnd: disabled
            ? null
            : (_) {
                final next = _position.value >= 0.5;
                if (next != widget.value) widget.onChanged?.call(next);
                _settle();
              },
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: disabled ? null : () => widget.onChanged!(!widget.value),
          child: SizedBox(
            width: 52,
            height: 44,
            child: Center(
              child: AnimatedBuilder(
                animation: _position,
                builder: (_, _) {
                  final t = _position.value.clamp(0.0, 1.0);
                  final pos = rtl ? 1 - _position.value : _position.value;
                  const trackW = 44.0;
                  const trackH = 26.0;
                  const thumbD = 20.0;
                  const pad = 3.0;
                  final travel = trackW - thumbD - pad * 2;
                  final left = (pad + travel * pos).clamp(
                    pad - 1.5,
                    pad + travel + 1.5,
                  );

                  return Container(
                    width: trackW,
                    height: trackH,
                    decoration: ShapeDecoration(
                      color: tone(
                        widget.trackColor,
                        disabled ? qy.disBg : qy.outline,
                        disabled ? qy.disBg : qy.accent,
                        t,
                      ),
                      shape: StadiumBorder(
                        side: widget.trackOutlineColor == null
                            ? BorderSide.none
                            : BorderSide(
                                width: 1,
                                color: tone(
                                  widget.trackOutlineColor,
                                  qy.outline,
                                  Colors.transparent,
                                  t,
                                ),
                              ),
                      ),
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: left,
                          top: (trackH - thumbD) / 2,
                          width: thumbD,
                          height: thumbD,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              shape: const CircleBorder(),
                              color: tone(
                                widget.thumbColor,
                                disabled ? qy.disFg : qy.surface,
                                disabled ? qy.disFg : qy.onAccent,
                                t,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppElasticSwitchTile extends StatelessWidget {
  const AppElasticSwitchTile({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    super.key,
  });

  final Widget title;
  final Widget? subtitle, secondary;
  final EdgeInsetsGeometry? contentPadding;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: ListTile(
      leading: secondary,
      title: title,
      subtitle: subtitle,
      contentPadding: contentPadding,
      enabled: onChanged != null,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      trailing: AppElasticSwitch(value: value, onChanged: onChanged),
    ),
  );
}
