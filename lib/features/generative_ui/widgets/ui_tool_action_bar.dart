import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../models/ui_action.dart';

/// 界面内受控工具调用状态条与批量执行清单（严格对齐设计稿规范 07 与场景 ⑩）。
///
/// 覆盖全部 10 种阶段：待确认（60s 倒计时）/ 执行中 / 成功 / 部分成功 / 失败 /
/// 已取消 / 已拒绝 / 确认超时 / 上次未完成；终态提供「让相月看看」与「重试」出口。
class UiToolActionStatusBar extends StatelessWidget {
  const UiToolActionStatusBar({
    required this.state,
    required this.onCancel,
    required this.onRetry,
    required this.onSendToAssistant,
    this.onOpenConfirmation,
    super.key,
  });

  final UiToolActionState state;
  final VoidCallback onCancel;
  final VoidCallback? onRetry;
  final VoidCallback onSendToAssistant;
  final VoidCallback? onOpenConfirmation;

  @override
  Widget build(BuildContext context) {
    if (state.phase == UiToolActionPhase.idle) return const SizedBox.shrink();
    final qy = context.qy;
    final (icon, fg, bg, border, title) = _phaseAppearance(qy);

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              QiaoyueIcon(icon, size: 16, color: fg),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              if (state.phase == UiToolActionPhase.awaitingConfirmation &&
                  state.confirmationLeftSeconds != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: qy.line),
                  ),
                  child: Text(
                    '${state.confirmationLeftSeconds}s',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 15,
                      fontWeight: FontWeight.w600,
                      color: qy.accent,
                    ),
                  ),
                ),
            ],
          ),
          if (state.errorMessage != null && state.errorMessage!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              state.errorMessage!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink3),
            ),
          ] else if (state.resultText != null &&
              state.resultText!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              state.resultText!.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ],
          if (state.items.isNotEmpty) ...[
            const SizedBox(height: 8),
            const QiaoyueDashedDivider(),
            const SizedBox(height: 6),
            for (var i = 0; i < state.items.length; i++) ...[
              if (i > 0) const SizedBox(height: 4),
              _UiToolItemRow(item: state.items[i]),
            ],
          ],
          const SizedBox(height: 10),
          _buildActionButtons(qy),
        ],
      ),
    );
  }

  Widget _buildActionButtons(QiaoyueColors qy) {
    final buttons = <Widget>[];
    switch (state.phase) {
      case UiToolActionPhase.awaitingConfirmation:
        if (onOpenConfirmation != null) {
          buttons.add(
            _MiniActionButton(
              label: '查看确认',
              bg: qy.accent,
              fg: qy.onAccent,
              onTap: onOpenConfirmation!,
            ),
          );
        }
        buttons.add(
          _MiniActionButton(
            label: '取消',
            bg: qy.surface,
            fg: qy.ink2,
            border: qy.outline,
            onTap: onCancel,
          ),
        );

      case UiToolActionPhase.running:
        buttons.add(
          _MiniActionButton(
            label: '取消',
            bg: qy.surface,
            fg: qy.err,
            border: qy.errBorder,
            onTap: onCancel,
          ),
        );

      case UiToolActionPhase.succeeded || UiToolActionPhase.partialSuccess:
        buttons.add(
          _MiniActionButton(
            label: state.continued ? '已同步给相月' : '让相月看看',
            bg: state.continued ? qy.disBg : qy.inkBtn,
            fg: state.continued ? qy.disFg : qy.onInkBtn,
            onTap: state.continued ? null : onSendToAssistant,
          ),
        );
        if (state.phase == UiToolActionPhase.partialSuccess) {
          final canRetry = onRetry != null;
          buttons.add(
            _MiniActionButton(
              label: '重试失败项',
              bg: canRetry ? qy.surface : qy.disBg,
              fg: canRetry ? qy.ink : qy.disFg,
              border: canRetry ? qy.outline : null,
              onTap: onRetry,
            ),
          );
        }

      case UiToolActionPhase.failed ||
          UiToolActionPhase.cancelled ||
          UiToolActionPhase.rejected ||
          UiToolActionPhase.timedOut ||
          UiToolActionPhase.incomplete:
        final canRetry = onRetry != null;
        buttons.add(
          _MiniActionButton(
            label: '重试',
            bg: canRetry ? qy.inkBtn : qy.disBg,
            fg: canRetry ? qy.onInkBtn : qy.disFg,
            onTap: onRetry,
          ),
        );
        if (state.phase == UiToolActionPhase.failed) {
          buttons.add(
            _MiniActionButton(
              label: state.continued ? '已同步给相月' : '让相月看看',
              bg: qy.surface,
              fg: state.continued ? qy.disFg : qy.ink,
              border: qy.outline,
              onTap: state.continued ? null : onSendToAssistant,
            ),
          );
        }

      case UiToolActionPhase.idle:
        break;
    }

    return Wrap(spacing: 8, runSpacing: 6, children: buttons);
  }

  (QiaoyueIconData, Color, Color, Color, String) _phaseAppearance(
    QiaoyueColors qy,
  ) {
    final summary = state.summary.trim();
    return switch (state.phase) {
      UiToolActionPhase.awaitingConfirmation => (
        QiaoyueIcons.awaitConfirm,
        qy.accent,
        qy.halo,
        qy.line,
        summary.isEmpty ? '等待确认' : summary,
      ),
      UiToolActionPhase.running => (
        QiaoyueIcons.running,
        qy.accent,
        qy.code,
        qy.line,
        summary.isEmpty ? '执行中' : summary,
      ),
      UiToolActionPhase.succeeded => (
        QiaoyueIcons.success,
        qy.ready,
        qy.readyBg,
        qy.line,
        summary.isEmpty ? '已完成' : summary,
      ),
      UiToolActionPhase.partialSuccess => (
        QiaoyueIcons.warning,
        qy.err,
        qy.errBg,
        qy.errBorder,
        summary.isEmpty ? '部分完成' : summary,
      ),
      UiToolActionPhase.failed => (
        QiaoyueIcons.error,
        qy.err,
        qy.errBg,
        qy.errBorder,
        summary.isEmpty ? '执行失败' : summary,
      ),
      UiToolActionPhase.cancelled => (
        QiaoyueIcons.cancelled,
        qy.ink2,
        qy.code,
        qy.line,
        summary.isEmpty ? '已取消' : summary,
      ),
      UiToolActionPhase.rejected => (
        QiaoyueIcons.rejected,
        qy.ink2,
        qy.code,
        qy.line,
        summary.isEmpty ? '已拒绝' : summary,
      ),
      UiToolActionPhase.timedOut => (
        QiaoyueIcons.timedOut,
        qy.err,
        qy.errBg,
        qy.errBorder,
        summary.isEmpty ? '确认超时' : summary,
      ),
      UiToolActionPhase.incomplete => (
        QiaoyueIcons.interrupted,
        qy.err,
        qy.errBg,
        qy.errBorder,
        summary.isEmpty ? '上次执行未完成' : summary,
      ),
      UiToolActionPhase.idle => (
        QiaoyueIcons.tool,
        qy.ink2,
        qy.code,
        qy.line,
        '',
      ),
    };
  }
}

class _UiToolItemRow extends StatelessWidget {
  const _UiToolItemRow({required this.item});
  final UiToolItemState item;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final (icon, color) = switch (item.outcome) {
      UiToolItemOutcome.succeeded => (QiaoyueIcons.success, qy.ready),
      UiToolItemOutcome.failed => (QiaoyueIcons.error, qy.err),
      UiToolItemOutcome.running => (QiaoyueIcons.running, qy.accent),
      UiToolItemOutcome.cancelled => (QiaoyueIcons.cancelled, qy.ink2),
      UiToolItemOutcome.skipped => (QiaoyueIcons.remove, qy.ink2),
      _ => (QiaoyueIcons.pending, qy.ink2),
    };
    return Row(
      children: [
        QiaoyueIcon(icon, size: 13, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            item.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink),
          ),
        ),
        if (item.note != null && item.note!.isNotEmpty)
          Text(
            item.note!,
            style: QiaoyueTypography.mono(
              fontSize: 11,
              height: 16,
              color: item.outcome == UiToolItemOutcome.failed
                  ? qy.err
                  : qy.ink2,
            ),
          )
        else if (item.meta.isNotEmpty)
          Text(
            item.meta,
            style: QiaoyueTypography.mono(
              fontSize: 11,
              height: 16,
              color: qy.ink2,
            ),
          ),
      ],
    );
  }
}

class _MiniActionButton extends StatelessWidget {
  const _MiniActionButton({
    required this.label,
    required this.bg,
    required this.fg,
    this.border,
    this.onTap,
  });

  final String label;
  final Color bg;
  final Color fg;
  final Color? border;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: border == null ? BorderSide.none : BorderSide(color: border!),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 34),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  height: 16 / 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
