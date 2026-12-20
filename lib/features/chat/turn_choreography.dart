/// 巧月滚动窗口消息编排纯函数编译层。
///
/// 输入：[ChatMessage]、工具执行记录映射、流式工具快照、窗口大小 [windowSize] 与钉住序号 [pinIndex]。
/// 输出：无副作用的 [TurnChoreography] 视图模型，包含扁平步骤列表、窗口折叠划分、
/// 针脚序列、总结文案与整条丝线轨道着色。
/// 副作用：无 UI 副作用；使用弱引用 [Expando] 缓存不可变 [ToolCallRecord] 的派生指标以实现高频流式 O(1) 重编。
library;

import 'dart:convert';
import 'dart:math' as math;

import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/tool_source.dart';
import '../tools/ask_question_tool.dart';
import '../tools/tool_presentation.dart';
import '../tools/tool_ui_spec_panel.dart';
import 'live_thinking_window.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_call.dart';

export 'conversation_status.dart' show hasAwaitingBackgroundTasks;

/// 滚动窗口默认保留的最近消息条数（规范允许 3–6，默认 5：最新 4 条展开预览，最旧第 5 条先收起为单行）。
const int kDefaultChoreographyWindowSize = 5;
const int kMinChoreographyWindowSize = 3;
const int kMaxChoreographyWindowSize = 6;

/// 默认滚动窗口内保持展开预览的最近消息条数（窗口内超出该上限的较早条目先收起为单行，超出窗口再收进针脚）。
const int kDefaultChoreographyExpandedWindowCount = 4;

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
  uiSpec,
  toolSearch,
  mcpSearch,
  mcpResource,
  mcpPrompt,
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
    this.windowCollapsed = false,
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

  /// 是否仍留在滚动窗口内但处于最旧待入针脚位（默认收起为单行，点按仍可钉住展开）。
  final bool windowCollapsed;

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
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  });
}

/// 思考过程行（进行中显示「思考中 · 小节标题」+ 5 行平滑步进预览，完成后同位退色保持高度不变）。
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
    super.windowCollapsed,
    super.topLine,
    super.bottomLine,
  }) : super(stepCount: 0);

  /// 完整思考原文（钉住或手动展开时展示）。
  final String reasoning;

  /// 当前活跃小节标题（解析自 Markdown/加粗标题行；无标题时为 null）。
  final String? heading;

  /// 当前活跃小节正文（预览窗展示源文本）。
  final String body;
  final bool streaming;
  final DateTime? startedAt;
  final Duration? duration;

  @override
  ThinkingChoreographyRow withState({
    required bool folded,
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ThinkingChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    windowCollapsed: windowCollapsed,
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
    super.windowCollapsed,
    super.topLine,
    super.bottomLine,
  }) : super(stitches: const [], stepCount: 0);

  final String text;
  final bool streaming;

  @override
  NarrationChoreographyRow withState({
    required bool folded,
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => NarrationChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    windowCollapsed: windowCollapsed,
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
    super.windowCollapsed,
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
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ClusterChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    windowCollapsed: windowCollapsed,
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
    super.windowCollapsed,
    super.topLine,
    super.bottomLine,
  }) : super(stepCount: 1);

  final String toolCallId;
  final ToolCallRecord? record;
  final StreamingToolCall? streaming;

  /// 单次只读查阅在运行中保持紧凑 36dp 单行，不强行抬升空白卡片。
  final bool compactWhileRunning;

  bool get isAwaitingConfirmation =>
      record?.status == ToolCallStatus.awaitingConfirmation ||
      (record?.toolName == AskQuestionTool.toolName &&
          record?.status == ToolCallStatus.executing);

  bool get isFailed => record?.status == ToolCallStatus.failed;

  @override
  ToolChoreographyRow withState({
    required bool folded,
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => ToolChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    windowCollapsed: windowCollapsed,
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
    super.windowCollapsed,
    super.topLine,
    super.bottomLine,
  }) : super(isActive: false, stepCount: 1);

  final IncompleteToolCallPart part;

  bool get isInterrupted => part.reason == IncompleteToolCallReason.interrupted;

  @override
  IncompleteToolChoreographyRow withState({
    required bool folded,
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => IncompleteToolChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    folded: folded,
    windowCollapsed: windowCollapsed,
    stitches: stitches,
    part: part,
    topLine: topLine,
    bottomLine: bottomLine,
  );
}

/// 服务端协议级原生搜索步骤行（Responses / Codex、Anthropic / DeepSeek、Gemini、OpenRouter 等）。
class NativeWebSearchChoreographyRow extends ChoreographyRow {
  const NativeWebSearchChoreographyRow({
    required super.index,
    required super.sectionIndex,
    required super.stableId,
    required super.isActive,
    required super.folded,
    required super.stitches,
    required this.part,
    required this.snapshot,
    super.windowCollapsed,
    super.topLine,
    super.bottomLine,
  }) : super(stepCount: 1);

  final ProviderPart part;
  final NativeWebSearchSnapshot snapshot;

  bool get isFailed => snapshot.isFailed;

  @override
  NativeWebSearchChoreographyRow withState({
    required bool folded,
    bool windowCollapsed = false,
    required QiaoyueLineTone topLine,
    required QiaoyueLineTone bottomLine,
  }) => NativeWebSearchChoreographyRow(
    index: index,
    sectionIndex: sectionIndex,
    stableId: stableId,
    isActive: isActive,
    folded: folded,
    windowCollapsed: windowCollapsed,
    stitches: stitches,
    part: part,
    snapshot: snapshot,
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

/// 按正文边界切分的单个编排阶段：承载该段前置过程步骤（本段针脚 + 本段滚动窗口）与其管辖的正文。
class TurnStage {
  const TurnStage({
    required this.stageIndex,
    required this.stableId,
    required this.steps,
    required this.foldCount,
    required this.foldedStitches,
    required this.foldedItemCount,
    required this.foldedStepCount,
    required this.totalStepCount,
    required this.summaryText,
    required this.isSettledStage,
    required this.showLiveCursor,
    required this.stitchTopLine,
    required this.stitchBottomLine,
    required this.textTopLine,
    required this.textBottomLine,
    this.duration,
    this.failureNote,
    this.text,
    this.textStreaming = false,
  });

  final int stageIndex;
  final String stableId;

  /// 本段前置过程步骤（思考、查阅聚合、工具调用，不含正文）；
  /// 每项的 `index` 与 `stableId` 与全轮一致，保障跨段合并时状态与针脚 ID 连续。
  final List<ChoreographyRow> steps;

  /// 本段当前收进本段针脚汇总行的前缀条数。
  final int foldCount;

  /// 本段已折叠步骤对应的针脚序列（单针 ID 基于 `step.stableId`，跨段迁移时恒定）。
  final List<TurnStitch> foldedStitches;
  final int foldedItemCount;
  final int foldedStepCount;
  final int totalStepCount;
  final Duration? duration;
  final String summaryText;
  final String? failureNote;

  /// 本段过程是否已全部收束到本段针脚行（历史分段或等待后台任务挂起态为 true）。
  final bool isSettledStage;

  /// 本段针脚行末尾是否展示运行中呼吸指示针脚。
  final bool showLiveCursor;

  /// 本段管辖的正文 Markdown 源文本；末段尚未流出正文时为 null。
  final String? text;
  final bool textStreaming;

  final QiaoyueLineTone stitchTopLine;
  final QiaoyueLineTone stitchBottomLine;
  final QiaoyueLineTone textTopLine;
  final QiaoyueLineTone textBottomLine;

  bool get hasSteps => steps.isNotEmpty;
  bool get hasStitchRow => steps.isNotEmpty && foldCount > 0;
  bool get hasText => text != null && text!.trim().isNotEmpty;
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
    required this.standaloneThinking,
    required this.headerBottomLine,
    required this.stitchTopLine,
    required this.stitchBottomLine,
    this.stages = const [],
    this.isStagedMode = false,
    this.awaitingBackgroundTasks = false,
    this.isTurnSettled = true,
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

  /// 按正文切分的各阶段视图模型（有过程时非空；单段为 1 项，多段为 N 项）。
  final List<TurnStage> stages;

  /// 是否处于未完全结束的分段展示模式（多段正文或等待后台任务挂起时为 true；完全结束后合拢为 false）。
  final bool isStagedMode;

  /// 本轮是否因挂起后台任务并等待其完成续答而尚未完全结束。
  final bool awaitingBackgroundTasks;

  /// 整轮是否已完全结束（无流式、无待续答后台任务、无运行中步骤）。
  final bool isTurnSettled;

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

  final String? finalAnswer;
  final bool finalAnswerStreaming;

  /// 无工具调用时的纯思考块（复用三行滚动视窗与紧凑思考行，不生成「0 步」针脚行）。
  final List<StandaloneThinkingRow> standaloneThinking;

  final QiaoyueLineTone headerBottomLine;
  final QiaoyueLineTone stitchTopLine;
  final QiaoyueLineTone stitchBottomLine;
  final QiaoyueLineTone finalAnswerTopLine;
  final QiaoyueLineTone finalAnswerBottomLine;

  bool get hasStitchRow => hasProcess && foldCount > 0;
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
      toolName == 'write_memory' ||
      toolName == 'update_memory' ||
      toolName == 'delete_memory') {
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
  if (toolName == 'browser') {
    final action = record?.arguments['action'] as String?;
    if (action == 'snapshot' ||
        action == 'screenshot' ||
        action == 'wait' ||
        action == 'console' ||
        action == 'tabs') {
      return StitchKind.read;
    }
    return StitchKind.act;
  }
  if (toolName == 'delegate_task') {
    return StitchKind.act;
  }
  if (_inspectKindFor(toolName) != null ||
      toolName == 'web_search' ||
      toolName == r'$web_search' ||
      toolName == 'web_fetch' ||
      toolName == 'inspect_ui') {
    return StitchKind.read;
  }
  return StitchKind.act;
}

/// 把一轮合并后的 [ChatMessage] 与工具状态实时编译为滚动窗口 [TurnChoreography]。
///
/// 折叠规则（对齐编排规格 §1 & §7 与分段正文收束规则）：
/// - 未完全结束（运行中或挂起后台任务等待续答）且存在多段正文或后台等待时，按正文分段：
///   每段正文管辖其前置的一批过程步骤（独立的滚动窗口与本段针脚汇总行），已跨过的历史段与
///   等待后台任务态的前置过程先收束进各自针脚行，正文保持完整 Markdown 渲染不提前折叠；
/// - 单个活跃滚动窗口内，默认容量 `W = 5` 时最新 4 条展开预览、最旧第 5 条先收起为单行过渡
///   （活跃步骤与钉住项及其后续步骤不收起），超出 `W` 再收进本段针脚行；
/// - 整轮完全结束（非流式、无待续答后台任务且无运行中步骤）后，历史正文连同各段过程统一收进
///   顶部唯一总针脚汇总行，下方仅保留最终正文（仅含取消/中断且无已完成工作的单步保持直展）。
TurnChoreography compileTurnChoreography({
  required ChatMessage message,
  required bool isRunning,
  required bool isError,
  required bool showEndActions,
  bool isStopped = false,
  bool awaitingBackgroundTasks = false,
  int windowSize = kDefaultChoreographyWindowSize,
  int? expandedWindowSize,
  int pinIndex = -1,
  bool processExpanded = false,
  Set<String> expandedStageIds = const {},
  Map<String, ToolCallRecord> records = const {},
  Map<String, StreamingToolCall> streamingCalls = const {},
  DateTime? runCreatedAt,
  DateTime? runFinishedAt,
}) {
  final raw = _tokenizeParts(message);
  final lastToolIdx = raw.lastIndexWhere(
    (item) =>
        item is _RawTool ||
        item is _RawIncompleteTool ||
        item is _RawNativeSearch,
  );
  final streaming = isRunning || message.status == MessageStatus.streaming;
  final effectiveAwaitingBg =
      awaitingBackgroundTasks &&
      !isError &&
      !isStopped &&
      message.status != MessageStatus.failed &&
      message.status != MessageStatus.cancelled;
  final totalDuration = _resolveTurnDuration(
    message: message,
    records: records,
    runCreatedAt: runCreatedAt,
    runFinishedAt: runFinishedAt,
    isRunning: streaming || effectiveAwaitingBg,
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

  final allTextsAreProgress =
      message.parts.whereType<TextPart>().isNotEmpty &&
      message.parts.whereType<TextPart>().every(
        (p) => p.kind == TextPartKind.progress,
      );
  final rawStages = _splitRawStages(
    raw,
    streaming: streaming,
    allTextsAreProgress: allTextsAreProgress,
  );
  final lastStage = rawStages.isNotEmpty ? rawStages.last : null;
  final tailIsProgressOnly =
      lastStage != null && lastStage.text != null && allTextsAreProgress;
  final tailText = lastStage != null && !tailIsProgressOnly
      ? lastStage.text
      : null;
  final finalAnswer = tailText != null && tailText.trim().isNotEmpty
      ? tailText
      : null;
  final hasFinalAnswer = finalAnswer != null;

  final built = _buildStagedAndGlobalSteps(
    message: message,
    rawStages: rawStages,
    records: records,
    streamingCalls: streamingCalls,
    streaming: streaming,
    hasFinalAnswer: hasFinalAnswer,
  );
  final draftSteps = built.globalSteps;

  final effectiveWindow = windowSize.clamp(
    kMinChoreographyWindowSize,
    kMaxChoreographyWindowSize,
  );
  // 默认容量 W = 5 时最新 4 条展开预览、最旧第 5 条先收起为单行；显式传入更小窗口（3–4）时全部展开。
  final defaultExpanded = effectiveWindow >= kDefaultChoreographyWindowSize
      ? math.min(effectiveWindow - 1, kDefaultChoreographyExpandedWindowCount)
      : effectiveWindow;
  final effectiveExpanded = (expandedWindowSize ?? defaultExpanded).clamp(
    1,
    effectiveWindow,
  );
  final hasCompletedWork = _hasCompletedWork(draftSteps, records);
  final onlyStoppedWithoutWork =
      !streaming &&
      !effectiveAwaitingBg &&
      !hasFinalAnswer &&
      (isStopped ||
          message.status == MessageStatus.cancelled ||
          message.status == MessageStatus.failed) &&
      !hasCompletedWork;

  final firstActive = draftSteps.indexWhere((s) => s.isActive);
  final isTurnSettled = !streaming && !effectiveAwaitingBg && firstActive < 0;

  // 汇总整轮总结与失败说明。
  final (:summary, :failureNote) = _summarizeTurn(raw: raw, records: records);
  final totalStepCount = draftSteps.fold<int>(
    0,
    (acc, step) => acc + step.stepCount,
  );

  // 未完全结束且存在多段正文或正在等待后台任务时，启用分段编排模式。
  final useStagedMode =
      !isTurnSettled &&
      !onlyStoppedWithoutWork &&
      (rawStages.length > 1 || effectiveAwaitingBg);

  if (useStagedMode) {
    final stageDrafts = <_StageDraft>[];
    for (var sIdx = 0; sIdx < rawStages.length; sIdx++) {
      final rawStage = rawStages[sIdx];
      final stageSteps = built.stageSteps[sIdx];
      final isLastStage = sIdx == rawStages.length - 1;
      final stageFirstActive = stageSteps.indexWhere((s) => s.isActive);
      final stageSettled =
          stageSteps.isNotEmpty &&
          stageFirstActive < 0 &&
          (!isLastStage || (!streaming && effectiveAwaitingBg));

      final int stageFoldCount;
      final int stageCollapseLimit;
      if (stageSettled) {
        stageFoldCount = stageSteps.length;
        stageCollapseLimit = stageSteps.length;
      } else {
        final stagePinLocal = pinIndex < 0
            ? -1
            : stageSteps.indexWhere((s) => s.index >= pinIndex);
        final wantFold = math.max(0, stageSteps.length - effectiveWindow);
        var foldLimit = stagePinLocal >= 0
            ? math.min(wantFold, stagePinLocal)
            : wantFold;
        if (stageFirstActive >= 0 && stageFirstActive < foldLimit) {
          foldLimit = stageFirstActive;
        }
        stageFoldCount = foldLimit.clamp(0, stageSteps.length);

        final wantCollapse = math.max(0, stageSteps.length - effectiveExpanded);
        var nextCollapseLimit = stagePinLocal >= 0
            ? math.min(wantCollapse, stagePinLocal)
            : wantCollapse;
        if (stageFirstActive >= 0 && stageFirstActive < nextCollapseLimit) {
          nextCollapseLimit = stageFirstActive;
        }
        stageCollapseLimit = nextCollapseLimit.clamp(
          stageFoldCount,
          stageSteps.length,
        );
      }

      final collected = _collectFoldedStitches(stageSteps, stageFoldCount);
      final stageSummary = _summarizeTurn(
        raw: rawStage.processItems,
        records: records,
      );
      final stageDuration = _resolveStageDuration(
        steps: stageSteps,
        records: records,
      );
      stageDrafts.add(
        _StageDraft(
          stageIndex: sIdx,
          stableId: 'stage-${message.id}-$sIdx',
          steps: stageSteps,
          foldCount: stageFoldCount,
          collapseLimit: stageCollapseLimit,
          foldedStitches: collected.stitches,
          foldedItemCount: collected.foldedItemCount,
          foldedStepCount: collected.foldedStepCount,
          totalStepCount: collected.totalStepCount,
          duration: stageDuration,
          summaryText: stageSummary.summary,
          failureNote: stageSummary.failureNote,
          isSettledStage: stageSettled,
          showLiveCursor: !stageSettled && stageFoldCount > 0 && streaming,
          text: rawStage.text,
          textStreaming:
              isLastStage &&
              streaming &&
              rawStage.text != null &&
              rawStage.text!.trim().isNotEmpty,
        ),
      );
    }

    final wiredStages = _wireStagedRails(
      stageDrafts: stageDrafts,
      expandedStageIds: expandedStageIds,
      streaming: streaming,
      awaitingBackgroundTasks: effectiveAwaitingBg,
      isError: isError,
      showEndActions: showEndActions,
    );

    final topStage = wiredStages.stages.first;
    final allStagedFoldedStitches = <TurnStitch>[
      for (final st in wiredStages.stages) ...st.foldedStitches,
    ];
    final allStagedFoldedItems = wiredStages.stages.fold<int>(
      0,
      (acc, st) => acc + st.foldedItemCount,
    );
    final allStagedFoldedSteps = wiredStages.stages.fold<int>(
      0,
      (acc, st) => acc + st.foldedStepCount,
    );

    return TurnChoreography(
      hasProcess: true,
      steps: draftSteps,
      stages: wiredStages.stages,
      isStagedMode: true,
      awaitingBackgroundTasks: effectiveAwaitingBg,
      isTurnSettled: false,
      foldCount: topStage.foldCount,
      foldedStitches: allStagedFoldedStitches,
      foldedItemCount: allStagedFoldedItems,
      foldedStepCount: allStagedFoldedSteps,
      totalStepCount: totalStepCount,
      showLiveCursor: topStage.showLiveCursor,
      totalDuration: totalDuration,
      summaryText: summary,
      failureNote: failureNote,
      finalAnswer: finalAnswer,
      finalAnswerStreaming: streaming && hasFinalAnswer,
      standaloneThinking: const [],
      headerBottomLine: wiredStages.headerBottom,
      stitchTopLine: topStage.stitchTopLine,
      stitchBottomLine: topStage.stitchBottomLine,
      finalAnswerTopLine: wiredStages.stages.last.textTopLine,
      finalAnswerBottomLine: wiredStages.stages.last.textBottomLine,
    );
  }

  // 单段运行态或大轮完全结束（统一收束到顶部总针脚行）。
  final int foldCount;
  final int collapseLimit;
  if (onlyStoppedWithoutWork) {
    foldCount = 0;
    collapseLimit = 0;
  } else if (isTurnSettled) {
    foldCount = draftSteps.length;
    collapseLimit = draftSteps.length;
  } else {
    final wantFold = math.max(0, draftSteps.length - effectiveWindow);
    var foldLimit = pinIndex >= 0 ? math.min(wantFold, pinIndex) : wantFold;
    if (firstActive >= 0 && firstActive < foldLimit) {
      foldLimit = firstActive;
    }
    foldCount = foldLimit.clamp(0, draftSteps.length);

    final wantCollapse = math.max(0, draftSteps.length - effectiveExpanded);
    var nextCollapseLimit = pinIndex >= 0
        ? math.min(wantCollapse, pinIndex)
        : wantCollapse;
    if (firstActive >= 0 && firstActive < nextCollapseLimit) {
      nextCollapseLimit = firstActive;
    }
    collapseLimit = nextCollapseLimit.clamp(foldCount, draftSteps.length);
  }

  final collected = _collectFoldedStitches(draftSteps, foldCount);
  final hasStitchRow = foldCount > 0;
  final wired = _wireVisibleRails(
    steps: draftSteps,
    foldCount: foldCount,
    collapseLimit: collapseLimit,
    processExpanded: processExpanded,
    streaming: streaming,
    hasStitchRow: hasStitchRow,
    hasFinalAnswer: hasFinalAnswer,
    isError: isError,
    showEndActions: showEndActions,
  );

  // 为单段同步构造 stages（单段运行或终态供上层平滑追踪顶部针脚归属）。
  final stages = <TurnStage>[
    for (var sIdx = 0; sIdx < rawStages.length; sIdx++)
      () {
        final stageSteps = rawStages.length == 1
            ? wired.steps
            : built.stageSteps[sIdx];
        final stageFold = rawStages.length == 1
            ? foldCount
            : (isTurnSettled ? stageSteps.length : 0);
        final stageCollected = rawStages.length == 1
            ? collected
            : _collectFoldedStitches(stageSteps, stageFold);
        final stageSummary = rawStages.length == 1
            ? (summary: summary, failureNote: failureNote)
            : _summarizeTurn(
                raw: rawStages[sIdx].processItems,
                records: records,
              );
        return TurnStage(
          stageIndex: sIdx,
          stableId: 'stage-${message.id}-$sIdx',
          steps: stageSteps,
          foldCount: stageFold,
          foldedStitches: stageCollected.stitches,
          foldedItemCount: stageCollected.foldedItemCount,
          foldedStepCount: stageCollected.foldedStepCount,
          totalStepCount: stageCollected.totalStepCount,
          duration: rawStages.length == 1
              ? totalDuration
              : _resolveStageDuration(steps: stageSteps, records: records),
          summaryText: stageSummary.summary,
          failureNote: stageSummary.failureNote,
          isSettledStage: isTurnSettled,
          showLiveCursor: rawStages.length == 1 && hasStitchRow && streaming,
          text: rawStages[sIdx].text,
          textStreaming:
              sIdx == rawStages.length - 1 && streaming && hasFinalAnswer,
          stitchTopLine: wired.stitchTop,
          stitchBottomLine: wired.stitchBottom,
          textTopLine: wired.finalAnswerTop,
          textBottomLine: wired.finalAnswerBottom,
        );
      }(),
  ];

  return TurnChoreography(
    hasProcess: true,
    steps: wired.steps,
    stages: stages,
    isStagedMode: false,
    awaitingBackgroundTasks: false,
    isTurnSettled: isTurnSettled,
    foldCount: foldCount,
    foldedStitches: collected.stitches,
    foldedItemCount: collected.foldedItemCount,
    foldedStepCount: collected.foldedStepCount,
    totalStepCount: totalStepCount,
    showLiveCursor: hasStitchRow && streaming,
    totalDuration: totalDuration,
    summaryText: summary,
    failureNote: failureNote,
    finalAnswer: finalAnswer,
    finalAnswerStreaming: streaming && hasFinalAnswer,
    standaloneThinking: const [],
    headerBottomLine: wired.headerBottom,
    stitchTopLine: wired.stitchTop,
    stitchBottomLine: wired.stitchBottom,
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
    finalAnswer: finalAnswer,
    finalAnswerStreaming: streaming && hasFinalAnswer,
    standaloneThinking: standalone,
    headerBottomLine: headerBottom,
    stitchTopLine: QiaoyueLineTone.none,
    stitchBottomLine: QiaoyueLineTone.none,
  );
}

class _RawStage {
  const _RawStage({required this.processItems, this.text});

  final List<_RawItem> processItems;
  final String? text;
}

class _StageDraft {
  const _StageDraft({
    required this.stageIndex,
    required this.stableId,
    required this.steps,
    required this.foldCount,
    required this.collapseLimit,
    required this.foldedStitches,
    required this.foldedItemCount,
    required this.foldedStepCount,
    required this.totalStepCount,
    required this.summaryText,
    required this.isSettledStage,
    required this.showLiveCursor,
    this.duration,
    this.failureNote,
    this.text,
    this.textStreaming = false,
  });

  final int stageIndex;
  final String stableId;
  final List<ChoreographyRow> steps;
  final int foldCount;
  final int collapseLimit;
  final List<TurnStitch> foldedStitches;
  final int foldedItemCount;
  final int foldedStepCount;
  final int totalStepCount;
  final Duration? duration;
  final String summaryText;
  final String? failureNote;
  final bool isSettledStage;
  final bool showLiveCursor;
  final String? text;
  final bool textStreaming;

  bool get hasStitchRow => steps.isNotEmpty && foldCount > 0;
  bool get hasText => text != null && text!.trim().isNotEmpty;
}

/// 按正文（`_RawText`）边界将整轮原始片段切分为若干「前置过程 + 正文」阶段。
///
/// Gemini `groundingMetadata`、OpenRouter / Perplexity / OpenAI Chat `citations`
/// 等协议级引用块往往随流末段在正文之后送达；将其归入末段正文之前的过程步骤，
/// 避免把唯一回答误判成中段旁白并整体折叠进针脚行。
List<_RawStage> _splitRawStages(
  List<_RawItem> raw, {
  required bool streaming,
  required bool allTextsAreProgress,
}) {
  final stages = <_RawStage>[];
  var currentProcess = <_RawItem>[];
  for (final item in raw) {
    if (item case _RawText(:final text)) {
      stages.add(_RawStage(processItems: currentProcess, text: text));
      currentProcess = <_RawItem>[];
    } else {
      currentProcess.add(item);
    }
  }
  if (currentProcess.isNotEmpty) {
    final trailingSettledNativeSearchOnly =
        !allTextsAreProgress &&
        stages.isNotEmpty &&
        stages.last.text != null &&
        currentProcess.every(
          (item) =>
              item is _RawNativeSearch &&
              !(streaming && item.snapshot.isSearching),
        );
    if (trailingSettledNativeSearchOnly) {
      final prev = stages.removeLast();
      stages.add(
        _RawStage(
          processItems: [...prev.processItems, ...currentProcess],
          text: prev.text,
        ),
      );
    } else {
      stages.add(_RawStage(processItems: currentProcess));
    }
  }
  return stages;
}

/// 同步构建每段的过程步骤列表与全轮扁平过程列表（含历史正文 `NarrationChoreographyRow`），
/// 保证同一思考/工具/查阅在分段模式与终态合拢模式间拥有完全一致的 `index`、`stableId` 与 `sectionIndex`。
({List<ChoreographyRow> globalSteps, List<List<ChoreographyRow>> stageSteps})
_buildStagedAndGlobalSteps({
  required ChatMessage message,
  required List<_RawStage> rawStages,
  required Map<String, ToolCallRecord> records,
  required Map<String, StreamingToolCall> streamingCalls,
  required bool streaming,
  required bool hasFinalAnswer,
}) {
  final globalRows = <ChoreographyRow>[];
  final stageRowsList = <List<ChoreographyRow>>[];

  var thinkingCount = 0;
  for (final stage in rawStages) {
    for (final item in stage.processItems) {
      if (item is _RawThinking) thinkingCount++;
    }
  }
  final onlyThinking = thinkingCount == 1;
  var thinkOrdinal = 0;
  var narrOrdinal = 0;
  final seenNativeSearchKeys = <String, int>{};
  var sectionIndex = -1;
  var hasEmittedProcess = false;
  var pendingStageSectionBump = false;

  int currentSec() => sectionIndex < 0 ? 0 : sectionIndex;

  void prepareNonThinkingProcessSection() {
    if (pendingStageSectionBump && hasEmittedProcess) {
      sectionIndex++;
      pendingStageSectionBump = false;
    } else if (sectionIndex < 0) {
      sectionIndex = 0;
    }
  }

  for (var sIdx = 0; sIdx < rawStages.length; sIdx++) {
    final stage = rawStages[sIdx];
    final isLastStage = sIdx == rawStages.length - 1;
    final stageRows = <ChoreographyRow>[];
    final pendingCluster = <InspectClusterItem>[];

    void addProcessRow(ChoreographyRow row) {
      globalRows.add(row);
      stageRows.add(row);
      hasEmittedProcess = true;
    }

    void flushCluster() {
      if (pendingCluster.isEmpty) return;
      final sec = currentSec();
      if (pendingCluster.length == 1) {
        final single = pendingCluster.single;
        final stitch = stitchKindForTool(
          single.toolName,
          record: single.record,
        );
        addProcessRow(
          ToolChoreographyRow(
            index: globalRows.length,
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
        addProcessRow(
          ClusterChoreographyRow(
            index: globalRows.length,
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

    final items = stage.processItems;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final isLastProcessItem =
          isLastStage && i == items.length - 1 && !hasFinalAnswer;

      switch (item) {
        case _RawThinking():
          flushCluster();
          sectionIndex++;
          pendingStageSectionBump = false;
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
          addProcessRow(
            ThinkingChoreographyRow(
              index: globalRows.length,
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

        case _RawTool(:final toolCallId):
          prepareNonThinkingProcessSection();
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
            addProcessRow(
              ToolChoreographyRow(
                index: globalRows.length,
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
          prepareNonThinkingProcessSection();
          addProcessRow(
            IncompleteToolChoreographyRow(
              index: globalRows.length,
              sectionIndex: currentSec(),
              stableId:
                  'incomplete-tool-${message.id}-${part.partId ?? ordinal}',
              folded: false,
              stitches: [stitchKindForTool(part.toolName, incomplete: part)],
              part: part,
            ),
          );

        case _RawNativeSearch(:final part, :final snapshot, :final ordinal):
          flushCluster();
          prepareNonThinkingProcessSection();
          final rawKey = part.partId ?? '$ordinal';
          final seenCount = (seenNativeSearchKeys[rawKey] ?? 0) + 1;
          seenNativeSearchKeys[rawKey] = seenCount;
          final uniqueKey = seenCount == 1 ? rawKey : '$rawKey#$seenCount';
          addProcessRow(
            NativeWebSearchChoreographyRow(
              index: globalRows.length,
              sectionIndex: currentSec(),
              stableId: 'native-search-${message.id}-$uniqueKey',
              isActive: streaming && snapshot.isSearching,
              folded: false,
              stitches: [snapshot.isFailed ? StitchKind.fail : StitchKind.read],
              part: part,
              snapshot: snapshot,
            ),
          );

        case _RawText():
          break;
      }
    }
    flushCluster();
    stageRowsList.add(stageRows);

    // 非末段的正文属于历史过程正文：编入全轮历史步骤供终态合拢后展开查看，并在下一段产生段间空隙。
    final stageText = stage.text;
    if (!isLastStage && stageText != null && stageText.trim().isNotEmpty) {
      if (sectionIndex < 0) sectionIndex = 0;
      globalRows.add(
        NarrationChoreographyRow(
          index: globalRows.length,
          sectionIndex: currentSec(),
          stableId: 'narr-${message.id}-${narrOrdinal++}',
          isActive: false,
          folded: false,
          text: stageText.trim(),
          streaming: false,
        ),
      );
      if (hasEmittedProcess) {
        pendingStageSectionBump = true;
      }
    }
  }

  return (globalSteps: globalRows, stageSteps: stageRowsList);
}

({
  List<TurnStitch> stitches,
  int foldedItemCount,
  int foldedStepCount,
  int totalStepCount,
})
_collectFoldedStitches(List<ChoreographyRow> steps, int foldCount) {
  final foldedStitches = <TurnStitch>[];
  var foldedItemCount = 0;
  var foldedStepCount = 0;
  var totalStepCount = 0;
  var prevSec = -1;

  for (var i = 0; i < steps.length; i++) {
    final step = steps[i];
    totalStepCount += step.stepCount;
    if (i >= foldCount) continue;

    foldedItemCount++;
    foldedStepCount += step.stepCount;
    if (step.stitches.isNotEmpty) {
      if (prevSec >= 0 && step.sectionIndex != prevSec) {
        foldedStitches.add(
          TurnStitch(
            id: 'gap-${step.stableId}',
            kind: StitchKind.gap,
            stepIndex: step.index,
            indexInStep: 0,
            sectionIndex: step.sectionIndex,
          ),
        );
      }
      prevSec = step.sectionIndex;
      for (var k = 0; k < step.stitches.length; k++) {
        foldedStitches.add(
          TurnStitch(
            id: '${step.stableId}#$k',
            kind: step.stitches[k],
            stepIndex: step.index,
            indexInStep: k,
            sectionIndex: step.sectionIndex,
          ),
        );
      }
    }
  }

  return (
    stitches: foldedStitches,
    foldedItemCount: foldedItemCount,
    foldedStepCount: foldedStepCount,
    totalStepCount: totalStepCount,
  );
}

Duration? _resolveStageDuration({
  required List<ChoreographyRow> steps,
  required Map<String, ToolCallRecord> records,
}) {
  DateTime? earliest;
  DateTime? latest;
  var thinkingMs = 0;

  void recordToolSpan(ToolCallRecord? rec) {
    if (rec == null) return;
    final start = rec.startedAt ?? rec.createdAt;
    if (earliest == null || start.isBefore(earliest!)) earliest = start;
    final end = rec.finishedAt;
    if (end != null && (latest == null || end.isAfter(latest!))) latest = end;
  }

  for (final step in steps) {
    switch (step) {
      case ThinkingChoreographyRow(:final duration, :final startedAt):
        if (duration != null) thinkingMs += duration.inMilliseconds;
        if (startedAt != null &&
            (earliest == null || startedAt.isBefore(earliest!))) {
          earliest = startedAt;
        }
      case ClusterChoreographyRow(:final items):
        for (final item in items) {
          recordToolSpan(item.record ?? records[item.toolCallId]);
        }
      case ToolChoreographyRow(:final toolCallId, :final record):
        recordToolSpan(record ?? records[toolCallId]);
      case NarrationChoreographyRow() ||
          IncompleteToolChoreographyRow() ||
          NativeWebSearchChoreographyRow():
        break;
    }
  }

  var spanMs = 0;
  if (earliest != null && latest != null && !latest!.isBefore(earliest!)) {
    spanMs = latest!.difference(earliest!).inMilliseconds;
  }
  final bestMs = math.max(spanMs, thinkingMs);
  if (bestMs >= 100) return Duration(milliseconds: bestMs);
  return null;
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
      case NativeWebSearchChoreographyRow(:final snapshot):
        if (!snapshot.isSearching) return true;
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

void _applyRailTones(List<_RailNode> openNodes) {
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
}

({
  List<ChoreographyRow> steps,
  QiaoyueLineTone headerBottom,
  QiaoyueLineTone stitchTop,
  QiaoyueLineTone stitchBottom,
  QiaoyueLineTone finalAnswerTop,
  QiaoyueLineTone finalAnswerBottom,
})
_wireVisibleRails({
  required List<ChoreographyRow> steps,
  required int foldCount,
  required int collapseLimit,
  required bool processExpanded,
  required bool streaming,
  required bool hasStitchRow,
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

  final stepNodes = <int, _RailNode>{};
  for (var i = 0; i < steps.length; i++) {
    final folded = i < foldCount;
    if (folded && !processExpanded) continue;
    final row = steps[i];
    final confirming = row is ToolChoreographyRow && row.isAwaitingConfirmation;
    final failed =
        (row is ToolChoreographyRow && row.isFailed) ||
        (row is IncompleteToolChoreographyRow && row.isInterrupted) ||
        (row is NativeWebSearchChoreographyRow && row.isFailed);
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

  _applyRailTones(openNodes);

  final updatedSteps = <ChoreographyRow>[
    for (var i = 0; i < steps.length; i++)
      steps[i].withState(
        folded: i < foldCount,
        windowCollapsed:
            i >= foldCount && i < collapseLimit && !steps[i].isActive,
        topLine: stepNodes[i]?.top ?? QiaoyueLineTone.thread,
        bottomLine: stepNodes[i]?.bottom ?? QiaoyueLineTone.thread,
      ),
  ];

  return (
    steps: updatedSteps,
    headerBottom: headNode.bottom,
    stitchTop: stitchNode?.top ?? QiaoyueLineTone.none,
    stitchBottom: stitchNode?.bottom ?? QiaoyueLineTone.none,
    finalAnswerTop: finalNode?.top ?? QiaoyueLineTone.thread,
    finalAnswerBottom: finalNode?.bottom ?? QiaoyueLineTone.none,
  );
}

({List<TurnStage> stages, QiaoyueLineTone headerBottom}) _wireStagedRails({
  required List<_StageDraft> stageDrafts,
  required Set<String> expandedStageIds,
  required bool streaming,
  required bool awaitingBackgroundTasks,
  required bool isError,
  required bool showEndActions,
}) {
  final openNodes = <_RailNode>[];
  final headNode = _RailNode(active: false);
  openNodes.add(headNode);

  final stitchNodes = <int, _RailNode>{};
  final stepNodesByStage = <int, Map<int, _RailNode>>{};
  final textNodes = <int, _RailNode>{};

  for (var sIdx = 0; sIdx < stageDrafts.length; sIdx++) {
    final draft = stageDrafts[sIdx];
    final stageExpanded = expandedStageIds.contains(draft.stableId);
    if (draft.hasStitchRow) {
      final stitchNode = _RailNode(active: false);
      stitchNodes[sIdx] = stitchNode;
      openNodes.add(stitchNode);
    }

    final stageStepNodes = <int, _RailNode>{};
    for (var i = 0; i < draft.steps.length; i++) {
      final folded = i < draft.foldCount;
      if (folded && !stageExpanded) continue;
      final row = draft.steps[i];
      final confirming =
          row is ToolChoreographyRow && row.isAwaitingConfirmation;
      final failed =
          (row is ToolChoreographyRow && row.isFailed) ||
          (row is IncompleteToolChoreographyRow && row.isInterrupted) ||
          (row is NativeWebSearchChoreographyRow && row.isFailed);
      final node = _RailNode(
        active: streaming && row.isActive,
        confirming: confirming,
        failed: failed,
      );
      stageStepNodes[i] = node;
      openNodes.add(node);
    }
    stepNodesByStage[sIdx] = stageStepNodes;

    if (draft.hasText) {
      final textNode = _RailNode(
        active: false,
        isStreamingFinal: draft.textStreaming,
      );
      textNodes[sIdx] = textNode;
      openNodes.add(textNode);
    }
  }

  final lastStreamingText =
      stageDrafts.isNotEmpty && stageDrafts.last.textStreaming;
  if (lastStreamingText) {
    openNodes.add(_RailNode(active: true));
  } else if (!streaming && awaitingBackgroundTasks) {
    openNodes.add(_RailNode(active: true));
  }

  if (isError) {
    openNodes.add(_RailNode(active: false, isErrorCard: true));
  }

  if (showEndActions) {
    openNodes.add(_RailNode(active: false));
  }

  _applyRailTones(openNodes);

  final stages = <TurnStage>[];
  for (var sIdx = 0; sIdx < stageDrafts.length; sIdx++) {
    final draft = stageDrafts[sIdx];
    final nodes = stepNodesByStage[sIdx] ?? const <int, _RailNode>{};
    final updatedSteps = <ChoreographyRow>[
      for (var i = 0; i < draft.steps.length; i++)
        draft.steps[i].withState(
          folded: i < draft.foldCount,
          windowCollapsed:
              i >= draft.foldCount &&
              i < draft.collapseLimit &&
              !draft.steps[i].isActive,
          topLine: nodes[i]?.top ?? QiaoyueLineTone.thread,
          bottomLine: nodes[i]?.bottom ?? QiaoyueLineTone.thread,
        ),
    ];
    stages.add(
      TurnStage(
        stageIndex: draft.stageIndex,
        stableId: draft.stableId,
        steps: updatedSteps,
        foldCount: draft.foldCount,
        foldedStitches: draft.foldedStitches,
        foldedItemCount: draft.foldedItemCount,
        foldedStepCount: draft.foldedStepCount,
        totalStepCount: draft.totalStepCount,
        duration: draft.duration,
        summaryText: draft.summaryText,
        failureNote: draft.failureNote,
        isSettledStage: draft.isSettledStage,
        showLiveCursor: draft.showLiveCursor,
        text: draft.text,
        textStreaming: draft.textStreaming,
        stitchTopLine: stitchNodes[sIdx]?.top ?? QiaoyueLineTone.none,
        stitchBottomLine: stitchNodes[sIdx]?.bottom ?? QiaoyueLineTone.none,
        textTopLine: textNodes[sIdx]?.top ?? QiaoyueLineTone.thread,
        textBottomLine: textNodes[sIdx]?.bottom ?? QiaoyueLineTone.none,
      ),
    );
  }

  return (stages: stages, headerBottom: headNode.bottom);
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
  'read_file' || 'video_metadata' || 'video_read' => InspectKind.read,
  'list_files' => InspectKind.list,
  'grep' => InspectKind.grep,
  'find' => InspectKind.find,
  'system_info' => InspectKind.info,
  'read_memory' => InspectKind.memory,
  'read_history' ||
  'search_history' ||
  'read_conversation' => InspectKind.history,
  'read_skill' => InspectKind.skill,
  'read_ui_spec' => InspectKind.uiSpec,
  'tool_search' => InspectKind.toolSearch,
  'mcp_search' => InspectKind.mcpSearch,
  'mcp_resource' => InspectKind.mcpResource,
  'mcp_prompt' => InspectKind.mcpPrompt,
  'task_list' => InspectKind.tasks,
  'list_apps' => InspectKind.apps,
  _ => null,
};

String _inspectStringArg(Map<String, dynamic> args, String key) {
  final value = args[key];
  return value is String ? value : '';
}

String _inspectFirstStringArg(
  Map<String, dynamic> args,
  String primary,
  String fallback,
) {
  final first = args[primary];
  if (first is String && first.isNotEmpty) return first;
  final second = args[fallback];
  return second is String ? second : '';
}

String _inspectTarget(
  String toolName,
  Map<String, dynamic> args,
  StreamingToolCall? streaming,
) {
  if (streaming?.target case final String target when target.isNotEmpty) {
    return target;
  }
  return switch (toolName) {
    'read_file' => _inspectStringArg(args, 'path'),
    'video_metadata' => '视频信息',
    'video_read' => _inspectVideoReadTarget(args),
    'list_files' => args['path'] is String ? args['path'] as String : '.',
    'grep' || 'find' => _inspectStringArg(args, 'pattern'),
    'read_memory' || 'search_history' => _inspectStringArg(args, 'query'),
    'read_skill' => _inspectFirstStringArg(args, 'name', 'skillId'),
    'read_ui_spec' => uiSpecTopicLabel(
      args['topic'] is String ? args['topic'] as String : null,
    ),
    'tool_search' => _inspectFirstStringArg(args, 'tool', 'query'),
    'mcp_search' => _inspectFirstStringArg(args, 'query', 'server'),
    'mcp_resource' => _inspectFirstStringArg(args, 'uri', 'server'),
    'mcp_prompt' => _inspectFirstStringArg(args, 'name', 'server'),
    _ => '',
  };
}

String _inspectVideoReadTarget(Map<String, dynamic> args) {
  final start = (args['start_seconds'] as num?)?.toDouble();
  final end = (args['end_seconds'] as num?)?.toDouble();
  if (start != null && end != null) {
    String fmt(double s) {
      final total = s.round().clamp(0, 86400);
      final m = total ~/ 60;
      final sec = total % 60;
      return '${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
    }

    return '${fmt(start)}–${fmt(end)}';
  }
  return '视频片段';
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
    InspectKind.history => switch (toolName) {
      'search_history' => target.isEmpty ? '搜索历史会话' : '搜索历史「$target」',
      'read_conversation' => '回读历史会话',
      _ => '读取历史详情',
    },
    InspectKind.skill => target.isEmpty ? '读取 Skill' : '读取 Skill $target',
    InspectKind.uiSpec => target.isEmpty ? '读取界面规范' : '读取$target规范',
    InspectKind.toolSearch => target.isEmpty ? '发现工具' : '发现工具「$target」',
    InspectKind.mcpSearch => target.isEmpty ? '搜索 MCP 工具' : '搜索 MCP「$target」',
    InspectKind.mcpResource => target.isEmpty ? '查看 MCP 资源' : '读取资源 $target',
    InspectKind.mcpPrompt => target.isEmpty ? '查看 MCP 提示词' : '获取提示词 $target',
    InspectKind.tasks => '查看后台任务',
    InspectKind.apps => '获取应用列表',
  };
}

/// 不可变 [ToolCallRecord] 的派生指标缓存（弱引用，避免流式帧重复解析 JSON）。
class _DerivedToolMetrics {
  _DerivedToolMetrics({required this.isImageRead, required this.inspectMetric});

  final bool isImageRead;
  final String? inspectMetric;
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

  final computed = _DerivedToolMetrics(
    isImageRead: isImage,
    inspectMetric: inspectMetric,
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
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          if (decoded['type'] == 'audio') return '音频';
          if (decoded['type'] == 'video') return '视频';
        }
      } on FormatException {
        // 文本分页回执不是 JSON
      }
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
    case 'read_ui_spec':
      return uiSpecToolRightSummary(record);
    case 'tool_search':
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic> && decoded['totalMatches'] is num) {
          final count = (decoded['totalMatches'] as num).toInt();
          final activated =
              (decoded['activatedBuiltInTools'] as List?)?.length ?? 0;
          if (count == 0) return '无匹配';
          return activated > 0 ? '$count 项 · 激活 $activated' : '$count 个';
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
  if (source.any((it) => it.kind == InspectKind.uiSpec)) {
    parts.add('读取界面规范');
  }
  if (source.any((it) => it.kind == InspectKind.toolSearch)) {
    parts.add('发现工具');
  }
  if (source.any((it) => it.kind == InspectKind.mcpSearch)) {
    parts.add('搜索 MCP');
  }
  if (source.any((it) => it.kind == InspectKind.mcpResource)) {
    parts.add('读取 MCP 资源');
  }
  if (source.any((it) => it.kind == InspectKind.mcpPrompt)) {
    parts.add('获取 MCP 提示词');
  }
  if (source.any((it) => it.kind == InspectKind.tasks)) {
    parts.add('查看任务');
  }
  if (source.any((it) => it.kind == InspectKind.apps)) {
    parts.add('查看应用');
  }

  return parts.isEmpty ? '…' : parts.join(' · ');
}

({String summary, String? failureNote}) _summarizeTurn({
  required List<_RawItem> raw,
  required Map<String, ToolCallRecord> records,
}) {
  var dirsListed = 0;
  var filesRead = 0;
  var searches = 0;
  var commands = 0;
  var edits = 0;
  final editedFilePaths = <String>{};
  var webFetches = 0;
  var browserOps = 0;
  var httpRequests = 0;
  var deviceActions = 0;
  var subagents = 0;
  var questions = 0;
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
    if (item is _RawNativeSearch) {
      if (item.snapshot.isSearching) continue;
      if (item.snapshot.isFailed) {
        failedOthers++;
      } else if (item.snapshot.action == 'open_page') {
        webFetches++;
      } else {
        searches++;
      }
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
      case 'read_file' || 'video_metadata' || 'video_read':
        filesRead++;
      case 'grep' ||
          'find' ||
          'web_search' ||
          r'$web_search' ||
          'mcp_search' ||
          'tool_search':
        searches++;
      case 'shell' || 'android_shell' || 'root_device':
        commands++;
      case 'edit_file' || 'write_file':
        edits++;
        final rawPath = (rec.arguments['path'] as String?)?.trim() ?? '';
        if (rawPath.isNotEmpty) editedFilePaths.add(rawPath);
      case 'web_fetch':
        webFetches++;
      case 'browser':
        browserOps++;
      case 'http_request':
        httpRequests++;
      case 'delegate_task':
        subagents++;
      case AskQuestionTool.toolName:
        questions++;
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

  final editedFileCount = editedFilePaths.isNotEmpty
      ? editedFilePaths.length
      : edits;
  final parts = <String>[
    if (dirsListed > 0) '列目录',
    if (filesRead > 0) '读 $filesRead 个文件',
    if (searches > 0) '搜索 $searches 次',
    if (editedFileCount > 0) '改 $editedFileCount 个文件',
    if (commands > 0) '$commands 条命令',
    if (webFetches > 0) '抓取 $webFetches 个网页',
    if (browserOps > 0) '浏览网页 $browserOps 次',
    if (httpRequests > 0) '$httpRequests 次请求',
    if (subagents > 0) '委派 $subagents 个子任务',
    if (questions > 0) '询问 $questions 次',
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
      path.endsWith('.heic') ||
      path.endsWith('.mp3') ||
      path.endsWith('.wav') ||
      path.endsWith('.m4a') ||
      path.endsWith('.ogg') ||
      path.endsWith('.opus') ||
      path.endsWith('.flac') ||
      path.endsWith('.aac') ||
      path.endsWith('.mp4') ||
      path.endsWith('.webm') ||
      path.endsWith('.mov') ||
      path.endsWith('.mkv') ||
      path.endsWith('.avi')) {
    return true;
  }
  final raw = record.result;
  if (raw == null || raw.isEmpty) return false;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> &&
        (decoded['type'] == 'image' ||
            decoded['type'] == 'audio' ||
            decoded['type'] == 'video');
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
  var nativeSearchOrdinal = 0;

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
      case ProviderPart():
        final snapshot = NativeWebSearchSnapshot.tryParse(part.data);
        if (snapshot != null) {
          flush();
          items.add(_RawNativeSearch(part, snapshot, nativeSearchOrdinal++));
        }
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

class _RawNativeSearch extends _RawItem {
  const _RawNativeSearch(this.part, this.snapshot, this.ordinal);
  final ProviderPart part;
  final NativeWebSearchSnapshot snapshot;
  final int ordinal;
}
