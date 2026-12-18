import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_menu_anchor.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/message_part.dart';
import '../../data/models/writing_block.dart';
import '../chat/chat_markdown.dart';

/// 巧月原生可编辑文案块卡片（严格对齐 DESIGN.md 令牌与浅/深色对比度规范）。
///
/// 职责边界：
/// - 输入：[WritingBlockPart]、分支持久化 [WritingBlockStateRecord] 与动作回调
/// - 输出：支持阅读/编辑原位切换、版本切换、纯净 Markdown 复制、「继续润色」目标绑定、
///   「重新生成」独立触发与并发手改冲突横幅的原生纸面卡片
/// - 副作用：编辑与复制/切版本均零模型请求；编辑通过外部防抖回调落盘
class WritingBlockCard extends StatefulWidget {
  const WritingBlockCard({
    required this.part,
    required this.conversationId,
    required this.messageId,
    required this.branchId,
    this.record,
    this.pendingDraftText,
    this.onDraftChanged,
    this.onSwitchVersion,
    this.onResolveConflict,
    this.onPolish,
    this.onRegenerate,
    super.key,
  });

  final WritingBlockPart part;
  final String conversationId;
  final String messageId;
  final String branchId;
  final WritingBlockStateRecord? record;
  final String? pendingDraftText;
  final void Function(String draftText, String baseVersionId)? onDraftChanged;
  final void Function(String versionId)? onSwitchVersion;
  final void Function(bool adoptNewVersion)? onResolveConflict;
  final void Function(WritingBlockTargetRef target)? onPolish;
  final VoidCallback? onRegenerate;

  @override
  State<WritingBlockCard> createState() => _WritingBlockCardState();
}

class _WritingBlockCardState extends State<WritingBlockCard> {
  final _versionMenuCtrl = MenuController();
  late final TextEditingController _editCtrl;
  bool _editing = false;

  String get _displayTitle {
    final trimmed = widget.part.title.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return switch (widget.part.kind) {
      'issue' => 'Issue 草稿',
      'email' => '邮件草稿',
      'article' => '文章草稿',
      'reply' => '回复草稿',
      _ => '文案草稿',
    };
  }

  String get _activeVersionId =>
      widget.record?.activeVersionId ?? 'v${widget.part.revision}';

  String get _effectiveContent {
    if (widget.pendingDraftText != null) return widget.pendingDraftText!;
    return widget.record?.effectiveContent(widget.part.content) ??
        widget.part.content;
  }

  bool get _hasLocalEdits {
    final activeBase =
        widget.record?.activeVersion?.content ?? widget.part.content;
    return _effectiveContent != activeBase;
  }

  @override
  void initState() {
    super.initState();
    _editCtrl = TextEditingController(text: _effectiveContent);
  }

  @override
  void didUpdateWidget(covariant WritingBlockCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextContent = _effectiveContent;
    if (!_editing && _editCtrl.text != nextContent) {
      _editCtrl.text = nextContent;
    }
  }

  @override
  void dispose() {
    _editCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final status = widget.part.status;
    final isStreaming = status == WritingBlockStatus.streaming;
    final versions = widget.record?.versions ?? const <WritingBlockVersion>[];
    final conflictVersion = widget.record?.conflictPendingVersion;

    if (!isStreaming &&
        status == WritingBlockStatus.invalid &&
        _effectiveContent.trim().isEmpty) {
      return _buildEmptyFallbackBar(qy);
    }

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(qy, isStreaming, versions),
          if (conflictVersion != null)
            _buildConflictBanner(qy, conflictVersion),
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: _editing
                ? _buildEditor(qy)
                : ChatMarkdown(
                    text: _effectiveContent,
                    textColor: qy.ink,
                    streaming: isStreaming,
                  ),
          ),
          if (!isStreaming) ...[const QiaoyueDashedDivider(), _buildFooter(qy)],
        ],
      ),
    );
  }

  Widget _buildHeader(
    QiaoyueColors qy,
    bool isStreaming,
    List<WritingBlockVersion> versions,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.writingBlock, size: 16, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.serif(
                    fontSize: 15,
                    height: 21,
                    color: qy.ink,
                  ),
                ),
                if (isStreaming)
                  QiaoyueShimmerText(
                    '起草中',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 15,
                      color: qy.accent,
                    ),
                  )
                else if (_hasLocalEdits)
                  Text(
                    '已手动修改',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 15,
                      color: qy.ink2,
                    ),
                  ),
              ],
            ),
          ),
          if (!isStreaming && versions.length > 1)
            _buildVersionMenu(qy, versions)
          else if (!isStreaming)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: qy.tag,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                _activeVersionId,
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 15,
                  color: qy.ink2,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildVersionMenu(
    QiaoyueColors qy,
    List<WritingBlockVersion> versions,
  ) {
    return AppMenuAnchor(
      controller: _versionMenuCtrl,
      menuChildren: [
        for (final v in versions.reversed)
          MenuItemButton(
            onPressed: () {
              _versionMenuCtrl.close();
              setState(() => _editing = false);
              widget.onSwitchVersion?.call(v.versionId);
            },
            trailingIcon: v.versionId == _activeVersionId
                ? QiaoyueIcon(QiaoyueIcons.confirm, size: 14, color: qy.ink)
                : null,
            child: Text('${v.versionId} · ${_sourceLabel(v.source)}'),
          ),
      ],
      builder: (context, ctrl, _) => InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => ctrl.isOpen ? ctrl.close() : ctrl.open(),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: qy.tag,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _activeVersionId,
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 15,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
              const SizedBox(width: 2),
              QiaoyueIcon(QiaoyueIcons.chevronDown, size: 12, color: qy.ink2),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConflictBanner(
    QiaoyueColors qy,
    WritingBlockVersion conflictVersion,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: BoxDecoration(
        color: qy.code,
        border: Border(top: BorderSide(color: qy.line)),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '有新的润色版本（${conflictVersion.versionId}）',
            style: TextStyle(
              fontSize: 12,
              height: 17 / 12,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          _bannerAction(
            qy,
            label: '对比差异',
            emphasized: false,
            onTap: () => _showDiffSheet(conflictVersion),
          ),
          _bannerAction(
            qy,
            label: '切到新版',
            emphasized: true,
            onTap: () {
              setState(() => _editing = false);
              widget.onResolveConflict?.call(true);
            },
          ),
          _bannerAction(
            qy,
            label: '保留手改',
            emphasized: false,
            onTap: () => widget.onResolveConflict?.call(false),
          ),
        ],
      ),
    );
  }

  Widget _bannerAction(
    QiaoyueColors qy, {
    required String label,
    required bool emphasized,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            height: 17 / 12,
            fontWeight: FontWeight.w600,
            color: emphasized ? qy.ink : qy.ink2,
            decoration: emphasized ? TextDecoration.underline : null,
          ),
        ),
      ),
    );
  }

  Widget _buildEditor(QiaoyueColors qy) {
    return TextField(
      key: ValueKey('writing-block-editor-${widget.part.blockId}'),
      controller: _editCtrl,
      minLines: 4,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: qy.bg,
        contentPadding: const EdgeInsets.all(10),
        border: OutlineInputBorder(
          borderRadius: AppRadius.innerAll,
          borderSide: BorderSide(color: qy.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.innerAll,
          borderSide: BorderSide(color: qy.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.innerAll,
          borderSide: BorderSide(color: qy.ink2),
        ),
      ),
      onChanged: (value) {
        widget.onDraftChanged?.call(value, _activeVersionId);
        setState(() {});
      },
    );
  }

  Widget _buildFooter(QiaoyueColors qy) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _footerButton(
            qy,
            icon: _editing ? QiaoyueIcons.confirm : QiaoyueIcons.edit,
            label: _editing ? '完成编辑' : '编辑',
            onTap: () {
              setState(() {
                if (!_editing) {
                  _editCtrl.text = _effectiveContent;
                }
                _editing = !_editing;
              });
            },
          ),
          _footerButton(
            qy,
            icon: QiaoyueIcons.copy,
            label: '复制',
            onTap: () {
              final text = _editing ? _editCtrl.text : _effectiveContent;
              Clipboard.setData(ClipboardData(text: text));
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  buildAppSnackBar(content: const Text('已复制文案正文')),
                );
            },
          ),
          if (widget.onPolish != null)
            _footerButton(
              qy,
              icon: QiaoyueIcons.polishDraft,
              label: '继续润色',
              emphasized: true,
              onTap: () {
                widget.onPolish!(
                  WritingBlockTargetRef(
                    conversationId: widget.conversationId,
                    branchId: widget.branchId,
                    messageId: widget.messageId,
                    blockId: widget.part.blockId,
                    draftId: widget.part.draftId,
                    title: _displayTitle,
                    selectedVersionId: _activeVersionId,
                  ),
                );
              },
            ),
          if (widget.onRegenerate != null)
            _footerButton(
              qy,
              icon: QiaoyueIcons.regenerate,
              label: '重新生成',
              onTap: widget.onRegenerate!,
            ),
        ],
      ),
    );
  }

  Widget _footerButton(
    QiaoyueColors qy, {
    required QiaoyueIconData icon,
    required String label,
    required VoidCallback onTap,
    bool emphasized = false,
  }) {
    final fg = emphasized ? qy.ink : qy.ink2;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            QiaoyueIcon(icon, size: 14, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                height: 17 / 12,
                fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyFallbackBar(QiaoyueColors qy) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.interrupted, size: 15, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '该文案内容未能完整生成',
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ),
          if (widget.onRegenerate != null)
            GestureDetector(
              onTap: widget.onRegenerate,
              child: Text(
                '重新生成',
                style: TextStyle(
                  fontSize: 12,
                  height: 17 / 12,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _showDiffSheet(WritingBlockVersion incoming) {
    final qy = context.qy;
    final currentText = _editing ? _editCtrl.text : _effectiveContent;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => AppSheet(
        title: '对比版本差异',
        subtitle: '你的手改稿与新版本 ${incoming.versionId}',
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _diffPane(qy, label: '当前手改稿', content: currentText),
              const SizedBox(height: 12),
              _diffPane(
                qy,
                label: '新润色版本（${incoming.versionId}）',
                content: incoming.content,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        widget.onResolveConflict?.call(false);
                      },
                      child: const Text('保留手改'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        setState(() => _editing = false);
                        widget.onResolveConflict?.call(true);
                      },
                      child: const Text('切到新版'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _diffPane(
    QiaoyueColors qy, {
    required String label,
    required String content,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: qy.bg,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w600,
              color: qy.ink2,
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            content,
            style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
          ),
        ],
      ),
    );
  }

  static String _sourceLabel(WritingBlockVersionSource source) =>
      switch (source) {
        WritingBlockVersionSource.assistant => '初稿',
        WritingBlockVersionSource.userEdit => '手改',
        WritingBlockVersionSource.polish => '润色',
        WritingBlockVersionSource.regenerate => '重新生成',
      };
}
