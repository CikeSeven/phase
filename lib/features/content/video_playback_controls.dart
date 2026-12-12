import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月视频播放器底部实色控制条：进度滑块、等宽时间戳、播放/暂停、静音、倍速与全屏切换。
///
/// 遵循 DESIGN.md：不使用渐变蒙层与按压缩放，常规态取 `surface` + `1dp line` 描边，
/// 沉浸全屏态取 `term` + `1dp termLine` 描边，确保浅深主题下对比度充足。
class VideoPlaybackControls extends StatelessWidget {
  const VideoPlaybackControls({
    required this.playing,
    required this.muted,
    required this.positionMs,
    required this.durationMs,
    required this.speed,
    required this.fullscreen,
    required this.enabled,
    required this.onTogglePlay,
    required this.onToggleMute,
    required this.onCycleSpeed,
    required this.onToggleFullscreen,
    required this.onScrubStart,
    required this.onScrubChanged,
    required this.onScrubEnd,
    this.darkChrome = false,
    super.key,
  });

  final bool playing;
  final bool muted;
  final int positionMs;
  final int durationMs;
  final double speed;
  final bool fullscreen;
  final bool enabled;
  final VoidCallback onTogglePlay;
  final VoidCallback onToggleMute;
  final VoidCallback onCycleSpeed;
  final VoidCallback onToggleFullscreen;
  final ValueChanged<double> onScrubStart;
  final ValueChanged<double> onScrubChanged;
  final ValueChanged<double> onScrubEnd;
  final bool darkChrome;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final bg = darkChrome ? qy.term : qy.surface;
    final border = darkChrome ? qy.termLine : qy.line;
    final fg = darkChrome ? qy.termInk : qy.ink;
    final subFg = darkChrome ? qy.termDim : qy.ink2;
    final trackColor = darkChrome ? qy.termLine : qy.track;
    final maxMs = math.max(1, durationMs).toDouble();
    final clampedPos = positionMs.toDouble().clamp(0.0, maxMs);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        border: Border(top: BorderSide(color: border)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.m,
          AppSpacing.s,
          AppSpacing.m,
          AppSpacing.m,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  formatVideoDuration(positionMs),
                  key: const ValueKey('video-position-label'),
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: subFg,
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      activeTrackColor: qy.accent,
                      inactiveTrackColor: trackColor,
                      thumbColor: qy.accent,
                      overlayColor: qy.haloAlpha,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                    ),
                    child: Slider(
                      key: const ValueKey('video-progress-slider'),
                      min: 0,
                      max: maxMs,
                      value: clampedPos,
                      onChangeStart: enabled && durationMs > 0
                          ? onScrubStart
                          : null,
                      onChanged: enabled && durationMs > 0
                          ? onScrubChanged
                          : null,
                      onChangeEnd: enabled && durationMs > 0
                          ? onScrubEnd
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                Text(
                  formatVideoDuration(durationMs),
                  key: const ValueKey('video-duration-label'),
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: subFg,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Row(
              children: [
                IconButton(
                  key: const ValueKey('video-play-pause'),
                  tooltip: playing ? '暂停' : '播放',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(44),
                    backgroundColor: darkChrome ? qy.termLine : qy.inkBtn,
                    foregroundColor: darkChrome ? qy.termInk : qy.onInkBtn,
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.controlAll,
                    ),
                  ),
                  onPressed: enabled ? onTogglePlay : null,
                  icon: QiaoyueIcon(
                    playing ? QiaoyueIcons.pause : QiaoyueIcons.resume,
                    size: 18,
                    color: darkChrome ? qy.termInk : qy.onInkBtn,
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                IconButton(
                  key: const ValueKey('video-mute-toggle'),
                  tooltip: muted ? '取消静音' : '静音',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(44),
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.innerAll,
                    ),
                  ),
                  onPressed: enabled ? onToggleMute : null,
                  icon: QiaoyueIcon(
                    muted ? QiaoyueIcons.volumeOff : QiaoyueIcons.volumeOn,
                    size: 19,
                    color: muted ? qy.accent : fg,
                  ),
                ),
                const Spacer(),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: const ValueKey('video-speed-button'),
                    borderRadius: AppRadius.tagAll,
                    onTap: enabled ? onCycleSpeed : null,
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: darkChrome ? qy.termLine : qy.tag,
                        borderRadius: AppRadius.tagAll,
                        border: Border.all(
                          color: (speed - 1.0).abs() > 0.01
                              ? qy.accent
                              : border,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        formatPlaybackSpeed(speed),
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 16,
                          fontWeight: FontWeight.w600,
                          color: (speed - 1.0).abs() > 0.01 ? qy.accent : fg,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                IconButton(
                  key: const ValueKey('video-fullscreen-toggle'),
                  tooltip: fullscreen ? '退出全屏' : '全屏播放',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(44),
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.innerAll,
                    ),
                  ),
                  onPressed: onToggleFullscreen,
                  icon: QiaoyueIcon(
                    fullscreen
                        ? QiaoyueIcons.exitFullscreen
                        : QiaoyueIcons.fullscreen,
                    size: 19,
                    color: fg,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 将毫秒格式化为 `MM:SS` 或 `H:MM:SS`。
String formatVideoDuration(int milliseconds) {
  final totalSeconds = math.max(0, milliseconds ~/ 1000);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$mm:$ss';
}

/// 将播放倍速格式化为紧凑等宽文案（如 `1×`、`1.25×`、`1.5×`、`2×`）。
String formatPlaybackSpeed(double speed) {
  if ((speed - speed.roundToDouble()).abs() < 0.01) {
    return '${speed.round()}×';
  }
  final two = speed.toStringAsFixed(2);
  if (two.endsWith('0')) return '${speed.toStringAsFixed(1)}×';
  return '$two×';
}
