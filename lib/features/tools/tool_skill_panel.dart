import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/chat_code_highlighter.dart';
import 'extension_tool_presentation.dart';
import 'tool_code_view.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';
import '../../core/widgets/icons/icons.dart';

/// `read_skill` 巧月展开面板：顶栏 Skill 名与路径 + 语法着色正文 + 可选辅助文件清单。
///
/// 输入：单条 `read_skill` [ToolCallRecord]、错误与运行占位回调及复制回调。
/// 输出：无外层冗余封装的巧月圆角 `10` 内容面板；副作用：仅通过 [onCopy] 写剪贴板。
class ToolReadSkillPanel extends StatelessWidget {
  const ToolReadSkillPanel({
    required this.record,
    required this.output,
    this.runningPlaceholder,
    this.onCopy,
    super.key,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (record.status == ToolCallStatus.failed) {
      return _SkillErrorBanner(
        recordId: record.id,
        message: output.isEmpty ? '读取 Skill 失败' : output,
      );
    }
    final data = ReadSkillViewData.fromRecord(record);
    if (data == null) {
      if (ToolPresentation.isInFlight(record.status) &&
          runningPlaceholder != null) {
        return runningPlaceholder!;
      }
      return _SkillErrorBanner(
        recordId: record.id,
        message: output.isEmpty ? '（无内容）' : output,
        isError: false,
      );
    }

    final lang = ChatCodeHighlighter.languageForPath(data.relativePath);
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
            padding: onCopy != null
                ? const EdgeInsets.fromLTRB(12, 2, 4, 2)
                : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.skillOpen, size: 14, color: qy.ink2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: data.skillName,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        TextSpan(
                          text: '  ${data.relativePath}',
                          style: QiaoyueTypography.mono(
                            fontSize: 11.5,
                            height: 18,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (data.hasMore) ...[
                  const SizedBox(width: 6),
                  Text(
                    '位置 ${data.offset}–${data.nextOffset} · 未完',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                ],
                if (onCopy != null)
                  IconButton(
                    tooltip: '复制内容',
                    onPressed: () => onCopy!(data.content, '复制内容'),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 14,
                      color: qy.ink2,
                    ),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ToolPanelScrollBox(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            scrollKey: PageStorageKey('tool-output-${record.id}'),
            child: SelectionArea(
              child: data.content.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        '（空内容）',
                        key: ValueKey('tool-result-${record.id}'),
                        style: TextStyle(fontSize: 12, color: qy.ink2),
                      ),
                    )
                  : ToolCodeView(
                      code: data.content,
                      language: lang,
                      textKey: ValueKey('tool-result-${record.id}'),
                    ),
            ),
          ),
          if (data.extraFiles.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '目录内辅助文件（${data.extraFiles.length}）',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final file in data.extraFiles.take(12))
                        _MonoChip(icon: QiaoyueIcons.fileCode, label: file),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// `manage_skill` 巧月结构化面板：涵盖列表、创建/更新/导入预览、启停与删除四态展示。
///
/// 输入：单条 `manage_skill` [ToolCallRecord]、纯文本回执兜底及可选复制/占位回调。
/// 输出：按操作语义定制的巧月圆角 `10` 容器；绝不以原始 JSON 倾倒输入参数或输出回执。
class ToolManageSkillPanel extends StatelessWidget {
  const ToolManageSkillPanel({
    required this.record,
    this.output = '',
    this.runningPlaceholder,
    this.onCopy,
    super.key,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final data = ManageSkillViewData.fromRecord(record);
    final inFlight = ToolPresentation.isInFlight(record.status);

    if (record.status == ToolCallStatus.failed) {
      return _SkillErrorBanner(
        recordId: record.id,
        message: output.isEmpty ? 'Skill 操作失败' : output,
      );
    }

    if (data.action == 'list') {
      if (!data.hasResult && inFlight && runningPlaceholder != null) {
        return runningPlaceholder!;
      }
      return _SkillListView(recordId: record.id, data: data);
    }

    if (data.action == 'delete') {
      return _SkillDeleteView(record: record, data: data);
    }

    if (data.action == 'set_enabled') {
      return _SkillToggleView(record: record, data: data);
    }

    return _SkillMutationView(record: record, data: data, onCopy: onCopy);
  }
}

class _SkillListView extends StatelessWidget {
  const _SkillListView({required this.recordId, required this.data});

  final String recordId;
  final ManageSkillViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.skill, size: 14, color: qy.ink2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    data.skillsRoot,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 17,
                      color: qy.ink,
                    ),
                  ),
                ),
                Text(
                  '${data.items.length} 个 Skill',
                  style: TextStyle(
                    fontSize: 12,
                    color: qy.ink2,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ],
            ),
          ),
          if (data.items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '暂无已安装 Skill',
                key: ValueKey('tool-result-$recordId'),
                style: TextStyle(fontSize: 12.5, color: qy.ink2),
              ),
            )
          else
            ToolPanelScrollBox.builder(
              defaultMaxHeight: 240,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              fixedHeight: data.items.length > 14,
              builder: (context, controller, physics) => ListView.separated(
                key: ValueKey('tool-result-$recordId'),
                controller: controller,
                shrinkWrap: data.items.length <= 14,
                primary: false,
                physics: physics,
                itemCount: data.items.length,
                separatorBuilder: (_, _) =>
                    const QiaoyueDashedDivider(indent: 12, endIndent: 12),
                itemBuilder: (_, i) {
                  final item = data.items[i];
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
                            QiaoyueIcon(
                              QiaoyueIcons.skill,
                              size: 14,
                              color: qy.ink2,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 18 / 13,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            QiaoyueStatusPill(
                              label: item.statusLabel,
                              tone: item.enabled && item.boundToAssistant
                                  ? QiaoyuePillTone.ready
                                  : QiaoyuePillTone.neutral,
                            ),
                          ],
                        ),
                        if (item.description.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            item.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 17 / 12,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                        if (item.auxiliaryFiles.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            '含 ${item.auxiliaryFiles.length} 个辅助文件',
                            style: QiaoyueTypography.mono(
                              fontSize: 11,
                              height: 15,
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
      ),
    );
  }
}

class _SkillMutationView extends StatelessWidget {
  const _SkillMutationView({
    required this.record,
    required this.data,
    this.onCopy,
  });

  final ToolCallRecord record;
  final ManageSkillViewData data;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final skill = data.skill;
    final title = skill?.name.isNotEmpty == true ? skill!.name : 'Skill';
    final path = skill?.guestPath ?? '';
    final statusPill = _statusPillFor(record, skill);
    final auxFromResult = skill?.auxiliaryFiles ?? const <String>[];

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                _ActionBadge(label: data.badgeLabel),
                const SizedBox(width: 8),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: title,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        if (path.isNotEmpty)
                          TextSpan(
                            text: '  $path',
                            style: QiaoyueTypography.mono(
                              fontSize: 11.5,
                              height: 18,
                              color: qy.ink2,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (statusPill != null) ...[
                  const SizedBox(width: 8),
                  statusPill,
                ],
              ],
            ),
          ),
          if (skill != null && skill.description.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Text(
                skill.description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  color: qy.ink3,
                ),
              ),
            ),
          ],
          if (data.importSource != null) ...[
            const QiaoyueDashedDivider(),
            _SkillMetaRow(
              label: data.action == 'import_github' ? 'GitHub 仓库' : '来源目录',
              value: data.action == 'import_github'
                  ? shortenGitHubUrl(data.importSource!)
                  : data.importSource!,
              mono: true,
            ),
          ],
          if (data.replaceName != null) ...[
            const QiaoyueDashedDivider(),
            _SkillMetaRow(label: '替换目标', value: data.replaceName!, mono: true),
          ],
          if (data.previewMarkdown != null) ...[
            const QiaoyueDashedDivider(),
            Container(
              color: qy.code,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: onCopy != null
                        ? const EdgeInsets.fromLTRB(12, 2, 4, 2)
                        : const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                    child: Row(
                      children: [
                        Text(
                          'SKILL.md',
                          style: QiaoyueTypography.mono(
                            fontSize: 11.5,
                            height: 16,
                            fontWeight: FontWeight.w600,
                            color: qy.ink2,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${countTextLines(data.previewMarkdown!)} 行',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                        const Spacer(),
                        if (onCopy != null)
                          IconButton(
                            tooltip: '复制 Skill 正文',
                            onPressed: () =>
                                onCopy!(data.previewMarkdown!, '复制 Skill 正文'),
                            icon: QiaoyueIcon(
                              QiaoyueIcons.copy,
                              size: 14,
                              color: qy.ink2,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const QiaoyueDashedDivider(),
                  ToolPanelScrollBox(
                    defaultMaxHeight: 180,
                    previewMaxHeight: 108,
                    pinnedMaxHeight: 360,
                    child: SelectionArea(
                      child: ToolCodeView(
                        code: data.previewMarkdown!,
                        language: 'markdown',
                        textKey: ValueKey('tool-result-${record.id}'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (data.fileChanges.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 140,
              previewMaxHeight: 84,
              pinnedMaxHeight: 240,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '辅助文件（${data.fileChanges.length}）',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final (i, item) in data.fileChanges.indexed) ...[
                    if (i > 0) const SizedBox(height: 4),
                    Row(
                      children: [
                        QiaoyueIcon(
                          item.removed
                              ? QiaoyueIcons.fileRemoved
                              : QiaoyueIcons.fileCode,
                          size: 13,
                          color: item.removed ? qy.err : qy.ink2,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            item.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 11.5,
                              height: 16,
                              color: item.removed ? qy.err : qy.ink,
                            ),
                          ),
                        ),
                        Text(
                          item.removed ? '移除' : '写入',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: item.removed ? qy.err : qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ] else if (auxFromResult.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final file in auxFromResult.take(12))
                    _MonoChip(icon: QiaoyueIcons.fileCode, label: file),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  QiaoyueStatusPill? _statusPillFor(
    ToolCallRecord record,
    SkillSummaryViewItem? skill,
  ) {
    if (record.status == ToolCallStatus.awaitingConfirmation) {
      return const QiaoyueStatusPill(
        label: '待确认',
        tone: QiaoyuePillTone.progress,
      );
    }
    if (ToolPresentation.isInFlight(record.status)) {
      return const QiaoyueStatusPill(
        label: '处理中',
        tone: QiaoyuePillTone.progress,
      );
    }
    if (skill == null) return null;
    return QiaoyueStatusPill(
      label: skill.boundToAssistant ? '已绑定助手' : skill.statusLabel,
      tone: skill.enabled && skill.boundToAssistant
          ? QiaoyuePillTone.ready
          : QiaoyuePillTone.neutral,
    );
  }
}

class _SkillToggleView extends StatelessWidget {
  const _SkillToggleView({required this.record, required this.data});

  final ToolCallRecord record;
  final ManageSkillViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final skill = data.skill;
    final name = skill?.name.isNotEmpty == true ? skill!.name : 'Skill';
    final path = skill?.guestPath ?? '';

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                const _ActionBadge(label: '启停'),
                const SizedBox(width: 8),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: name,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        if (path.isNotEmpty)
                          TextSpan(
                            text: '  $path',
                            style: QiaoyueTypography.mono(
                              fontSize: 11.5,
                              height: 17,
                              color: qy.ink2,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (data.hasResult && skill != null) ...[
            const QiaoyueDashedDivider(),
            _SkillStatusRow(
              label: '全局状态',
              pillLabel: skill.enabled ? '已启用' : '已停用',
              tone: skill.enabled
                  ? QiaoyuePillTone.ready
                  : QiaoyuePillTone.neutral,
            ),
            const QiaoyueDashedDivider(),
            _SkillStatusRow(
              label: '当前助手',
              pillLabel: skill.boundToAssistant ? '已绑定' : '未绑定',
              tone: skill.boundToAssistant
                  ? QiaoyuePillTone.ready
                  : QiaoyuePillTone.neutral,
            ),
          ] else ...[
            if (data.desiredEnabled != null) ...[
              const QiaoyueDashedDivider(),
              _SkillMetaRow(
                label: '全局状态',
                value: data.desiredEnabled! ? '设为启用' : '设为停用',
              ),
            ],
            if (data.desiredBind != null) ...[
              const QiaoyueDashedDivider(),
              _SkillMetaRow(
                label: '当前助手',
                value: data.desiredBind! ? '绑定到当前助手' : '从当前助手解绑',
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _SkillDeleteView extends StatelessWidget {
  const _SkillDeleteView({required this.record, required this.data});

  final ToolCallRecord record;
  final ManageSkillViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final name = data.deletedName ?? data.skill?.name ?? 'Skill';
    final slug = data.deletedSlug;
    final pending = ToolPresentation.isInFlight(record.status);

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                const _ActionBadge(label: '删除', danger: true),
                const SizedBox(width: 8),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: name,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        if (slug != null && slug.isNotEmpty)
                          TextSpan(
                            text: '  /skills/$slug',
                            style: QiaoyueTypography.mono(
                              fontSize: 11.5,
                              height: 17,
                              color: qy.ink2,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                QiaoyueStatusPill(
                  label: pending ? '待确认' : '已删除',
                  tone: pending
                      ? QiaoyuePillTone.warning
                      : QiaoyuePillTone.neutral,
                ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Text(
              pending ? '将移除本地 Skill 目录并解除关联助手绑定' : '已移除本地 Skill 目录并解除关联助手绑定',
              key: ValueKey('tool-result-${record.id}'),
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionBadge extends StatelessWidget {
  const _ActionBadge({required this.label, this.danger = false});

  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: danger ? qy.errBg : qy.inkBtn,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          height: 14 / 10.5,
          fontWeight: FontWeight.w600,
          color: danger ? qy.err : qy.onInkBtn,
        ),
      ),
    );
  }
}

class _SkillMetaRow extends StatelessWidget {
  const _SkillMetaRow({
    required this.label,
    required this.value,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: qy.ink2)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono
                  ? QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink,
                    )
                  : TextStyle(fontSize: 12.5, color: qy.ink),
            ),
          ),
        ],
      ),
    );
  }
}

class _SkillStatusRow extends StatelessWidget {
  const _SkillStatusRow({
    required this.label,
    required this.pillLabel,
    required this.tone,
  });

  final String label;
  final String pillLabel;
  final QiaoyuePillTone tone;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: qy.ink2)),
          const Spacer(),
          QiaoyueStatusPill(label: pillLabel, tone: tone),
        ],
      ),
    );
  }
}

class _MonoChip extends StatelessWidget {
  const _MonoChip({required this.icon, required this.label});

  final QiaoyueIconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: qy.tag, borderRadius: AppRadius.tagAll),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          QiaoyueIcon(icon, size: 12, color: qy.ink2),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 15,
                color: qy.ink3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SkillErrorBanner extends StatelessWidget {
  const _SkillErrorBanner({
    required this.recordId,
    required this.message,
    this.isError = true,
  });

  final String recordId;
  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: isError ? qy.errBg : qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: isError ? qy.errBorder : qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: ToolPanelScrollBox(
        defaultMaxHeight: 200,
        previewMaxHeight: 108,
        pinnedMaxHeight: 320,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isError) ...[
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: QiaoyueIcon(QiaoyueIcons.error, size: 15, color: qy.err),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: SelectionArea(
                child: Text(
                  message,
                  key: ValueKey('tool-result-$recordId'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 19 / 12.5,
                    color: isError ? qy.err : qy.ink2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
