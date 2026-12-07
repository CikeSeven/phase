import 'dart:convert';
import 'dart:math' as math;

import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/tool_source.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_diff.dart';
import '../tools/tool_presentation.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_call.dart';

/// 针脚条单针语义形态（对标交互原型 `.st.*`）。
enum StitchKind {
  /// 思考（6×6 空心圆）。
  think,

  /// 查阅 / 搜索 / 列表（6×3 短丝线）。
  read,

  /// 命令 / 执行 / 请求 / 操控（12×3 次墨长线）。
  act,

  /// 文件编辑 / 写入 / 记忆写入（12×3 主墨长线）。
  edit,

  /// 失败或中断（12×3 赭色长线）。
  fail,

  /// 拒绝或取消（12×3 虚线灰长线）。
  mute,

  /// 段间空白间隔（4dp）。
  gap,

  /// 运行中末端呼吸茜环（10×10 空心茜环）。
  cur,
}

/// 针脚条上的单针数据，携带所属段落与段内序号以计算 80 + i*28ms 错峰延迟。
class TurnStitch {
  const TurnStitch({
    required this.kind,
    required this.sectionIndex,
    required this.indexInSection,
  });

  final StitchKind kind;
  final int sectionIndex;
  final int indexInSection;

  int get delayMs => kind == StitchKind.gap || kind == StitchKind.cur
      ? 0
      : 80 + indexInSection * 28;
}

/// 产出汇总中的单个已改动文件（聚合本轮同一文件的全部 edit/write diff）。
class TurnOutcomeFile {
  const TurnOutcomeFile({
    required this.path,
    required this.fileName,
    required this.directory,
    required this.added,
    required this.removed,
    required this.toolCallIds,
  });

  final String path;
  final String fileName;
  final String directory;
  final int added;
  final int removed;
  final List<String> toolCallIds;
}

/// 查阅聚合行内的子项类别。
enum InspectKind {
  read,
  list,
  grep,
  find,
  info,
  memory,
  history,
  skill,
  mcpSearch,
  tasks,
  apps,
}

/// 查阅聚合行内的单条子项。
class InspectClusterItem {
  const InspectClusterItem({
    required this.toolCallId,
    required this.toolName,
    required this.kind,
    required this.label,
    required this.shortTarget,
    required this.isRunning,
    this.metric,
    this.record,
    this.streaming,
  });

  final String toolCallId;
  final String toolName;
  final InspectKind kind;
  final String label;
  final String shortTarget;
  final bool isRunning;
  final String? metric;
  final ToolCallRecord? record;
  final StreamingToolCall? streaming;
}

/// 编排段落内的一行步骤。
sealed class ChoreographyRow {
  const ChoreographyRow({
    required this.stableId,
    required this.isActive,
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.thread,
  });

  final String stableId;
  final bool isActive;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;

  ChoreographyRow withRails({
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  });
}

/// 连续只读/查阅工具聚合行（2 条及以上连续查阅合并为「查阅」行）。
class ClusterChoreographyRow extends ChoreographyRow {
  const ClusterChoreographyRow({
    required super.stableId,
    required super.isActive,
    required this.items,
    required this.summary,
    this.activeItemLabel,
    this.lastActiveItemLabel,
    super.topLine,
    super.bottomLine,
  });

  final List<InspectClusterItem> items;
  final String summary;
  final String? activeItemLabel;
  final String? lastActiveItemLabel;

  @override
  ClusterChoreographyRow withRails({
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ClusterChoreographyRow(
    stableId: stableId,
    isActive: isActive,
    items: items,
    summary: summary,
    activeItemLabel: activeItemLabel,
    lastActiveItemLabel: lastActiveItemLabel,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 段内紧随工具之后出现的紧凑思考行（`.r-think`，高 28dp，无图标）。
class InlineThinkingChoreographyRow extends ChoreographyRow {
  const InlineThinkingChoreographyRow({
    required super.stableId,
    required super.isActive,
    required this.reasoning,
    required this.streaming,
    this.startedAt,
    this.duration,
    super.topLine,
    super.bottomLine,
  });

  final String reasoning;
  final bool streaming;
  final DateTime? startedAt;
  final Duration? duration;

  @override
  InlineThinkingChoreographyRow withRails({
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => InlineThinkingChoreographyRow(
    stableId: stableId,
    isActive: isActive,
    reasoning: reasoning,
    streaming: streaming,
    startedAt: startedAt,
    duration: duration,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 独立工具行或抬升卡片（命令、编辑、确认、单独一次读取、网页/图像/MCP 等）。
class ToolChoreographyRow extends ChoreographyRow {
  const ToolChoreographyRow({
    required super.stableId,
    required super.isActive,
    required this.toolCallId,
    this.record,
    this.streaming,
    this.compactWhileRunning = false,
    super.topLine,
    super.bottomLine,
  });

  final String toolCallId;
  final ToolCallRecord? record;
  final StreamingToolCall? streaming;

  /// 单次只读查阅在运行中保持紧凑 36dp 单行，不强行抬升空白卡片（对齐原型 `readOne`）。
  final bool compactWhileRunning;

  @override
  ToolChoreographyRow withRails({
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ToolChoreographyRow(
    stableId: stableId,
    isActive: isActive,
    toolCallId: toolCallId,
    record: record,
    streaming: streaming,
    compactWhileRunning: compactWhileRunning,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 流式生成中途取消或中断的未完成工具提示行。
class IncompleteToolChoreographyRow extends ChoreographyRow {
  const IncompleteToolChoreographyRow({
    required super.stableId,
    required this.part,
    super.topLine,
    super.bottomLine,
  }) : super(isActive: false);

  final IncompleteToolCallPart part;

  @override
  IncompleteToolChoreographyRow withRails({
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => IncompleteToolChoreographyRow(
    stableId: stableId,
    part: part,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 一轮助手执行中的一个阶段段落（思考 + 旁白 + 工具步骤）。
class ChoreographySection {
  const ChoreographySection({
    required this.index,
    required this.stableId,
    required this.rows,
    required this.folded,
    required this.stitches,
    required this.stepCount,
    this.narration,
    this.narrationStreaming = false,
    this.thinking,
    this.thinkingStreaming = false,
    this.thinkingStartedAt,
    this.thinkingDuration,
    this.headerTopLine = QiaoyueLineTone.thread,
    this.headerBottomLine = QiaoyueLineTone.thread,
  });

  final int index;
  final String stableId;
  final String? narration;
  final bool narrationStreaming;
  final String? thinking;
  final bool thinkingStreaming;
  final DateTime? thinkingStartedAt;
  final Duration? thinkingDuration;
  final List<ChoreographyRow> rows;
  final bool folded;
  final List<StitchKind> stitches;
  final int stepCount;
  final QiaoyueLineTone headerTopLine;
  final QiaoyueLineTone headerBottomLine;

  bool get hasHeader =>
      (narration != null && narration!.trim().isNotEmpty) ||
      (thinking != null && thinking!.trim().isNotEmpty);

  bool get headerActive => thinkingStreaming || narrationStreaming;

  ChoreographySection copyWith({
    List<ChoreographyRow>? rows,
    QiaoyueLineTone? headerTopLine,
    QiaoyueLineTone? headerBottomLine,
  }) => ChoreographySection(
    index: index,
    stableId: stableId,
    rows: rows ?? this.rows,
    folded: folded,
    stitches: stitches,
    stepCount: stepCount,
    narration: narration,
    narrationStreaming: narrationStreaming,
    thinking: thinking,
    thinkingStreaming: thinkingStreaming,
    thinkingStartedAt: thinkingStartedAt,
    thinkingDuration: thinkingDuration,
    headerTopLine: headerTopLine ?? this.headerTopLine,
    headerBottomLine: headerBottomLine ?? this.headerBottomLine,
  );
}

/// 整轮助手消息的完整编排视图模型（纯函数计算，不依赖 BuildContext）。
class TurnChoreography {
  const TurnChoreography({
    required this.hasProcess,
    required this.sections,
    required this.foldedStitches,
    required this.foldedSectionCount,
    required this.foldedStepCount,
    required this.totalStepCount,
    required this.summaryText,
    required this.outcomeFiles,
    required this.outcomeAddedTotal,
    required this.outcomeRemovedTotal,
    required this.standaloneThinking,
    required this.headerBottomLine,
    required this.stitchTopLine,
    required this.stitchBottomLine,
    this.outcomeBottomLine = QiaoyueLineTone.thread,
    this.foldedDuration,
    this.totalDuration,
    this.failureNote,
    this.finalAnswer,
    this.finalAnswerStreaming = false,
  });

  /// 本轮是否包含工具调用过程（有过程则启用分段/针脚/产出条编排；纯问答保持极简直落）。
  final bool hasProcess;
  final List<ChoreographySection> sections;
  final List<TurnStitch> foldedStitches;
  final int foldedSectionCount;
  final int foldedStepCount;
  final int totalStepCount;
  final Duration? foldedDuration;
  final Duration? totalDuration;
  final String summaryText;
  final String? failureNote;
  final List<TurnOutcomeFile> outcomeFiles;
  final int outcomeAddedTotal;
  final int outcomeRemovedTotal;
  final String? finalAnswer;
  final bool finalAnswerStreaming;

  /// 无工具调用时的纯思考块（复用原型三行滚动视窗与紧凑思考行，不生成「0 步」针脚行）。
  final List<InlineThinkingChoreographyRow> standaloneThinking;

  final QiaoyueLineTone headerBottomLine;
  final QiaoyueLineTone stitchTopLine;
  final QiaoyueLineTone stitchBottomLine;
  final QiaoyueLineTone outcomeBottomLine;

  bool get hasStitchRow => hasProcess && foldedStitches.isNotEmpty;
  bool get hasOutcomeBar => outcomeFiles.isNotEmpty;
  bool get hasFinalAnswer =>
      finalAnswer != null && finalAnswer!.trim().isNotEmpty;
  bool get hasFoldedSections => sections.any((s) => s.folded);
}

/// 格式化中文时长（1 秒、42 秒、1 分 12 秒），数字与单位间保留半角空格。
String formatChoreographyDuration(Duration duration) {
  final totalSeconds = math.max(1, (duration.inMilliseconds / 1000).round());
  if (totalSeconds < 60) return '$totalSeconds 秒';
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return seconds == 0 ? '$minutes 分' : '$minutes 分 $seconds 秒';
}

/// 格式化运行中抬头计时时钟（`M:SS`，如 `0:18`、`1:04`）。
String formatTurnClock(Duration duration) {
  final totalSeconds = math.max(0, duration.inSeconds);
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// 判断内置工具是否属于可聚类的轻量只读查阅工具。
bool isClusterableInspectTool(
  String toolName, {
  ToolCallRecord? record,
  StreamingToolCall? streaming,
}) {
  if (record != null) {
    if (record.source?.kind == ToolSourceKind.mcp) return false;
    // 需确认、失败、拒绝、取消或图片读取不归入查阅聚类，独立突出展示。
    if (record.status == ToolCallStatus.awaitingConfirmation ||
        record.status == ToolCallStatus.failed ||
        record.status == ToolCallStatus.rejected ||
        record.status == ToolCallStatus.cancelled) {
      return false;
    }
    if (toolName == 'read_file' && _isImageReadRecord(record)) return false;
  }
  if (streaming != null && (streaming.isMcp || streaming.canElevate)) {
    return false;
  }
  return _inspectKindFor(toolName) != null;
}

/// 工具类型映射为针脚语义（与原型 `read / act / edit / fail / mute` 一一对应）。
StitchKind stitchKindForTool(
  String toolName, {
  ToolCallRecord? record,
  IncompleteToolCallPart? incomplete,
}) {
  if (incomplete != null) {
    return incomplete.reason == IncompleteToolCallReason.interrupted
        ? StitchKind.fail
        : StitchKind.mute;
  }
  if (record != null) {
    switch (record.status) {
      case ToolCallStatus.failed:
        return StitchKind.fail;
      case ToolCallStatus.rejected:
      case ToolCallStatus.cancelled:
        return StitchKind.mute;
      case ToolCallStatus.prepared:
      case ToolCallStatus.awaitingConfirmation:
      case ToolCallStatus.executing:
      case ToolCallStatus.succeeded:
        break;
    }
  }
  if (toolName == 'edit_file' ||
      toolName == 'write_file' ||
      toolName == 'write_memory') {
    return StitchKind.edit;
  }
  if (toolName == 'manage_skill') {
    final action = record?.arguments['action'] as String?;
    if (action == 'list') return StitchKind.read;
    if (action == 'create' ||
        action == 'update' ||
        action == 'delete' ||
        action == 'import_dir' ||
        action == 'import_github') {
      return StitchKind.edit;
    }
    return StitchKind.act;
  }
  if (toolName == 'manage_mcp') {
    final action = record?.arguments['action'] as String?;
    if (action == 'list') return StitchKind.read;
    if (action == 'add' ||
        action == 'update' ||
        action == 'remove' ||
        action == 'import_json') {
      return StitchKind.edit;
    }
    return StitchKind.act;
  }
  if (_inspectKindFor(toolName) != null ||
      toolName == 'web_search' ||
      toolName == 'web_fetch' ||
      toolName == 'inspect_ui') {
    return StitchKind.read;
  }
  return StitchKind.act;
}

/// 把一轮合并后的 [ChatMessage] 与工具状态实时编译为 [TurnChoreography]。
TurnChoreography compileTurnChoreography({
  required ChatMessage message,
  required bool isRunning,
  required bool isError,
  required bool showEndActions,
  bool isStopped = false,
  Map<String, ToolCallRecord> records = const {},
  Map<String, StreamingToolCall> streamingCalls = const {},
  DateTime? runCreatedAt,
  DateTime? runFinishedAt,
}) {
  final raw = _tokenizeParts(message);
  final lastToolIdx = raw.lastIndexWhere(
    (item) => item is _RawTool || item is _RawIncompleteTool,
  );
  final streaming = isRunning || message.status == MessageStatus.streaming;
  final totalDuration = _resolveTurnDuration(
    message: message,
    records: records,
    runCreatedAt: runCreatedAt,
    runFinishedAt: runFinishedAt,
    isRunning: streaming,
  );

  // 无工具调用：走极简问答路径（支持纯思考流式三行窗 + 回答，不显示 0 步针脚行）。
  if (lastToolIdx < 0) {
    return _compilePureAnswerTurn(
      message: message,
      raw: raw,
      streaming: streaming,
      isError: isError,
      showEndActions: showEndActions,
      totalDuration: totalDuration,
    );
  }

  // 分离过程段与尾部最终回答。
  final processEnd = _resolveProcessBoundary(
    raw: raw,
    lastToolIdx: lastToolIdx,
    streaming: streaming,
  );
  final processItems = raw.sublist(0, processEnd);
  final tailItems = raw.sublist(processEnd);

  final finalTextBuf = StringBuffer();
  for (final item in tailItems) {
    if (item is _RawText) {
      if (finalTextBuf.isNotEmpty) finalTextBuf.write('\n\n');
      finalTextBuf.write(item.text);
    }
  }
  final finalAnswer = finalTextBuf.isEmpty ? null : finalTextBuf.toString();
  final hasFinalAnswer = finalAnswer != null && finalAnswer.trim().isNotEmpty;

  final draftSections = _buildDraftSections(
    message: message,
    items: processItems,
    records: records,
    streamingCalls: streamingCalls,
    streaming: streaming,
    hasFinalAnswer: hasFinalAnswer,
  );

  final totalSections = draftSections.length;
  final builtSections = <ChoreographySection>[];
  final foldedStitches = <TurnStitch>[];
  var foldedSectionCount = 0;
  var foldedStepCount = 0;
  var totalStepCount = 0;
  DateTime? lastFoldedEnd;

  for (var i = 0; i < totalSections; i++) {
    final draft = draftSections[i];
    final isLastSection = i == totalSections - 1;
    final hasActiveTool = _sectionHasActiveTool(draft, records, streamingCalls);
    final onlyStoppedWithoutWork =
        totalSections == 1 &&
        !hasFinalAnswer &&
        (isStopped ||
            message.status == MessageStatus.cancelled ||
            message.status == MessageStatus.failed) &&
        !_sectionHasCompletedWork(draft, records);
    // 含活跃/待确认工具的段绝不收起；仅含取消/中断痕迹且无终答的单段保持直展；其余前置段或已收口段收进针脚行。
    final folded =
        !hasActiveTool &&
        !onlyStoppedWithoutWork &&
        (!streaming || hasFinalAnswer || !isLastSection);

    final rows = _buildSectionRows(
      draft: draft,
      records: records,
      streamingCalls: streamingCalls,
    );
    final sectionStitches = <StitchKind>[];
    if (draft.thinking != null && !draft.thinkingStreaming) {
      sectionStitches.add(StitchKind.think);
    }
    var sectionSteps = 0;
    for (final row in rows) {
      switch (row) {
        case ClusterChoreographyRow(:final items):
          for (final item in items) {
            sectionSteps++;
            if (!item.isRunning) {
              sectionStitches.add(
                stitchKindForTool(item.toolName, record: item.record),
              );
              if (folded) {
                lastFoldedEnd = _later(lastFoldedEnd, item.record?.finishedAt);
              }
            }
          }
        case InlineThinkingChoreographyRow(:final streaming):
          if (!streaming) sectionStitches.add(StitchKind.think);
        case ToolChoreographyRow(
          :final record,
          :final streaming,
          :final isActive,
        ):
          sectionSteps++;
          final name = record?.toolName ?? streaming?.toolName ?? '';
          if (!isActive && name.isNotEmpty) {
            sectionStitches.add(stitchKindForTool(name, record: record));
            if (folded) {
              lastFoldedEnd = _later(lastFoldedEnd, record?.finishedAt);
            }
          }
        case IncompleteToolChoreographyRow(:final part):
          sectionSteps++;
          sectionStitches.add(
            stitchKindForTool(part.toolName, incomplete: part),
          );
      }
    }

    totalStepCount += sectionSteps;
    if (folded && sectionStitches.isNotEmpty) {
      if (foldedStitches.isNotEmpty) {
        foldedStitches.add(
          TurnStitch(kind: StitchKind.gap, sectionIndex: i, indexInSection: 0),
        );
      }
      for (var k = 0; k < sectionStitches.length; k++) {
        foldedStitches.add(
          TurnStitch(
            kind: sectionStitches[k],
            sectionIndex: i,
            indexInSection: k,
          ),
        );
      }
      foldedSectionCount++;
      foldedStepCount += sectionSteps;
    }

    builtSections.add(
      ChoreographySection(
        index: i,
        stableId: 'section-${message.id}-$i',
        narration: draft.narration,
        narrationStreaming: draft.narrationStreaming,
        thinking: draft.thinking,
        thinkingStreaming: draft.thinkingStreaming,
        thinkingStartedAt: draft.thinkingStartedAt,
        thinkingDuration: draft.thinkingDuration,
        rows: rows,
        folded: folded,
        stitches: sectionStitches,
        stepCount: sectionSteps,
      ),
    );
  }

  if (streaming && foldedStitches.isNotEmpty) {
    foldedStitches.add(
      const TurnStitch(
        kind: StitchKind.cur,
        sectionIndex: -1,
        indexInSection: 0,
      ),
    );
  }

  // 计算整条结链上的丝线着色：通向活跃结的线段用茜色，运行中最后一结以下不画线。
  final hasTailBelowSections = hasFinalAnswer || isError || showEndActions;
  final wiredSections = _wireSectionRails(
    sections: builtSections,
    streaming: streaming,
    hasTailBelowSections: hasTailBelowSections,
    isError: isError,
  );

  // 汇总产出文件与增删行数。
  final outcomeFiles = _aggregateOutcomeFiles(raw, records);
  final outcomeAddedTotal = outcomeFiles.fold<int>(0, (s, f) => s + f.added);
  final outcomeRemovedTotal = outcomeFiles.fold<int>(
    0,
    (s, f) => s + f.removed,
  );

  // 汇总针脚行底部总结与失败说明。
  final (:summary, :failureNote) = _summarizeTurn(
    raw: raw,
    records: records,
    outcomeFileCount: outcomeFiles.length,
  );

  final startAnchor = runCreatedAt ?? message.createdAt;
  final foldedDuration =
      lastFoldedEnd != null && !lastFoldedEnd.isBefore(startAnchor)
      ? lastFoldedEnd.difference(startAnchor)
      : null;

  // 决定抬头下段线与针脚行上下线色调。
  final hasStitchRow = foldedStitches.isNotEmpty;
  final firstUnfoldedSection = wiredSections
      .where((s) => !s.folded)
      .firstOrNull;
  final firstActiveDirectly =
      streaming &&
      !hasStitchRow &&
      outcomeFiles.isEmpty &&
      firstUnfoldedSection != null &&
      _sectionFirstNodeActive(firstUnfoldedSection);
  final stitchBottomAccent =
      streaming &&
      outcomeFiles.isEmpty &&
      firstUnfoldedSection != null &&
      _sectionFirstNodeActive(firstUnfoldedSection);

  final hasBodyBelowHeader =
      hasStitchRow ||
      outcomeFiles.isNotEmpty ||
      wiredSections.isNotEmpty ||
      hasFinalAnswer ||
      isError ||
      showEndActions;

  final headerBottomLine = !hasBodyBelowHeader
      ? QiaoyueLineTone.none
      : firstActiveDirectly
      ? QiaoyueLineTone.accent
      : QiaoyueLineTone.thread;

  final hasAnythingBelowStitch =
      outcomeFiles.isNotEmpty ||
      wiredSections.any((s) => !s.folded) ||
      hasFinalAnswer ||
      isError ||
      showEndActions;

  final stitchBottomLine = !hasAnythingBelowStitch
      ? QiaoyueLineTone.none
      : stitchBottomAccent
      ? QiaoyueLineTone.accent
      : QiaoyueLineTone.thread;

  final outcomeBottomAccent =
      streaming &&
      outcomeFiles.isNotEmpty &&
      firstUnfoldedSection != null &&
      _sectionFirstNodeActive(firstUnfoldedSection);
  final hasAnythingBelowOutcome =
      wiredSections.any((s) => !s.folded) ||
      hasFinalAnswer ||
      isError ||
      showEndActions;
  final outcomeBottomLine = !hasAnythingBelowOutcome
      ? QiaoyueLineTone.none
      : outcomeBottomAccent
      ? QiaoyueLineTone.accent
      : QiaoyueLineTone.thread;

  return TurnChoreography(
    hasProcess: true,
    sections: wiredSections,
    foldedStitches: foldedStitches,
    foldedSectionCount: foldedSectionCount,
    foldedStepCount: foldedStepCount,
    totalStepCount: totalStepCount,
    foldedDuration: foldedDuration,
    totalDuration: totalDuration,
    summaryText: summary,
    failureNote: failureNote,
    outcomeFiles: outcomeFiles,
    outcomeAddedTotal: outcomeAddedTotal,
    outcomeRemovedTotal: outcomeRemovedTotal,
    finalAnswer: finalAnswer,
    finalAnswerStreaming: streaming && hasFinalAnswer,
    standaloneThinking: const [],
    headerBottomLine: headerBottomLine,
    stitchTopLine: QiaoyueLineTone.thread,
    stitchBottomLine: stitchBottomLine,
    outcomeBottomLine: outcomeBottomLine,
  );
}

TurnChoreography _compilePureAnswerTurn({
  required ChatMessage message,
  required List<_RawItem> raw,
  required bool streaming,
  required bool isError,
  required bool showEndActions,
  required Duration? totalDuration,
}) {
  final thinkingItems = <_RawThinking>[];
  final textBuf = StringBuffer();
  for (final item in raw) {
    if (item is _RawThinking) {
      thinkingItems.add(item);
    } else if (item is _RawText) {
      if (textBuf.isNotEmpty) textBuf.write('\n\n');
      textBuf.write(item.text);
    }
  }
  final finalAnswer = textBuf.isEmpty ? null : textBuf.toString();
  final hasFinalAnswer = finalAnswer != null && finalAnswer.trim().isNotEmpty;
  final onlyThinking = thinkingItems.length == 1;
  final lastRawIsThinking = raw.isNotEmpty && raw.last is _RawThinking;

  final standalone = <InlineThinkingChoreographyRow>[];
  for (var i = 0; i < thinkingItems.length; i++) {
    final item = thinkingItems[i];
    final isLast = i == thinkingItems.length - 1;
    final live =
        streaming &&
        isLast &&
        lastRawIsThinking &&
        item.parts.last.durationMs == null;
    final hasNext = !isLast || hasFinalAnswer || isError || showEndActions;
    standalone.add(
      InlineThinkingChoreographyRow(
        stableId: 'thinking-${message.id}-$i',
        isActive: live,
        reasoning: item.text,
        streaming: live,
        startedAt: item.parts.last.durationMs == null
            ? item.parts.last.startedAt
            : null,
        duration: _sumThinkingDuration(
          item.parts,
          fallbackMs: onlyThinking && !streaming
              ? message.thinkingDurationMs
              : null,
        ),
        topLine: live ? QiaoyueLineTone.accent : QiaoyueLineTone.thread,
        bottomLine: !hasNext
            ? QiaoyueLineTone.none
            : (isError && !hasFinalAnswer && isLast)
            ? QiaoyueLineTone.dashed
            : QiaoyueLineTone.thread,
      ),
    );
  }

  final hasBody =
      standalone.isNotEmpty || hasFinalAnswer || isError || showEndActions;
  final headerBottom = !hasBody
      ? QiaoyueLineTone.none
      : (isError && standalone.isEmpty && !hasFinalAnswer)
      ? QiaoyueLineTone.dashed
      : (standalone.isNotEmpty && standalone.first.isActive)
      ? QiaoyueLineTone.accent
      : (streaming && !hasFinalAnswer && standalone.isEmpty)
      ? QiaoyueLineTone.accent
      : QiaoyueLineTone.thread;

  return TurnChoreography(
    hasProcess: false,
    sections: const [],
    foldedStitches: const [],
    foldedSectionCount: 0,
    foldedStepCount: 0,
    totalStepCount: 0,
    totalDuration: totalDuration,
    summaryText: '',
    outcomeFiles: const [],
    outcomeAddedTotal: 0,
    outcomeRemovedTotal: 0,
    finalAnswer: finalAnswer,
    finalAnswerStreaming: streaming && hasFinalAnswer,
    standaloneThinking: standalone,
    headerBottomLine: headerBottom,
    stitchTopLine: QiaoyueLineTone.none,
    stitchBottomLine: QiaoyueLineTone.none,
  );
}

/// 确定哪些尾部项归入过程段、哪些归入最终回答。
int _resolveProcessBoundary({
  required List<_RawItem> raw,
  required int lastToolIdx,
  required bool streaming,
}) {
  final tailStart = lastToolIdx + 1;
  if (tailStart >= raw.length) return raw.length;
  final tail = raw.sublist(tailStart);

  // 非流式终态：工具之后的所有思考归入过程尾段以便纳入针脚与折叠，所有正文归入最终回答。
  if (!streaming) {
    var boundary = tailStart;
    while (boundary < raw.length && raw[boundary] is _RawThinking) {
      boundary++;
    }
    return boundary;
  }

  // 流式态：若尾部只有思考（尚未吐正文），留在过程段作为实时思考区块/思考行展示。
  final firstTextInTail = tail.indexWhere((e) => e is _RawText);
  if (firstTextInTail < 0) return raw.length;

  // 若尾部正文尚短且像过渡旁白（单行无 Markdown 结构且 ≤ 100 字），暂留在活动段抬头等待可能的工具调用；
  // 一旦出现换行、列表/标题/代码围栏或超过 100 字，立即转入最终回答槽位并自动收拢前置段。
  final tailText = (tail[firstTextInTail] as _RawText).text.trim();
  if (_looksLikeIntermediateNarration(tailText) &&
      firstTextInTail == tail.length - 1) {
    return raw.length;
  }

  // 思考留在过程段，正式回答从第一个正文块开始。
  return tailStart + firstTextInTail;
}

bool _looksLikeIntermediateNarration(String text) {
  if (text.isEmpty || text.length > 100) return false;
  if (text.contains('\n')) return false;
  if (text.startsWith('#') ||
      text.startsWith('- ') ||
      text.startsWith('* ') ||
      text.startsWith('```') ||
      text.startsWith('|')) {
    return false;
  }
  return true;
}

List<_DraftSection> _buildDraftSections({
  required ChatMessage message,
  required List<_RawItem> items,
  required Map<String, ToolCallRecord> records,
  required Map<String, StreamingToolCall> streamingCalls,
  required bool streaming,
  required bool hasFinalAnswer,
}) {
  final sections = <_DraftSection>[];
  _DraftSection? current;

  _DraftSection openNew() {
    final s = _DraftSection();
    sections.add(s);
    current = s;
    return s;
  }

  var thinkingCount = 0;
  for (final item in items) {
    if (item is _RawThinking) thinkingCount++;
  }
  final onlyThinking = thinkingCount == 1;
  var inlineThinkOrdinal = 0;

  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final isLastProcessItem = i == items.length - 1 && !hasFinalAnswer;

    switch (item) {
      case _RawThinking():
        final live =
            streaming &&
            isLastProcessItem &&
            item.parts.last.durationMs == null;
        final duration = _sumThinkingDuration(
          item.parts,
          fallbackMs: onlyThinking && !streaming
              ? message.thinkingDurationMs
              : null,
        );
        final startedAt = item.parts.last.durationMs == null
            ? item.parts.last.startedAt
            : null;
        final next = i + 1 < items.length ? items[i + 1] : null;
        final followedByNarration = next is _RawText;

        if (current == null) {
          openNew()
            ..thinking = item.text
            ..thinkingStreaming = live
            ..thinkingStartedAt = startedAt
            ..thinkingDuration = duration;
        } else if (current!.entries.isEmpty &&
            current!.thinking == null &&
            current!.narration == null) {
          current!
            ..thinking = item.text
            ..thinkingStreaming = live
            ..thinkingStartedAt = startedAt
            ..thinkingDuration = duration;
        } else if (followedByNarration ||
            (!_lastToolFailed(current!, records) &&
                current!.entries.isNotEmpty &&
                _hasSubstantiveWork(current!, records))) {
          // 紧接旁白或已完成一个完整阶段后进入下一轮思考：自动开启新段并收起上一段。
          openNew()
            ..thinking = item.text
            ..thinkingStreaming = live
            ..thinkingStartedAt = startedAt
            ..thinkingDuration = duration;
        } else {
          // 失败后或同阶段内补充思考：作为紧凑段内思考行（`.r-think`）留在当前段内。
          current!.entries.add(
            _DraftInlineThinking(
              stableId: 'inline-think-${message.id}-${inlineThinkOrdinal++}',
              reasoning: item.text,
              streaming: live,
              startedAt: startedAt,
              duration: duration,
            ),
          );
        }

      case _RawText():
        final live = streaming && isLastProcessItem;
        if (current == null ||
            current!.entries.isNotEmpty ||
            current!.narration != null) {
          openNew()
            ..narration = item.text.trim()
            ..narrationStreaming = live;
        } else {
          current!
            ..narration = item.text.trim()
            ..narrationStreaming = live;
        }

      case _RawTool(:final toolCallId):
        current ??= openNew();
        current!.entries.add(_DraftTool(toolCallId));

      case _RawIncompleteTool(:final part, :final ordinal):
        current ??= openNew();
        current!.entries.add(
          _DraftIncompleteTool(
            stableId: 'incomplete-tool-${message.id}-${part.partId ?? ordinal}',
            part: part,
          ),
        );
    }
  }

  return sections;
}

bool _lastToolFailed(
  _DraftSection section,
  Map<String, ToolCallRecord> records,
) {
  for (var i = section.entries.length - 1; i >= 0; i--) {
    final entry = section.entries[i];
    if (entry is _DraftTool) {
      final status = records[entry.toolCallId]?.status;
      return status == ToolCallStatus.failed ||
          status == ToolCallStatus.rejected ||
          status == ToolCallStatus.cancelled;
    }
    if (entry is _DraftIncompleteTool) return true;
  }
  return false;
}

bool _hasSubstantiveWork(
  _DraftSection section,
  Map<String, ToolCallRecord> records,
) {
  var completedTools = 0;
  for (final entry in section.entries) {
    if (entry is _DraftTool) {
      final rec = records[entry.toolCallId];
      if (rec != null && rec.status == ToolCallStatus.succeeded) {
        completedTools++;
        if (rec.toolName == 'shell' ||
            rec.toolName == 'android_shell' ||
            rec.toolName == 'root_device' ||
            rec.toolName == 'edit_file' ||
            rec.toolName == 'write_file' ||
            rec.toolName == 'mcp_call' ||
            ((rec.toolName == 'manage_skill' || rec.toolName == 'manage_mcp') &&
                rec.arguments['action'] != 'list')) {
          return true;
        }
      }
    }
  }
  return completedTools >= 2;
}

bool _sectionHasActiveTool(
  _DraftSection section,
  Map<String, ToolCallRecord> records,
  Map<String, StreamingToolCall> streamingCalls,
) {
  for (final entry in section.entries) {
    if (entry is _DraftTool) {
      final rec = records[entry.toolCallId];
      if (rec != null &&
          (rec.status == ToolCallStatus.prepared ||
              rec.status == ToolCallStatus.executing ||
              rec.status == ToolCallStatus.awaitingConfirmation)) {
        return true;
      }
      if (rec == null && streamingCalls.containsKey(entry.toolCallId)) {
        return true;
      }
    }
  }
  return false;
}

bool _sectionHasCompletedWork(
  _DraftSection section,
  Map<String, ToolCallRecord> records,
) {
  for (final entry in section.entries) {
    if (entry is _DraftTool) {
      final rec = records[entry.toolCallId];
      if (rec != null &&
          (rec.status == ToolCallStatus.succeeded ||
              rec.status == ToolCallStatus.failed ||
              rec.status == ToolCallStatus.rejected)) {
        return true;
      }
    }
  }
  return false;
}

List<ChoreographyRow> _buildSectionRows({
  required _DraftSection draft,
  required Map<String, ToolCallRecord> records,
  required Map<String, StreamingToolCall> streamingCalls,
}) {
  final rows = <ChoreographyRow>[];
  final pendingCluster = <InspectClusterItem>[];

  void flushCluster() {
    if (pendingCluster.isEmpty) return;
    if (pendingCluster.length == 1) {
      final single = pendingCluster.single;
      rows.add(
        ToolChoreographyRow(
          stableId: 'tool-${single.toolCallId}',
          isActive: single.isRunning,
          toolCallId: single.toolCallId,
          record: single.record,
          streaming: single.streaming,
          compactWhileRunning: true,
        ),
      );
    } else {
      final items = List<InspectClusterItem>.unmodifiable(pendingCluster);
      final running = items.any((it) => it.isRunning);
      final activeItem = items.where((it) => it.isRunning).lastOrNull;
      rows.add(
        ClusterChoreographyRow(
          stableId: 'cluster-${items.first.toolCallId}',
          isActive: running,
          items: items,
          summary: buildClusterSummary(items),
          activeItemLabel: activeItem?.label,
          lastActiveItemLabel: activeItem?.label ?? items.last.label,
        ),
      );
    }
    pendingCluster.clear();
  }

  for (final entry in draft.entries) {
    switch (entry) {
      case _DraftInlineThinking():
        flushCluster();
        rows.add(
          InlineThinkingChoreographyRow(
            stableId: entry.stableId,
            isActive: entry.streaming,
            reasoning: entry.reasoning,
            streaming: entry.streaming,
            startedAt: entry.startedAt,
            duration: entry.duration,
          ),
        );
      case _DraftIncompleteTool():
        flushCluster();
        rows.add(
          IncompleteToolChoreographyRow(
            stableId: entry.stableId,
            part: entry.part,
          ),
        );
      case _DraftTool(:final toolCallId):
        final record = records[toolCallId];
        final streaming = streamingCalls[toolCallId];
        final toolName = record?.toolName ?? streaming?.toolName;
        if (toolName != null &&
            isClusterableInspectTool(
              toolName,
              record: record,
              streaming: streaming,
            )) {
          pendingCluster.add(
            _buildInspectItem(
              toolCallId: toolCallId,
              toolName: toolName,
              record: record,
              streaming: streaming,
            ),
          );
        } else {
          flushCluster();
          final active = record != null
              ? ToolPresentation.isInFlight(record.status)
              : (streaming?.isActive ?? false);
          rows.add(
            ToolChoreographyRow(
              stableId: 'tool-$toolCallId',
              isActive: active,
              toolCallId: toolCallId,
              record: record,
              streaming: streaming,
            ),
          );
        }
    }
  }
  flushCluster();
  return rows;
}

InspectClusterItem _buildInspectItem({
  required String toolCallId,
  required String toolName,
  ToolCallRecord? record,
  StreamingToolCall? streaming,
}) {
  final kind = _inspectKindFor(toolName) ?? InspectKind.read;
  final args = record?.arguments ?? const <String, dynamic>{};
  final rawTarget = _inspectTarget(toolName, args, streaming);
  final shortTarget = _shortInspectTarget(kind, rawTarget);
  final label = _inspectLabel(toolName, kind, rawTarget, args, streaming);
  final running = record != null
      ? ToolPresentation.isInFlight(record.status)
      : (streaming?.isActive ?? true);
  final metric = running || record == null ? null : _inspectMetric(record);
  return InspectClusterItem(
    toolCallId: toolCallId,
    toolName: toolName,
    kind: kind,
    label: label,
    shortTarget: shortTarget,
    isRunning: running,
    metric: metric,
    record: record,
    streaming: streaming,
  );
}

InspectKind? _inspectKindFor(String toolName) => switch (toolName) {
  'read_file' => InspectKind.read,
  'list_files' => InspectKind.list,
  'grep' => InspectKind.grep,
  'find' => InspectKind.find,
  'system_info' => InspectKind.info,
  'read_memory' => InspectKind.memory,
  'read_history' => InspectKind.history,
  'read_skill' => InspectKind.skill,
  'mcp_search' => InspectKind.mcpSearch,
  'task_list' => InspectKind.tasks,
  'list_apps' => InspectKind.apps,
  _ => null,
};

String _inspectTarget(
  String toolName,
  Map<String, dynamic> args,
  StreamingToolCall? streaming,
) {
  if (streaming?.target case final String target when target.isNotEmpty) {
    return target;
  }
  return switch (toolName) {
    'read_file' => (args['path'] as String?) ?? '',
    'list_files' => (args['path'] as String?) ?? '.',
    'grep' || 'find' => (args['pattern'] as String?) ?? '',
    'read_memory' => (args['query'] as String?) ?? '',
    'read_skill' => ((args['name'] ?? args['skillId']) as String?) ?? '',
    'mcp_search' => ((args['query'] ?? args['server']) as String?) ?? '',
    _ => '',
  };
}

String _shortInspectTarget(InspectKind kind, String target) {
  final cleaned = target.trim();
  if (cleaned.isEmpty) return '';
  if (kind == InspectKind.read) {
    final parts = cleaned.split('/').where((s) => s.isNotEmpty).toList();
    return parts.isEmpty ? cleaned : parts.last;
  }
  if (kind == InspectKind.list) {
    if (cleaned == '.') return './';
    return cleaned.endsWith('/') ? cleaned : '$cleaned/';
  }
  return cleaned;
}

String _inspectLabel(
  String toolName,
  InspectKind kind,
  String target,
  Map<String, dynamic> args,
  StreamingToolCall? streaming,
) {
  final desc =
      streaming?.description ??
      (args['description'] is String
          ? (args['description'] as String).trim()
          : null);
  if (desc != null && desc.isNotEmpty) return desc;
  return switch (kind) {
    InspectKind.read => target.isEmpty ? '读取文件' : '读取 $target',
    InspectKind.list => '列出 ${_shortInspectTarget(InspectKind.list, target)}',
    InspectKind.grep => target.isEmpty ? '搜索内容' : '搜索「$target」',
    InspectKind.find => target.isEmpty ? '查找文件' : '查找「$target」',
    InspectKind.info => '查看时间与时区',
    InspectKind.memory => target.isEmpty ? '检索记忆' : '检索「$target」',
    InspectKind.history => '读取历史详情',
    InspectKind.skill => target.isEmpty ? '读取 Skill' : '读取 Skill $target',
    InspectKind.mcpSearch => target.isEmpty ? '搜索 MCP 工具' : '搜索 MCP「$target」',
    InspectKind.tasks => '查看后台任务',
    InspectKind.apps => '获取应用列表',
  };
}

String? _inspectMetric(ToolCallRecord record) {
  final raw = record.result;
  if (raw == null || raw.isEmpty) return null;
  switch (record.toolName) {
    case 'read_file':
      final text = _extractReadText(raw);
      if (text == null || text.isEmpty) return null;
      final lineCount = '\n'.allMatches(text.trimRight()).length + 1;
      return '$lineCount 行';
    case 'list_files':
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final total = decoded['total'];
          if (total is num) return '${total.toInt()} 项';
          final files = decoded['files'];
          if (files is List) return '${files.length} 项';
        }
      } on FormatException {
        // 退化按行计数
      }
      final lines = raw.split('\n').where((l) => l.trim().isNotEmpty).length;
      return '$lines 项';
    case 'grep':
      final lines = raw
          .split('\n')
          .map((l) => l.trim())
          .where(
            (l) =>
                l.isNotEmpty &&
                !l.startsWith('…') &&
                !l.startsWith('未找到') &&
                !l.startsWith('共 '),
          )
          .length;
      return '$lines 处';
    case 'find':
      final lines = raw
          .split('\n')
          .map((l) => l.trim())
          .where(
            (l) => l.isNotEmpty && !l.startsWith('…') && !l.startsWith('未找到'),
          )
          .length;
      return '$lines 项';
    case 'system_info':
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final tz = decoded['timezone'] ?? decoded['timeZone'];
          if (tz is String && tz.isNotEmpty) return tz;
        }
      } on FormatException {
        // 纯文本忽略
      }
      return null;
    case 'task_list':
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic> && decoded['tasks'] is List) {
          return '${(decoded['tasks'] as List).length} 项';
        }
      } on FormatException {
        // 忽略
      }
      return null;
    case 'read_skill':
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic> && decoded['content'] is String) {
          final content = (decoded['content'] as String).trimRight();
          if (content.isEmpty) return null;
          final lineCount = '\n'.allMatches(content).length + 1;
          return '$lineCount 行';
        }
      } on FormatException {
        // 忽略
      }
      return null;
    case 'mcp_search':
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic> && decoded['totalMatches'] is num) {
          final count = (decoded['totalMatches'] as num).toInt();
          return count == 0 ? '无匹配' : '$count 个';
        }
      } on FormatException {
        // 忽略
      }
      return null;
  }
  return null;
}

String? _extractReadText(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic> && decoded['text'] is String) {
      return decoded['text'] as String;
    }
  } on FormatException {
    return raw;
  }
  return raw;
}

/// 生成「查阅」聚合行摘要（对标原型 `clusterSum`：如 `读 5 个文件，列出 src/，搜索 cron`）。
String buildClusterSummary(List<InspectClusterItem> items) {
  final done = items.where((it) => !it.isRunning).toList();
  final source = done.isEmpty ? items : done;
  final parts = <String>[];

  final reads = source.where((it) => it.kind == InspectKind.read).toList();
  if (reads.length == 1) {
    final target = reads.first.shortTarget;
    parts.add(target.isEmpty ? '读 1 个文件' : '读 $target');
  } else if (reads.length > 1) {
    parts.add('读 ${reads.length} 个文件');
  }

  for (final item in source.where((it) => it.kind == InspectKind.list)) {
    parts.add('列出 ${item.shortTarget.isEmpty ? './' : item.shortTarget}');
  }
  final greps = source.where((it) => it.kind == InspectKind.grep).toList();
  if (greps.length == 1) {
    parts.add(
      greps.first.shortTarget.isEmpty
          ? '搜索内容'
          : '搜索 ${greps.first.shortTarget}',
    );
  } else if (greps.length > 1) {
    parts.add('搜索 ${greps.length} 次');
  }
  final finds = source.where((it) => it.kind == InspectKind.find).toList();
  if (finds.length == 1) {
    parts.add(
      finds.first.shortTarget.isEmpty
          ? '查找文件'
          : '查找 ${finds.first.shortTarget}',
    );
  } else if (finds.length > 1) {
    parts.add('查找 ${finds.length} 次');
  }
  if (source.any((it) => it.kind == InspectKind.info)) {
    parts.add('查看时区');
  }
  if (source.any((it) => it.kind == InspectKind.memory)) {
    parts.add('检索记忆');
  }
  if (source.any((it) => it.kind == InspectKind.history)) {
    parts.add('查阅历史');
  }
  if (source.any((it) => it.kind == InspectKind.skill)) {
    parts.add('读取 Skill');
  }
  if (source.any((it) => it.kind == InspectKind.mcpSearch)) {
    parts.add('搜索 MCP');
  }
  if (source.any((it) => it.kind == InspectKind.tasks)) {
    parts.add('查看任务');
  }
  if (source.any((it) => it.kind == InspectKind.apps)) {
    parts.add('查看应用');
  }

  return parts.isEmpty ? '…' : parts.join('，');
}

List<ChoreographySection> _wireSectionRails({
  required List<ChoreographySection> sections,
  required bool streaming,
  required bool hasTailBelowSections,
  required bool isError,
}) {
  // 把全部段的抬头与步骤排成有序结链，按原型公式推导每段丝线的上下色调。
  final nodes = <({bool active, bool failed, bool confirming})>[];
  final headerNodeIndices = <int, int>{};
  final rowNodeIndices = <(int, int), int>{};

  for (var si = 0; si < sections.length; si++) {
    final s = sections[si];
    if (s.hasHeader) {
      headerNodeIndices[si] = nodes.length;
      nodes.add((
        active: streaming && s.headerActive,
        failed: false,
        confirming: false,
      ));
    }
    for (var ri = 0; ri < s.rows.length; ri++) {
      final row = s.rows[ri];
      var failed = false;
      var confirming = false;
      if (row is ToolChoreographyRow) {
        final st = row.record?.status;
        failed = st == ToolCallStatus.failed;
        confirming = st == ToolCallStatus.awaitingConfirmation;
      } else if (row is IncompleteToolChoreographyRow) {
        failed = row.part.reason == IncompleteToolCallReason.interrupted;
      }
      rowNodeIndices[(si, ri)] = nodes.length;
      nodes.add((
        active: streaming && row.isActive,
        failed: failed,
        confirming: confirming,
      ));
    }
  }

  QiaoyueLineTone topFor(int idx) {
    final n = nodes[idx];
    return n.active ? QiaoyueLineTone.accent : QiaoyueLineTone.thread;
  }

  QiaoyueLineTone bottomFor(int idx) {
    final n = nodes[idx];
    final isLast = idx == nodes.length - 1;
    if (n.confirming) return QiaoyueLineTone.none;
    if (streaming && isLast && !hasTailBelowSections) {
      return QiaoyueLineTone.none;
    }
    if (isLast && !hasTailBelowSections) return QiaoyueLineTone.none;
    if (!isLast && nodes[idx + 1].active) return QiaoyueLineTone.accent;
    if (n.failed && isLast && isError) return QiaoyueLineTone.dashed;
    return QiaoyueLineTone.thread;
  }

  return [
    for (var si = 0; si < sections.length; si++)
      sections[si].copyWith(
        headerTopLine: headerNodeIndices.containsKey(si)
            ? topFor(headerNodeIndices[si]!)
            : QiaoyueLineTone.thread,
        headerBottomLine: headerNodeIndices.containsKey(si)
            ? bottomFor(headerNodeIndices[si]!)
            : QiaoyueLineTone.thread,
        rows: [
          for (var ri = 0; ri < sections[si].rows.length; ri++)
            sections[si].rows[ri].withRails(
              topLine: topFor(rowNodeIndices[(si, ri)]!),
              bottomLine: bottomFor(rowNodeIndices[(si, ri)]!),
            ),
        ],
      ),
  ];
}

bool _sectionFirstNodeActive(ChoreographySection section) {
  if (section.hasHeader) return section.headerActive;
  if (section.rows.isNotEmpty) return section.rows.first.isActive;
  return false;
}

List<TurnOutcomeFile> _aggregateOutcomeFiles(
  List<_RawItem> raw,
  Map<String, ToolCallRecord> records,
) {
  final orderedPaths = <String>[];
  final acc = <String, _OutcomeAccumulator>{};

  for (final item in raw) {
    if (item is! _RawTool) continue;
    final rec = records[item.toolCallId];
    if (rec == null || rec.status != ToolCallStatus.succeeded) continue;
    if (rec.toolName != 'edit_file' && rec.toolName != 'write_file') continue;
    final rawPath = (rec.arguments['path'] as String?)?.trim() ?? '';
    if (rawPath.isEmpty) continue;

    final display = ToolCallDisplay.fromRecord(rec);
    final diff = display.diff;
    var added = 0;
    var removed = 0;
    if (diff != null) {
      for (final line in diff) {
        if (line.kind == ToolDiffKind.added) {
          added++;
        } else if (line.kind == ToolDiffKind.removed) {
          removed++;
        }
      }
    }

    final existing = acc[rawPath];
    if (existing != null) {
      existing.added += added;
      existing.removed += removed;
      existing.toolCallIds.add(rec.id);
    } else {
      orderedPaths.add(rawPath);
      final split = _splitFilePath(rawPath);
      acc[rawPath] = _OutcomeAccumulator(
        path: rawPath,
        fileName: split.fileName,
        directory: split.directory,
        added: added,
        removed: removed,
        toolCallIds: [rec.id],
      );
    }
  }

  return [
    for (final path in orderedPaths)
      TurnOutcomeFile(
        path: acc[path]!.path,
        fileName: acc[path]!.fileName,
        directory: acc[path]!.directory,
        added: acc[path]!.added,
        removed: acc[path]!.removed,
        toolCallIds: List.unmodifiable(acc[path]!.toolCallIds),
      ),
  ];
}

({String fileName, String directory}) _splitFilePath(String path) {
  final normalized = path.replaceAll('\\', '/');
  final slash = normalized.lastIndexOf('/');
  if (slash < 0) return (fileName: normalized, directory: '');
  return (
    fileName: normalized.substring(slash + 1),
    directory: normalized.substring(0, slash + 1),
  );
}

({String summary, String? failureNote}) _summarizeTurn({
  required List<_RawItem> raw,
  required Map<String, ToolCallRecord> records,
  required int outcomeFileCount,
}) {
  var filesRead = 0;
  var searches = 0;
  var commands = 0;
  var edits = 0;
  var webFetches = 0;
  var httpRequests = 0;
  var deviceActions = 0;
  var otherTools = 0;
  var failedCommands = 0;
  var failedOthers = 0;
  var succeededCommandAfterFail = false;
  var succeededAnyAfterFail = false;

  for (final item in raw) {
    if (item is _RawIncompleteTool &&
        item.part.reason == IncompleteToolCallReason.interrupted) {
      failedOthers++;
      continue;
    }
    if (item is! _RawTool) continue;
    final rec = records[item.toolCallId];
    if (rec == null) continue;
    final status = rec.status;
    if (status == ToolCallStatus.rejected ||
        status == ToolCallStatus.cancelled ||
        ToolPresentation.isInFlight(status)) {
      continue;
    }
    final isCmd = StreamingToolCall.isCommandTool(rec.toolName);
    if (status == ToolCallStatus.failed) {
      if (isCmd) {
        failedCommands++;
      } else {
        failedOthers++;
      }
      if (isCmd) commands++;
      continue;
    }
    // succeeded
    if (failedCommands > 0 && isCmd) succeededCommandAfterFail = true;
    if (failedCommands + failedOthers > 0) succeededAnyAfterFail = true;

    switch (rec.toolName) {
      case 'read_file':
        filesRead++;
      case 'grep' || 'find' || 'web_search' || 'mcp_search':
        searches++;
      case 'shell' || 'android_shell' || 'root_device':
        commands++;
      case 'edit_file' || 'write_file':
        edits++;
      case 'web_fetch':
        webFetches++;
      case 'http_request':
        httpRequests++;
      case 'open_app' ||
          'capture_screen' ||
          'perform_gestures' ||
          'shizuku_display' ||
          'root_display' ||
          'click_node' ||
          'scroll' ||
          'input_text':
        deviceActions++;
      case 'list_files' || 'system_info':
        // 辅助探索不单独占摘要字数，若全轮只有它们再兜底
        break;
      default:
        otherTools++;
    }
  }

  final parts = <String>[
    if (filesRead > 0) '读 $filesRead 个文件',
    if (searches > 0) '搜索 $searches 次',
    if (commands > 0) '$commands 条命令',
    if (outcomeFileCount > 0)
      '改 $outcomeFileCount 个文件'
    else if (edits > 0)
      '改 $edits 个文件',
    if (webFetches > 0) '抓取 $webFetches 个网页',
    if (httpRequests > 0) '$httpRequests 次请求',
    if (deviceActions > 0) '$deviceActions 次设备操作',
    if (otherTools > 0) '$otherTools 次工具调用',
  ];

  final totalFails = failedCommands + failedOthers;
  String? failureNote;
  if (totalFails > 0) {
    if (failedCommands > 0 && failedOthers == 0 && succeededCommandAfterFail) {
      failureNote = '$failedCommands 次命令失败，已恢复';
    } else if (succeededAnyAfterFail) {
      failureNote = '$totalFails 项执行失败，已继续处理';
    } else {
      failureNote = '$totalFails 项执行失败';
    }
  }

  return (summary: parts.join(' · '), failureNote: failureNote);
}

Duration? _resolveTurnDuration({
  required ChatMessage message,
  required Map<String, ToolCallRecord> records,
  required DateTime? runCreatedAt,
  required DateTime? runFinishedAt,
  required bool isRunning,
}) {
  final start = runCreatedAt ?? message.createdAt;
  if (runFinishedAt != null && !runFinishedAt.isBefore(start)) {
    return runFinishedAt.difference(start);
  }
  if (!isRunning) {
    DateTime? latestToolEnd;
    for (final rec in records.values) {
      latestToolEnd = _later(latestToolEnd, rec.finishedAt);
    }
    if (latestToolEnd != null && !latestToolEnd.isBefore(start)) {
      return latestToolEnd.difference(start);
    }
  }
  final thinkingMs = message.thinkingDurationMs;
  if (thinkingMs != null && thinkingMs >= 100) {
    return Duration(milliseconds: thinkingMs);
  }
  return null;
}

DateTime? _later(DateTime? a, DateTime? b) {
  if (a == null) return b;
  if (b == null) return a;
  return b.isAfter(a) ? b : a;
}

bool _isImageReadRecord(ToolCallRecord record) {
  final path = (record.arguments['path'] as String? ?? '').toLowerCase();
  if (path.endsWith('.png') ||
      path.endsWith('.jpg') ||
      path.endsWith('.jpeg') ||
      path.endsWith('.webp') ||
      path.endsWith('.gif') ||
      path.endsWith('.bmp') ||
      path.endsWith('.heic')) {
    return true;
  }
  final raw = record.result;
  if (raw == null || raw.isEmpty) return false;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> && decoded['type'] == 'image';
  } on FormatException {
    return false;
  }
}

Duration? _sumThinkingDuration(List<ReasoningPart> parts, {int? fallbackMs}) {
  var total = 0;
  var hasKnown = false;
  for (final part in parts) {
    if (part.durationMs != null) {
      total += part.durationMs!;
      hasKnown = true;
    }
  }
  if (!hasKnown) {
    return fallbackMs == null ? null : Duration(milliseconds: fallbackMs);
  }
  return Duration(milliseconds: total);
}

List<_RawItem> _tokenizeParts(ChatMessage message) {
  final items = <_RawItem>[];
  final textBuf = StringBuffer();
  final thinkBuf = StringBuffer();
  final thinkParts = <ReasoningPart>[];
  var pending = _RawPending.none;
  var incompleteOrdinal = 0;

  void flush() {
    if (pending == _RawPending.text && textBuf.isNotEmpty) {
      final text = textBuf.toString();
      if (text.trim().isNotEmpty) items.add(_RawText(text));
      textBuf.clear();
    } else if (pending == _RawPending.thinking && thinkBuf.isNotEmpty) {
      items.add(_RawThinking(thinkBuf.toString(), List.of(thinkParts)));
      thinkBuf.clear();
      thinkParts.clear();
    }
    pending = _RawPending.none;
  }

  for (final part in message.parts) {
    switch (part) {
      case TextPart(:final text):
        if (text.isEmpty) break;
        if (pending != _RawPending.text) flush();
        pending = _RawPending.text;
        textBuf.write(text);
      case ReasoningPart(:final publicText):
        if (publicText.isEmpty) break;
        if (pending != _RawPending.thinking) flush();
        pending = _RawPending.thinking;
        thinkBuf.write(publicText);
        thinkParts.add(part);
      case ToolCallPart(:final toolCallId):
        flush();
        items.add(_RawTool(toolCallId));
      case IncompleteToolCallPart():
        flush();
        items.add(_RawIncompleteTool(part, incompleteOrdinal++));
      default:
        break;
    }
  }
  flush();
  return items;
}

enum _RawPending { none, text, thinking }

sealed class _RawItem {
  const _RawItem();
}

class _RawText extends _RawItem {
  const _RawText(this.text);
  final String text;
}

class _RawThinking extends _RawItem {
  const _RawThinking(this.text, this.parts);
  final String text;
  final List<ReasoningPart> parts;
}

class _RawTool extends _RawItem {
  const _RawTool(this.toolCallId);
  final String toolCallId;
}

class _RawIncompleteTool extends _RawItem {
  const _RawIncompleteTool(this.part, this.ordinal);
  final IncompleteToolCallPart part;
  final int ordinal;
}

class _DraftSection {
  String? narration;
  bool narrationStreaming = false;
  String? thinking;
  bool thinkingStreaming = false;
  DateTime? thinkingStartedAt;
  Duration? thinkingDuration;
  final List<_DraftEntry> entries = <_DraftEntry>[];
}

sealed class _DraftEntry {
  const _DraftEntry();
}

class _DraftInlineThinking extends _DraftEntry {
  const _DraftInlineThinking({
    required this.stableId,
    required this.reasoning,
    required this.streaming,
    this.startedAt,
    this.duration,
  });

  final String stableId;
  final String reasoning;
  final bool streaming;
  final DateTime? startedAt;
  final Duration? duration;
}

class _DraftTool extends _DraftEntry {
  const _DraftTool(this.toolCallId);
  final String toolCallId;
}

class _DraftIncompleteTool extends _DraftEntry {
  const _DraftIncompleteTool({required this.stableId, required this.part});
  final String stableId;
  final IncompleteToolCallPart part;
}

class _OutcomeAccumulator {
  _OutcomeAccumulator({
    required this.path,
    required this.fileName,
    required this.directory,
    required this.added,
    required this.removed,
    required this.toolCallIds,
  });

  final String path;
  final String fileName;
  final String directory;
  int added;
  int removed;
  final List<String> toolCallIds;
}
