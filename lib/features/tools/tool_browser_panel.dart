import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../browser/workbench/workbench_panel.dart';
import 'browser_tool_presentation.dart';
import 'tool_browser_interaction_views.dart';
import 'tool_presentation.dart';
import 'tool_screenshot_preview.dart';

/// `browser` 工具的巧月结构化面板：涵盖确认预览、导航结果、页面快照、截图、标签列表与失败诊断。
///
/// 输入：单条 `browser` [ToolCallRecord]、关联图片产物列表及可选占位/打开/复制回调。
/// 输出：遵循巧月圆角 `10`、`QiaoyueColors` 语义令牌与受限滚动高度的脱敏展示面板。
class ToolBrowserPanel extends StatelessWidget {
  const ToolBrowserPanel({
    required this.record,
    this.artifacts = const [],
    this.runningPlaceholder,
    this.previewMode = false,
    this.onOpenArtifact,
    this.onOpenImage,
    this.onCopy,
    this.onOpenWorkbench,
    super.key,
  });

  final ToolCallRecord record;
  final List<({Attachment artifact, String label})> artifacts;
  final Widget? runningPlaceholder;

  /// 是否处于消息生成中的滚动窗口预览态；仅收紧内部长滚动内容区，不截断外层边框与底部操作按钮。
  final bool previewMode;
  final ValueChanged<Attachment>? onOpenArtifact;
  final void Function(Attachment artifact, Object heroTag)? onOpenImage;
  final void Function(String text, String label)? onCopy;
  final void Function({String? tabId})? onOpenWorkbench;

  @override
  Widget build(BuildContext context) {
    final data = BrowserToolViewData.fromRecord(record);
    final openWorkbench = onOpenWorkbench ?? WorkbenchHostScope.openOf(context);
    final targetTabId = _extractTargetTabId(record);

    Widget attachWorkbenchButton(Widget panel) {
      if (openWorkbench == null || data.action == 'close') return panel;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          panel,
          const SizedBox(height: 8),
          _OpenWorkbenchButton(
            onPressed: () => openWorkbench(
              tabId: targetTabId?.isNotEmpty == true ? targetTabId : null,
            ),
          ),
        ],
      );
    }

    if (record.status == ToolCallStatus.failed && data.error != null) {
      return _BrowserErrorBanner(
        recordId: record.id,
        diagnosis: data.error!,
        sanitizedUrl: data.sanitizedUrl,
      );
    }

    if (record.status == ToolCallStatus.awaitingConfirmation) {
      return _BrowserConfirmationPreview(recordId: record.id, data: data);
    }

    if (ToolPresentation.isInFlight(record.status) && !data.hasResult) {
      final base =
          runningPlaceholder ??
          _BrowserConfirmationPreview(recordId: record.id, data: data);
      return attachWorkbenchButton(base);
    }

    final body = switch (data.action) {
      'navigate' => _BrowserNavigateView(
        recordId: record.id,
        data: data,
        onCopy: onCopy,
      ),
      'snapshot' => _BrowserSnapshotView(
        recordId: record.id,
        data: data,
        previewMode: previewMode,
        onCopy: onCopy,
      ),
      'screenshot' => _BrowserScreenshotView(
        recordId: record.id,
        data: data,
        imageArtifact: artifacts
            .where((entry) => entry.artifact.isImage)
            .firstOrNull
            ?.artifact,
        onOpenArtifact: onOpenArtifact,
        onOpenImage: onOpenImage,
      ),
      'click' ||
      'type' ||
      'select' ||
      'scroll' ||
      'wait' => BrowserActionResultView(recordId: record.id, data: data),
      'console' => BrowserConsoleView(
        recordId: record.id,
        data: data,
        previewMode: previewMode,
        onCopy: onCopy,
      ),
      'eval' => BrowserEvalView(
        recordId: record.id,
        data: data,
        previewMode: previewMode,
        onCopy: onCopy,
      ),
      'download' || 'upload' => BrowserFileTransferView(
        recordId: record.id,
        data: data,
        onCopy: onCopy,
      ),
      'tabs' => _BrowserTabsView(
        recordId: record.id,
        data: data,
        previewMode: previewMode,
      ),
      'close' => _BrowserCloseView(recordId: record.id, data: data),
      _ => _BrowserConfirmationPreview(recordId: record.id, data: data),
    };
    return attachWorkbenchButton(body);
  }
}

String? _extractTargetTabId(ToolCallRecord record) {
  final rawResult = record.result;
  if (rawResult != null && rawResult.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(rawResult);
      if (decoded is Map<String, dynamic>) {
        final tabId =
            (decoded['tabId'] as String?) ??
            (decoded['activeTabId'] as String?);
        if (tabId != null && tabId.trim().isNotEmpty) return tabId.trim();
      }
    } on FormatException {
      // 非 JSON 结果回退至入参 tabId。
    }
  }
  final argTab = (record.arguments['tabId'] as String?)?.trim();
  return (argTab != null && argTab.isNotEmpty) ? argTab : null;
}

class _OpenWorkbenchButton extends StatelessWidget {
  const _OpenWorkbenchButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return SizedBox(
      height: 36,
      child: OutlinedButton.icon(
        key: const ValueKey('browser-open-in-workbench'),
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: qy.ink,
          side: BorderSide(color: qy.outline),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        icon: const Icon(LucideIcons.panelRight, size: 16),
        label: const Text('在工作台查看'),
      ),
    );
  }
}

class _BrowserPanelFrame extends StatelessWidget {
  const _BrowserPanelFrame({required this.header, required this.children});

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

class _BrowserConfirmationPreview extends StatelessWidget {
  const _BrowserConfirmationPreview({
    required this.recordId,
    required this.data,
  });

  final String recordId;
  final BrowserToolViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _BrowserPanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.compass, size: 14, color: qy.ink2),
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
          if (data.newTab)
            const QiaoyueStatusPill(
              label: '新标签',
              tone: QiaoyuePillTone.progress,
            )
          else if (data.closeAll)
            const QiaoyueStatusPill(
              label: '全部标签',
              tone: QiaoyuePillTone.neutral,
            )
          else if (data.action == 'type' && data.submitted)
            const QiaoyueStatusPill(
              label: '提交表单',
              tone: QiaoyuePillTone.progress,
            )
          else if (data.action == 'eval')
            const QiaoyueStatusPill(
              label: '单次确认',
              tone: QiaoyuePillTone.warning,
            )
          else if (data.action == 'upload')
            const QiaoyueStatusPill(
              label: '外发文件',
              tone: QiaoyuePillTone.warning,
            ),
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
              if (data.action == 'eval' && data.evalScript.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: AppRadius.smallAll,
                    border: Border.all(color: qy.line),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 120),
                    child: SingleChildScrollView(
                      primary: false,
                      child: Text(
                        data.evalScript,
                        style: QiaoyueTypography.mono(
                          fontSize: 11.5,
                          height: 17,
                          color: qy.ink,
                        ),
                      ),
                    ),
                  ),
                )
              else if (data.sanitizedUrl.isNotEmpty) ...[
                Text(
                  data.sanitizedUrl,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 18,
                    color: qy.ink,
                  ),
                ),
                if (data.action == 'download') ...[
                  const SizedBox(height: 6),
                  Text(
                    data.downloadPath.isNotEmpty
                        ? '保存至工作区：${data.downloadPath}'
                        : '保存至当前会话工作区 downloads/ 目录',
                    style: TextStyle(
                      fontSize: 12,
                      height: 17 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ] else
                Text(
                  _previewSummary(data),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    color: qy.ink2,
                  ),
                ),
              if (data.timeoutSeconds != null) ...[
                const SizedBox(height: 6),
                Text(
                  '等待上限 ${data.timeoutSeconds} 秒',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: qy.ink3,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  String _previewSummary(BrowserToolViewData data) => switch (data.action) {
    'navigate' => switch (data.direction) {
      'back' => '在当前标签页返回上一页历史记录',
      'forward' => '在当前标签页前进到下一页历史记录',
      'reload' => '重新加载当前网页',
      _ => data.actionLabel,
    },
    'click' =>
      data.ref.isNotEmpty
          ? '点击页面元素 ${data.ref}'
          : (data.clickPointLabel != null
                ? '点击页面坐标 ${data.clickPointLabel}'
                : '点击页面目标元素'),
    'type' => () {
      final target = data.ref.isNotEmpty ? '输入框 ${data.ref}' : '页面输入框';
      final suffix = data.submitted ? '并提交表单' : '';
      if (data.isPassword) {
        return '在$target输入密码内容（已隐藏，${data.typedLength} 字符）$suffix';
      }
      if (data.confirmationTextPreview.isNotEmpty) {
        return '在$target输入「${data.confirmationTextPreview}」$suffix';
      }
      return '在$target输入内容$suffix';
    }(),
    'select' =>
      data.selectedLabel.isNotEmpty
          ? '在下拉框 ${data.ref} 选择「${data.selectedLabel}」'
          : '在下拉框 ${data.ref} 选择目标项',
    'scroll' =>
      data.deltaY != null
          ? '${data.deltaY! >= 0 ? '向下' : '向上'}滚动网页 ${data.deltaY!.abs()}px'
          : data.actionLabel,
    'wait' =>
      data.waitText.isNotEmpty
          ? '等待网页出现「${data.waitText}」'
          : (data.waitSelector.isNotEmpty
                ? '等待页面元素 ${data.waitSelector} 可见'
                : (data.waitMs != null ? '等待页面稳定 ${data.waitMs}ms' : '等待网页就绪')),
    'console' => switch (data.consoleLevel) {
      'error' => '读取当前网页的错误级别控制台日志',
      'warn' => '读取当前网页的警告与错误控制台日志',
      _ => '读取当前网页的控制台日志',
    },
    'eval' => '在当前网页执行受限 JavaScript 脚本',
    'download' =>
      data.downloadPath.isNotEmpty
          ? '下载网页文件至工作区 ${data.downloadPath}'
          : '下载网页文件至当前工作区 downloads/',
    'upload' =>
      data.uploadSource.isNotEmpty
          ? '向网页文件框 ${data.ref} 上传 ${data.uploadSource}'
          : '向网页文件框 ${data.ref} 上传本地文件',
    _ => data.actionLabel,
  };
}

class _BrowserNavigateView extends StatelessWidget {
  const _BrowserNavigateView({
    required this.recordId,
    required this.data,
    this.onCopy,
  });

  final String recordId;
  final BrowserToolViewData data;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _BrowserPanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.compass, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.title.isNotEmpty ? data.title : data.actionLabel,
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
          const QiaoyueStatusPill(label: '已加载', tone: QiaoyuePillTone.ready),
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
              if (data.sanitizedUrl.isNotEmpty)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: SelectionArea(
                        child: Text(
                          data.sanitizedUrl,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.mono(
                            fontSize: 11.5,
                            height: 17,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                    ),
                    if (onCopy != null)
                      _MiniCopyButton(
                        tooltip: '复制网址',
                        onPressed: () => onCopy!(data.sanitizedUrl, '网址'),
                      ),
                  ],
                ),
              if (data.canGoBack || data.canGoForward) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (data.canGoBack)
                      const QiaoyueStatusPill(
                        label: '可后退',
                        tone: QiaoyuePillTone.neutral,
                      ),
                    if (data.canGoForward)
                      const QiaoyueStatusPill(
                        label: '可前进',
                        tone: QiaoyuePillTone.neutral,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _BrowserSnapshotView extends StatelessWidget {
  const _BrowserSnapshotView({
    required this.recordId,
    required this.data,
    this.previewMode = false,
    this.onCopy,
  });

  final String recordId;
  final BrowserToolViewData data;
  final bool previewMode;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _BrowserPanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.fileText, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.title.isNotEmpty ? data.title : '网页快照',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          if (onCopy != null && data.text.isNotEmpty)
            _MiniCopyButton(
              tooltip: '复制正文',
              onPressed: () => onCopy!(data.text, '网页正文'),
            ),
        ],
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (data.sanitizedUrl.isNotEmpty)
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
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  QiaoyueStatusPill(
                    label: '${data.totalElements} 个交互元素',
                    tone: QiaoyuePillTone.neutral,
                  ),
                  if (data.textTruncated)
                    const QiaoyueStatusPill(
                      label: '正文已截断',
                      tone: QiaoyuePillTone.warning,
                    ),
                  if (data.elementsTruncated)
                    QiaoyueStatusPill(
                      label:
                          '已展示 ${data.elements.length}/${data.totalElements}',
                      tone: QiaoyuePillTone.warning,
                    ),
                ],
              ),
            ],
          ),
        ),
        const QiaoyueDashedDivider(indent: 12, endIndent: 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: previewMode ? 96 : 220),
          child: SingleChildScrollView(
            key: ValueKey('tool-result-$recordId'),
            primary: false,
            physics: previewMode ? const NeverScrollableScrollPhysics() : null,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (data.text.isNotEmpty)
                  SelectionArea(
                    child: Text(
                      data.text,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 19 / 12.5,
                        color: qy.ink,
                      ),
                    ),
                  )
                else
                  Text(
                    '页面暂无可提取的正文文本',
                    style: TextStyle(fontSize: 12.5, color: qy.ink2),
                  ),
                if (data.elements.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  const QiaoyueDashedDivider(),
                  const SizedBox(height: 8),
                  Text(
                    '可见交互元素',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final el in data.elements.take(12))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: qy.surface,
                              borderRadius: AppRadius.smallAll,
                              border: Border.all(color: qy.line),
                            ),
                            child: Text(
                              el.ref,
                              style: QiaoyueTypography.mono(
                                fontSize: 11,
                                height: 15,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            el.roleLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: qy.ink2,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              el.name.isNotEmpty
                                  ? el.name
                                  : (el.value ?? '未命名'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: el.disabled ? qy.ink3 : qy.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _BrowserScreenshotView extends StatelessWidget {
  const _BrowserScreenshotView({
    required this.recordId,
    required this.data,
    required this.imageArtifact,
    this.onOpenArtifact,
    this.onOpenImage,
  });

  final String recordId;
  final BrowserToolViewData data;
  final Attachment? imageArtifact;
  final ValueChanged<Attachment>? onOpenArtifact;
  final void Function(Attachment artifact, Object heroTag)? onOpenImage;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _BrowserPanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.image, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.title.isNotEmpty ? data.title : '网页截图',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          if (data.screenshotWidth > 0 && data.screenshotHeight > 0) ...[
            const SizedBox(width: 6),
            Text(
              '${data.screenshotWidth}×${data.screenshotHeight}',
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ],
        ],
      ),
      children: [
        Padding(
          key: ValueKey('tool-result-$recordId'),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (data.sanitizedUrl.isNotEmpty)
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
              if (imageArtifact != null)
                ToolScreenshotPreview(
                  attachment: imageArtifact!,
                  semanticsLabel: '查看网页截图',
                  onOpen: onOpenArtifact == null
                      ? null
                      : () => onOpenArtifact!(imageArtifact!),
                  onOpenImage: onOpenImage == null
                      ? null
                      : (tag) => onOpenImage!(imageArtifact!, tag),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '网页截图已保存',
                    style: TextStyle(fontSize: 12.5, color: qy.ink2),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BrowserTabsView extends StatelessWidget {
  const _BrowserTabsView({
    required this.recordId,
    required this.data,
    this.previewMode = false,
  });

  final String recordId;
  final BrowserToolViewData data;
  final bool previewMode;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _BrowserPanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.layers, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '浏览器标签',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          Text(
            '${data.tabs.length} 个标签',
            style: TextStyle(
              fontSize: 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
        ],
      ),
      children: [
        if (data.tabs.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '当前会话暂无已打开的网页标签',
              key: ValueKey('tool-result-$recordId'),
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: previewMode ? 96 : 220),
            child: ListView.separated(
              key: ValueKey('tool-result-$recordId'),
              shrinkWrap: true,
              primary: false,
              physics: previewMode
                  ? const NeverScrollableScrollPhysics()
                  : null,
              itemCount: data.tabs.length,
              separatorBuilder: (_, _) =>
                  const QiaoyueDashedDivider(indent: 12, endIndent: 12),
              itemBuilder: (_, index) {
                final tab = data.tabs[index];
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              tab.title.isNotEmpty
                                  ? tab.title
                                  : (tab.compactUrl.isNotEmpty
                                        ? tab.compactUrl
                                        : '未命名标签'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: qy.ink,
                              ),
                            ),
                          ),
                          if (tab.active) ...[
                            const SizedBox(width: 6),
                            const QiaoyueStatusPill(
                              label: '当前',
                              tone: QiaoyuePillTone.ready,
                            ),
                          ],
                        ],
                      ),
                      if (tab.sanitizedUrl.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          tab.sanitizedUrl,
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
                );
              },
            ),
          ),
      ],
    );
  }
}

class _BrowserCloseView extends StatelessWidget {
  const _BrowserCloseView({required this.recordId, required this.data});

  final String recordId;
  final BrowserToolViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _BrowserPanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.circleCheck, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.actionLabel,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          QiaoyueStatusPill(
            label: '关闭 ${data.closedCount} 个',
            tone: QiaoyuePillTone.neutral,
          ),
        ],
      ),
      children: [
        Padding(
          key: ValueKey('tool-result-$recordId'),
          padding: const EdgeInsets.all(12),
          child: Text(
            data.remainingTabs > 0
                ? '已关闭 ${data.closedCount} 个浏览器标签，当前剩余 ${data.remainingTabs} 个标签。'
                : '已关闭 ${data.closedCount} 个浏览器标签，当前会话已无活动标签。',
            style: TextStyle(fontSize: 12.5, height: 18 / 12.5, color: qy.ink2),
          ),
        ),
      ],
    );
  }
}

class _BrowserErrorBanner extends StatelessWidget {
  const _BrowserErrorBanner({
    required this.recordId,
    required this.diagnosis,
    required this.sanitizedUrl,
  });

  final String recordId;
  final BrowserErrorDiagnosis diagnosis;
  final String sanitizedUrl;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: qy.errBg,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.errBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  diagnosis.title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.err,
                  ),
                ),
                const SizedBox(height: 2),
                SelectionArea(
                  child: Text(
                    diagnosis.message,
                    key: ValueKey('tool-result-$recordId'),
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 19 / 12.5,
                      color: qy.err,
                    ),
                  ),
                ),
                if (sanitizedUrl.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    sanitizedUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                ],
                if (diagnosis.hint != null && diagnosis.hint!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    diagnosis.hint!,
                    style: TextStyle(
                      fontSize: 12,
                      height: 17 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniCopyButton extends StatelessWidget {
  const _MiniCopyButton({required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(LucideIcons.copy, size: 14, color: qy.ink2),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    );
  }
}
