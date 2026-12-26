import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_expansion.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/content_expansion_notification.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/nested_scroll_handoff.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_source.dart';
import '../browser/workbench/workbench_panel.dart';
import '../chat/chat_code_highlighter.dart';
import '../chat/choreography_primitives.dart';
import '../chat/tool_confirmation_host.dart';
import '../web_search/web_tool_result_view.dart';
import 'ask_question_models.dart';
import 'ask_question_presentation.dart';
import 'ask_question_tool.dart';
import 'browser_tool_presentation.dart';
import 'extension_tool_presentation.dart';
import 'media_generation_presentation.dart';
import 'subagent_tool_presentation.dart';
import 'tool_browser_panel.dart';
import 'tool_builtin_panels.dart';
import 'tool_call_display.dart';
import 'tool_media_generation_panel.dart';
import 'tool_media_panel.dart';
import 'tool_code_view.dart';
import 'tool_diff.dart';
import 'tool_diff_view.dart';
import 'tool_manage_mcp_panel.dart';
import 'tool_mcp_proxy_panel.dart';
import 'tool_mcp_resource_prompt_panel.dart';
import 'tool_memory_history_panel.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';
import 'tool_header_icon.dart';
import 'tool_question_panel.dart';
import 'tool_screenshot_preview.dart';
import 'tool_search_panel.dart';
import 'tool_skill_panel.dart';
import 'tool_subagent_panel.dart';
import 'tool_terminal_panel.dart';
import 'tool_ui_spec_panel.dart';
import '../../core/widgets/icons/icons.dart';

/// 工具卡片所处的编排渲染模式。
enum ToolCardDisplayMode {
  /// 独立卡片或历史展开视图（默认完成即收起，手动展开限高 `240dp`）。
  standalone,

  /// 滚动窗口内默认形态（运行中抬升为卡片，完成后去框保留 `108dp` 预览不跳高；含图片工具完整展示预览不截断）。
  windowPreview,

  /// 滚动窗口内最旧待入针脚位的收起态（单行标题、收起体部，点按可钉住展开至 `420dp`）。
  windowCollapsed,

  /// 滚动窗口内被用户点开钉住的形态（无框平铺，限高 `320ms` 平滑扩至 `420dp`，箭头朝上）。
  windowPinned,

  /// 刚被挤出滚动窗口时的第一拍收起态（去框、内边距归零、体部 440ms 合上）。
  windowClosing,
}

/// 巧月工具卡片：支持独立单行/展开、滚动窗口 `CARD_ON ↔ CARD_FLAT ↔ CARD_OFF` 零跳高切换
/// 与抬升运行/确认卡（圆角 14），按 18+ 工具类型渲染对应专用面板。
class ToolCard extends StatefulWidget {
  const ToolCard({
    required this.record,
    this.appName,
    this.artifacts = const [],
    this.conversationAttachments = const {},
    this.onOpenArtifact,
    this.onOpenImage,
    this.onOpenGallery,
    this.grouped = false,
    this.compactWhileRunning = false,
    this.displayMode = ToolCardDisplayMode.standalone,
    this.bodyOnly = false,
    this.maxPanelHeight,
    this.onTogglePinned,
    super.key,
  });

  final ToolCallRecord record;
  final String? appName;
  final bool grouped;

  /// 单次只读工具在运行中保持 36dp 紧凑单行，不抬升空白卡片。
  final bool compactWhileRunning;

  /// 编排渲染模式；默认 [ToolCardDisplayMode.standalone] 保持独立卡片既有行为。
  final ToolCardDisplayMode displayMode;

  /// 为 true 时省去可折叠标题行与外层卡片壳，直接渲染结构化内容面板（供详情底板直出）。
  final bool bodyOnly;

  /// 可选的内容滚动区限高覆写（配合 [bodyOnly] 充分利用底板大视口阅读空间）。
  final double? maxPanelHeight;

  /// 滚动窗口内点按已完成工具标题时触发，用于切换钉住态（`108dp ↔ 420dp`）。
  final VoidCallback? onTogglePinned;
  final List<Attachment> artifacts;
  final Map<String, Attachment> conversationAttachments;
  final void Function(Attachment attachment)? onOpenArtifact;
  final void Function(Attachment attachment, Object heroTag)? onOpenImage;
  final void Function(
    List<Attachment> images,
    int initialIndex,
    MediaGenerationViewModel? viewModel,
  )?
  onOpenGallery;

  /// 运行中或等待确认的工具采用抬升卡片形态（不可收起）。
  static bool isElevatedStatus(ToolCallStatus status) =>
      status == ToolCallStatus.executing ||
      status == ToolCallStatus.prepared ||
      status == ToolCallStatus.awaitingConfirmation;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard>
    with AutomaticKeepAliveClientMixin {
  final _headerKey = GlobalKey();
  final _inputController = NestedScrollHandoffController();
  final _outputController = NestedScrollHandoffController();
  final _clock = ValueNotifier<DateTime>(DateTime.now());
  Timer? _ticker;

  bool _expanded = false;
  bool _userToggled = false;
  bool _followInput = true;
  bool _followOutput = true;
  bool _scrollToEndScheduled = false;
  ToolCallRecord? _displayRecord;
  ToolCallDisplay? _display;
  int _diffAdded = 0;
  int _diffRemoved = 0;
  void Function(String? toolCallId)? _reportVisibleCard;
  String? _submittedConfirmationId;
  bool _lastConfirmAllowForRun = false;

  (String, String?, Brightness, int)? _callSpanKey;
  TextSpan? _callSpan;
  (String, String?, Brightness, int)? _outputSpanKey;
  TextSpan? _outputSpan;

  @override
  bool get wantKeepAlive => _userToggled;

  bool get _inRollingWindow =>
      widget.displayMode != ToolCardDisplayMode.standalone;

  bool get _isWindowPreview =>
      widget.displayMode == ToolCardDisplayMode.windowPreview ||
      widget.displayMode == ToolCardDisplayMode.windowCollapsed ||
      widget.displayMode == ToolCardDisplayMode.windowClosing;

  /// 滚动窗口展示预览（展示队列）、钉住展开与独立展开均允许卡片内部上下滚动；
  /// 仅在单行收起位与退场折叠动画期间关闭内部滚动。
  bool get _allowInnerScroll =>
      widget.displayMode != ToolCardDisplayMode.windowCollapsed &&
      widget.displayMode != ToolCardDisplayMode.windowClosing;

  bool get _isWindowPinned =>
      widget.displayMode == ToolCardDisplayMode.windowPinned;

  double get _panelMaxHeight {
    if (widget.maxPanelHeight case final double override) {
      return override;
    }
    return switch (widget.displayMode) {
      ToolCardDisplayMode.standalone => 240.0,
      ToolCardDisplayMode.windowPreview ||
      ToolCardDisplayMode.windowCollapsed ||
      ToolCardDisplayMode.windowClosing => 108.0,
      ToolCardDisplayMode.windowPinned => 420.0,
    };
  }

  ToolPanelViewportData get _panelViewport {
    if (!_inRollingWindow && widget.maxPanelHeight != null) {
      return ToolPanelViewportData(
        maxHeightOverride: widget.maxPanelHeight,
        useOverrideDirectly: true,
        scrollable: true,
        animateMaxHeight: false,
      );
    }
    return switch (widget.displayMode) {
      ToolCardDisplayMode.standalone => ToolPanelViewportData.standalone,
      ToolCardDisplayMode.windowPreview => const ToolPanelViewportData(
        maxHeightOverride: 108.0,
        previewMode: true,
        scrollable: true,
        animateMaxHeight: true,
      ),
      ToolCardDisplayMode.windowPinned => const ToolPanelViewportData(
        maxHeightOverride: 420.0,
        previewMode: false,
        scrollable: true,
        animateMaxHeight: true,
      ),
      ToolCardDisplayMode.windowCollapsed ||
      ToolCardDisplayMode.windowClosing => const ToolPanelViewportData(
        maxHeightOverride: 108.0,
        previewMode: true,
        scrollable: false,
        animateMaxHeight: true,
      ),
    };
  }

  bool get _isElevated =>
      ToolCard.isElevatedStatus(widget.record.status) &&
      !(widget.compactWhileRunning &&
          widget.record.status != ToolCallStatus.awaitingConfirmation);

  bool get _isBodyOpen {
    if (widget.bodyOnly) return true;
    return switch (widget.displayMode) {
      ToolCardDisplayMode.standalone => _isElevated || _expanded,
      ToolCardDisplayMode.windowPreview =>
        _isElevated || !ToolPresentation.isInFlight(widget.record.status),
      ToolCardDisplayMode.windowCollapsed => _isElevated,
      ToolCardDisplayMode.windowPinned => true,
      ToolCardDisplayMode.windowClosing => false,
    };
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reportVisibleCard = ToolConfirmationHost.inlineCardReporterOf(
      context,
      this,
    );
    _syncInlineCardVisibility();
    _syncTicker();
  }

  void _syncInlineCardVisibility() {
    final awaiting =
        widget.record.status == ToolCallStatus.awaitingConfirmation;
    _reportVisibleCard?.call(awaiting ? widget.record.id : null);
    if (!awaiting && _submittedConfirmationId == widget.record.id) {
      _submittedConfirmationId = null;
    }
  }

  void _syncTicker() {
    final status = widget.record.status;
    final awaitingQuestion =
        widget.record.toolName == AskQuestionTool.toolName &&
        status == ToolCallStatus.executing;
    final needsClock =
        status == ToolCallStatus.prepared ||
        (status == ToolCallStatus.executing && !awaitingQuestion) ||
        (status == ToolCallStatus.awaitingConfirmation &&
            widget.record.confirmationExpiresAt != null);
    final running = needsClock && TickerMode.valuesOf(context).enabled;
    if (!running) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _clock.value = DateTime.now();
    _ticker ??= Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) _clock.value = DateTime.now();
    });
  }

  List<({Attachment artifact, String label})> _resolveArtifacts(
    ToolCallRecord record,
  ) => [
    for (final artifact in widget.artifacts)
      if (ToolCallDisplay.artifactLabel(record, artifact)
          case final String label)
        (artifact: artifact, label: label),
  ];

  ToolCallDisplay? _ensureDisplay(ToolCallRecord record) {
    if (!identical(record, _displayRecord)) {
      final display = ToolCallDisplay.fromRecord(record);
      _display = display;
      _displayRecord = record;
      var added = 0;
      var removed = 0;
      final diffLines = display.diff;
      if (diffLines != null) {
        for (final line in diffLines) {
          if (line.kind == ToolDiffKind.added) {
            added++;
          } else if (line.kind == ToolDiffKind.removed) {
            removed++;
          }
        }
      }
      _diffAdded = added;
      _diffRemoved = removed;
      _callSpan = null;
      _callSpanKey = null;
      _outputSpan = null;
      _outputSpanKey = null;
    }
    return _display;
  }

  TextSpan _highlightedSpan(
    BuildContext context, {
    required String text,
    required String? language,
    required TextStyle baseStyle,
    required bool isCall,
  }) {
    final key = (
      text,
      language,
      Theme.of(context).brightness,
      baseStyle.color?.toARGB32() ?? 0,
    );
    if (isCall && _callSpan != null && _callSpanKey == key) return _callSpan!;
    if (!isCall && _outputSpan != null && _outputSpanKey == key) {
      return _outputSpan!;
    }
    final parsed = ChatCodeHighlighter.parse(language, text);
    final span = ChatCodeHighlighter.render(context, parsed, text, baseStyle);
    if (isCall) {
      _callSpanKey = key;
      _callSpan = span;
    } else {
      _outputSpanKey = key;
      _outputSpan = span;
    }
    return span;
  }

  @override
  void didUpdateWidget(covariant ToolCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.id != widget.record.id) {
      _expanded = false;
      _userToggled = false;
      _display = null;
      _displayRecord = null;
      _diffAdded = 0;
      _diffRemoved = 0;
      _callSpan = null;
      _callSpanKey = null;
      _outputSpan = null;
      _outputSpanKey = null;
      _submittedConfirmationId = null;
      _lastConfirmAllowForRun = false;
      updateKeepAlive();
    } else if (_isBodyOpen &&
        !_isWindowPreview &&
        ToolPresentation.isInFlight(widget.record.status) &&
        oldWidget.record.result != widget.record.result) {
      _scheduleScrollToEnd();
    }
    _syncInlineCardVisibility();
    _syncTicker();
  }

  void _toggle() {
    if (_isElevated ||
        widget.displayMode == ToolCardDisplayMode.windowClosing) {
      return;
    }
    if (_inRollingWindow && widget.onTogglePinned != null) {
      widget.onTogglePinned!();
      return;
    }
    final ctx = _headerKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() {
      _expanded = !_expanded;
      _userToggled = true;
    });
    updateKeepAlive();
  }

  void _scheduleScrollToEnd() {
    if (!mounted || !_isBodyOpen || _isWindowPreview || _scrollToEndScheduled) {
      return;
    }
    _scrollToEndScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToEndScheduled = false;
      if (!mounted) return;
      if (_followInput && _inputController.hasClients) {
        final pos = _inputController.position;
        if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
          pos.jumpTo(pos.maxScrollExtent);
        }
      }
      if (_followOutput && _outputController.hasClients) {
        final pos = _outputController.position;
        if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
          pos.jumpTo(pos.maxScrollExtent);
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _reportVisibleCard?.call(null);
    _ticker?.cancel();
    _clock.dispose();
    _inputController.dispose();
    _outputController.dispose();
    super.dispose();
  }

  bool _trackFollowScroll(
    ScrollNotification notification,
    void Function(bool) setFollow,
  ) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      setFollow(false);
    } else if (notification is ScrollEndNotification) {
      setFollow(notification.metrics.extentAfter <= 1);
    }
    return false;
  }

  static String? _extractRecordPath(ToolCallRecord record) {
    for (final key in const [
      'path',
      'filePath',
      'file_path',
      'target',
      'uri',
      'file',
      'filename',
      'relativePath',
      'destination',
      'source',
    ]) {
      if (record.arguments[key] case final String path when path.isNotEmpty) {
        return path;
      }
    }
    return null;
  }

  String _rightStatusText(
    ToolCallRecord record,
    DateTime now, {
    DateTime? confirmationExpiresAt,
  }) {
    switch (record.status) {
      case ToolCallStatus.awaitingConfirmation:
        final expiresAt = confirmationExpiresAt ?? record.confirmationExpiresAt;
        if (expiresAt != null) {
          final leftMs = expiresAt.difference(now).inMilliseconds;
          final sec = leftMs <= 0 ? 0 : (leftMs / 1000).ceil();
          return '等你确认 · $sec 秒';
        }
        return '等你确认';
      case ToolCallStatus.prepared:
      case ToolCallStatus.executing:
        if (record.toolName == AskQuestionTool.toolName &&
            record.status == ToolCallStatus.executing) {
          return '等你回答';
        }
        final start = record.startedAt ?? record.createdAt;
        final elapsed = now.difference(start);
        final sec = elapsed.isNegative
            ? 0.0
            : elapsed.inMilliseconds / Duration.millisecondsPerSecond;
        return '${sec.toStringAsFixed(1)} 秒';
      case ToolCallStatus.failed:
        return record.hasUncertainOutcome ? '结果不明' : '已失败';
      case ToolCallStatus.rejected:
        if (record.decision == ToolDecision.expired) return '超时未确认';
        return '已拒绝';
      case ToolCallStatus.cancelled:
        return record.hasUncertainOutcome ? '结果不明' : '已取消';
      case ToolCallStatus.succeeded:
        if (record.toolName == 'write_file' || record.toolName == 'edit_file') {
          if (_diffAdded > 0 || _diffRemoved > 0) {
            return '+$_diffAdded −$_diffRemoved';
          }
        }
        if (record.source?.kind != ToolSourceKind.mcp) {
          if (browserToolRightSummary(record) case final String summary) {
            return summary;
          }
          if (subagentToolRightSummary(record) case final String summary) {
            return summary;
          }
          if (extensionToolRightSummary(record) case final String summary) {
            return summary;
          }
          if (uiSpecToolRightSummary(record) case final String summary) {
            return summary;
          }
          if (askQuestionToolRightSummary(record) case final String summary) {
            return summary;
          }
          if (readFileMediaRightSummary(record) case final String summary) {
            return summary;
          }
          if (videoNativeToolRightSummary(record) case final String summary) {
            return summary;
          }
          if (mediaGenerationRightSummary(record, artifacts: widget.artifacts)
              case final String summary) {
            return summary;
          }
        }
        if (record.finishedAt case final end?) {
          final start = record.startedAt ?? record.createdAt;
          final elapsed = end.difference(start);
          if (!elapsed.isNegative && elapsed.inMilliseconds >= 100) {
            return '${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)} 秒';
          }
        }
        return ToolPresentation.statusLabel(record.status);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final qy = context.qy;
    final record = widget.record;
    final elevated = _isElevated;
    final inWindow = _inRollingWindow;
    final isClosing = widget.displayMode == ToolCardDisplayMode.windowClosing;
    final isWindowCollapsed =
        widget.displayMode == ToolCardDisplayMode.windowCollapsed;
    final isPinned = _isWindowPinned;
    final failed = record.status == ToolCallStatus.failed;
    final awaiting = record.status == ToolCallStatus.awaitingConfirmation;
    final awaitingQuestion =
        record.toolName == AskQuestionTool.toolName &&
        record.status == ToolCallStatus.executing;
    final inFlight = ToolPresentation.isInFlight(record.status);
    final generatedImage = record.toolName == 'generate_image';
    final generatedVideo = record.toolName == 'generate_video';
    final isOpen = _isBodyOpen;
    final useWindowCardGeometry =
        inWindow && !isClosing && !isWindowCollapsed && (elevated || !inFlight);

    final needsHeaderDisplay =
        isOpen ||
        record.toolName == 'write_file' ||
        record.toolName == 'edit_file' ||
        generatedImage;
    final headerDisplay = needsHeaderDisplay ? _ensureDisplay(record) : null;
    final description = ToolCallDisplay.description(record);
    final detail = description == null
        ? ToolCallDisplay.detail(record, appName: widget.appName)
        : null;
    final mediaArtifacts = generatedImage || generatedVideo
        ? _resolveArtifacts(record)
        : const <({Attachment artifact, String label})>[];

    final iconColor = failed
        ? qy.err
        : inFlight
        ? qy.accent
        : qy.ink2;

    final statusColor = switch (record.status) {
      ToolCallStatus.failed => qy.err,
      ToolCallStatus.prepared ||
      ToolCallStatus.executing ||
      ToolCallStatus.awaitingConfirmation => qy.accent,
      _ => qy.ink2,
    };

    final reduced = AppMotion.reduce(context);
    final hostActions = (awaiting || awaitingQuestion)
        ? ToolConfirmationHost.actionsOf(context)
        : null;
    final confirmActions = awaiting ? hostActions : null;
    final activeConfirmation = confirmActions?.activeConfirmation;
    final matchesActiveConfirmation =
        activeConfirmation != null && activeConfirmation.record.id == record.id;
    final activeQuestion = awaitingQuestion
        ? hostActions?.questionFor(record.id)
        : null;
    final submitQuestion = awaitingQuestion
        ? hostActions?.submitQuestion
        : null;

    if (widget.bodyOnly) {
      final mediaInlineContent =
          !elevated && generatedImage && mediaArtifacts.isNotEmpty
          ? Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildGeneratedImageInline(
                context,
                record,
                mediaArtifacts,
              ),
            )
          : !elevated && generatedVideo && mediaArtifacts.isNotEmpty
          ? Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildGeneratedVideoInline(
                context,
                record,
                mediaArtifacts,
              ),
            )
          : null;
      return ToolPanelViewportScope(
        data: _panelViewport,
        child: Column(
          key: ValueKey('tool-card-body-${record.id}'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?mediaInlineContent,
            _buildExpandedPanel(
              context,
              record,
              mediaArtifacts,
              activeQuestion: activeQuestion,
              submitQuestion: submitQuestion,
            ),
          ],
        ),
      );
    }

    // 箭头朝向严格对齐设计稿：执行中隐藏，窗口预览态朝下（+90°），窗口单行收起态朝右（0°），钉住全文朝上（-90°），独立卡朝右↔朝下。
    final double? chevronTurns = inWindow
        ? (elevated
              ? 0.0
              : isClosing || isWindowCollapsed
              ? 0.0
              : isPinned
              ? -0.25
              : 0.25)
        : null;
    final canTapHeader = !elevated && !isClosing;

    final header = Semantics(
      key: _headerKey,
      button: canTapHeader,
      expanded: inWindow ? isPinned : isOpen,
      hint: isPinned ? '已固定展开，再次点按取消固定' : null,
      child: InkWell(
        key: ValueKey('tool-toggle-${record.id}'),
        borderRadius: AppRadius.tagAll,
        onTap: canTapHeader ? _toggle : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final maxStatusWidth = (constraints.maxWidth - 72.0).clamp(
                  0.0,
                  double.infinity,
                );
                return Row(
                  children: [
                    TweenAnimationBuilder<Color?>(
                      tween: ColorTween(end: iconColor),
                      duration: reduced
                          ? Duration.zero
                          : const Duration(milliseconds: 240),
                      curve: Curves.easeOut,
                      builder: (_, color, _) => ToolHeaderIcon(
                        toolName: record.toolName,
                        status: record.status,
                        color: color ?? iconColor,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (description != null)
                      Expanded(
                        child: Text(
                          description,
                          key: ValueKey('tool-description-${record.id}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: elevated && !inWindow
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, innerConstraints) {
                            final hasDetail =
                                detail != null && detail.isNotEmpty;
                            final titleMaxWidth =
                                (innerConstraints.maxWidth -
                                        (hasDetail ? 8.0 : 0.0))
                                    .clamp(0.0, double.infinity);
                            return Row(
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: titleMaxWidth,
                                  ),
                                  child: Text(
                                    ToolCallDisplay.title(record),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 18 / 13,
                                      fontWeight: elevated && !inWindow
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: qy.ink,
                                    ),
                                  ),
                                ),
                                if (hasDetail) ...[
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      detail,
                                      key: ValueKey('tool-detail-${record.id}'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        height: 18 / 13,
                                        color: qy.ink2,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxStatusWidth),
                      child:
                          headerDisplay?.diff != null &&
                              record.status == ToolCallStatus.succeeded &&
                              (_diffAdded > 0 || _diffRemoved > 0)
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    '+$_diffAdded',
                                    key: ValueKey(
                                      'tool-diff-added-${record.id}',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      fontWeight: FontWeight.w600,
                                      color: qy.addInk,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    '−$_diffRemoved',
                                    key: ValueKey(
                                      'tool-diff-removed-${record.id}',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      fontWeight: FontWeight.w600,
                                      color: qy.delInk,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : ValueListenableBuilder<DateTime>(
                              valueListenable: _clock,
                              builder: (_, now, _) {
                                final statusText = Text(
                                  _rightStatusText(
                                    record,
                                    now,
                                    confirmationExpiresAt:
                                        matchesActiveConfirmation
                                        ? activeConfirmation.expiresAt
                                        : null,
                                  ),
                                  key: ValueKey('tool-status-${record.id}'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 16 / 12,
                                    fontWeight: (inFlight || failed)
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: statusColor,
                                    fontFeatures:
                                        QiaoyueTypography.tabularFeatures,
                                  ),
                                );
                                if (!awaiting && !awaitingQuestion) {
                                  return statusText;
                                }
                                // 对齐原型 .mt.pill：最小高 22dp、圆角 8、茜晕底 + 茜色粗体状态胶囊（大字体下可自然增高不裁剪）。
                                return Container(
                                  constraints: const BoxConstraints(
                                    minHeight: 22,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: qy.halo,
                                    borderRadius: AppRadius.tagAll,
                                  ),
                                  child: statusText,
                                );
                              },
                            ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedOpacity(
                      opacity: elevated ? 0 : 1,
                      duration: reduced
                          ? Duration.zero
                          : const Duration(milliseconds: 160),
                      curve: Curves.easeOut,
                      child: AppExpansionArrow(
                        expanded: isOpen,
                        turnsOverride: chevronTurns,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    final bodyPadding = inWindow
        ? const EdgeInsets.fromLTRB(0, 2, 0, 6)
        : EdgeInsets.only(top: elevated ? 6 : 4, bottom: elevated ? 0 : 8);

    final body = ToolPanelViewportScope(
      data: _panelViewport,
      child: inWindow
          ? QiaoyueCollapsible.rollingPanel(
              key: ValueKey('tool-expansion-${record.id}'),
              expanded: isOpen,
              maintainState: false,
              builder: (context) => Padding(
                padding: bodyPadding,
                child: _buildExpandedPanel(
                  context,
                  record,
                  mediaArtifacts,
                  activeQuestion: activeQuestion,
                  submitQuestion: submitQuestion,
                ),
              ),
            )
          : QiaoyueCollapsible.toolBody(
              key: ValueKey('tool-expansion-${record.id}'),
              expanded: isOpen,
              builder: (context) => Padding(
                padding: bodyPadding,
                child: _buildExpandedPanel(
                  context,
                  record,
                  mediaArtifacts,
                  activeQuestion: activeQuestion,
                  submitQuestion: submitQuestion,
                ),
              ),
            ),
    );

    final allowForRun = awaiting
        ? matchesActiveConfirmation &&
              activeConfirmation.applicationOperationsForRun
        : _lastConfirmAllowForRun;
    if (awaiting && confirmActions != null) {
      _lastConfirmAllowForRun = allowForRun;
    }

    // 收起动画期间 awaiting 已转为 false、confirmActions 为 null，不能在此强解包，
    // 否则 QiaoyueCollapsible 退场帧会抛空值异常并在 release/profile 闪出全屏灰白 ErrorWidget。
    final confirmFooter = QiaoyueCollapsible(
      key: ValueKey('tool-confirm-footer-${record.id}'),
      expanded: awaiting && confirmActions != null,
      maintainState: false,
      builder: (context) => _buildInlineConfirmFooter(
        context,
        record: record,
        actions: confirmActions,
        isActive: activeConfirmation == null || matchesActiveConfirmation,
        allowForRun: allowForRun,
      ),
    );

    final mediaInlineContent =
        !elevated && generatedImage && mediaArtifacts.isNotEmpty
        ? Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 6),
            child: _buildGeneratedImageInline(context, record, mediaArtifacts),
          )
        : !elevated && generatedVideo && mediaArtifacts.isNotEmpty
        ? Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 6),
            child: _buildGeneratedVideoInline(context, record, mediaArtifacts),
          )
        : null;
    final mediaInline = mediaInlineContent == null
        ? null
        : inWindow
        ? QiaoyueCollapsible.rollingPanel(
            key: ValueKey('tool-media-inline-${record.id}'),
            expanded: !isWindowCollapsed && !isClosing,
            maintainState: false,
            builder: (_) => mediaInlineContent,
          )
        : mediaInlineContent;

    // 滚动窗口内 CARD_ON（14,4,14,10）↔ CARD_FLAT（0,4,0,10）上下留白恒定（零跳高），
    // 被挤出窗口时切为 CARD_OFF（0,0）；独立卡片保持原有抬升/单行边距。
    final EdgeInsetsGeometry cardMargin;
    final EdgeInsetsGeometry cardPadding;
    if (inWindow) {
      if (useWindowCardGeometry) {
        cardMargin = const EdgeInsets.fromLTRB(0, 2, 0, 8);
        cardPadding = elevated
            ? const EdgeInsets.fromLTRB(14, 4, 14, 10)
            : const EdgeInsets.fromLTRB(0, 4, 0, 10);
      } else {
        cardMargin = EdgeInsets.zero;
        cardPadding = EdgeInsets.zero;
      }
    } else {
      cardMargin = elevated
          ? const EdgeInsets.only(bottom: 6)
          : EdgeInsets.zero;
      cardPadding = elevated
          ? const EdgeInsets.fromLTRB(14, 3, 14, 14)
          : EdgeInsets.zero;
    }

    return AnimatedContainer(
      key: ValueKey('tool-card-${record.id}'),
      duration: reduced ? Duration.zero : AppMotion.toolCardBody,
      curve: inWindow ? AppMotion.rollingCurve : AppMotion.toolCardBodyCurve,
      margin: cardMargin,
      padding: cardPadding,
      decoration: BoxDecoration(
        color: elevated && !isClosing ? qy.surface : Colors.transparent,
        borderRadius: AppRadius.cardAll,
        border: Border.all(
          color: elevated && !isClosing ? qy.line : Colors.transparent,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, ?mediaInline, body, confirmFooter],
      ),
    );
  }

  /// 巧月工具卡片行内确认操作栏（对照 Prototype.dc.html：详情 / 拒绝 / 允许一次，不再强行弹底板）。
  Widget _buildInlineConfirmFooter(
    BuildContext context, {
    required ToolCallRecord record,
    required ToolConfirmationActions? actions,
    required bool isActive,
    required bool allowForRun,
  }) {
    final qy = context.qy;
    final busy =
        actions == null || _submittedConfirmationId == record.id || !isActive;

    void submit(bool Function() action) {
      if (busy) return;
      if (action()) {
        setState(() => _submittedConfirmationId = record.id);
      }
    }

    final detailButton = TextButton(
      key: ValueKey('tool-inline-detail-${record.id}'),
      onPressed: busy ? null : actions.openSheet,
      style: TextButton.styleFrom(
        foregroundColor: qy.ink2,
        minimumSize: const Size(44, AppControlStyle.compactHeight),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      child: const Text('详情'),
    );

    final rejectButton = OutlinedButton(
      key: ValueKey('tool-inline-reject-${record.id}'),
      onPressed: busy
          ? null
          : () => submit(() => actions.reject(record.runId, record.id)),
      style: AppControlStyle.secondaryOutlined(context, compact: true).copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 16),
        ),
      ),
      child: const Text('拒绝'),
    );

    final allowButton = FilledButton(
      key: ValueKey('tool-inline-allow-${record.id}'),
      onPressed: busy
          ? null
          : () => submit(
              () => allowForRun
                  ? actions.allowForRun(record.runId, record.id)
                  : actions.allowOnce(record.runId, record.id),
            ),
      style: AppControlStyle.madderConfirm(context, compact: true).copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 16),
        ),
      ),
      child: Text(allowForRun ? '允许本轮' : '允许一次'),
    );

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          if (constraints.maxWidth >= 230 * scale) {
            return Row(
              children: [
                detailButton,
                const Spacer(),
                rejectButton,
                const SizedBox(width: AppSpacing.s),
                allowButton,
              ],
            );
          }
          return Wrap(
            spacing: AppSpacing.s,
            runSpacing: AppSpacing.s,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.end,
            children: [detailButton, rejectButton, allowButton],
          );
        },
      ),
    );
  }

  Widget _buildExpandedPanel(
    BuildContext context,
    ToolCallRecord record,
    List<({Attachment artifact, String label})> mediaArtifacts, {
    AskQuestionRequest? activeQuestion,
    bool Function(
      String runId,
      String toolCallId,
      AskQuestionResponse response,
    )?
    submitQuestion,
  }) {
    final qy = context.qy;
    final display = _ensureDisplay(record);
    if (display == null) return const SizedBox.shrink();

    final inFlight = ToolPresentation.isInFlight(record.status);
    final failed = record.status == ToolCallStatus.failed;
    final isStorageError = record.errorCode == 'storageError';
    final hasOutput = display.output != null && display.output!.isNotEmpty;
    final artifacts =
        record.toolName == 'generate_image' ||
            record.toolName == 'generate_video'
        ? mediaArtifacts
        : _resolveArtifacts(record);

    // 所有面板均在各自内部滚动正文区承接 ToolPanelViewportScope 限高，
    // 外层不再套 108dp AnimatedMaxHeightBox + NestedScrollArea，避免截断面板底边与圆角。
    Widget wrapWithExtras(
      Widget panel, {
      List<({Attachment artifact, String label})> extraArtifacts = const [],
    }) {
      if (!isStorageError && extraArtifacts.isEmpty) return panel;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isStorageError) ...[
            _buildStorageErrorBanner(context),
            const SizedBox(height: 8),
          ],
          panel,
          if (extraArtifacts.isNotEmpty) ...[
            const SizedBox(height: 8),
            _buildArtifactList(context, record, extraArtifacts, display),
          ],
        ],
      );
    }

    // 1. MCP 远程工具优先按 MCP 面板展示，避免同名工具套用内置面板规则。
    if (record.source?.kind == ToolSourceKind.mcp) {
      return wrapWithExtras(
        _buildMcpPanel(context, record, display),
        extraArtifacts: artifacts,
      );
    }

    // 2. 终端命令工具（shell / android_shell / root_device）
    if (record.toolName == 'shell' ||
        record.toolName == 'android_shell' ||
        record.toolName == 'root_device') {
      return wrapWithExtras(
        ToolTerminalPanel(
          record: record,
          display: display,
          open: _isBodyOpen,
          maxOutputHeight: _panelMaxHeight,
          previewMode: _isWindowPreview,
          scrollable: _allowInnerScroll,
          animateMaxHeight: _inRollingWindow,
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 3. 文件读写与编辑（read_file / write_file / edit_file）
    if (record.toolName == 'video_metadata' ||
        record.toolName == 'video_read') {
      return wrapWithExtras(
        ToolVideoReadPanel(
          record: record,
          artifacts: [for (final e in artifacts) e.artifact],
          onOpenArtifact: widget.onOpenArtifact,
        ),
        extraArtifacts: const [],
      );
    }

    if (record.toolName == 'read_file' ||
        record.toolName == 'write_file' ||
        record.toolName == 'edit_file') {
      final readMedia = record.toolName == 'read_file' && !failed
          ? parseReadFileMediaResult(record)
          : null;
      final handledIds = record.toolName == 'read_file' && !failed
          ? {
              for (final e in artifacts)
                if (e.artifact.isImage ||
                    (readMedia != null &&
                        (e.artifact.isAudio || e.artifact.isVideo)))
                  e.artifact.id,
            }
          : const <String>{};
      final extra = artifacts
          .where((e) => !handledIds.contains(e.artifact.id))
          .toList();
      return wrapWithExtras(
        _buildFilePanel(context, record, display, artifacts),
        extraArtifacts: extra,
      );
    }

    // 4. 目录浏览（list_files）
    if (record.toolName == 'list_files') {
      return wrapWithExtras(
        _buildListFilesPanel(context, record, display),
        extraArtifacts: artifacts,
      );
    }

    // 5. 正则 / 通配搜索（grep / find）
    if (record.toolName == 'grep' || record.toolName == 'find') {
      return wrapWithExtras(
        _buildSearchPanel(context, record, display),
        extraArtifacts: artifacts,
      );
    }

    // 6. 网页搜索 / 抓取（web_search / $web_search / web_fetch）
    if (record.toolName == 'web_search' ||
        record.toolName == r'$web_search' ||
        record.toolName == 'web_fetch') {
      if (display.webSearch != null || display.webFetch != null) {
        final rawQueries = record.arguments['queries'];
        final queries = rawQueries is List
            ? rawQueries
                  .whereType<String>()
                  .where((q) => q.trim().isNotEmpty)
                  .toList()
            : const <String>[];
        return wrapWithExtras(
          WebToolResultView(
            search: display.webSearch,
            fetch: display.webFetch,
            queries: queries,
            maxBodyHeight: _inRollingWindow ? _panelMaxHeight : null,
            scrollable: _allowInnerScroll,
            animateMaxHeight: _inRollingWindow,
          ),
          extraArtifacts: artifacts,
        );
      }
      return wrapWithExtras(
        ToolWebPreviewPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 7. 内置浏览器（browser）
    if (record.toolName == 'browser') {
      final isScreenshotAction =
          record.arguments['action'] == 'screenshot' ||
          (record.arguments['action'] == null &&
              BrowserToolViewData.fromRecord(record).action == 'screenshot');
      final shownImageId = !failed && isScreenshotAction
          ? artifacts.where((e) => e.artifact.isImage).firstOrNull?.artifact.id
          : null;
      final extra = artifacts
          .where((e) => e.artifact.id != shownImageId)
          .toList();
      return wrapWithExtras(
        ToolBrowserPanel(
          record: record,
          artifacts: artifacts,
          runningPlaceholder: _buildRunningPlaceholder(record),
          previewMode: _isWindowPreview,
          scrollable: _allowInnerScroll,
          onOpenArtifact: widget.onOpenArtifact,
          onOpenImage: widget.onOpenImage,
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: extra,
      );
    }

    // 7. HTTP 请求
    if (record.toolName == 'http_request') {
      return wrapWithExtras(
        _buildHttpPanel(context, record, display),
        extraArtifacts: artifacts,
      );
    }

    // 8. 打开应用（open_app）
    if (record.toolName == 'open_app') {
      return wrapWithExtras(
        _buildOpenAppPanel(context, record, display),
        extraArtifacts: artifacts,
      );
    }

    // 9. 截图 / 手势 / 虚拟屏
    if (record.toolName == 'capture_screen' ||
        record.toolName == 'perform_gestures' ||
        record.toolName == 'shizuku_display' ||
        record.toolName == 'root_display') {
      final shownImageId = !failed
          ? artifacts.where((e) => e.artifact.isImage).firstOrNull?.artifact.id
          : null;
      final extra = artifacts
          .where((e) => e.artifact.id != shownImageId)
          .toList();
      return wrapWithExtras(
        _buildDeviceVisualPanel(context, record, display, artifacts),
        extraArtifacts: extra,
      );
    }

    // 10. 记忆管理（read_memory / write_memory / update_memory / delete_memory）
    if (record.toolName == 'read_memory' ||
        record.toolName == 'write_memory' ||
        record.toolName == 'update_memory' ||
        record.toolName == 'delete_memory') {
      return wrapWithExtras(
        ToolMemoryPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 10b. 跨会话历史检索与有界回读（search_history / read_conversation）
    if (record.toolName == 'search_history' ||
        record.toolName == 'read_conversation') {
      return wrapWithExtras(
        ToolCrossConversationPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 11. 依赖安装（install_packages）
    if (record.toolName == 'install_packages') {
      return wrapWithExtras(
        ToolInstallPackagesPanel(record: record, output: display.output ?? ''),
        extraArtifacts: artifacts,
      );
    }

    // 11b. 历史读取（read_history）
    if (record.toolName == 'read_history') {
      return wrapWithExtras(
        ToolReadHistoryPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 11c. 后台任务管理（task_list / task_output / task_stop）
    if (record.toolName == 'task_list' ||
        record.toolName == 'task_output' ||
        record.toolName == 'task_stop') {
      return wrapWithExtras(
        ToolTaskPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 11d-q. 向用户提问（ask_question）：活跃态在消息列表内直接作答，完成态结构化回看。
    if (record.toolName == AskQuestionTool.toolName) {
      return wrapWithExtras(
        ToolQuestionPanel(
          record: record,
          activeRequest: activeQuestion,
          onSubmit: submitQuestion == null
              ? null
              : (response) => submitQuestion(record.runId, record.id, response),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 11c-2. 媒体生成专属巧月面板（图像生成/参考图改图/视频生成/任务续查）
    if (record.toolName == 'generate_image' ||
        record.toolName == 'generate_video') {
      return wrapWithExtras(
        ToolMediaGenerationPanel(
          record: record,
          attachments: widget.conversationAttachments,
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
          onOpenReferenceGallery: _openReferenceGallery,
        ),
      );
    }

    // 11d. 等待用户、系统时间与无障碍控件工具
    if (record.toolName == 'wait_for_user' ||
        record.toolName == 'system_info' ||
        record.toolName == 'list_apps' ||
        record.toolName == 'inspect_ui' ||
        record.toolName == 'click_node' ||
        record.toolName == 'scroll' ||
        record.toolName == 'input_text') {
      return wrapWithExtras(
        ToolStructuredInfoPanel(
          record: record,
          display: display,
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 12. 扩展管理与按需代理（read_skill / read_ui_spec / manage_skill / manage_mcp / mcp_search / mcp_call）
    if (record.toolName == 'read_skill') {
      return wrapWithExtras(
        ToolReadSkillPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'read_ui_spec') {
      return wrapWithExtras(
        ToolReadUiSpecPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'manage_skill') {
      return wrapWithExtras(
        ToolManageSkillPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'manage_mcp') {
      return wrapWithExtras(
        ToolManageMcpPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'mcp_search' || record.toolName == 'tool_search') {
      return wrapWithExtras(
        ToolMcpSearchPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'mcp_call') {
      return wrapWithExtras(
        ToolMcpCallPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'mcp_resource' || record.toolName == 'mcp_prompt') {
      return wrapWithExtras(
        ToolMcpResourcePromptPanel(
          record: record,
          output: display.output ?? '',
          runningPlaceholder: _buildRunningPlaceholder(record),
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }
    if (record.toolName == 'delegate_task') {
      return wrapWithExtras(
        ToolSubagentPanel(
          record: record,
          runningPlaceholder: _buildRunningPlaceholder(record),
          previewMode: _isWindowPreview,
          animateMaxHeight: _inRollingWindow,
          onCopy: (text, label) => _copy(context, text, label),
        ),
        extraArtifacts: artifacts,
      );
    }

    // 12. 通用运行占位（无输出且进行中）
    if (inFlight &&
        !hasOutput &&
        (display.call == null || display.call!.isEmpty)) {
      return wrapWithExtras(_buildRunningPlaceholder(record));
    }

    // 13. 通用详情面板
    final extraArtifacts =
        record.toolName == 'generate_image' ||
            record.toolName == 'generate_video'
        ? const <({Attachment artifact, String label})>[]
        : artifacts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isStorageError) ...[
          _buildStorageErrorBanner(context),
          const SizedBox(height: 8),
        ],
        if (failed && !isStorageError)
          _buildErrorBanner(context, display.output ?? '执行失败'),
        if (display.call != null && display.call!.isNotEmpty) ...[
          _buildCodeBox(
            context,
            header: '参数',
            copyTooltip: display.copyLabel,
            text: display.call!,
            language: 'json',
            isCall: true,
            valueKey: ValueKey('tool-arguments-${record.id}'),
            controller: _inputController,
            onScroll: (n) => _trackFollowScroll(n, (f) => _followInput = f),
          ),
          if (hasOutput && (!failed || isStorageError))
            const SizedBox(height: 8),
        ],
        if (hasOutput && (!failed || isStorageError))
          _buildCodeBox(
            context,
            header: '结果',
            copyTooltip: '复制输出',
            text: display.output!,
            language: null,
            isCall: false,
            valueKey: ValueKey('tool-result-${record.id}'),
            controller: _outputController,
            onScroll: (n) => _trackFollowScroll(n, (f) => _followOutput = f),
          )
        else if (inFlight)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _buildRunningPlaceholder(record),
          ),
        if (extraArtifacts.isNotEmpty) ...[
          const SizedBox(height: 8),
          _buildArtifactList(context, record, extraArtifacts, display),
        ],
        if (display.metadata != null && display.metadata!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            display.metadata!,
            style: TextStyle(fontSize: 12, color: qy.ink2),
          ),
        ],
      ],
    );
  }

  /// 文件读写与 Diff 面板（read_file / write_file / edit_file）。
  Widget _buildFilePanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
    List<({Attachment artifact, String label})> artifacts,
  ) {
    final qy = context.qy;
    final path = _extractRecordPath(record) ?? '';
    final segments = path.split('/');
    final fileName = segments.isNotEmpty ? segments.last : path;
    final dirPath = segments.length > 1
        ? segments.sublist(0, segments.length - 1).join('/')
        : '';
    final hasDiff = display.diff != null;
    final lang = path.isEmpty
        ? null
        : ChatCodeHighlighter.languageForPath(path);
    final failed = record.status == ToolCallStatus.failed;
    final isStorageError = record.errorCode == 'storageError';
    final output = display.output ?? '';
    final readPage = record.toolName == 'read_file' && !hasDiff
        ? _ReadFilePage.parse(output, record.arguments['offset'])
        : null;

    if (failed && !hasDiff) {
      return Container(
        decoration: BoxDecoration(
          color: isStorageError ? qy.code : qy.errBg,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: isStorageError ? qy.line : qy.errBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: ToolPanelScrollBox(
          defaultMaxHeight: 240,
          previewMaxHeight: 108,
          pinnedMaxHeight: 420,
          scrollKey: PageStorageKey('tool-output-${record.id}'),
          controller: _outputController,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          onScrollNotification: (n) =>
              _trackFollowScroll(n, (f) => _followOutput = f),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isStorageError) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: QiaoyueIcon(
                    QiaoyueIcons.error,
                    size: 15,
                    color: qy.err,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: SelectionArea(
                  child: Text(
                    output.isEmpty ? '文件操作失败' : output,
                    key: ValueKey('tool-result-${record.id}'),
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 19,
                      color: isStorageError ? qy.ink : qy.err,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final imageArtifacts = artifacts.where((e) => e.artifact.isImage).toList();
    if (record.toolName == 'read_file' && imageArtifacts.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final entry in imageArtifacts)
            ToolScreenshotPreview(
              key: ValueKey('tool-artifact-${entry.artifact.id}'),
              attachment: entry.artifact,
              semanticsLabel: '查看图片',
              onOpen: widget.onOpenArtifact == null
                  ? null
                  : () => widget.onOpenArtifact!(entry.artifact),
              onOpenImage: widget.onOpenImage == null
                  ? null
                  : (tag) => widget.onOpenImage!(entry.artifact, tag),
            ),
        ],
      );
    }

    final readMedia = record.toolName == 'read_file'
        ? parseReadFileMediaResult(record)
        : null;
    if (readMedia != null) {
      final mediaArtifact = artifacts
          .where(
            (e) => readMedia.isAudio ? e.artifact.isAudio : e.artifact.isVideo,
          )
          .firstOrNull
          ?.artifact;
      return ToolReadMediaPanel(
        record: record,
        summary: readMedia,
        artifact: mediaArtifact,
        onOpenArtifact: widget.onOpenArtifact,
      );
    }

    final card = Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
            child: Row(
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: fileName,
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 18,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        if (dirPath.isNotEmpty)
                          TextSpan(
                            text: '  $dirPath',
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
                if (hasDiff && (_diffAdded > 0 || _diffRemoved > 0)) ...[
                  const SizedBox(width: 8),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '+$_diffAdded',
                          style: TextStyle(color: qy.addInk),
                        ),
                        const TextSpan(text: ' '),
                        TextSpan(
                          text: '−$_diffRemoved',
                          style: TextStyle(color: qy.delInk),
                        ),
                      ],
                    ),
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                ] else if (readPage?.rangeLabel case final range?) ...[
                  const SizedBox(width: 8),
                  Text(
                    range,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                ],
                IconButton(
                  tooltip: display.copyLabel,
                  onPressed: () => _copy(
                    context,
                    display.resolveCopyText() ?? output,
                    display.copyLabel,
                  ),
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
          if (hasDiff)
            _wrapFileHeightBox(
              display.diff!.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        '（空文件）',
                        style: TextStyle(fontSize: 12, color: qy.ink2),
                      ),
                    )
                  : display.diff!.length > 400
                  ? ToolDiffView(
                      lines: display.diff!,
                      language: lang,
                      showLineNumbers: record.toolName == 'write_file',
                      virtualizedHeight: _panelMaxHeight,
                      verticalController: _inputController,
                      scrollKey: PageStorageKey('tool-input-${record.id}'),
                      scrollable: _allowInnerScroll,
                      onScrollNotification: (n) =>
                          _trackFollowScroll(n, (f) => _followInput = f),
                    )
                  : NestedScrollArea(
                      scrollKey: PageStorageKey('tool-input-${record.id}'),
                      controller: _inputController,
                      scrollable: _allowInnerScroll,
                      onScrollNotification: (n) =>
                          _trackFollowScroll(n, (f) => _followInput = f),
                      child: ToolDiffView(
                        lines: display.diff!,
                        language: lang,
                        showLineNumbers: record.toolName == 'write_file',
                      ),
                    ),
            )
          else if (output.isNotEmpty)
            _wrapFileHeightBox(
              _buildFileCodeContent(
                context,
                record: record,
                code: readPage?.content ?? output,
                language: lang,
                startLine: readPage?.startLine,
                isEmptyRead: readPage != null && readPage.content.isEmpty,
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(12),
              child: _buildRunningPlaceholder(record),
            ),
          if (hasDiff && !failed && output.isNotEmpty && !_isWindowPreview) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                output,
                key: ValueKey('tool-result-${record.id}'),
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
              ),
            ),
          ],
        ],
      ),
    );

    if (failed && hasDiff && output.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isStorageError)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.innerAll,
                  border: Border.all(color: qy.line),
                ),
                child: Text(
                  output,
                  key: ValueKey('tool-result-${record.id}'),
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 18,
                    color: qy.ink,
                  ),
                ),
              ),
            )
          else ...[
            _buildErrorBanner(context, output),
            const SizedBox(height: 8),
          ],
          card,
        ],
      );
    }
    return card;
  }

  Widget _wrapFileHeightBox(Widget child) {
    if (_inRollingWindow) {
      return AnimatedMaxHeightBox(maxHeight: _panelMaxHeight, child: child);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: _panelMaxHeight),
      child: child,
    );
  }

  Widget _buildFileCodeContent(
    BuildContext context, {
    required ToolCallRecord record,
    required String code,
    required String? language,
    required int? startLine,
    required bool isEmptyRead,
  }) {
    final qy = context.qy;
    if (isEmptyRead) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          '（空文件）',
          key: ValueKey('tool-result-${record.id}'),
          style: TextStyle(fontSize: 12, color: qy.ink2),
        ),
      );
    }
    var lineCount = 1;
    for (var i = 0; i < code.length; i++) {
      if (code.codeUnitAt(i) == 0x0A) {
        lineCount++;
        if (lineCount > 120) break;
      }
    }
    if (lineCount > 120) {
      return ToolCodeView(
        code: code,
        language: language,
        startLine: startLine,
        textKey: ValueKey('tool-result-${record.id}'),
        virtualizedHeight: _panelMaxHeight,
        verticalController: _outputController,
        scrollKey: PageStorageKey('tool-output-${record.id}'),
        scrollable: _allowInnerScroll,
        onScrollNotification: (n) =>
            _trackFollowScroll(n, (f) => _followOutput = f),
      );
    }
    return NestedScrollArea(
      scrollKey: PageStorageKey('tool-output-${record.id}'),
      controller: _outputController,
      scrollable: _allowInnerScroll,
      onScrollNotification: (n) =>
          _trackFollowScroll(n, (f) => _followOutput = f),
      child: SelectionArea(
        child: ToolCodeView(
          code: code,
          language: language,
          startLine: startLine,
          textKey: ValueKey('tool-result-${record.id}'),
        ),
      ),
    );
  }

  /// 目录浏览面板（list_files）。
  Widget _buildListFilesPanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
  ) {
    final qy = context.qy;
    final dir = (record.arguments['path'] as String?) ?? '.';
    final output = display.output ?? '';
    if (record.status == ToolCallStatus.failed) {
      return _buildErrorBanner(context, output.isEmpty ? '无法列出目录' : output);
    }
    final lines = output
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty && ToolPresentation.isInFlight(record.status)) {
      return _buildRunningPlaceholder(record);
    }

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.workspace, size: 14, color: qy.ink2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dir,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink,
                    ),
                  ),
                ),
                Text(
                  '${lines.length} 项',
                  style: TextStyle(
                    fontSize: 12,
                    color: qy.ink2,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ],
            ),
          ),
          ToolPanelScrollBox.builder(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            fixedHeight: lines.length > 16,
            builder: (context, controller, physics) => ListView.separated(
              controller: controller,
              physics: physics,
              shrinkWrap: lines.length <= 16,
              primary: false,
              itemCount: lines.length,
              separatorBuilder: (_, _) =>
                  const QiaoyueDashedDivider(indent: 36, endIndent: 12),
              itemBuilder: (_, i) {
                final line = lines[i];
                final isDir = line.endsWith('/') || line.startsWith('d ');
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      QiaoyueIcon(
                        isDir ? QiaoyueIcons.folder : QiaoyueIcons.file,
                        size: 15,
                        color: qy.ink2,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          line,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.mono(
                            fontSize: 12.5,
                            height: 18,
                            color: qy.ink,
                          ),
                        ),
                      ),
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

  /// 正则与文件搜索面板（grep / find）。
  Widget _buildSearchPanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
  ) {
    final output = display.output ?? '';
    if (record.status == ToolCallStatus.failed) {
      return _buildErrorBanner(context, output.isEmpty ? '搜索失败' : output);
    }
    if (output.isEmpty && ToolPresentation.isInFlight(record.status)) {
      return _buildRunningPlaceholder(record);
    }
    final args = record.arguments;
    return ToolSearchPanel(
      findFiles: record.toolName == 'find',
      pattern: (args['pattern'] as String?) ?? '',
      scope: (args['path'] as String?) ?? '.',
      output: output,
      ignoreCase: args['ignoreCase'] == true,
      literal: args['literal'] == true,
    );
  }

  /// HTTP 请求面板（http_request）。
  Widget _buildHttpPanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
  ) {
    final qy = context.qy;
    final method = (record.arguments['method'] as String? ?? 'GET')
        .toUpperCase();
    final safeUrl = sanitizeHttpUrlForDisplay(
      (record.arguments['url'] as String?) ?? '',
    );
    final rawHeaders = record.arguments['headers'];
    final safeHeaders = rawHeaders is Map
        ? sanitizeHttpHeadersForDisplay(rawHeaders)
        : const <String, String>{};
    final rawBody = record.arguments['body'] as String? ?? '';
    final awaiting = record.status == ToolCallStatus.awaitingConfirmation;
    final output = awaiting ? '' : (display.output ?? '');
    final failed = record.status == ToolCallStatus.failed;
    final statusMatch = output.isEmpty
        ? null
        : RegExp(r'\b([1-5]\d\d)\b').firstMatch(output);
    final statusCode = int.tryParse(statusMatch?.group(1) ?? '');
    final okStatus = statusCode != null && statusCode < 400;

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.inkBtn,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    method,
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 15,
                      fontWeight: FontWeight.w600,
                      color: qy.onInkBtn,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    safeUrl,
                    key: ValueKey('tool-arguments-${record.id}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 17,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (awaiting && (safeHeaders.isNotEmpty || rawBody.isNotEmpty)) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 160,
              previewMaxHeight: 108,
              pinnedMaxHeight: 360,
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in safeHeaders.entries)
                    Text(
                      '${entry.key}: ${entry.value}',
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 17,
                        color: qy.ink2,
                      ),
                    ),
                  if (rawBody.isNotEmpty) ...[
                    if (safeHeaders.isNotEmpty) const SizedBox(height: 6),
                    Text(
                      rawBody,
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 17,
                        color: qy.ink,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (!awaiting && (statusCode != null || failed)) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 2, 2),
              child: Row(
                children: [
                  QiaoyueStatusPill(
                    label: statusCode != null ? 'HTTP $statusCode' : '请求失败',
                    tone: failed || !okStatus
                        ? QiaoyuePillTone.warning
                        : QiaoyuePillTone.ready,
                  ),
                  const Spacer(),
                  if (output.isNotEmpty)
                    IconButton(
                      tooltip: '复制响应',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      onPressed: () => _copy(context, output, '复制响应'),
                      icon: QiaoyueIcon(
                        QiaoyueIcons.copy,
                        size: 14,
                        color: qy.ink2,
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (output.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 220,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              scrollKey: PageStorageKey('tool-output-${record.id}'),
              controller: _outputController,
              padding: const EdgeInsets.all(10),
              child: SelectionArea(
                child: _buildHttpBody(context, record, output, failed),
              ),
            ),
          ] else if (!awaiting && ToolPresentation.isInFlight(record.status))
            Padding(
              padding: const EdgeInsets.all(12),
              child: _buildRunningPlaceholder(record),
            ),
        ],
      ),
    );
  }

  /// 响应回执首行是 `HTTP 200…` 状态摘要，其余为正文：正文按内容识别
  /// JSON / XML / HTML 并着色，状态行退为次要色（失败时为赭色）。
  Widget _buildHttpBody(
    BuildContext context,
    ToolCallRecord record,
    String output,
    bool failed,
  ) {
    final qy = context.qy;
    final style = QiaoyueTypography.mono(
      fontSize: 12,
      height: 18,
      color: qy.ink,
    );
    final key = ValueKey('tool-result-${record.id}');
    final newline = output.indexOf('\n');
    if (!output.startsWith('HTTP ') || newline < 0) {
      return Text(
        output,
        key: key,
        style: style.copyWith(color: failed ? qy.err : qy.ink),
      );
    }
    final body = output.substring(newline + 1);
    return HighlightedCodeText(
      output,
      key: key,
      style: style,
      highlightSpan: TextSpan(
        style: style,
        children: [
          TextSpan(
            text: output.substring(0, newline + 1),
            style: TextStyle(color: failed ? qy.err : qy.ink2),
          ),
          ChatCodeHighlighter.highlight(
            context,
            language: null,
            code: body,
            style: style,
          ),
        ],
      ),
    );
  }

  /// 打开应用面板（open_app）：纯色圆角字块（不仿绘第三方图标）+ 应用名 + 包名。
  Widget _buildOpenAppPanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
  ) {
    final qy = context.qy;
    final pkg =
        (record.arguments['packageName'] as String?) ?? (record.target ?? '');
    final resolved = widget.appName?.trim();
    final hasResolvedName =
        resolved != null &&
        resolved.isNotEmpty &&
        resolved != '应用名称不可用' &&
        resolved != '正在读取应用名称';
    final name = resolved != null && resolved.isNotEmpty ? resolved : '应用名称不可用';
    final letter = hasResolvedName ? resolved.substring(0, 1) : 'A';
    final failed = record.status == ToolCallStatus.failed;
    final card = Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: qy.track,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            alignment: Alignment.center,
            child: Text(
              letter.toUpperCase(),
              style: QiaoyueTypography.serif(
                fontSize: 18,
                height: 22,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                // 未获取到系统应用名称时不直接暴露原始包名。
                if (hasResolvedName && pkg.isNotEmpty)
                  Text(
                    pkg,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
              ],
            ),
          ),
          QiaoyueStatusPill(
            label: ToolPresentation.statusLabel(record.status),
            tone: failed
                ? QiaoyuePillTone.warning
                : record.status == ToolCallStatus.succeeded
                ? QiaoyuePillTone.ready
                : QiaoyuePillTone.progress,
          ),
        ],
      ),
    );
    if (!failed) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        card,
        const SizedBox(height: 8),
        _buildErrorBanner(context, display.output ?? '打开应用失败'),
      ],
    );
  }

  /// 截图与手势面板（capture_screen / perform_gestures / virtual display）。
  Widget _buildDeviceVisualPanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
    List<({Attachment artifact, String label})> artifacts,
  ) {
    final qy = context.qy;
    final images = artifacts.where((e) => e.artifact.isImage).toList();
    final actions = record.arguments['actions'] as List?;

    if (record.status == ToolCallStatus.failed) {
      return _buildErrorBanner(context, display.output ?? '设备操作失败');
    }

    final isVirtualDisplay =
        record.toolName == 'shizuku_display' ||
        record.toolName == 'root_display';
    final isCloseAction = record.arguments['action'] == 'close';
    final openVirtualDisplay = WorkbenchHostScope.openVirtualDisplayOf(context);
    final floatVirtualDisplay = WorkbenchHostScope.floatVirtualDisplayOf(
      context,
    );
    final showVirtualDisplayActions =
        isVirtualDisplay &&
        !isCloseAction &&
        record.status != ToolCallStatus.awaitingConfirmation &&
        (openVirtualDisplay != null || floatVirtualDisplay != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (images.isNotEmpty)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 118,
                decoration: BoxDecoration(
                  borderRadius: AppRadius.panelAll,
                  border: Border.all(color: qy.ink, width: 2.5),
                ),
                clipBehavior: Clip.antiAlias,
                child: ToolScreenshotPreview(
                  key: ValueKey('tool-artifact-${images.first.artifact.id}'),
                  attachment: images.first.artifact,
                  semanticsLabel: '查看截图',
                  padding: EdgeInsets.zero,
                  onOpen: widget.onOpenArtifact == null
                      ? null
                      : () => widget.onOpenArtifact!(images.first.artifact),
                  onOpenImage: widget.onOpenImage == null
                      ? null
                      : (tag) =>
                            widget.onOpenImage!(images.first.artifact, tag),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildGestureStepList(context, record, actions, display),
              ),
            ],
          )
        else
          _buildGestureStepList(context, record, actions, display),
        if (showVirtualDisplayActions) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              if (openVirtualDisplay != null)
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 36),
                    child: OutlinedButton.icon(
                      key: const ValueKey('vdisp-open-in-workbench'),
                      onPressed: openVirtualDisplay,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: qy.ink,
                        side: BorderSide(color: qy.outline),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        textStyle: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      icon: const QiaoyueIcon(QiaoyueIcons.workbench, size: 15),
                      label: const Text('工作台实时预览'),
                    ),
                  ),
                ),
              if (openVirtualDisplay != null && floatVirtualDisplay != null)
                const SizedBox(width: 8),
              if (floatVirtualDisplay != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 36),
                  child: OutlinedButton.icon(
                    key: const ValueKey('vdisp-open-floating-from-card'),
                    onPressed: floatVirtualDisplay,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: qy.ink,
                      side: BorderSide(color: qy.outline),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      textStyle: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    icon: const QiaoyueIcon(
                      QiaoyueIcons.floatingCard,
                      size: 15,
                    ),
                    label: const Text('悬浮窗'),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildGestureStepList(
    BuildContext context,
    ToolCallRecord record,
    List<dynamic>? actions,
    ToolCallDisplay display,
  ) {
    final qy = context.qy;
    final hasCall = display.call != null && display.call!.isNotEmpty;
    final hasOutput = display.output != null && display.output!.isNotEmpty;
    if (hasCall || (actions != null && actions.isNotEmpty)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasCall)
            _buildCodeBox(
              context,
              header: '手势步骤',
              copyTooltip: display.copyLabel,
              text: display.call!,
              language: null,
              isCall: true,
              valueKey: ValueKey('tool-arguments-${record.id}'),
              controller: _inputController,
              onScroll: (n) => _trackFollowScroll(n, (f) => _followInput = f),
            )
          else
            ToolPanelScrollBox(
              defaultMaxHeight: 220,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < actions!.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              color: qy.halo,
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${i + 1}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: qy.accent,
                                fontFeatures: QiaoyueTypography.tabularFeatures,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              actions[i] is Map
                                  ? '手势步骤（${(actions[i] as Map)['type'] ?? '自定义'}）'
                                  : '${actions[i]}',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 18 / 12.5,
                                color: qy.ink3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          if (hasOutput) ...[
            const SizedBox(height: 8),
            ToolPanelScrollBox(
              defaultMaxHeight: 200,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              child: Text(
                display.output!,
                key: ValueKey('tool-result-${record.id}'),
                style: TextStyle(
                  fontSize: 12.5,
                  height: 19 / 12.5,
                  color: qy.ink3,
                ),
              ),
            ),
          ],
        ],
      );
    }
    if (hasOutput) {
      return ToolPanelScrollBox(
        defaultMaxHeight: 220,
        previewMaxHeight: 108,
        pinnedMaxHeight: 420,
        child: Text(
          display.output!,
          key: ValueKey('tool-result-${record.id}'),
          style: TextStyle(fontSize: 12.5, height: 19 / 12.5, color: qy.ink3),
        ),
      );
    }
    if (ToolPresentation.isInFlight(record.status)) {
      return _buildRunningPlaceholder(record);
    }
    return const SizedBox.shrink();
  }

  /// MCP 工具卡片面板（MCP 墨底标牌 + 服务名 + 工具名 + 虚线参数表 + 结果）。
  Widget _buildMcpPanel(
    BuildContext context,
    ToolCallRecord record,
    ToolCallDisplay display,
  ) {
    final qy = context.qy;
    final rawTarget = record.target?.trim();
    final targetServer = rawTarget != null && rawTarget.contains(' · ')
        ? rawTarget.split(' · ').first.trim()
        : null;
    final serverName = (targetServer != null && targetServer.isNotEmpty)
        ? targetServer
        : (record.source?.id ?? 'MCP');
    final toolName = record.source?.originalName ?? record.toolName;
    final args = record.arguments;
    final output = display.output ?? '';

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.inkBtn,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'MCP',
                    style: QiaoyueTypography.mono(
                      fontSize: 10.5,
                      height: 14,
                      fontWeight: FontWeight.w600,
                      color: qy.onInkBtn,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  serverName,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    toolName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 17,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (args.isNotEmpty)
            ToolPanelScrollBox(
              defaultMaxHeight: 160,
              previewMaxHeight: output.isNotEmpty ? 72 : 108,
              pinnedMaxHeight: 240,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, entry) in args.entries.indexed) ...[
                    if (i > 0) const QiaoyueDashedDivider(),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 84,
                            child: Text(
                              entry.key,
                              style: QiaoyueTypography.mono(
                                fontSize: 11.5,
                                height: 17,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              entry.value is String
                                  ? entry.value as String
                                  : const JsonEncoder().convert(entry.value),
                              style: QiaoyueTypography.mono(
                                fontSize: 12,
                                height: 17,
                                color: qy.ink,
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
          if (output.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 200,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              padding: const EdgeInsets.all(10),
              child: SelectionArea(
                child: Text(
                  output,
                  key: ValueKey('tool-result-${record.id}'),
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 18,
                    color: record.status == ToolCallStatus.failed
                        ? qy.err
                        : qy.ink3,
                  ),
                ),
              ),
            ),
          ] else if (ToolPresentation.isInFlight(record.status))
            Padding(
              padding: const EdgeInsets.all(12),
              child: _buildRunningPlaceholder(record),
            ),
        ],
      ),
    );
  }

  Widget _buildGeneratedImageInline(
    BuildContext context,
    ToolCallRecord record,
    List<({Attachment artifact, String label})> artifacts,
  ) {
    final images = [
      for (final entry in artifacts)
        if (entry.artifact.isImage) entry.artifact,
    ];
    if (images.isEmpty) return const SizedBox.shrink();
    return GeneratedImageShowcase(
      record: record,
      artifacts: images,
      onOpenArtifact: widget.onOpenArtifact,
      onOpenImage: widget.onOpenImage,
      onOpenGallery: widget.onOpenGallery,
    );
  }

  Widget _buildGeneratedVideoInline(
    BuildContext context,
    ToolCallRecord record,
    List<({Attachment artifact, String label})> artifacts,
  ) {
    final videos = [
      for (final entry in artifacts)
        if (entry.artifact.isVideo) entry.artifact,
    ];
    final items = videos.isNotEmpty
        ? videos
        : [for (final entry in artifacts) entry.artifact];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          GeneratedVideoShowcase(
            record: record,
            artifact: items[i],
            onOpenArtifact: widget.onOpenArtifact,
          ),
        ],
      ],
    );
  }

  void _openReferenceGallery(List<Attachment> images, int initialIndex) {
    if (images.isEmpty) return;
    final safeIndex = initialIndex.clamp(0, images.length - 1);
    if (widget.onOpenGallery != null) {
      widget.onOpenGallery!(images, safeIndex, null);
      return;
    }
    final target = images[safeIndex];
    if (widget.onOpenImage != null) {
      widget.onOpenImage!(target, 'media-ref-${target.id}');
    } else if (widget.onOpenArtifact != null) {
      widget.onOpenArtifact!(target);
    }
  }

  Widget _buildRunningPlaceholder(ToolCallRecord record) {
    final label = switch (record.toolName) {
      'web_search' => '正在搜索网页…',
      r'$web_search' => '正在执行服务端搜索…',
      'web_fetch' => '正在读取网页…',
      'generate_image' => '正在生成图片…',
      'generate_video' => '正在生成视频…',
      _ => '正在${ToolPresentation.recordLabel(record)}…',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        QiaoyueShimmerText(
          label,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 10),
        const QiaoyueSkeletonBars(lines: 3),
      ],
    );
  }

  Widget _buildStorageErrorBanner(BuildContext context) {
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
            child: QiaoyueIcon(QiaoyueIcons.error, size: 15, color: qy.err),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              ToolPresentation.storageFailureMessage,
              style: TextStyle(
                fontSize: 12.5,
                height: 19 / 12.5,
                fontWeight: FontWeight.w500,
                color: qy.err,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context, String message) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.errBg,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.errBorder),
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
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: QiaoyueIcon(QiaoyueIcons.error, size: 15, color: qy.err),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SelectionArea(
                child: Text(
                  message,
                  key: ValueKey('tool-result-${widget.record.id}'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 19 / 12.5,
                    color: qy.err,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCodeBox(
    BuildContext context, {
    required String header,
    required String text,
    required String? language,
    required bool isCall,
    required Key valueKey,
    required ScrollController controller,
    required bool Function(ScrollNotification) onScroll,
    String? copyTooltip,
  }) {
    final qy = context.qy;
    final useMono = isCall || language != null;
    final style = useMono
        ? QiaoyueTypography.mono(fontSize: 12, height: 18, color: qy.ink)
        : TextStyle(fontSize: 12.5, height: 19 / 12.5, color: qy.ink);
    final tooltip = copyTooltip ?? '复制$header';
    final span = useMono
        ? _highlightedSpan(
            context,
            text: text,
            language: language,
            baseStyle: style,
            isCall: isCall,
          )
        : null;
    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 2, 0),
            child: Row(
              children: [
                Text(
                  header,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink2,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: tooltip,
                  onPressed: () => _copy(context, text, tooltip),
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
            defaultMaxHeight: 220,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            controller: controller,
            padding: const EdgeInsets.all(10),
            onScrollNotification: onScroll,
            child: SelectionArea(
              child: span != null
                  ? HighlightedCodeText(
                      text,
                      key: valueKey,
                      highlightSpan: span,
                      style: style,
                    )
                  : Text(text, key: valueKey, style: style),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArtifactList(
    BuildContext context,
    ToolCallRecord record,
    List<({Attachment artifact, String label})> artifacts,
    ToolCallDisplay display,
  ) {
    return Wrap(
      spacing: AppSpacing.s,
      runSpacing: AppSpacing.xs,
      children: [
        for (final (:artifact, :label) in artifacts)
          OutlinedButton.icon(
            key: ValueKey('tool-artifact-${artifact.id}'),
            style: AppControlStyle.secondaryOutlined(context, compact: true),
            icon: QiaoyueIcon(
              artifact.isImage
                  ? QiaoyueIcons.image
                  : artifact.isAudio
                  ? QiaoyueIcons.fileAudio
                  : artifact.isVideo
                  ? QiaoyueIcons.video
                  : QiaoyueIcons.attach,
              size: 15,
            ),
            label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: widget.onOpenArtifact == null
                ? null
                : () => widget.onOpenArtifact!(artifact),
          ),
      ],
    );
  }
}

Future<void> _copy(BuildContext context, String text, String label) async {
  String feedback;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    feedback = '已$label';
  } on PlatformException {
    feedback = '复制失败，请重试';
  }
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(buildAppSnackBar(content: Text(feedback)));
}

/// read_file 文本回执的展示投影：正文与 `[第 a–b 行；…]` 页脚分离，
/// 页脚折算为顶栏行范围，正文按首行行号显示行号列。
class _ReadFilePage {
  const _ReadFilePage(this.content, this.startLine, this.rangeLabel);

  static final _footer = RegExp(r'\n\n\[第 (\d+)–(\d+) 行；([^\]\n]*)\]$');

  final String content;
  final int startLine;
  final String? rangeLabel;

  /// 无页脚（旧记录或非文本结果）时整段视为正文，行号取调用参数 `offset`。
  static _ReadFilePage parse(String output, Object? offset) {
    final match = _footer.firstMatch(output);
    if (match == null) {
      return _ReadFilePage(
        output,
        offset is int && offset > 0 ? offset : 1,
        null,
      );
    }
    final first = int.parse(match.group(1)!);
    final last = int.parse(match.group(2)!);
    final more = !match.group(3)!.startsWith('已到结尾');
    return _ReadFilePage(
      output.substring(0, match.start),
      first,
      last < first ? null : '$first–$last 行${more ? ' · 未完' : ''}',
    );
  }
}
