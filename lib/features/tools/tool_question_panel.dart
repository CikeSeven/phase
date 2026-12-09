import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../chat/choreography_primitives.dart';
import '../chat/tool_confirmation_host.dart';
import 'ask_question_models.dart';
import 'ask_question_presentation.dart';

/// `ask_question` 巧月专属面板：统一覆盖活跃作答、完成回看、待确认预览与失败诊断四态。
///
/// 输入：工具调用记录 [record]、可选的运行中提问请求 [activeRequest] 与提交回调 [onSubmit]。
/// 输出：巧月视觉规范下的结构化交互表单或只读回看面板。
/// 副作用：活跃作答态使用 [PageStorage] 暂存草稿（滚出列表或切会话不丢），并向 [ToolConfirmationHost]
/// 登记当前卡片视口可见性。
class ToolQuestionPanel extends StatefulWidget {
  const ToolQuestionPanel({
    super.key,
    required this.record,
    this.activeRequest,
    this.onSubmit,
    this.onCopy,
    this.readOnlyPreview = false,
    this.reportVisibility = true,
  });

  final ToolCallRecord record;
  final AskQuestionRequest? activeRequest;
  final bool Function(AskQuestionResponse response)? onSubmit;
  final void Function(String text, String label)? onCopy;

  /// 设为 true 时仅以只读预览形态展示问题清单（用于待确认底板等场景）。
  final bool readOnlyPreview;

  /// 是否向 [ToolConfirmationHost] 登记当前卡片可见性（底板内复用时设为 false）。
  final bool reportVisibility;

  @override
  State<ToolQuestionPanel> createState() => _ToolQuestionPanelState();
}

class _ToolQuestionPanelState extends State<ToolQuestionPanel> {
  late List<AskQuestionItem> _questions;
  late List<Set<int>> _selected;
  late List<bool> _skipped;
  late List<bool> _customOpen;
  late List<TextEditingController> _controllers;
  bool _submitted = false;
  void Function(String? toolCallId)? _reportVisibleQuestion;

  bool get _isInteractive =>
      !widget.readOnlyPreview &&
      widget.record.status == ToolCallStatus.executing &&
      widget.activeRequest != null &&
      widget.onSubmit != null;

  String get _draftKey => 'ask-question-${widget.record.id}';

  @override
  void initState() {
    super.initState();
    _initFields();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _restoreDraftIfNeeded();
    if (widget.reportVisibility) {
      _reportVisibleQuestion = ToolConfirmationHost.inlineQuestionReporterOf(
        context,
        this,
      );
      _syncVisibility();
    }
  }

  @override
  void didUpdateWidget(covariant ToolQuestionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.id != widget.record.id) {
      _disposeControllers();
      _submitted = false;
      _initFields();
      _restoreDraftIfNeeded();
    } else if (!_isInteractive && _submitted) {
      _submitted = false;
    }
    if (widget.reportVisibility) {
      _syncVisibility();
    }
  }

  @override
  void dispose() {
    _reportVisibleQuestion?.call(null);
    _disposeControllers();
    super.dispose();
  }

  void _initFields() {
    _questions =
        widget.activeRequest?.questions ??
        normalizeAskQuestions(widget.record.arguments);
    _selected = [for (final _ in _questions) <int>{}];
    _skipped = [for (final _ in _questions) false];
    _customOpen = [for (final q in _questions) q.options.isEmpty];
    _controllers = [for (final _ in _questions) TextEditingController()];
  }

  void _disposeControllers() {
    for (final controller in _controllers) {
      controller.dispose();
    }
  }

  void _restoreDraftIfNeeded() {
    if (!_isInteractive || _questions.isEmpty) return;
    final storage = PageStorage.maybeOf(context);
    final raw = storage?.readState(context, identifier: _draftKey);
    if (raw is! _QuestionDraft || raw.length != _questions.length) return;
    for (var i = 0; i < _questions.length; i++) {
      _selected[i]
        ..clear()
        ..addAll(raw.selected[i]);
      _skipped[i] = raw.skipped[i];
      _customOpen[i] = raw.customOpen[i];
      if (_controllers[i].text != raw.texts[i]) {
        _controllers[i].text = raw.texts[i];
      }
    }
  }

  void _saveDraft() {
    final storage = PageStorage.maybeOf(context);
    storage?.writeState(
      context,
      _QuestionDraft(
        selected: [
          for (final s in _selected) {...s},
        ],
        skipped: [..._skipped],
        customOpen: [..._customOpen],
        texts: [for (final c in _controllers) c.text],
      ),
      identifier: _draftKey,
    );
  }

  void _clearDraft() {
    PageStorage.maybeOf(context)
        ?.writeState(context, null, identifier: _draftKey);
  }

  void _syncVisibility() {
    _reportVisibleQuestion?.call(_isInteractive ? widget.record.id : null);
  }

  bool get _canSubmit {
    if (_questions.isEmpty || _submitted) return false;
    for (var i = 0; i < _questions.length; i++) {
      if (_skipped[i]) continue;
      final hasPicked = _selected[i].isNotEmpty;
      final hasText = _controllers[i].text.trim().isNotEmpty;
      if (!hasPicked && !hasText) return false;
    }
    return true;
  }

  void _toggleOption(int questionIndex, int optionIndex) {
    if (_submitted) return;
    final question = _questions[questionIndex];
    setState(() {
      _skipped[questionIndex] = false;
      final picked = _selected[questionIndex];
      if (question.multiSelect) {
        if (!picked.remove(optionIndex)) {
          picked.add(optionIndex);
        }
      } else {
        picked
          ..clear()
          ..add(optionIndex);
        // 单选题点击预设选项时收起并清空自填，避免预设选项与自定义文本互相冲突。
        if (question.options.isNotEmpty) {
          _controllers[questionIndex].clear();
          _customOpen[questionIndex] = false;
        }
      }
    });
    _saveDraft();
  }

  void _toggleCustom(int questionIndex) {
    if (_submitted) return;
    setState(() {
      final nextOpen = !_customOpen[questionIndex];
      _customOpen[questionIndex] = nextOpen;
      if (nextOpen) {
        _skipped[questionIndex] = false;
      } else {
        _controllers[questionIndex].clear();
      }
    });
    _saveDraft();
  }

  void _onCustomTextChanged(int questionIndex, String value) {
    if (_submitted) return;
    final question = _questions[questionIndex];
    setState(() {
      if (value.trim().isNotEmpty) {
        _skipped[questionIndex] = false;
        if (!question.multiSelect && question.options.isNotEmpty) {
          _selected[questionIndex].clear();
        }
      }
    });
    _saveDraft();
  }

  void _toggleSkip(int questionIndex) {
    if (_submitted) return;
    setState(() {
      final next = !_skipped[questionIndex];
      _skipped[questionIndex] = next;
      if (next) {
        _selected[questionIndex].clear();
        _controllers[questionIndex].clear();
        if (_questions[questionIndex].options.isNotEmpty) {
          _customOpen[questionIndex] = false;
        }
      }
    });
    _saveDraft();
  }

  void _submitAnswers() {
    if (!_canSubmit || widget.onSubmit == null) return;
    final answers = <AskQuestionAnswer>[];
    for (var i = 0; i < _questions.length; i++) {
      final q = _questions[i];
      if (_skipped[i]) {
        answers.add(
          AskQuestionAnswer(id: q.id, question: q.question, skipped: true),
        );
        continue;
      }
      final selectedLabels = [
        for (var j = 0; j < q.options.length; j++)
          if (_selected[i].contains(j)) q.options[j].label,
      ];
      final custom = _controllers[i].text.trim();
      answers.add(
        AskQuestionAnswer(
          id: q.id,
          question: q.question,
          selected: selectedLabels,
          custom: custom.isEmpty ? null : custom,
        ),
      );
    }
    if (widget.onSubmit!(AskQuestionResponse.answered(answers))) {
      _clearDraft();
      setState(() => _submitted = true);
    }
  }

  void _dismiss() {
    if (_submitted || widget.onSubmit == null) return;
    if (widget.onSubmit!(const AskQuestionResponse.dismissed())) {
      _clearDraft();
      setState(() => _submitted = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    if (widget.readOnlyPreview ||
        record.status == ToolCallStatus.awaitingConfirmation) {
      return _buildPreviewPanel(context);
    }
    if (record.status == ToolCallStatus.failed) {
      return _buildFailurePanel(context);
    }
    if (record.status == ToolCallStatus.cancelled ||
        record.status == ToolCallStatus.rejected) {
      return _buildTerminatedPanel(context);
    }
    if (_isInteractive) {
      return _buildInteractiveForm(context);
    }
    if (record.status == ToolCallStatus.succeeded) {
      return _buildAnsweredPanel(context);
    }
    // executing 但本地尚未拿到活跃请求（如重启恢复前瞬间），展示只读问题清单。
    return _buildPreviewPanel(context);
  }

  Widget _buildInteractiveForm(BuildContext context) {
    final qy = context.qy;
    final multiQuestion = _questions.length > 1;
    final dismissButton = OutlinedButton(
      key: ValueKey('ask-question-dismiss-${widget.record.id}'),
      onPressed: _submitted ? null : _dismiss,
      style: AppControlStyle.secondaryOutlined(context, compact: true).copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 16),
        ),
      ),
      child: const Text('不回答'),
    );
    final submitButton = FilledButton(
      key: ValueKey('ask-question-submit-${widget.record.id}'),
      onPressed: _canSubmit ? _submitAnswers : null,
      style: AppControlStyle.madderConfirm(context, compact: true).copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 16),
        ),
      ),
      child: const Text('提交回答'),
    );

    return Column(
      key: ValueKey('ask-question-form-${widget.record.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < _questions.length; i++) ...[
          if (i > 0)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: QiaoyueDashedDivider(),
            ),
          _InteractiveQuestionBlock(
            recordId: widget.record.id,
            index: i,
            showIndex: multiQuestion,
            question: _questions[i],
            selected: _selected[i],
            skipped: _skipped[i],
            customOpen: _customOpen[i],
            controller: _controllers[i],
            enabled: !_submitted,
            allowSingleSkip: multiQuestion,
            onToggleOption: (optionIndex) => _toggleOption(i, optionIndex),
            onToggleCustom: () => _toggleCustom(i),
            onTextChanged: (value) => _onCustomTextChanged(i, value),
            onToggleSkip: () => _toggleSkip(i),
          ),
        ],
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            if (constraints.maxWidth >= 220 * scale) {
              return Row(
                children: [
                  const Spacer(),
                  dismissButton,
                  const SizedBox(width: AppSpacing.s),
                  submitButton,
                ],
              );
            }
            return Wrap(
              spacing: AppSpacing.s,
              runSpacing: AppSpacing.s,
              alignment: WrapAlignment.end,
              children: [dismissButton, submitButton],
            );
          },
        ),
        if (_questions.isEmpty)
          Text('没有可展示的问题内容', style: TextStyle(fontSize: 13, color: qy.ink2)),
      ],
    );
  }

  Widget _buildAnsweredPanel(BuildContext context) {
    final qy = context.qy;
    final response = AskQuestionResponse.tryParseResultJson(
      widget.record.result,
    );
    final copyText = formatAskQuestionOutputText(
      widget.record,
      parsedResponse: response,
    );

    return Container(
      key: ValueKey('ask-question-answered-${widget.record.id}'),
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
            padding: const EdgeInsets.fromLTRB(10, 2, 4, 2),
            constraints: const BoxConstraints(minHeight: 36),
            child: Row(
              children: [
                Icon(
                  LucideIcons.messageCircleQuestionMark,
                  size: 14,
                  color: qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    response?.isDismissed == true ? '提问记录' : '提问与回答',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                if (response != null)
                  QiaoyueStatusPill(
                    label: response.isDismissed
                        ? '未回答'
                        : '${response.answers.length} 题',
                    tone: QiaoyuePillTone.neutral,
                    showDot: false,
                  ),
                if (copyText.isNotEmpty && widget.onCopy != null)
                  IconButton(
                    tooltip: '复制回答',
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: Icon(LucideIcons.copy, size: 14, color: qy.ink2),
                    onPressed: () => widget.onCopy!(copyText, '复制回答'),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: response == null
                  ? Text(
                      copyText.isEmpty ? '已回答' : copyText,
                      style: TextStyle(
                        fontSize: 13,
                        height: 19 / 13,
                        color: qy.ink,
                      ),
                    )
                  : response.isDismissed
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '已选择不回答',
                          style: TextStyle(
                            fontSize: 13,
                            height: 19 / 13,
                            color: qy.ink2,
                          ),
                        ),
                        if (_questions.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          for (var i = 0; i < _questions.length; i++) ...[
                            if (i > 0)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 6),
                                child: QiaoyueDashedDivider(),
                              ),
                            Text(
                              _questions.length > 1
                                  ? '${i + 1}. ${_questions[i].question}'
                                  : _questions[i].question,
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 18 / 12.5,
                                color: qy.ink2,
                              ),
                            ),
                          ],
                        ],
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < response.answers.length; i++) ...[
                          if (i > 0)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: QiaoyueDashedDivider(),
                            ),
                          _AnsweredQuestionRow(
                            index: response.answers.length > 1 ? i + 1 : null,
                            answer: response.answers[i],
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

  Widget _buildPreviewPanel(BuildContext context) {
    final qy = context.qy;
    final copyText = formatAskQuestionPromptText(_questions);
    return Container(
      key: ValueKey('ask-question-preview-${widget.record.id}'),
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
            padding: const EdgeInsets.fromLTRB(10, 2, 6, 2),
            constraints: const BoxConstraints(minHeight: 36),
            child: Row(
              children: [
                Icon(
                  LucideIcons.messageCircleQuestionMark,
                  size: 14,
                  color: qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    widget.record.status == ToolCallStatus.awaitingConfirmation
                        ? '将向你提问'
                        : '提问内容',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                if (_questions.isNotEmpty)
                  QiaoyueStatusPill(
                    label: '${_questions.length} 题',
                    tone: QiaoyuePillTone.neutral,
                    showDot: false,
                  ),
                if (copyText.isNotEmpty && widget.onCopy != null)
                  IconButton(
                    tooltip: '复制问题',
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: Icon(LucideIcons.copy, size: 14, color: qy.ink2),
                    onPressed: () => widget.onCopy!(copyText, '复制问题'),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _questions.length; i++) ...[
                    if (i > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: QiaoyueDashedDivider(),
                      ),
                    _ReadOnlyQuestionPreviewItem(
                      index: _questions.length > 1 ? i + 1 : null,
                      question: _questions[i],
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

  Widget _buildFailurePanel(BuildContext context) {
    final qy = context.qy;
    final message = widget.record.result?.trim();
    final reason = (message != null && message.isNotEmpty) ? message : '提问未能完成';
    return Column(
      key: ValueKey('ask-question-failed-${widget.record.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: qy.errBg,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.errBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  reason,
                  key: ValueKey('tool-result-${widget.record.id}'),
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.err,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_questions.isNotEmpty) ...[
          const SizedBox(height: 8),
          _buildPreviewPanel(context),
        ],
      ],
    );
  }

  Widget _buildTerminatedPanel(BuildContext context) {
    final qy = context.qy;
    final text = widget.record.status == ToolCallStatus.rejected
        ? (widget.record.decision == ToolDecision.expired
              ? '确认已过期，未展示提问'
              : '已拒绝提问')
        : '已取消提问';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          text,
          style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
        ),
        if (_questions.isNotEmpty) ...[
          const SizedBox(height: 8),
          _buildPreviewPanel(context),
        ],
      ],
    );
  }
}

/// 供非聊天页或问题卡片滚出视口时使用的底板视图，复用 [ToolQuestionPanel] 交互表单。
class ToolQuestionSheet extends StatelessWidget {
  const ToolQuestionSheet({
    super.key,
    required this.request,
    required this.onSubmit,
  });

  final AskQuestionRequest request;
  final bool Function(AskQuestionResponse response) onSubmit;

  @override
  Widget build(BuildContext context) {
    final count = request.questions.length;
    final syntheticRecord = ToolCallRecord(
      id: request.toolCallId,
      runId: request.runId,
      assistantMessageId: '',
      toolName: 'ask_question',
      arguments: {
        'questions': [for (final q in request.questions) q.toJson()],
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: ToolCallStatus.executing,
      createdAt: DateTime.now(),
    );
    return AppSheet(
      title: count > 1 ? '需要你回答 $count 个问题' : '需要你回答',
      showClose: true,
      fitContent: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.s),
        child: ToolQuestionPanel(
          record: syntheticRecord,
          activeRequest: request,
          reportVisibility: false,
          onSubmit: (response) {
            final accepted = onSubmit(response);
            if (accepted && context.mounted) {
              Navigator.of(context).pop(response);
            }
            return accepted;
          },
        ),
      ),
    );
  }
}

class _InteractiveQuestionBlock extends StatelessWidget {
  const _InteractiveQuestionBlock({
    required this.recordId,
    required this.index,
    required this.showIndex,
    required this.question,
    required this.selected,
    required this.skipped,
    required this.customOpen,
    required this.controller,
    required this.enabled,
    required this.allowSingleSkip,
    required this.onToggleOption,
    required this.onToggleCustom,
    required this.onTextChanged,
    required this.onToggleSkip,
  });

  final String recordId;
  final int index;
  final bool showIndex;
  final AskQuestionItem question;
  final Set<int> selected;
  final bool skipped;
  final bool customOpen;
  final TextEditingController controller;
  final bool enabled;
  final bool allowSingleSkip;
  final ValueChanged<int> onToggleOption;
  final VoidCallback onToggleCustom;
  final ValueChanged<String> onTextChanged;
  final VoidCallback onToggleSkip;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final metaParts = <String>[
      if (showIndex) '${index + 1}',
      if (question.header != null && question.header!.isNotEmpty)
        question.header!,
      if (question.multiSelect) '多选',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (metaParts.isNotEmpty || allowSingleSkip)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Expanded(
                  child: metaParts.isEmpty
                      ? const SizedBox.shrink()
                      : Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 16 / 12,
                            fontWeight: FontWeight.w600,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                ),
                if (allowSingleSkip)
                  InkWell(
                    key: ValueKey('ask-question-skip-$recordId-$index'),
                    borderRadius: AppRadius.tagAll,
                    onTap: enabled ? onToggleSkip : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Text(
                        skipped ? '已跳过' : '跳过',
                        style: TextStyle(
                          fontSize: 12,
                          height: 16 / 12,
                          fontWeight: skipped
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: skipped ? qy.accent : qy.ink2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Text(
          question.question,
          style: TextStyle(
            fontSize: 14,
            height: 20 / 14,
            fontWeight: FontWeight.w600,
            color: skipped ? qy.ink2 : qy.ink,
          ),
        ),
        if (question.options.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (var i = 0; i < question.options.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _QuestionOptionRow(
              key: ValueKey('ask-question-option-$recordId-$index-$i'),
              option: question.options[i],
              selected: !skipped && selected.contains(i),
              multiSelect: question.multiSelect,
              enabled: enabled,
              onTap: () => onToggleOption(i),
            ),
          ],
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              key: ValueKey('ask-question-custom-toggle-$recordId-$index'),
              borderRadius: AppRadius.tagAll,
              onTap: enabled ? onToggleCustom : null,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedRotation(
                        turns: customOpen ? 0.125 : 0,
                        duration: reduced
                            ? Duration.zero
                            : AppMotion.snapDuration,
                        curve: AppMotion.snapCurve,
                        child: Icon(
                          LucideIcons.plus,
                          size: 15,
                          color: customOpen ? qy.accent : qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '其他回答',
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight: FontWeight.w500,
                          color: customOpen ? qy.accent : qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        QiaoyueCollapsible(
          expanded: customOpen,
          maintainState: true,
          builder: (context) => Padding(
            padding: EdgeInsets.only(top: question.options.isEmpty ? 8 : 4),
            child: TextField(
              key: ValueKey('ask-question-input-$recordId-$index'),
              controller: controller,
              enabled: enabled,
              minLines: 1,
              maxLines: 4,
              onChanged: onTextChanged,
              style: TextStyle(fontSize: 14, height: 20 / 14, color: qy.ink),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: qy.surface,
                hintText: question.options.isEmpty ? '输入你的回答' : '补充或输入自定义回答',
                hintStyle: TextStyle(fontSize: 13.5, color: qy.ink3),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                border: OutlineInputBorder(
                  borderRadius: AppRadius.controlAll,
                  borderSide: BorderSide(color: qy.line),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: AppRadius.controlAll,
                  borderSide: BorderSide(color: qy.line),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: AppRadius.controlAll,
                  borderSide: BorderSide(color: qy.ink, width: 2),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _QuestionOptionRow extends StatelessWidget {
  const _QuestionOptionRow({
    super.key,
    required this.option,
    required this.selected,
    required this.multiSelect,
    required this.enabled,
    required this.onTap,
  });

  final AskQuestionOption option;
  final bool selected;
  final bool multiSelect;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: AppRadius.innerAll,
          onTap: enabled ? onTap : null,
          child: AnimatedContainer(
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: selected ? qy.halo : qy.surface,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: selected ? qy.accent : qy.line),
            ),
            child: Row(
              crossAxisAlignment: option.description != null
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Padding(
                  padding: EdgeInsets.only(
                    top: option.description != null ? 2 : 0,
                  ),
                  child: _OptionIndicator(
                    selected: selected,
                    multiSelect: multiSelect,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        option.label,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 19 / 13.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                      if (option.description != null &&
                          option.description!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          option.description!,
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
          ),
        ),
      ),
    );
  }
}

class _OptionIndicator extends StatelessWidget {
  const _OptionIndicator({required this.selected, required this.multiSelect});

  final bool selected;
  final bool multiSelect;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return ExcludeSemantics(
      child: AnimatedContainer(
        duration: AppMotion.reduce(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        width: 18,
        height: 18,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? qy.accent : Colors.transparent,
          shape: multiSelect ? BoxShape.rectangle : BoxShape.circle,
          borderRadius: multiSelect ? BorderRadius.circular(5) : null,
          border: Border.all(
            color: selected ? qy.accent : qy.outline,
            width: 1.5,
          ),
        ),
        child: selected
            ? Icon(LucideIcons.check, size: 12, color: qy.onAccent)
            : null,
      ),
    );
  }
}

class _AnsweredQuestionRow extends StatelessWidget {
  const _AnsweredQuestionRow({required this.index, required this.answer});

  final int? index;
  final AskQuestionAnswer answer;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final values = answer.combinedValues;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          index != null ? '$index. ${answer.question}' : answer.question,
          style: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
        ),
        const SizedBox(height: 6),
        if (answer.skipped || values.isEmpty)
          const Align(
            alignment: Alignment.centerLeft,
            child: QiaoyueStatusPill(
              label: '已跳过',
              tone: QiaoyuePillTone.neutral,
              showDot: false,
            ),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final value in values)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: qy.halo,
                    borderRadius: AppRadius.tagAll,
                  ),
                  child: Text(
                    value,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 17 / 12.5,
                      fontWeight: FontWeight.w500,
                      color: qy.accent,
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _ReadOnlyQuestionPreviewItem extends StatelessWidget {
  const _ReadOnlyQuestionPreviewItem({
    required this.index,
    required this.question,
  });

  final int? index;
  final AskQuestionItem question;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (question.header != null && question.header!.isNotEmpty ||
            question.multiSelect)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(
              [
                if (question.header != null && question.header!.isNotEmpty)
                  question.header!,
                if (question.multiSelect) '多选',
              ].join(' · '),
              style: TextStyle(
                fontSize: 11.5,
                height: 15 / 11.5,
                fontWeight: FontWeight.w600,
                color: qy.ink2,
              ),
            ),
          ),
        Text(
          index != null ? '$index. ${question.question}' : question.question,
          style: TextStyle(
            fontSize: 13,
            height: 19 / 13,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
        ),
        if (question.options.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final option in question.options)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: qy.code,
                    borderRadius: AppRadius.tagAll,
                    border: Border.all(color: qy.line),
                  ),
                  child: Text(
                    option.label,
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ),
            ],
          ),
        ] else ...[
          const SizedBox(height: 4),
          Text(
            '自由文本输入',
            style: TextStyle(fontSize: 12, height: 16 / 12, color: qy.ink3),
          ),
        ],
      ],
    );
  }
}

class _QuestionDraft {
  const _QuestionDraft({
    required this.selected,
    required this.skipped,
    required this.customOpen,
    required this.texts,
  });

  final List<Set<int>> selected;
  final List<bool> skipped;
  final List<bool> customOpen;
  final List<String> texts;

  int get length => selected.length;
}
