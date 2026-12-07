/// 巧月滚动窗口消息编排纯函数编译层。
///
/// 输入：[ChatMessage]、工具执行记录映射、流式工具快照、窗口大小 [windowSize] 与钉住序号 [pinIndex]。
/// 输出：无副作用的 [TurnChoreography] 视图模型，包含扁平步骤列表、窗口折叠划分、
/// 针脚序列、产出文件聚合、总结文案与整条丝线轨道着色。
/// 副作用：无 UI 副作用；使用弱引用 [Expando] 缓存不可变 [ToolCallRecord] 的派生指标以实现高频流式 O(1) 重编。
library;

import 'dart:convert';
import 'dart:math' as math;

import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/tool_source.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_diff.dart';
import '../tools/tool_presentation.dart';
import 'live_thinking_window.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_call.dart';

/// 滚动窗口默认保留的最近消息条数（规范允许 3–6，默认 4）。
const int kDefaultChoreographyWindowSize = 4;
const int kMinChoreographyWindowSize = 3;
const int kMaxChoreographyWindowSize = 6;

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

/// 针脚条上的单针数据，携带稳定标识与来源步骤序号以精准对接飞行珠子落点。
class TurnStitch {
  const TurnStitch({
    required this.id,
    required this.kind,
    required this.stepIndex,
    required this.indexInStep,
    required this.sectionIndex,
  });

  /// 针脚稳定 ID（如 `s-2-0`、`gap-2`），供飞行珠子在 Overlay 中定位落点。
  final String id;
  final StitchKind kind;
  final int stepIndex;
  final int indexInStep;
  final int sectionIndex;

  bool get isGap => kind == StitchKind.gap;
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

/// 滚动窗口编排中的单条过程消息（思考、旁白、查阅聚合或独立工具各算一条）。
sealed class ChoreographyRow {
  const ChoreographyRow({
    required this.index,
    required this.sectionIndex,
    required this.stableId,
    required this.isActive,
    required this.folded,
    required this.stitches,
    required this.stepCount,
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.thread,
  });

  /// 本轮过程消息中的扁平序号（从 0 起连续递增）。
  final int index;

  /// 所属思考阶段序号，用于在针脚条中插入段间空隙（`StitchKind.gap`）。
  final int sectionIndex;
  final String stableId;
  final bool isActive;

  /// 是否已被挤出滚动窗口（或随回复完成收进针脚行）。
  final bool folded;

  /// 本条收进针脚行时贡献的针脚序列（思考 1 针、查阅 N 项对应 N 针、工具 1 针）。
  final List<StitchKind> stitches;

  /// 本条计入的工具调用步数（思考/旁白为 0，查阅为子项数，单工具为 1）。
  final int stepCount;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;

  /// 是否停留在滚动窗口内。
  bool get inWindow => !folded;

  ChoreographyRow withState({
    required bool folded,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  });
}

/// 思考过程行（进行中显示「思考中 · 小节标题」+ 3 行渐隐预览，完成后同位退色保持高度不变）。
class ThinkingChoreographyRow extends ChoreographyRow {
  const ThinkingChoreographyRow({
    required super.index,
    required super.sectionIndex,
    required super.stableId,
    required super.isActive,
    required super.folded,
    required super.stitches,
    required this.reasoning,
    required this.body,
    required this.streaming,
    this.heading,
    this.startedAt,
    this.duration,
    super.topLine,
    super.bottomLine,
  }) : super(stepCount: 0);

  /// 完整思考原文（钉住或手动展开时展示）。
  final String reasoning;

  /// 当前活跃小节标题（解析自 Markdown/加粗标题行；无标题时为 null）。
  final String? heading;

  /// 当前活跃小节正文（3 行预览窗展示源文本）。
  final String body;
  final bool streaming;
  final DateTime? startedAt;
  final Duration? duration;

  @override
  ThinkingChoreographyRow withState({
    required bool folded,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ThinkingChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    stitches: stitches,
    reasoning: reasoning,
    heading: heading,
    body: body,
    streaming: streaming,
    startedAt: startedAt,
    duration: duration,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 工具之间的过渡旁白行（若有中段文本时保留在过程流中，不产生多余针脚）。
class NarrationChoreographyRow extends ChoreographyRow {
  const NarrationChoreographyRow({
    required super.index,
    required super.sectionIndex,
    required super.stableId,
    required super.isActive,
    required super.folded,
    required this.text,
    required this.streaming,
    super.topLine,
    super.bottomLine,
  }) : super(stitches: const [], stepCount: 0);

  final String text;
  final bool streaming;

  @override
  NarrationChoreographyRow withState({
    required bool folded,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => NarrationChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    text: text,
    streaming: streaming,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 连续只读/查阅工具聚合行（2 条及以上连续查阅合并为单行「查阅」）。
class ClusterChoreographyRow extends ChoreographyRow {
  const ClusterChoreographyRow({
    required super.index,
    required super.sectionIndex,
    required super.stableId,
    required super.isActive,
    required super.folded,
    required super.stitches,
    required this.items,
    required this.summary,
    required this.activeCount,
    this.activeItemLabel,
    this.lastActiveItemLabel,
    super.topLine,
    super.bottomLine,
  }) : super(stepCount: items.length);

  final List<InspectClusterItem> items;
  final String summary;

  /// 进行中右侧 `n / 总数` 里的当前进度计数。
  final int activeCount;
  final String? activeItemLabel;
  final String? lastActiveItemLabel;

  @override
  ClusterChoreographyRow withState({
    required bool folded,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ClusterChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    stitches: stitches,
    items: items,
    summary: summary,
    activeCount: activeCount,
    activeItemLabel: activeItemLabel,
    lastActiveItemLabel: lastActiveItemLabel,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 独立工具行或抬升卡片（命令、编辑、确认、单独一次读取、网页/图像/MCP 等）。
class ToolChoreographyRow extends ChoreographyRow {
  const ToolChoreographyRow({
    required super.index,
    required super.sectionIndex,
    required super.stableId,
    required super.isActive,
    required super.folded,
    required super.stitches,
    required this.toolCallId,
    this.record,
    this.streaming,
    this.compactWhileRunning = false,
    super.topLine,
    super.bottomLine,
  }) : super(stepCount: 1);

  final String toolCallId;
  final ToolCallRecord? record;
  final StreamingToolCall? streaming;

  /// 单次只读查阅在运行中保持紧凑 36dp 单行，不强行抬升空白卡片。
  final bool compactWhileRunning;

  bool get isAwaitingConfirmation =>
      record?.status == ToolCallStatus.awaitingConfirmation;

  bool get isFailed => record?.status == ToolCallStatus.failed;

  @override
  ToolChoreographyRow withState({
    required bool folded,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ToolChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    stitches: stitches,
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
    required super.index,
    required super.sectionIndex,
    required super.stableId,
    required super.folded,
    required super.stitches,
    required this.part,
    super.topLine,
    super.bottomLine,
  }) : super(isActive: false, stepCount: 1);

  final IncompleteToolCallPart part;

  bool get isInterrupted => part.reason == IncompleteToolCallReason.interrupted;

  @override
  IncompleteToolChoreographyRow withState({
    required bool folded,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => IncompleteToolChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    folded: folded,
    stitches: stitches,
    part: part,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 纯问答路径（无工具调用）的独立思考行。
class StandaloneThinkingRow {
  const StandaloneThinkingRow({
    required this.stableId,
    required this.isActive,
    required this.reasoning,
    required this.streaming,
    this.startedAt,
    this.duration,
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.thread,
  });

  final String stableId;
  final bool isActive;
  final String reasoning;
  final bool streaming;
  final DateTime? startedAt;
  final Duration? duration;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
}

/// 整轮助手消息的完整滚动窗口编排视图模型（纯函数计算，不依赖 BuildContext）。
class TurnChoreography {
  const TurnChoreography({
    required this.hasProcess,
    required this.steps,
    required this.foldCount,
    required this.foldedStitches,
    required this.foldedItemCount,
    required this.foldedStepCount,
    required this.totalStepCount,
    required this.summaryText,
    required this.outcomeFiles,
    required this.outcomeAddedTotal,
    required this.outcomeRemovedTotal,
    required this.showOutcomeBar,
    required this.standaloneThinking,
    required this.headerBottomLine,
    required this.stitchTopLine,
    required this.stitchBottomLine,
    this.outcomeTopLine = QiaoyueLineTone.thread,
    this.outcomeBottomLine = QiaoyueLineTone.thread,
    this.finalAnswerTopLine = QiaoyueLineTone.thread,
    this.finalAnswerBottomLine = QiaoyueLineTone.none,
    this.showLiveCursor = false,
    this.totalDuration,
    this.failureNote,
    this.finalAnswer,
    this.finalAnswerStreaming = false,
  });

  /// 本轮是否包含工具调用过程（有过程则启用滚动窗口与顶部固定针脚行；纯问答保持极简直落）。
  final bool hasProcess;

  /// 按时间顺序排列的全部过程消息（思考、旁白、查阅、工具）。
  final List<ChoreographyRow> steps;

  /// 当前已收进针脚行的前缀条数（`steps[0 ..< foldCount]` 均为 `folded == true`）。
  final int foldCount;

  /// 已折叠步骤对应的全部针脚（含段间空隙 `StitchKind.gap`，不含运行态指示针脚）。
  final List<TurnStitch> foldedStitches;

  /// 已收起的过程消息条数（标题「已收起 N 条」）。
  final int foldedItemCount;

  /// 已收起的工具调用步数（标题「· M 步」）。
  final int foldedStepCount;

  /// 整轮累计工具调用步数。
  final int totalStepCount;

  /// 针脚行右侧是否展示运行中呼吸指示针脚。
  final bool showLiveCursor;

  final Duration? totalDuration;
  final String summaryText;
  final String? failureNote;
  final List<TurnOutcomeFile> outcomeFiles;
  final int outcomeAddedTotal;
  final int outcomeRemovedTotal;

  /// 是否在当前时刻展示文件改动产出条（运行中仅在改动已折入针脚或回复完成后出现，避免窗口内状态切换跳高）。
  final bool showOutcomeBar;

  final String? finalAnswer;
  final bool finalAnswerStreaming;

  /// 无工具调用时的纯思考块（复用三行滚动视窗与紧凑思考行，不生成「0 步」针脚行）。
  final List<StandaloneThinkingRow> standaloneThinking;

  final QiaoyueLineTone headerBottomLine;
  final QiaoyueLineTone stitchTopLine;
  final QiaoyueLineTone stitchBottomLine;
  final QiaoyueLineTone outcomeTopLine;
  final QiaoyueLineTone outcomeBottomLine;
  final QiaoyueLineTone finalAnswerTopLine;
  final QiaoyueLineTone finalAnswerBottomLine;

  bool get hasStitchRow => hasProcess && foldCount > 0;
  bool get hasOutcomeBar => outcomeFiles.isNotEmpty;
  bool get hasFinalAnswer =>
      finalAnswer != null && finalAnswer!.trim().isNotEmpty;
  bool get hasFoldedSteps => foldCount > 0;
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
    if (toolName == 'read_file' && _derivedMetricsFor(record).isImageRead) {
      return false;
    }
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

/// 把一轮合并后的 [ChatMessage] 与工具状态实时编译为滚动窗口 [TurnChoreography]。
///
/// 折叠规则（对齐编排规格 §1 & §7）：
/// - 运行中第 `i` 条折叠当且仅当 `i < max(0, 已出现条数 - W)` 且 `i < pinIndex`（若已钉住）且不早于仍在运行的活跃步骤；
/// - 最终回答开始流出时，窗口内步骤继续保留在原位；
/// - 回复完成后全部步骤收进顶部针脚行（仅含取消/中断且无已完成工作的单步场景保持直展）。
TurnChoreography compileTurnChoreography({
  required ChatMessage message,
  required bool isRunning,
  required bool isError,
  required bool showEndActions,
  bool isStopped = false,
  int windowSize = kDefaultChoreographyWindowSize,
  int pinIndex = -1,
  bool processExpanded = false,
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

  // 无工具调用：走极简问答路径（支持纯思考预览窗 + 回答，不显示 0 步针脚行）。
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

  final draftSteps = _buildFlatSteps(
    message: message,
    items: processItems,
    records: records,
    streamingCalls: streamingCalls,
    streaming: streaming,
    hasFinalAnswer: hasFinalAnswer,
  );

  final effectiveWindow = windowSize.clamp(
    kMinChoreographyWindowSize,
    kMaxChoreographyWindowSize,
  );
  final hasCompletedWork = _hasCompletedWork(draftSteps, records);
  final onlyStoppedWithoutWork =
      !streaming &&
      !hasFinalAnswer &&
      (isStopped ||
          message.status == MessageStatus.cancelled ||
          message.status == MessageStatus.failed) &&
      !hasCompletedWork;

  // 滚动窗口折叠边界计算：运行中或待确认步骤即使在非流式状态下也不收进针脚行。
  final firstActive = draftSteps.indexWhere((s) => s.isActive);
  final int foldCount;
  if (onlyStoppedWithoutWork) {
    foldCount = 0;
  } else if (!streaming && firstActive < 0) {
    foldCount = draftSteps.length;
  } else {
    final want = math.max(0, draftSteps.length - effectiveWindow);
    var limit = pinIndex >= 0 ? math.min(want, pinIndex) : want;
    if (firstActive >= 0 && firstActive < limit) {
      limit = firstActive;
    }
    foldCount = limit.clamp(0, draftSteps.length);
  }

  // 汇总已折叠步骤的针脚、条数与步数。
  final foldedStitches = <TurnStitch>[];
  var foldedItemCount = 0;
  var foldedStepCount = 0;
  var totalStepCount = 0;
  var prevSec = -1;
  var hasFoldedEdit = false;

  for (var i = 0; i < draftSteps.length; i++) {
    final step = draftSteps[i];
    totalStepCount += step.stepCount;
    if (i >= foldCount) continue;

    foldedItemCount++;
    foldedStepCount += step.stepCount;
    if (step is ToolChoreographyRow &&
        step.record?.status == ToolCallStatus.succeeded &&
        (step.record!.toolName == 'edit_file' ||
            step.record!.toolName == 'write_file')) {
      hasFoldedEdit = true;
    }
    if (step.stitches.isNotEmpty) {
      if (prevSec >= 0 && step.sectionIndex != prevSec) {
        foldedStitches.add(
          TurnStitch(
            id: 'gap-$i',
            kind: StitchKind.gap,
            stepIndex: i,
            indexInStep: 0,
            sectionIndex: step.sectionIndex,
          ),
        );
      }
      prevSec = step.sectionIndex;
      for (var k = 0; k < step.stitches.length; k++) {
        foldedStitches.add(
          TurnStitch(
            id: 's-$i-$k',
            kind: step.stitches[k],
            stepIndex: i,
            indexInStep: k,
            sectionIndex: step.sectionIndex,
          ),
        );
      }
    }
  }

  // 汇总产出文件与增删行数（通过弱引用缓存避免流式阶段重复计算 diff）。
  final outcomeFiles = _aggregateOutcomeFiles(raw, records);
  final outcomeAddedTotal = outcomeFiles.fold<int>(0, (s, f) => s + f.added);
  final outcomeRemovedTotal = outcomeFiles.fold<int>(
    0,
    (s, f) => s + f.removed,
  );
  // 运行中仅在编辑步骤已收进针脚或回合完成后才展示产出条，保证窗口内工具完成瞬间高度恒定。
  final showOutcomeBar =
      outcomeFiles.isNotEmpty && (!streaming || hasFoldedEdit);

  // 汇总针脚行底部总结与失败说明。
  final (:summary, :failureNote) = _summarizeTurn(
    raw: raw,
    records: records,
    outcomeFileCount: outcomeFiles.length,
  );

  // 对全部当前可见（未折叠或手动展开）的行统一计算左侧丝线色调。
  final hasStitchRow = foldCount > 0;
  final wired = _wireVisibleRails(
    steps: draftSteps,
    foldCount: foldCount,
    processExpanded: processExpanded,
    streaming: streaming,
    hasStitchRow: hasStitchRow,
    showOutcomeBar: showOutcomeBar,
    hasFinalAnswer: hasFinalAnswer,
    isError: isError,
    showEndActions: showEndActions,
  );

  return TurnChoreography(
    hasProcess: true,
    steps: wired.steps,
    foldCount: foldCount,
    foldedStitches: foldedStitches,
    foldedItemCount: foldedItemCount,
    foldedStepCount: foldedStepCount,
    totalStepCount: totalStepCount,
    showLiveCursor: hasStitchRow && streaming,
    totalDuration: totalDuration,
    summaryText: summary,
    failureNote: failureNote,
    outcomeFiles: outcomeFiles,
    outcomeAddedTotal: outcomeAddedTotal,
    outcomeRemovedTotal: outcomeRemovedTotal,
    showOutcomeBar: showOutcomeBar,
    finalAnswer: finalAnswer,
    finalAnswerStreaming: streaming && hasFinalAnswer,
    standaloneThinking: const [],
    headerBottomLine: wired.headerBottom,
    stitchTopLine: wired.stitchTop,
    stitchBottomLine: wired.stitchBottom,
    outcomeTopLine: wired.outcomeTop,
    outcomeBottomLine: wired.outcomeBottom,
    finalAnswerTopLine: wired.finalAnswerTop,
    finalAnswerBottomLine: wired.finalAnswerBottom,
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

  final standalone = <StandaloneThinkingRow>[];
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
      StandaloneThinkingRow(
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
    steps: const [],
    foldCount: 0,
    foldedStitches: const [],
    foldedItemCount: 0,
    foldedStepCount: 0,
    totalStepCount: 0,
    totalDuration: totalDuration,
    summaryText: '',
    outcomeFiles: const [],
    outcomeAddedTotal: 0,
    outcomeRemovedTotal: 0,
    showOutcomeBar: false,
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

  if (!streaming) {
    var boundary = tailStart;
    while (boundary < raw.length && raw[boundary] is _RawThinking) {
      boundary++;
    }
    return boundary;
  }

  final firstTextInTail = tail.indexWhere((e) => e is _RawText);
  if (firstTextInTail < 0) return raw.length;
  return tailStart + firstTextInTail;
}

List<ChoreographyRow> _buildFlatSteps({
  required ChatMessage message,
  required List<_RawItem> items,
  required Map<String, ToolCallRecord> records,
  required Map<String, StreamingToolCall> streamingCalls,
  required bool streaming,
  required bool hasFinalAnswer,
}) {
  final rows = <ChoreographyRow>[];
  final pendingCluster = <InspectClusterItem>[];

  var thinkingCount = 0;
  for (final item in items) {
    if (item is _RawThinking) thinkingCount++;
  }
  final onlyThinking = thinkingCount == 1;
  var thinkOrdinal = 0;
  var narrOrdinal = 0;
  var sectionIndex = -1;

  int currentSec() => sectionIndex < 0 ? 0 : sectionIndex;

  void flushCluster() {
    if (pendingCluster.isEmpty) return;
    final sec = currentSec();
    if (pendingCluster.length == 1) {
      final single = pendingCluster.single;
      final stitch = stitchKindForTool(single.toolName, record: single.record);
      rows.add(
        ToolChoreographyRow(
          index: rows.length,
          sectionIndex: sec,
          stableId: 'tool-${single.toolCallId}',
          isActive: single.isRunning,
          folded: false,
          stitches: [stitch],
          toolCallId: single.toolCallId,
          record: single.record,
          streaming: single.streaming,
          compactWhileRunning: true,
        ),
      );
    } else {
      final clusterItems = List<InspectClusterItem>.unmodifiable(
        pendingCluster,
      );
      final running = clusterItems.any((it) => it.isRunning);
      final activeItem = clusterItems.where((it) => it.isRunning).lastOrNull;
      final started = clusterItems
          .where(
            (it) =>
                it.record == null ||
                it.record!.status != ToolCallStatus.prepared,
          )
          .length
          .clamp(1, clusterItems.length);
      rows.add(
        ClusterChoreographyRow(
          index: rows.length,
          sectionIndex: sec,
          stableId: 'cluster-${clusterItems.first.toolCallId}',
          isActive: running,
          folded: false,
          stitches: [
            for (final it in clusterItems)
              stitchKindForTool(it.toolName, record: it.record),
          ],
          items: clusterItems,
          summary: buildClusterSummary(clusterItems),
          activeCount: started,
          activeItemLabel: activeItem?.label,
          lastActiveItemLabel: activeItem?.label ?? clusterItems.last.label,
        ),
      );
    }
    pendingCluster.clear();
  }

  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final isLastProcessItem = i == items.length - 1 && !hasFinalAnswer;

    switch (item) {
      case _RawThinking():
        flushCluster();
        sectionIndex++;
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
        final slice = _cachedThinkingSlice(item.text);
        rows.add(
          ThinkingChoreographyRow(
            index: rows.length,
            sectionIndex: currentSec(),
            stableId: 'think-${message.id}-${thinkOrdinal++}',
            isActive: live,
            folded: false,
            stitches: const [StitchKind.think],
            reasoning: item.text,
            heading: slice.heading,
            body: slice.body,
            streaming: live,
            startedAt: startedAt,
            duration: duration,
          ),
        );

      case _RawText():
        flushCluster();
        if (sectionIndex < 0) sectionIndex = 0;
        final live = streaming && isLastProcessItem;
        rows.add(
          NarrationChoreographyRow(
            index: rows.length,
            sectionIndex: currentSec(),
            stableId: 'narr-${message.id}-${narrOrdinal++}',
            isActive: live,
            folded: false,
            text: item.text.trim(),
            streaming: live,
          ),
        );

      case _RawTool(:final toolCallId):
        if (sectionIndex < 0) sectionIndex = 0;
        final record = records[toolCallId];
        final streamingCall = streamingCalls[toolCallId];
        final toolName = record?.toolName ?? streamingCall?.toolName;
        if (toolName != null &&
            isClusterableInspectTool(
              toolName,
              record: record,
              streaming: streamingCall,
            )) {
          pendingCluster.add(
            _buildInspectItem(
              toolCallId: toolCallId,
              toolName: toolName,
              record: record,
              streaming: streamingCall,
            ),
          );
        } else {
          flushCluster();
          final active = record != null
              ? ToolPresentation.isInFlight(record.status)
              : (streamingCall?.isActive ?? false);
          final stitch = toolName == null || toolName.isEmpty
              ? StitchKind.act
              : stitchKindForTool(toolName, record: record);
          rows.add(
            ToolChoreographyRow(
              index: rows.length,
              sectionIndex: currentSec(),
              stableId: 'tool-$toolCallId',
              isActive: active,
              folded: false,
              stitches: [stitch],
              toolCallId: toolCallId,
              record: record,
              streaming: streamingCall,
            ),
          );
        }

      case _RawIncompleteTool(:final part, :final ordinal):
        flushCluster();
        if (sectionIndex < 0) sectionIndex = 0;
        rows.add(
          IncompleteToolChoreographyRow(
            index: rows.length,
            sectionIndex: currentSec(),
            stableId: 'incomplete-tool-${message.id}-${part.partId ?? ordinal}',
            folded: false,
            stitches: [stitchKindForTool(part.toolName, incomplete: part)],
            part: part,
          ),
        );
    }
  }
  flushCluster();
  return rows;
}

bool _hasCompletedWork(
  List<ChoreographyRow> steps,
  Map<String, ToolCallRecord> records,
) {
  for (final step in steps) {
    switch (step) {
      case ClusterChoreographyRow():
        for (final it in step.items) {
          final st = it.record?.status;
          if (st == ToolCallStatus.succeeded ||
              st == ToolCallStatus.failed ||
              st == ToolCallStatus.rejected) {
            return true;
          }
        }
      case ToolChoreographyRow(:final toolCallId):
        final st = records[toolCallId]?.status;
        if (st == ToolCallStatus.succeeded ||
            st == ToolCallStatus.failed ||
            st == ToolCallStatus.rejected) {
          return true;
        }
      case ThinkingChoreographyRow() ||
          NarrationChoreographyRow() ||
          IncompleteToolChoreographyRow():
        break;
    }
  }
  return false;
}

class _RailNode {
  _RailNode({
    required this.active,
    this.confirming = false,
    this.failed = false,
    this.isErrorCard = false,
    this.isStreamingFinal = false,
  });

  final bool active;
  final bool confirming;
  final bool failed;
  final bool isErrorCard;
  final bool isStreamingFinal;
  QiaoyueLineTone top = QiaoyueLineTone.none;
  QiaoyueLineTone bottom = QiaoyueLineTone.none;
}

({
  List<ChoreographyRow> steps,
  QiaoyueLineTone headerBottom,
  QiaoyueLineTone stitchTop,
  QiaoyueLineTone stitchBottom,
  QiaoyueLineTone outcomeTop,
  QiaoyueLineTone outcomeBottom,
  QiaoyueLineTone finalAnswerTop,
  QiaoyueLineTone finalAnswerBottom,
})
_wireVisibleRails({
  required List<ChoreographyRow> steps,
  required int foldCount,
  required bool processExpanded,
  required bool streaming,
  required bool hasStitchRow,
  required bool showOutcomeBar,
  required bool hasFinalAnswer,
  required bool isError,
  required bool showEndActions,
}) {
  final openNodes = <_RailNode>[];
  final headNode = _RailNode(active: false);
  openNodes.add(headNode);

  _RailNode? stitchNode;
  if (hasStitchRow) {
    stitchNode = _RailNode(active: false);
    openNodes.add(stitchNode);
  }

  _RailNode? outcomeNode;
  if (showOutcomeBar) {
    outcomeNode = _RailNode(active: false);
    openNodes.add(outcomeNode);
  }

  final stepNodes = <int, _RailNode>{};
  for (var i = 0; i < steps.length; i++) {
    final folded = i < foldCount;
    if (folded && !processExpanded) continue;
    final row = steps[i];
    final confirming = row is ToolChoreographyRow && row.isAwaitingConfirmation;
    final failed =
        (row is ToolChoreographyRow && row.isFailed) ||
        (row is IncompleteToolChoreographyRow && row.isInterrupted);
    final node = _RailNode(
      active: streaming && row.isActive,
      confirming: confirming,
      failed: failed,
    );
    stepNodes[i] = node;
    openNodes.add(node);
  }

  if (processExpanded && !streaming && foldCount > 0) {
    openNodes.add(_RailNode(active: false));
  }

  _RailNode? finalNode;
  if (hasFinalAnswer) {
    finalNode = _RailNode(active: false, isStreamingFinal: streaming);
    openNodes.add(finalNode);
  }

  if (streaming && hasFinalAnswer) {
    openNodes.add(_RailNode(active: true));
  }

  if (isError) {
    openNodes.add(_RailNode(active: false, isErrorCard: true));
  }

  if (showEndActions) {
    openNodes.add(_RailNode(active: false));
  }

  // 对齐原型：相邻展开行之间为丝线，通向活跃结的一段为茜色，待确认结之后止住，末行以下不画线。
  for (var j = 0; j < openNodes.length; j++) {
    final node = openNodes[j];
    node.top = j == 0 ? QiaoyueLineTone.none : QiaoyueLineTone.thread;
    node.bottom = j == openNodes.length - 1
        ? QiaoyueLineTone.none
        : QiaoyueLineTone.thread;
  }
  for (var j = 0; j < openNodes.length; j++) {
    final node = openNodes[j];
    if (node.active) {
      if (j > 0) {
        node.top = QiaoyueLineTone.accent;
        openNodes[j - 1].bottom = QiaoyueLineTone.accent;
      }
    }
    if (node.confirming) {
      node.bottom = QiaoyueLineTone.none;
      if (j + 1 < openNodes.length) {
        openNodes[j + 1].top = QiaoyueLineTone.none;
      }
    }
    if (node.isErrorCard && j > 0) {
      node.top = QiaoyueLineTone.dashed;
      openNodes[j - 1].bottom = QiaoyueLineTone.dashed;
    }
    if (node.isStreamingFinal) {
      node.bottom = QiaoyueLineTone.accent;
    }
  }

  final updatedSteps = <ChoreographyRow>[
    for (var i = 0; i < steps.length; i++)
      steps[i].withState(
        folded: i < foldCount,
        topLine: stepNodes[i]?.top ?? QiaoyueLineTone.thread,
        bottomLine: stepNodes[i]?.bottom ?? QiaoyueLineTone.thread,
      ),
  ];

  return (
    steps: updatedSteps,
    headerBottom: headNode.bottom,
    stitchTop: stitchNode?.top ?? QiaoyueLineTone.none,
    stitchBottom: stitchNode?.bottom ?? QiaoyueLineTone.none,
    outcomeTop: outcomeNode?.top ?? QiaoyueLineTone.thread,
    outcomeBottom: outcomeNode?.bottom ?? QiaoyueLineTone.none,
    finalAnswerTop: finalNode?.top ?? QiaoyueLineTone.thread,
    finalAnswerBottom: finalNode?.bottom ?? QiaoyueLineTone.none,
  );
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
  final metric = running || record == null
      ? null
      : _derivedMetricsFor(record).inspectMetric;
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

/// 不可变 [ToolCallRecord] 的派生指标缓存（弱引用，避免流式帧重复解析 JSON / 计算 Myers diff）。
class _DerivedToolMetrics {
  _DerivedToolMetrics({
    required this.isImageRead,
    required this.inspectMetric,
    required this.diffAdded,
    required this.diffRemoved,
  });

  final bool isImageRead;
  final String? inspectMetric;
  final int diffAdded;
  final int diffRemoved;
}

final Expando<_DerivedToolMetrics> _toolMetricsCache =
    Expando<_DerivedToolMetrics>('TurnChoreography.toolMetrics');

_DerivedToolMetrics _derivedMetricsFor(ToolCallRecord record) {
  final cached = _toolMetricsCache[record];
  if (cached != null) return cached;

  final isImage = record.toolName == 'read_file' && _isImageReadRecord(record);
  final inspectMetric = _inspectKindFor(record.toolName) != null
      ? _computeInspectMetric(record)
      : null;

  var added = 0;
  var removed = 0;
  if (record.status == ToolCallStatus.succeeded &&
      (record.toolName == 'edit_file' || record.toolName == 'write_file')) {
    final diff = ToolCallDisplay.fromRecord(record).diff;
    if (diff != null) {
      for (final line in diff) {
        if (line.kind == ToolDiffKind.added) {
          added++;
        } else if (line.kind == ToolDiffKind.removed) {
          removed++;
        }
      }
    }
  }

  final computed = _DerivedToolMetrics(
    isImageRead: isImage,
    inspectMetric: inspectMetric,
    diffAdded: added,
    diffRemoved: removed,
  );
  _toolMetricsCache[record] = computed;
  return computed;
}

// 思考小节解析的小容量缓存（流式过程中除末尾块外其余思考文本保持引用不变）。
final List<(String, ThinkingPreviewSlice)> _thinkingSliceCache = [];

ThinkingPreviewSlice _cachedThinkingSlice(String text) {
  for (var i = _thinkingSliceCache.length - 1; i >= 0; i--) {
    if (identical(_thinkingSliceCache[i].$1, text)) {
      return _thinkingSliceCache[i].$2;
    }
  }
  final parsed = parseActiveThinkingSlice(text);
  _thinkingSliceCache.add((text, parsed));
  if (_thinkingSliceCache.length > 24) {
    _thinkingSliceCache.removeAt(0);
  }
  return parsed;
}

String? _computeInspectMetric(ToolCallRecord record) {
  final raw = record.result;
  if (raw == null || raw.isEmpty) return null;
  switch (record.toolName) {
    case 'read_file':
      final text = _extractReadText(raw);
      if (text == null || text.isEmpty) return null;
      final lineCount = _countNewlines(text.trimRight()) + 1;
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
          final lineCount = _countNewlines(content) + 1;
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

int _countNewlines(String text) {
  var count = 0;
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) count++;
  }
  return count;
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

/// 生成「查阅」聚合行摘要（如 `列出 src/ · 读 3 个文件 · 搜索 1 次`）。
String buildClusterSummary(List<InspectClusterItem> items) {
  final done = items.where((it) => !it.isRunning).toList();
  final source = done.isEmpty ? items : done;
  final parts = <String>[];

  for (final item in source.where((it) => it.kind == InspectKind.list)) {
    parts.add('列出 ${item.shortTarget.isEmpty ? './' : item.shortTarget}');
  }

  final reads = source.where((it) => it.kind == InspectKind.read).toList();
  if (reads.length == 1) {
    final target = reads.first.shortTarget;
    parts.add(target.isEmpty ? '读 1 个文件' : '读 $target');
  } else if (reads.length > 1) {
    parts.add('读 ${reads.length} 个文件');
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

  return parts.isEmpty ? '…' : parts.join(' · ');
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

    final metrics = _derivedMetricsFor(rec);
    final existing = acc[rawPath];
    if (existing != null) {
      existing.added += metrics.diffAdded;
      existing.removed += metrics.diffRemoved;
      existing.toolCallIds.add(rec.id);
    } else {
      orderedPaths.add(rawPath);
      final split = _splitFilePath(rawPath);
      acc[rawPath] = _OutcomeAccumulator(
        path: rawPath,
        fileName: split.fileName,
        directory: split.directory,
        added: metrics.diffAdded,
        removed: metrics.diffRemoved,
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
  var dirsListed = 0;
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
        commands++;
      } else {
        failedOthers++;
      }
      continue;
    }
    if (failedCommands > 0 && isCmd) succeededCommandAfterFail = true;
    if (failedCommands + failedOthers > 0) succeededAnyAfterFail = true;

    switch (rec.toolName) {
      case 'list_files':
        dirsListed++;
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
      case 'system_info':
        break;
      default:
        otherTools++;
    }
  }

  final parts = <String>[
    if (dirsListed > 0) '列目录',
    if (filesRead > 0) '读 $filesRead 个文件',
    if (searches > 0) '搜索 $searches 次',
    if (outcomeFileCount > 0)
      '改 $outcomeFileCount 个文件'
    else if (edits > 0)
      '改 $edits 个文件',
    if (commands > 0) '$commands 条命令',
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
