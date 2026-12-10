import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/nested_scroll_handoff.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'browser_tool_presentation.dart';
import '../../core/widgets/icons/icons.dart';

/// `browser` 面板公共线框容器（圆角 10、等宽代码底色与虚线分隔）。
class BrowserPanelFrame extends StatelessWidget {
  const BrowserPanelFrame({
    required this.header,
    required this.children,
    super.key,
  });

  final Widget header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: header,
          ),
          if (children.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            ...children,
          ],
        ],
      ),
    );
  }
}

/// 面板内轻量复制按钮。
class BrowserMiniCopyButton extends StatelessWidget {
  const BrowserMiniCopyButton({
    required this.tooltip,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: QiaoyueIcon(QiaoyueIcons.copy, size: 14, color: qy.ink2),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    );
  }
}

/// `click` / `type` / `select` / `scroll` / `wait` 的结构化回执视图。
class BrowserActionResultView extends StatelessWidget {
  const BrowserActionResultView({
    required this.recordId,
    required this.data,
    super.key,
  });

  final String recordId;
  final BrowserToolViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final (icon, pillLabel, pillTone) = switch (data.action) {
      'click' => (
        QiaoyueIcons.tap,
        data.navigated ? '已跳转' : '已点击',
        QiaoyuePillTone.ready,
      ),
      'type' => (
        QiaoyueIcons.textInput,
        data.submitted ? '已提交' : '已输入',
        QiaoyuePillTone.ready,
      ),
      'select' => (QiaoyueIcons.select, '已选择', QiaoyuePillTone.ready),
      'scroll' => (
        QiaoyueIcons.scroll,
        data.atBottom ? '已到底部' : (data.atTop ? '已到顶部' : '已滚动'),
        QiaoyuePillTone.neutral,
      ),
      'wait' => (
        QiaoyueIcons.pending,
        data.waitedMs > 0 ? '${data.waitedMs}ms' : '已就绪',
        QiaoyuePillTone.ready,
      ),
      _ => (QiaoyueIcons.browser, '已完成', QiaoyuePillTone.ready),
    };

    return BrowserPanelFrame(
      header: Row(
        children: [
          QiaoyueIcon(icon, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.actionLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 6),
          QiaoyueStatusPill(label: pillLabel, tone: pillTone),
        ],
      ),
      children: [
        Padding(
          key: ValueKey('tool-result-$recordId'),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ..._buildDetailRows(context, qy),
              if (data.sanitizedUrl.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  data.sanitizedUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: qy.ink2,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _buildDetailRows(BuildContext context, QiaoyueColors qy) {
    switch (data.action) {
      case 'click':
        final targetText = data.targetName.isNotEmpty
            ? data.targetName
            : (data.clickPointLabel != null
                  ? '页面坐标 ${data.clickPointLabel}'
                  : '目标元素');
        return [
          Row(
            children: [
              if (data.ref.isNotEmpty) ...[
                _RefBadge(refCode: data.ref),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  targetText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
            ],
          ),
          if (data.title.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              data.navigated ? '跳转到：${data.title}' : '所在页面：${data.title}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: qy.ink2),
            ),
          ],
        ];
      case 'type':
        return [
          Row(
            children: [
              if (data.ref.isNotEmpty) ...[
                _RefBadge(refCode: data.ref),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  data.targetName.isNotEmpty ? data.targetName : '页面输入框',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              QiaoyueStatusPill(
                label: data.isPassword
                    ? '密码已隐藏 · ${data.typedLength} 字符'
                    : '输入 ${data.typedLength} 字符',
                tone: QiaoyuePillTone.neutral,
              ),
              if (data.submitted)
                const QiaoyueStatusPill(
                  label: '已提交表单',
                  tone: QiaoyuePillTone.progress,
                ),
              if (data.navigated)
                const QiaoyueStatusPill(
                  label: '页面已跳转',
                  tone: QiaoyuePillTone.ready,
                ),
            ],
          ),
        ];
      case 'select':
        return [
          Row(
            children: [
              if (data.ref.isNotEmpty) ...[
                _RefBadge(refCode: data.ref),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  data.selectedLabel.isNotEmpty
                      ? '已选「${data.selectedLabel}」'
                      : '已切换下拉选项',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
            ],
          ),
        ];
      case 'scroll':
        final movedLabel = data.movedPx == 0
            ? '页面位置未变化'
            : '${data.movedPx > 0 ? '向下移动' : '向上移动'} ${data.movedPx.abs()}px';
        return [
          Text(
            movedLabel,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: qy.ink,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
          if (data.scrollHeight > 0) ...[
            const SizedBox(height: 4),
            Text(
              '当前位置 ${data.scrollY} / ${data.scrollHeight}px',
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ],
        ];
      case 'wait':
        final conditionText = switch (data.matchedCondition) {
          'text' => '目标文本已出现在页面中',
          'selector' => '目标页面元素已可见',
          'ms' => '定时等待已完成',
          _ => '页面内容已就绪',
        };
        return [
          Text(
            conditionText,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          if (data.waitText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '目标文本：「${data.waitText}」',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: qy.ink2),
            ),
          ] else if (data.waitSelector.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              data.waitSelector,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ],
        ];
      default:
        return [
          Text(
            data.actionLabel,
            style: TextStyle(fontSize: 12.5, color: qy.ink2),
          ),
        ];
    }
  }
}

/// `console` 控制台日志结构化视图（限高滚动，按错误 / 警告 / 普通级别着色）。
class BrowserConsoleView extends StatelessWidget {
  const BrowserConsoleView({
    required this.recordId,
    required this.data,
    this.previewMode = false,
    this.scrollable = true,
    this.onCopy,
    super.key,
  });

  final String recordId;
  final BrowserToolViewData data;
  final bool previewMode;
  final bool scrollable;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final copyText = [
      for (final entry in data.consoleEntries)
        '[${entry.levelLabel}] ${entry.message}'
            '${entry.sourceLocation != null ? ' (${entry.sourceLocation})' : ''}',
    ].join('\n');

    return BrowserPanelFrame(
      header: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.terminal, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '控制台日志',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          Text(
            '${data.consoleEntries.length} 条',
            style: TextStyle(
              fontSize: 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
          if (onCopy != null && copyText.isNotEmpty) ...[
            const SizedBox(width: 4),
            BrowserMiniCopyButton(
              tooltip: '复制控制台日志',
              onPressed: () => onCopy!(copyText, '控制台日志'),
            ),
          ],
        ],
      ),
      children: [
        if (data.consoleEntries.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '当前页面暂无捕获到控制台日志',
              key: ValueKey('tool-result-$recordId'),
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: previewMode ? 96 : 220),
            child: NestedScrollArea.builder(
              scrollable: scrollable,
              builder: (context, controller, physics) => ListView.separated(
                key: ValueKey('tool-result-$recordId'),
                controller: controller,
                shrinkWrap: true,
                primary: false,
                physics: physics,
                itemCount: data.consoleEntries.length,
                separatorBuilder: (_, _) =>
                    const QiaoyueDashedDivider(indent: 12, endIndent: 12),
                itemBuilder: (_, index) {
                  final entry = data.consoleEntries[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _ConsoleLevelPill(
                              level: entry.level,
                              label: entry.levelLabel,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                entry.message,
                                style: QiaoyueTypography.mono(
                                  fontSize: 11.5,
                                  height: 17,
                                  color: entry.level == 'error'
                                      ? qy.err
                                      : qy.ink,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (entry.sourceLocation != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            entry.sourceLocation!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 11,
                              height: 15,
                              color: qy.ink3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

/// `eval` 页面脚本执行结果视图（等宽代码块 + 类型/截断徽章 + 复制按钮）。
class BrowserEvalView extends StatelessWidget {
  const BrowserEvalView({
    required this.recordId,
    required this.data,
    this.previewMode = false,
    this.scrollable = true,
    this.onCopy,
    super.key,
  });

  final String recordId;
  final BrowserToolViewData data;
  final bool previewMode;
  final bool scrollable;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return BrowserPanelFrame(
      header: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.code, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '页面脚本返回值',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 6),
          QiaoyueStatusPill(
            label: evalValueTypeLabel(data.evalValueType),
            tone: QiaoyuePillTone.neutral,
          ),
          if (data.evalTruncated) ...[
            const SizedBox(width: 4),
            const QiaoyueStatusPill(
              label: '已截断',
              tone: QiaoyuePillTone.warning,
            ),
          ],
          if (onCopy != null && data.evalValue.isNotEmpty) ...[
            const SizedBox(width: 4),
            BrowserMiniCopyButton(
              tooltip: '复制返回值',
              onPressed: () => onCopy!(data.evalValue, '脚本返回值'),
            ),
          ],
        ],
      ),
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: previewMode ? 96 : 220),
          child: NestedScrollArea(
            scrollKey: ValueKey('tool-result-$recordId'),
            scrollable: scrollable,
            padding: const EdgeInsets.all(12),
            child: SelectionArea(
              child: Text(
                data.evalValue.isNotEmpty ? data.evalValue : 'undefined',
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 17,
                  color: qy.ink,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// `download` 与 `upload` 网页文件收发的结构化回执视图。
class BrowserFileTransferView extends StatelessWidget {
  const BrowserFileTransferView({
    required this.recordId,
    required this.data,
    this.onCopy,
    super.key,
  });

  final String recordId;
  final BrowserToolViewData data;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isDownload = data.action == 'download';
    final fileName = isDownload
        ? (data.downloadFileName.isNotEmpty ? data.downloadFileName : '已下载文件')
        : (data.uploadFileName.isNotEmpty ? data.uploadFileName : '已上传文件');
    final byteSize = isDownload ? data.downloadSize : data.uploadSize;
    final copyTarget = isDownload ? data.downloadPath : data.uploadFileName;

    return BrowserPanelFrame(
      header: Row(
        children: [
          QiaoyueIcon(
            isDownload ? QiaoyueIcons.download : QiaoyueIcons.upload,
            size: 14,
            color: qy.ink2,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.actionLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 6),
          QiaoyueStatusPill(
            label: byteSize > 0
                ? formatBrowserByteSize(byteSize)
                : (isDownload ? '已下载' : '已上传'),
            tone: QiaoyuePillTone.ready,
          ),
          if (onCopy != null && copyTarget.isNotEmpty) ...[
            const SizedBox(width: 4),
            BrowserMiniCopyButton(
              tooltip: isDownload ? '复制保存路径' : '复制文件名',
              onPressed: () => onCopy!(copyTarget, isDownload ? '文件路径' : '文件名'),
            ),
          ],
        ],
      ),
      children: [
        Padding(
          key: ValueKey('tool-result-$recordId'),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (!isDownload && data.ref.isNotEmpty) ...[
                    _RefBadge(refCode: data.ref),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                  ),
                ],
              ),
              if (isDownload && data.downloadPath.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  '已保存到工作区：${data.downloadPath}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: qy.ink2,
                  ),
                ),
              ] else if (isDownload && data.downloadSavedTo == 'artifact') ...[
                const SizedBox(height: 5),
                const QiaoyueStatusPill(
                  label: '已保存为会话产物',
                  tone: QiaoyuePillTone.neutral,
                ),
              ],
              if (data.sanitizedUrl.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  data.sanitizedUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: qy.ink3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ConsoleLevelPill extends StatelessWidget {
  const _ConsoleLevelPill({required this.level, required this.label});

  final String level;
  final String label;

  @override
  Widget build(BuildContext context) {
    if (level == 'error') {
      final qy = context.qy;
      return Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: qy.errBg,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: qy.errBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: qy.err, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.0,
                color: qy.err,
              ),
            ),
          ],
        ),
      );
    }
    return QiaoyueStatusPill(
      label: label,
      tone: (level == 'warn' || level == 'warning')
          ? QiaoyuePillTone.warning
          : QiaoyuePillTone.neutral,
    );
  }
}

class _RefBadge extends StatelessWidget {
  const _RefBadge({required this.refCode});

  final String refCode;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.smallAll,
        border: Border.all(color: qy.line),
      ),
      child: Text(
        refCode,
        style: QiaoyueTypography.mono(fontSize: 11, height: 15, color: qy.ink2),
      ),
    );
  }
}
