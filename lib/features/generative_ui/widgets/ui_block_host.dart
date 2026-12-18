import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_expansion.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/tool_call_record.dart';
import '../../chat/chat_markdown.dart';
import '../engine/ui_branch_topology.dart';
import '../engine/ui_fallback_synthesizer.dart';
import '../engine/ui_parser.dart';
import '../engine/ui_validator.dart';
import '../models/ui_action.dart';
import '../models/ui_document.dart';
import '../models/ui_state_record.dart';
import '../state/ui_block_controller.dart';
import 'ui_input_widgets.dart';
import 'ui_node_renderer.dart';
import 'ui_source_sheet.dart';
import 'ui_tool_action_bar.dart';

/// 单个生成式 UI 块的宿主渲染容器（严格对齐设计稿规范 01 / 04 / 07 / 08 与场景 ①–⑫）。
///
/// 职责边界：
/// - 输入：[GeneratedUiPart]、分支拓扑条目、持久化状态记录、附件与当前分支工具记录、宿主动作回调
/// - 输出：按三形态（Inline / Panel / Card）渲染可交互原生界面，并托管流式骨架、提交冻结、
///   跨轮次 v1→v2 单行折叠、版本迁移提示、数据来源条与异常降级卡
/// - 副作用：持有并释放 [UiBlockController] 生命周期
class UiBlockHost extends StatefulWidget {
  const UiBlockHost({
    required this.part,
    required this.conversationId,
    required this.messageId,
    this.branchScopeKey = '',
    this.topologyEntry,
    this.persistedRecord,
    this.previousVersionState,
    this.previousVersionUpdatedAt,
    this.attachments = const {},
    this.branchToolCalls = const {},
    this.isToolDataLoading = false,
    this.onPersistState,
    this.onLiveStateChanged,
    this.onSubmitEvent,
    this.onFollowup,
    this.onReferenceUi,
    this.onExecuteToolAction,
    this.onSendToolFeedback,
    this.onJumpToBlock,
    this.onViewToolCall,
    this.onRegenerate,
    super.key,
  });

  final GeneratedUiPart part;
  final String conversationId;
  final String messageId;
  final String branchScopeKey;
  final UiBlockTopologyEntry? topologyEntry;
  final GeneratedUiStateRecord? persistedRecord;
  final Map<String, Object?>? previousVersionState;
  final DateTime? previousVersionUpdatedAt;
  final Map<String, Attachment> attachments;
  final Map<String, ToolCallRecord> branchToolCalls;
  final bool isToolDataLoading;
  final Future<void> Function(GeneratedUiStateRecord record)? onPersistState;
  final void Function(GeneratedUiStateRecord record)? onLiveStateChanged;
  final void Function(UiEventPart event)? onSubmitEvent;
  final void Function(String prompt)? onFollowup;
  final void Function(String uiId)? onReferenceUi;
  final UiToolExecutionCallback? onExecuteToolAction;
  final void Function(UiEventPart event)? onSendToolFeedback;
  final void Function(String targetBlockId)? onJumpToBlock;
  final void Function(String toolCallId)? onViewToolCall;
  final VoidCallback? onRegenerate;

  @override
  State<UiBlockHost> createState() => _UiBlockHostState();
}

class _UiBlockHostState extends State<UiBlockHost> {
  late UiBlockController _controller;
  final _moreMenuCtrl = MenuController();
  bool _snapshotExpanded = false;

  UiDocument _parseCurrentDoc() {
    if (widget.topologyEntry != null &&
        widget.topologyEntry!.part.rawSource == widget.part.rawSource &&
        widget.topologyEntry!.part.status == widget.part.status) {
      return widget.topologyEntry!.doc;
    }
    final isStreaming = widget.part.status == GeneratedUiStatus.streaming;
    return UiValidator().validate(
      UiParser.parseDocument(
        widget.part.rawSource,
        allowIncomplete: isStreaming,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    final doc = _parseCurrentDoc();
    _controller = UiBlockController(
      doc: doc,
      conversationId: widget.conversationId,
      messageId: widget.messageId,
      branchScopeKey: widget.branchScopeKey,
      blockId: widget.part.blockId,
      initialRecord: widget.persistedRecord,
      replacesDoc: widget.topologyEntry?.replacesDoc,
      replacesBlockId: widget.topologyEntry?.replacesBlockId,
      replacesState: widget.previousVersionState,
      replacesUpdatedAt: widget.previousVersionUpdatedAt,
      branchToolCalls: widget.branchToolCalls,
      isToolDataLoading: widget.isToolDataLoading,
      onPersist: widget.onPersistState,
      onLiveStateChanged: widget.onLiveStateChanged,
    );
    _controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant UiBlockHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.part.blockId != widget.part.blockId ||
        oldWidget.conversationId != widget.conversationId ||
        oldWidget.branchScopeKey != widget.branchScopeKey) {
      _controller.removeListener(_onControllerChanged);
      _controller.dispose();
      final doc = _parseCurrentDoc();
      _controller = UiBlockController(
        doc: doc,
        conversationId: widget.conversationId,
        messageId: widget.messageId,
        branchScopeKey: widget.branchScopeKey,
        blockId: widget.part.blockId,
        initialRecord: widget.persistedRecord,
        replacesDoc: widget.topologyEntry?.replacesDoc,
        replacesBlockId: widget.topologyEntry?.replacesBlockId,
        replacesState: widget.previousVersionState,
        replacesUpdatedAt: widget.previousVersionUpdatedAt,
        branchToolCalls: widget.branchToolCalls,
        isToolDataLoading: widget.isToolDataLoading,
        onPersist: widget.onPersistState,
        onLiveStateChanged: widget.onLiveStateChanged,
      );
      _controller.addListener(_onControllerChanged);
      return;
    }

    if (oldWidget.part.rawSource != widget.part.rawSource ||
        oldWidget.part.status != widget.part.status) {
      _controller.updateDocument(
        _parseCurrentDoc(),
        branchToolCalls: widget.branchToolCalls,
        isToolDataLoading: widget.isToolDataLoading,
      );
    } else if (!identical(oldWidget.branchToolCalls, widget.branchToolCalls) ||
        oldWidget.isToolDataLoading != widget.isToolDataLoading) {
      _controller.syncBranchToolCalls(
        widget.branchToolCalls,
        isLoading: widget.isToolDataLoading,
      );
    }
    if (widget.persistedRecord != null &&
        widget.persistedRecord != oldWidget.persistedRecord) {
      _controller.syncExternalRecord(widget.persistedRecord!);
    }
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = _controller.doc;
    final status = widget.part.status;
    final isStreaming = status == GeneratedUiStatus.streaming;
    final versions = widget.topologyEntry?.versionChain ?? const [];

    final reduced = AppMotion.reduce(context);
    final allNodesFailed = !isStreaming && _allTopLevelNodesFailed(doc);
    late final Widget content;
    // 1. 生成中途取消或失败：优先展示已提取的正文，否则克制单行兜底
    if (status == GeneratedUiStatus.cancelled ||
        status == GeneratedUiStatus.incomplete) {
      content = _buildIncompleteTrace(context, doc, status, versions);
    } else if (!isStreaming &&
        (doc.hasFatalError ||
            allNodesFailed ||
            status == GeneratedUiStatus.invalid ||
            status == GeneratedUiStatus.unsupportedVersion)) {
      // 2. 致命错误、版本不兼容或全部组件均失败：三级柔和降级链
      content = _buildFatalFallbackCard(context, doc, versions);
    } else if (!isStreaming &&
        widget.topologyEntry?.supersededByRevision != null) {
      // 3. 跨轮次已被新版取代（v1 -> v2）：440ms 柔和折成单行摘要，可展开只读快照
      content = _buildSupersededShell(
        context,
        doc,
        widget.topologyEntry!.supersededByRevision!,
        versions,
      );
    } else {
      // 4. 正常三形态渲染（Inline / Panel / Card）
      content = switch (doc.form) {
        UiForm.inline => _buildInline(context, doc, isStreaming),
        UiForm.panel => _buildPanel(context, doc, isStreaming),
        UiForm.card => _buildCard(context, doc, isStreaming, versions),
      };
    }

    if (reduced) return content;
    return AnimatedSize(
      duration: AppMotion.uiSupersede,
      curve: AppMotion.rollingCurve,
      alignment: Alignment.topCenter,
      child: content,
    );
  }

  Widget _buildInline(BuildContext context, UiDocument doc, bool isStreaming) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: _buildBodyNodes(doc, isStreaming: isStreaming, readOnly: false),
    );
  }

  Widget _buildPanel(BuildContext context, UiDocument doc, bool isStreaming) {
    final qy = context.qy;
    final title = doc.title?.trim() ?? '';
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                ),
                if (isStreaming)
                  QiaoyueShimmerText(
                    '构建中',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.accent,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          _buildDataProvenanceBar(context),
          _buildBodyNodes(doc, isStreaming: isStreaming, readOnly: false),
          _buildToolActionBars(context),
        ],
      ),
    );
  }

  Widget _buildCard(
    BuildContext context,
    UiDocument doc,
    bool isStreaming,
    List<UiVersionEntry> versions, {
    bool readOnly = false,
  }) {
    final qy = context.qy;
    final title = doc.title?.trim() ?? '';
    final adjusted = _controller.adjustedCount;
    final migSummary = _controller.migrationSummary;
    final migText = migSummary?.shortLabel(
      modifiedAfterMigration: _controller.modifiedAfterMigration,
    );
    final hasHeader =
        title.isNotEmpty ||
        isStreaming ||
        doc.revision > 1 ||
        adjusted > 0 ||
        !readOnly;

    final reduced = AppMotion.reduce(context);
    final bodyWidget = AnimatedSwitcher(
      duration: reduced ? Duration.zero : AppMotion.uiSubmitFreeze,
      switchInCurve: AppMotion.criticalCurve,
      switchOutCurve: AppMotion.criticalReverseCurve,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SizeTransition(
          sizeFactor: anim,
          alignment: Alignment.topCenter,
          child: child,
        ),
      ),
      child: _controller.submitted
          ? _buildSubmittedReceipt(context, key: const ValueKey('submitted'))
          : Column(
              key: const ValueKey('interactive'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildDataProvenanceBar(context),
                _buildBodyNodes(
                  doc,
                  isStreaming: isStreaming,
                  readOnly: readOnly,
                ),
                _buildToolActionBars(context),
              ],
            ),
    );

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
          if (hasHeader) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            if (title.isNotEmpty)
                              Flexible(
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: QiaoyueTypography.serif(
                                    fontSize: 16,
                                    height: 22,
                                    color: qy.ink,
                                  ),
                                ),
                              ),
                            if (doc.revision > 1) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: qy.tag,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  'v${doc.revision}',
                                  style: QiaoyueTypography.mono(
                                    fontSize: 10,
                                    height: 14,
                                    fontWeight: FontWeight.w600,
                                    color: qy.ink2,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (isStreaming)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: QiaoyueShimmerText(
                              '构建中 · ${doc.nodeCount} 项',
                              style: QiaoyueTypography.mono(
                                fontSize: 11,
                                height: 15,
                                color: qy.accent,
                              ),
                            ),
                          )
                        else if (_controller.submitted)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              '已提交',
                              style: QiaoyueTypography.mono(
                                fontSize: 11,
                                height: 15,
                                color: qy.ready,
                              ),
                            ),
                          )
                        else if (migText != null && migText.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              migText,
                              style: QiaoyueTypography.mono(
                                fontSize: 11,
                                height: 15,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (!isStreaming &&
                      !readOnly &&
                      !_controller.submitted &&
                      adjusted > 0)
                    Tooltip(
                      message: '重置',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: _controller.resetToInitial,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '已调 $adjusted 项',
                                style: QiaoyueTypography.mono(
                                  fontSize: 11,
                                  height: 15,
                                  color: qy.ink2,
                                ),
                              ),
                              const SizedBox(width: 4),
                              QiaoyueIcon(
                                QiaoyueIcons.resetView,
                                size: 13,
                                color: qy.ink2,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (!isStreaming)
                    _buildMoreMenu(context, doc, versions, readOnly),
                ],
              ),
            ),
            const QiaoyueDashedDivider(),
          ],
          Padding(padding: const EdgeInsets.all(14), child: bodyWidget),
        ],
      ),
    );
  }

  Widget _buildMoreMenu(
    BuildContext context,
    UiDocument doc,
    List<UiVersionEntry> versions,
    bool readOnly,
  ) {
    final qy = context.qy;
    return AppMenuAnchor(
      controller: _moreMenuCtrl,
      menuChildren: [
        if (!readOnly &&
            !_controller.submitted &&
            _controller.adjustedCount > 0)
          MenuItemButton(
            leadingIcon: QiaoyueIcon(
              QiaoyueIcons.resetView,
              size: 15,
              color: qy.ink2,
            ),
            onPressed: () {
              _moreMenuCtrl.close();
              _controller.resetToInitial();
            },
            child: const Text('重置默认值'),
          ),
        if (!readOnly &&
            !_controller.submitted &&
            widget.onReferenceUi != null &&
            doc.states.any((s) => s.isPerceivable))
          MenuItemButton(
            leadingIcon: QiaoyueIcon(
              QiaoyueIcons.widget,
              size: 15,
              color: qy.ink2,
            ),
            onPressed: () {
              _moreMenuCtrl.close();
              widget.onReferenceUi!(doc.id);
            },
            child: const Text('引用此界面'),
          ),
        MenuItemButton(
          leadingIcon: QiaoyueIcon(QiaoyueIcons.code, size: 15, color: qy.ink2),
          onPressed: () {
            _moreMenuCtrl.close();
            showUiSourceSheet(
              context,
              doc: doc,
              diagnostics: _controller.allDiagnostics,
              versions: versions,
            );
          },
          child: const Text('查看描述'),
        ),
        if (versions.length > 1)
          MenuItemButton(
            leadingIcon: QiaoyueIcon(
              QiaoyueIcons.history,
              size: 15,
              color: qy.ink2,
            ),
            onPressed: () {
              _moreMenuCtrl.close();
              showUiSourceSheet(
                context,
                doc: doc,
                diagnostics: _controller.allDiagnostics,
                versions: versions,
                initialTab: 'versions',
              );
            },
            child: Text('版本记录 (${versions.length})'),
          ),
      ],
      builder: (context, menuCtrl, _) => IconButton(
        tooltip: '更多操作',
        visualDensity: VisualDensity.compact,
        icon: QiaoyueIcon(QiaoyueIcons.more, size: 16, color: qy.ink2),
        onPressed: () => menuCtrl.isOpen ? menuCtrl.close() : menuCtrl.open(),
      ),
    );
  }

  Widget _buildBodyNodes(
    UiDocument doc, {
    required bool isStreaming,
    required bool readOnly,
  }) {
    final callbacks = UiActionCallbacks(
      onSubmit: readOnly ? null : _handleSubmit,
      onFollowup: readOnly ? null : _handleFollowup,
      onToolCall: readOnly ? null : _handleToolCall,
      onRefreshData: readOnly
          ? null
          : () => _controller.refreshDataSources(widget.branchToolCalls),
      onViewTool: widget.onViewToolCall,
    );

    final visible = UiNodeRenderer.expandChildren(doc.children, _controller);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          UiNodeRenderer(
            key: ValueKey(visible[i].key),
            node: visible[i],
            controller: _controller,
            actions: callbacks,
            attachments: widget.attachments,
            isStreaming: isStreaming,
            readOnly: readOnly,
            animateWeave: isStreaming && visible[i].isClosed,
          ),
        ],
      ],
    );
  }

  Widget _buildSubmittedReceipt(BuildContext context, {Key? key}) {
    final qy = context.qy;
    final fields = _controller.buildSubmittedFields();
    return Column(
      key: key,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (fields.isEmpty)
          Text(
            '已提交表单',
            style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
          )
        else
          for (var i = 0; i < fields.length; i++) ...[
            if (i > 0) const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: Text(
                      fields[i].label,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 3,
                    child: Text(
                      fields[i].value,
                      textAlign: TextAlign.end,
                      style: QiaoyueTypography.mono(
                        fontSize: 13,
                        height: 18,
                        color: qy.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
      ],
    );
  }

  Widget _buildDataProvenanceBar(BuildContext context) {
    final snapshots = _controller.dataSnapshots;
    if (snapshots.isEmpty) return const SizedBox.shrink();
    final qy = context.qy;
    final now = DateTime.now();

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final snap in snapshots.values)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: snap.error != null ? qy.errBg : qy.code,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: snap.error != null ? qy.errBorder : qy.line,
                ),
              ),
              child: Row(
                children: [
                  QiaoyueIcon(
                    snap.error != null
                        ? QiaoyueIcons.warning
                        : QiaoyueIcons.database,
                    size: 13,
                    color: snap.error != null ? qy.err : qy.ink2,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      snap.loading
                          ? '正在读取 ${snap.sourceLabel}…'
                          : (snap.error != null
                                ? '${snap.sourceLabel} · ${snap.error}'
                                : '来自 ${snap.sourceLabel} · ${snap.recordCount} 条${snap.truncated ? ' · 已截断' : ''}${snap.isStale(now) ? ' · ${snap.staleLabel(now)}' : ''}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11,
                        height: 16,
                        color: snap.error != null ? qy.err : qy.ink2,
                      ),
                    ),
                  ),
                  if (!snap.loading &&
                      snap.error == null &&
                      snap.sourceId.isNotEmpty &&
                      widget.onViewToolCall != null)
                    GestureDetector(
                      onTap: () => widget.onViewToolCall!(snap.sourceId),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Text(
                          '来源',
                          style: TextStyle(
                            fontSize: 11,
                            height: 16 / 11,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolActionBars(BuildContext context) {
    final actions = _controller.actionStates.values
        .where((a) => a.phase != UiToolActionPhase.idle)
        .toList();
    if (actions.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final act in actions)
          UiToolActionStatusBar(
            state: act,
            onCancel: () => _controller.cancelToolAction(act.actionId),
            onRetry:
                widget.onExecuteToolAction != null &&
                    _controller.canRetryToolAction(act.actionId)
                ? () => _controller.retryToolAction(
                    actionId: act.actionId,
                    executor: widget.onExecuteToolAction!,
                  )
                : null,
            onSendToAssistant: () => _handleSendToolFeedback(act),
          ),
      ],
    );
  }

  Widget _buildSupersededShell(
    BuildContext context,
    UiDocument doc,
    int newerRev,
    List<UiVersionEntry> versions,
  ) {
    final qy = context.qy;
    final title = doc.title?.trim().isNotEmpty == true
        ? doc.title!.trim()
        : doc.id;
    final newerBlockId = widget.topologyEntry?.supersededByBlockId;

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
          InkWell(
            onTap: () => setState(() => _snapshotExpanded = !_snapshotExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  AppExpansionArrow(
                    expanded: _snapshotExpanded,
                    color: qy.ink2,
                    size: 14,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$title · v${doc.revision} · 已更新到 v$newerRev',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                  if (newerBlockId != null && widget.onJumpToBlock != null)
                    GestureDetector(
                      onTap: () => widget.onJumpToBlock!(newerBlockId),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Text(
                          '查看新版',
                          style: TextStyle(
                            fontSize: 12,
                            height: 17 / 12,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          AppExpansionBody(
            expanded: _snapshotExpanded,
            builder: (context) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const QiaoyueDashedDivider(),
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Opacity(
                    opacity: 0.78,
                    child: _buildBodyNodes(
                      doc,
                      isStreaming: false,
                      readOnly: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static bool _allTopLevelNodesFailed(UiDocument doc) {
    if (doc.children.isEmpty) return false;
    var effectiveCount = 0;
    var failedCount = 0;
    for (final child in doc.children) {
      if (child.type == 'Else') continue;
      effectiveCount++;
      if (child.nodeError != null) {
        failedCount++;
      } else if (child.children.isNotEmpty &&
          child.children.every((c) => c.nodeError != null)) {
        failedCount++;
      }
    }
    return effectiveCount > 0 && failedCount == effectiveCount;
  }

  Widget _buildFatalFallbackCard(
    BuildContext context,
    UiDocument doc,
    List<UiVersionEntry> versions,
  ) {
    final extracted = UiFallbackSynthesizer.extractReadableMarkdown(doc);
    if (extracted.trim().isNotEmpty) {
      return _buildReadableFallbackCard(
        context,
        doc: doc,
        markdown: extracted,
        footerHint: doc.unsupportedVersion ? '此界面版本高于当前支持' : '内容未完整渲染',
        versions: versions,
      );
    }
    return _buildMinimalUnavailableBar(
      context,
      doc: doc,
      label: doc.unsupportedVersion ? '此界面版本高于当前应用支持' : '该交互内容未能完整生成',
      versions: versions,
    );
  }

  Widget _buildIncompleteTrace(
    BuildContext context,
    UiDocument doc,
    GeneratedUiStatus status,
    List<UiVersionEntry> versions,
  ) {
    final extracted = UiFallbackSynthesizer.extractReadableMarkdown(doc);
    if (extracted.trim().isNotEmpty) {
      return _buildReadableFallbackCard(
        context,
        doc: doc,
        markdown: extracted,
        footerHint: status == GeneratedUiStatus.cancelled
            ? '界面构建已停止'
            : '内容未完整渲染',
        versions: versions,
      );
    }
    return _buildMinimalUnavailableBar(
      context,
      doc: doc,
      label: status == GeneratedUiStatus.cancelled
          ? '该交互内容生成已停止'
          : '该交互内容未能完整生成',
      versions: versions,
    );
  }

  Widget _buildReadableFallbackCard(
    BuildContext context, {
    required UiDocument doc,
    required String markdown,
    required String footerHint,
    required List<UiVersionEntry> versions,
  }) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ChatMarkdown(text: markdown, textColor: qy.ink),
          const SizedBox(height: 10),
          const QiaoyueDashedDivider(),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  footerHint,
                  style: TextStyle(
                    fontSize: 11,
                    height: 16 / 11,
                    color: qy.ink2,
                  ),
                ),
              ),
              if (widget.onRegenerate != null) ...[
                GestureDetector(
                  onTap: widget.onRegenerate,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      '重新生成',
                      style: TextStyle(
                        fontSize: 11,
                        height: 16 / 11,
                        fontWeight: FontWeight.w600,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              GestureDetector(
                onTap: () => showUiSourceSheet(
                  context,
                  doc: doc,
                  diagnostics: _controller.allDiagnostics,
                  versions: versions,
                  initialTab: 'diagnostics',
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    '查看描述',
                    style: TextStyle(
                      fontSize: 11,
                      height: 16 / 11,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMinimalUnavailableBar(
    BuildContext context, {
    required UiDocument doc,
    required String label,
    required List<UiVersionEntry> versions,
  }) {
    final qy = context.qy;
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
              label,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ),
          if (widget.onRegenerate != null) ...[
            GestureDetector(
              onTap: widget.onRegenerate,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
            ),
            const SizedBox(width: 6),
          ],
          GestureDetector(
            onTap: () => showUiSourceSheet(
              context,
              doc: doc,
              diagnostics: _controller.allDiagnostics,
              versions: versions,
              initialTab: 'diagnostics',
            ),
            child: Text(
              '查看原始描述',
              style: TextStyle(
                fontSize: 12,
                height: 17 / 12,
                fontWeight: FontWeight.w600,
                color: qy.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _handleFollowup(String prompt) {
    final live = _controller.flushPendingPersist();
    widget.onLiveStateChanged?.call(live);
    widget.onFollowup?.call(prompt);
  }

  void _handleSubmit() {
    if (!_controller.validateForSubmit()) return;
    final fields = _controller.markSubmitted();
    final doc = _controller.doc;
    final title = doc.title?.trim().isNotEmpty == true
        ? doc.title!.trim()
        : doc.id;
    widget.onSubmitEvent?.call(
      UiEventPart(
        kind: UiEventKind.submit,
        uiId: doc.id,
        blockId: widget.part.blockId,
        title: title,
        revision: doc.revision,
        fields: fields,
        summary: fields.map((f) => '${f.label}: ${f.value}').join('；'),
      ),
    );
  }

  void _handleToolCall(
    String actionId,
    String toolName,
    Map<String, Object?> arguments,
  ) {
    final executor = widget.onExecuteToolAction;
    if (executor == null) return;
    _controller.triggerToolAction(
      actionId: actionId,
      toolName: toolName,
      arguments: arguments,
      executor: executor,
    );
  }

  void _handleSendToolFeedback(UiToolActionState action) {
    final doc = _controller.doc;
    final title = doc.title?.trim().isNotEmpty == true
        ? doc.title!.trim()
        : doc.id;
    final summary = [
      if (action.summary.isNotEmpty) action.summary,
      if (action.resultText != null && action.resultText!.trim().isNotEmpty)
        action.resultText!.trim(),
      if (action.errorMessage != null && action.errorMessage!.trim().isNotEmpty)
        action.errorMessage!.trim(),
    ].join('\n');

    _controller.markToolActionContinued(action.actionId);
    widget.onSendToolFeedback?.call(
      UiEventPart(
        kind: UiEventKind.toolFeedback,
        uiId: doc.id,
        blockId: widget.part.blockId,
        actionId: action.actionId,
        title: title,
        revision: doc.revision,
        summary: summary.isEmpty ? '${action.toolName} 执行完成' : summary,
      ),
    );
  }
}
