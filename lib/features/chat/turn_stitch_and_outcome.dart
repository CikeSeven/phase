import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/tool_call_record.dart';
import '../content/content_toolbox.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_diff.dart';
import '../tools/tool_diff_view.dart';
import 'choreography_primitives.dart';
import 'qiaoyue_thread_rail.dart';
import 'turn_choreography.dart';

/// 巧月针脚汇总行（对标交互原型 `.r-stitch` + `.sth` + `.strip` + `.sumCls`）。
///
/// 输入：已收拢段落计数、步数、用时、针脚序列、总结文案与展开回调。
/// 输出：双叠菱形结 + 标题元信息行 + 错峰出针的针脚条（运行中末尾带呼吸茜环）+ 完成态总结区。
/// 副作用：单针首次挂载时按 `80 + i * 28ms` 错峰弹入；运行态尾环播放 1.5s 呼吸光晕。
class TurnStitchRow extends StatelessWidget {
  const TurnStitchRow({
    required this.choreography,
    required this.running,
    required this.stopped,
    required this.failed,
    required this.expanded,
    required this.onToggle,
    required this.animateEntrance,
    super.key,
  });

  final TurnChoreography choreography;
  final bool running;
  final bool stopped;
  final bool failed;
  final bool expanded;
  final VoidCallback onToggle;
  final bool animateEntrance;

  String get _title {
    if (running) return '已完成 ${choreography.foldedSectionCount} 段';
    if (stopped) return '已停止';
    if (failed) return '已中断';
    final dur = choreography.totalDuration;
    if (dur != null) return '工作了 ${formatChoreographyDuration(dur)}';
    return '已完成 ${choreography.totalStepCount} 步';
  }

  String get _meta {
    if (running) {
      final foldDur = choreography.foldedDuration;
      if (foldDur != null) {
        return '· ${choreography.foldedStepCount} 步 · ${formatChoreographyDuration(foldDur)}';
      }
      return '· ${choreography.foldedStepCount} 步';
    }
    return '· ${choreography.totalStepCount} 步';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final showSummary =
        !running &&
        !stopped &&
        (choreography.summaryText.isNotEmpty ||
            choreography.failureNote != null);

    return QiaoyueThreadRow(
      topLine: choreography.stitchTopLine,
      bottomLine: expanded
          ? QiaoyueLineTone.thread
          : choreography.stitchBottomLine,
      knot: QiaoyueKnotKind.toolDone,
      knotY: 18,
      stacked: true,
      animateEntrance: animateEntrance,
      child: Semantics(
        button: true,
        expanded: expanded,
        label: '$_title $_meta',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const ValueKey('turn-stitch-toggle'),
            borderRadius: AppRadius.innerAll,
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 36,
                    child: Row(
                      children: [
                        Flexible(
                          flex: 0,
                          child: Text(
                            _title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 20 / 13,
                              fontWeight: FontWeight.w500,
                              color: qy.ink,
                              fontFeatures: QiaoyueTypography.tabularFeatures,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 20 / 13,
                              color: qy.ink2,
                              fontFeatures: QiaoyueTypography.tabularFeatures,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        AppExpansionArrow(expanded: expanded, color: qy.ink2),
                      ],
                    ),
                  ),
                  ExcludeSemantics(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 12),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 3,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (
                              var i = 0;
                              i < choreography.foldedStitches.length;
                              i++
                            )
                              _StitchMark(
                                key: ValueKey(
                                  choreography.foldedStitches[i].kind ==
                                          StitchKind.cur
                                      ? 'stitch-cur'
                                      : 'stitch-${choreography.foldedStitches[i].sectionIndex}-${choreography.foldedStitches[i].indexInSection}-$i',
                                ),
                                stitch: choreography.foldedStitches[i],
                                animate: animateEntrance,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  QiaoyueCollapsible(
                    expanded: showSummary,
                    builder: (context) => Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (choreography.summaryText.isNotEmpty)
                            Text(
                              choreography.summaryText,
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          if (choreography.failureNote != null)
                            Text(
                              choreography.failureNote!,
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StitchMark extends StatefulWidget {
  const _StitchMark({required this.stitch, required this.animate, super.key});

  final TurnStitch stitch;
  final bool animate;

  @override
  State<_StitchMark> createState() => _StitchMarkState();
}

class _StitchMarkState extends State<_StitchMark>
    with TickerProviderStateMixin {
  AnimationController? _enter;
  AnimationController? _breathe;
  Timer? _delayTimer;
  bool _started = false;
  bool _reduced = false;

  bool get _isCur => widget.stitch.kind == StitchKind.cur;
  bool get _isGap => widget.stitch.kind == StitchKind.gap;

  @override
  void initState() {
    super.initState();
    if (!_isGap && widget.animate) {
      _enter = AnimationController(
        vsync: this,
        duration: _isCur ? AppMotion.knotPop : AppMotion.stitchIn,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _delayTimer?.cancel();
      _enter?.value = 1;
      _breathe?.stop();
      _started = true;
      return;
    }
    if (_enter != null && !_started) {
      _started = true;
      final delay = widget.stitch.delayMs;
      if (delay <= 0) {
        _enter!.forward();
      } else {
        _delayTimer = Timer(Duration(milliseconds: delay), () {
          if (mounted) _enter?.forward();
        });
      }
    }
    if (_isCur && TickerMode.valuesOf(context).enabled) {
      _breathe ??= AnimationController(
        vsync: this,
        duration: AppMotion.haloBreathe,
      );
      if (!_breathe!.isAnimating) _breathe!.repeat(reverse: true);
    } else {
      _breathe?.stop();
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _enter?.dispose();
    _breathe?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isGap) return const SizedBox(width: 4, height: 1);
    final qy = context.qy;
    final kind = widget.stitch.kind;

    Widget mark;
    if (_isCur) {
      mark = Padding(
        padding: const EdgeInsets.only(left: 4),
        child: AnimatedBuilder(
          animation: _breathe ?? const AlwaysStoppedAnimation(0.5),
          builder: (context, _) {
            final pulse = _breathe == null
                ? 0.5
                : Curves.easeInOut.transform(_breathe!.value);
            final spread = 2.0 + pulse * 2.0;
            return Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: qy.bg,
                border: Border.all(color: qy.accent, width: 2.5),
                boxShadow: [BoxShadow(color: qy.halo, spreadRadius: spread)],
              ),
            );
          },
        ),
      );
    } else if (kind == StitchKind.think) {
      mark = Container(
        width: 6,
        height: 6,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: qy.stitchCircle, width: 1.5),
        ),
      );
    } else {
      final (width, color) = switch (kind) {
        StitchKind.read => (6.0, qy.stitch),
        StitchKind.act => (12.0, qy.ink2),
        StitchKind.edit => (12.0, qy.ink),
        StitchKind.fail => (12.0, qy.err),
        StitchKind.mute => (12.0, qy.dashed),
        _ => (6.0, qy.stitch),
      };
      mark = Container(
        width: width,
        height: 3,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }

    if (_enter == null || _reduced) return mark;

    return AnimatedBuilder(
      animation: _enter!,
      child: mark,
      builder: (context, child) {
        final raw = _enter!.value;
        if (raw <= 0.001) return Opacity(opacity: 0, child: child);
        final opacity = Curves.easeOut.transform((raw * 2.2).clamp(0.0, 1.0));
        if (_isCur) {
          final scale = 0.2 + 0.8 * AppMotion.bounceCurve.transform(raw);
          return Opacity(
            opacity: opacity,
            child: Transform.scale(scale: scale, child: child),
          );
        }
        final sx = AppMotion.stitchInCurve.transform(raw).clamp(0.0, 1.3);
        return Opacity(
          opacity: opacity,
          child: Transform(
            alignment: Alignment.centerLeft,
            transform: Matrix4.diagonal3Values(sx, 1, 1),
            child: child,
          ),
        );
      },
    );
  }
}

/// 巧月文件改动产出条与横向文件芯片（对标交互原型 `.oc` + `.chips`）。
///
/// 输入：本轮已汇总的 [TurnOutcomeFile] 列表、原始 [records] 与运行态标志。
/// 输出：无结延续丝线 + `已改动/改动 N 个文件  +A −D ›` 标题行 + 横向可滚圆角 `8` 文件芯片；
/// 点击标题或任意芯片可拉起巧月 Diff 底板查看完整语法高亮变更。
class TurnOutcomeBar extends StatelessWidget {
  const TurnOutcomeBar({
    required this.choreography,
    required this.running,
    required this.records,
    required this.animateEntrance,
    required this.hasBelow,
    super.key,
  });

  final TurnChoreography choreography;
  final bool running;
  final Map<String, ToolCallRecord> records;
  final bool animateEntrance;
  final bool hasBelow;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final files = choreography.outcomeFiles;
    if (files.isEmpty) return const SizedBox.shrink();
    final title = '${running ? '已改动' : '改动'} ${files.length} 个文件';

    return QiaoyueThreadRow(
      topLine: QiaoyueLineTone.thread,
      bottomLine: !hasBelow
          ? QiaoyueLineTone.none
          : choreography.outcomeBottomLine == QiaoyueLineTone.accent
          ? QiaoyueLineTone.accent
          : QiaoyueLineTone.thread,
      knot: QiaoyueKnotKind.none,
      animateEntrance: animateEntrance,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            label:
                '$title +${choreography.outcomeAddedTotal} -${choreography.outcomeRemovedTotal}',
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey('turn-outcome-header'),
                borderRadius: AppRadius.innerAll,
                onTap: () => _showDiffSheet(context, initialIndex: 0),
                child: SizedBox(
                  height: 36,
                  child: Row(
                    children: [
                      Icon(LucideIcons.filePen, size: 16, color: qy.ink),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '+${choreography.outcomeAddedTotal}',
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 16,
                          color: qy.addInk,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '−${choreography.outcomeRemovedTotal}',
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 16,
                          color: qy.delInk,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(LucideIcons.chevronRight, size: 16, color: qy.ink2),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              primary: false,
              child: Row(
                children: [
                  for (var i = 0; i < files.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _AnimatedOutcomeChip(
                      key: ValueKey('outcome-chip-${files[i].path}'),
                      file: files[i],
                      animate: animateEntrance,
                      onTap: () => _showDiffSheet(context, initialIndex: i),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showDiffSheet(BuildContext context, {required int initialIndex}) {
    showAppOptionSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => _TurnOutcomeDiffSheet(
        files: choreography.outcomeFiles,
        records: records,
        initialIndex: initialIndex,
      ),
    );
  }
}

class _AnimatedOutcomeChip extends StatefulWidget {
  const _AnimatedOutcomeChip({
    required this.file,
    required this.animate,
    required this.onTap,
    super.key,
  });

  final TurnOutcomeFile file;
  final bool animate;
  final VoidCallback onTap;

  @override
  State<_AnimatedOutcomeChip> createState() => _AnimatedOutcomeChipState();
}

class _AnimatedOutcomeChipState extends State<_AnimatedOutcomeChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.chipIn,
    value: widget.animate ? 0 : 1,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.animate || AppMotion.reduce(context)) {
      _controller.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final chip = Material(
      color: qy.code,
      borderRadius: AppRadius.tagAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.file.fileName,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 16,
                  color: qy.ink,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '+${widget.file.added}',
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 16,
                  color: qy.addInk,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '−${widget.file.removed}',
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 16,
                  color: qy.delInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (!widget.animate || AppMotion.reduce(context)) return chip;
    return AnimatedBuilder(
      animation: _controller,
      child: chip,
      builder: (context, child) {
        final raw = _controller.value;
        final opacity = Curves.easeOut.transform((raw * 2.0).clamp(0.0, 1.0));
        final t = AppMotion.bounceCurve.transform(raw);
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(10 * (1 - t), 0),
            child: child,
          ),
        );
      },
    );
  }
}

class _TurnOutcomeDiffSheet extends StatefulWidget {
  const _TurnOutcomeDiffSheet({
    required this.files,
    required this.records,
    required this.initialIndex,
  });

  final List<TurnOutcomeFile> files;
  final Map<String, ToolCallRecord> records;
  final int initialIndex;

  @override
  State<_TurnOutcomeDiffSheet> createState() => _TurnOutcomeDiffSheetState();
}

class _TurnOutcomeDiffSheetState extends State<_TurnOutcomeDiffSheet> {
  late int _selected = widget.initialIndex.clamp(0, widget.files.length - 1);

  List<ToolDiffLine> _linesFor(TurnOutcomeFile file) {
    final lines = <ToolDiffLine>[];
    for (var i = 0; i < file.toolCallIds.length; i++) {
      final rec = widget.records[file.toolCallIds[i]];
      if (rec == null) continue;
      final diff = ToolCallDisplay.fromRecord(rec).diff;
      if (diff == null || diff.isEmpty) continue;
      if (lines.isNotEmpty) {
        lines.add(const ToolDiffLine(ToolDiffKind.separator, '⋯'));
      }
      lines.addAll(diff);
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final file = widget.files[_selected];
    final lines = _linesFor(file);
    final diffText = lines.map((l) => l.display).join('\n');

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            0,
            AppSpacing.page,
            AppSpacing.l,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '改动 ${widget.files.length} 个文件',
                      style: QiaoyueTypography.serif(
                        fontSize: 18,
                        height: 26,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  if (diffText.isNotEmpty)
                    IconButton(
                      tooltip: '复制差异',
                      onPressed: () {
                        copyContentText(context, diffText);
                      },
                      icon: Icon(LucideIcons.copy, size: 18, color: qy.ink2),
                    ),
                ],
              ),
              if (widget.files.length > 1) ...[
                const SizedBox(height: AppSpacing.s),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < widget.files.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Material(
                          color: i == _selected ? qy.track : qy.code,
                          shape: RoundedRectangleBorder(
                            borderRadius: AppRadius.tagAll,
                            side: BorderSide(
                              color: i == _selected
                                  ? qy.ink
                                  : Colors.transparent,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => setState(() => _selected = i),
                            child: Container(
                              height: 32,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    widget.files[i].fileName,
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      color: qy.ink,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '+${widget.files[i].added}',
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      color: qy.addInk,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '−${widget.files[i].removed}',
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      color: qy.delInk,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.m),
              Flexible(
                child: Container(
                  decoration: BoxDecoration(
                    color: qy.code,
                    borderRadius: AppRadius.innerAll,
                    border: Border.all(color: qy.line),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        alignment: Alignment.centerLeft,
                        child: Row(
                          children: [
                            Text(
                              file.fileName,
                              style: QiaoyueTypography.mono(
                                fontSize: 12,
                                height: 18,
                                fontWeight: FontWeight.w600,
                                color: qy.ink,
                              ),
                            ),
                            if (file.directory.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  file.directory,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: QiaoyueTypography.mono(
                                    fontSize: 12,
                                    height: 18,
                                    color: qy.ink2,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const QiaoyueDashedDivider(),
                      if (lines.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(AppSpacing.m),
                          child: Text(
                            '无差异明细',
                            style: TextStyle(fontSize: 13, color: qy.ink2),
                          ),
                        )
                      else
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: ToolDiffView(
                              lines: lines,
                              language: _detectLang(file.path),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String? _detectLang(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return null;
    return switch (path.substring(dot + 1).toLowerCase()) {
      'py' => 'python',
      'dart' => 'dart',
      'js' || 'jsx' => 'javascript',
      'ts' || 'tsx' => 'typescript',
      'yaml' || 'yml' => 'yaml',
      'json' => 'json',
      'kt' => 'kotlin',
      'sh' || 'bash' => 'bash',
      _ => null,
    };
  }
}
