import 'dart:convert';
import 'dart:math' as math;

import '../../../core/media/media_input_spec.dart';
import '../../../core/native/phase_core.dart';
import '../../../core/native/phase_tools_client.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../providers/request_plan.dart';
import '../../../providers/tool_result_images.dart';
import 'prompt_assembly.dart';

/// 10 类上下文预算分项估算（与服务端真实 [TokenUsage] 严格区分，仅用于本地预算护栏与调试对比）。
class ContextTokenBreakdown {
  const ContextTokenBreakdown({
    this.behaviorPromptTokens = 0,
    this.assistantPersonaTokens = 0,
    this.userInstructionsTokens = 0,
    this.dynamicMemoryAndRecallTokens = 0,
    this.toolDefinitionsAndDiscoveryTokens = 0,
    this.runtimeEnvironmentTokens = 0,
    this.historyAndSummaryTokens = 0,
    this.structuredBlocksTokens = 0,
    this.attachmentsAndToolResultsTokens = 0,
    this.outputAndReasoningReserveTokens = 0,
  });

  final int behaviorPromptTokens;
  final int assistantPersonaTokens;
  final int userInstructionsTokens;
  final int dynamicMemoryAndRecallTokens;
  final int toolDefinitionsAndDiscoveryTokens;
  final int runtimeEnvironmentTokens;
  final int historyAndSummaryTokens;
  final int structuredBlocksTokens;
  final int attachmentsAndToolResultsTokens;
  final int outputAndReasoningReserveTokens;

  int get totalInputTokens =>
      behaviorPromptTokens +
      assistantPersonaTokens +
      userInstructionsTokens +
      dynamicMemoryAndRecallTokens +
      toolDefinitionsAndDiscoveryTokens +
      runtimeEnvironmentTokens +
      historyAndSummaryTokens +
      structuredBlocksTokens +
      attachmentsAndToolResultsTokens;

  int get totalWithReserveTokens =>
      totalInputTokens + outputAndReasoningReserveTokens;

  List<({String key, String label, int tokens})> get labeledEntries => [
    (key: 'behaviorPrompt', label: '基础行为提示词', tokens: behaviorPromptTokens),
    (key: 'assistantPersona', label: '助手身份与人格', tokens: assistantPersonaTokens),
    (key: 'userInstructions', label: '用户全局指令', tokens: userInstructionsTokens),
    (
      key: 'dynamicMemoryAndRecall',
      label: '动态记忆与历史召回',
      tokens: dynamicMemoryAndRecallTokens,
    ),
    (
      key: 'toolDefinitionsAndDiscovery',
      label: '工具定义与发现结果',
      tokens: toolDefinitionsAndDiscoveryTokens,
    ),
    (
      key: 'runtimeEnvironment',
      label: '运行环境说明',
      tokens: runtimeEnvironmentTokens,
    ),
    (
      key: 'historyAndSummary',
      label: '对话历史与压缩摘要',
      tokens: historyAndSummaryTokens,
    ),
    (
      key: 'structuredBlocks',
      label: '生成式 UI 与文案块',
      tokens: structuredBlocksTokens,
    ),
    (
      key: 'attachmentsAndToolResults',
      label: '附件与工具执行结果',
      tokens: attachmentsAndToolResultsTokens,
    ),
    (
      key: 'outputAndReasoningReserve',
      label: '输出与推理预留空间',
      tokens: outputAndReasoningReserveTokens,
    ),
  ];

  Map<String, dynamic> toJson() => {
    'behaviorPromptTokens': behaviorPromptTokens,
    'assistantPersonaTokens': assistantPersonaTokens,
    'userInstructionsTokens': userInstructionsTokens,
    'dynamicMemoryAndRecallTokens': dynamicMemoryAndRecallTokens,
    'toolDefinitionsAndDiscoveryTokens': toolDefinitionsAndDiscoveryTokens,
    'runtimeEnvironmentTokens': runtimeEnvironmentTokens,
    'historyAndSummaryTokens': historyAndSummaryTokens,
    'structuredBlocksTokens': structuredBlocksTokens,
    'attachmentsAndToolResultsTokens': attachmentsAndToolResultsTokens,
    'outputAndReasoningReserveTokens': outputAndReasoningReserveTokens,
  };

  factory ContextTokenBreakdown.fromJson(Map<String, dynamic> json) {
    int readInt(String key) => (json[key] as num?)?.toInt() ?? 0;
    return ContextTokenBreakdown(
      behaviorPromptTokens: readInt('behaviorPromptTokens'),
      assistantPersonaTokens: readInt('assistantPersonaTokens'),
      userInstructionsTokens: readInt('userInstructionsTokens'),
      dynamicMemoryAndRecallTokens: readInt('dynamicMemoryAndRecallTokens'),
      toolDefinitionsAndDiscoveryTokens: readInt(
        'toolDefinitionsAndDiscoveryTokens',
      ),
      runtimeEnvironmentTokens: readInt('runtimeEnvironmentTokens'),
      historyAndSummaryTokens: readInt('historyAndSummaryTokens'),
      structuredBlocksTokens: readInt('structuredBlocksTokens'),
      attachmentsAndToolResultsTokens: readInt(
        'attachmentsAndToolResultsTokens',
      ),
      outputAndReasoningReserveTokens: readInt(
        'outputAndReasoningReserveTokens',
      ),
    );
  }
}

/// 7 级超限阶梯裁剪动作。
enum ContextTrimAction {
  downgradeOldVisualImages,
  foldHistoricalProgress,
  summarizeOlderStructuredBlocks,
  shrinkDynamicMemory,
  archiveStaleToolDiscovery,
  requiresCompaction,
  rejected,
}

/// 阶梯裁剪结果。
class ContextOverflowTrimResult {
  const ContextOverflowTrimResult({
    required this.messages,
    required this.appliedActions,
    required this.estimatedTokensAfter,
    required this.fitsBudget,
    required this.requiresCompaction,
    this.rejectionReason,
  });

  final List<ResolvedMessage> messages;
  final List<ContextTrimAction> appliedActions;
  final int estimatedTokensAfter;
  final bool fitsBudget;
  final bool requiresCompaction;
  final String? rejectionReason;
}

/// 上下文预算治理：10 类本地估算、动态窗口护栏与 7 级受保护阶梯裁剪。
abstract final class ContextBudgetGovernance {
  /// 本地文本 Token 估算：Rust 核心就绪时走精确 LRU `tiktoken-rs`，否则走语言感知校准估算。
  static int estimateTextTokens(String text) {
    if (text.isEmpty) return 0;
    if (PhaseCore.isInitialized) {
      try {
        return PhaseToolsClient.countTokensSync(text);
      } on Object {
        // 降级到纯 Dart 校准估算
      }
    }
    var cjkCount = 0;
    var asciiBytes = 0;
    var otherMultiBytes = 0;
    for (final rune in text.runes) {
      if (rune < 0x80) {
        asciiBytes++;
      } else if ((rune >= 0x4E00 && rune <= 0x9FFF) ||
          (rune >= 0x3400 && rune <= 0x4DBF) ||
          (rune >= 0x3000 && rune <= 0x30FF) ||
          (rune >= 0xFF00 && rune <= 0xFFEF)) {
        cjkCount++;
      } else {
        otherMultiBytes++;
      }
    }
    final asciiTokens = (asciiBytes / 3.7).ceil();
    final cjkTokens = (cjkCount * 0.95).ceil();
    final otherTokens = (otherMultiBytes * 0.85).ceil();
    return math.max(1, asciiTokens + cjkTokens + otherTokens);
  }

  /// 对 JSON 结构（如工具 Schema / 协议参数）执行一致的本地 Token 估算。
  static int estimateJsonTokens(Object? value) {
    if (value == null) return 0;
    if (value is String) return estimateTextTokens(value);
    if (PhaseCore.isInitialized) {
      try {
        return PhaseToolsClient.countTokensSync(jsonEncode(value));
      } on Object {
        // 降级估算
      }
    }
    final bytes = jsonUtf8ByteLength(value);
    return math.max(1, (bytes / 3.4).ceil());
  }

  /// 计算本次请求的 10 类独立分项估算。
  static ContextTokenBreakdown analyze({
    required ChatRequest request,
    AssembledSystemPrompt? assembledPrompt,
    required int outputReserveTokens,
    required int marginTokens,
  }) {
    var behavior = 0;
    var persona = 0;
    var userInstr = 0;

    if (assembledPrompt != null) {
      behavior = assembledPrompt.behaviorPromptTokens;
      persona = assembledPrompt.assistantPersonaTokens;
      userInstr = assembledPrompt.userInstructionsTokens;
    } else if (request.systemPrompt.isNotEmpty) {
      behavior += estimateTextTokens(request.systemPrompt);
    }

    var dynamicMemory = 0;
    var toolsAndDiscovery = 0;
    for (final tool in request.tools) {
      toolsAndDiscovery += estimateJsonTokens({
        'name': tool.name,
        'description': tool.description,
        'parameters': tool.inputSchema,
      });
    }

    var runtimeEnv = 0;
    var historyAndSummary = 0;
    var structuredBlocks = 0;
    var attachmentsAndResults = 0;

    final discoveryCallIds = <String>{};
    for (final msg in request.messages) {
      for (final part in msg.parts) {
        if (part is ResolvedToolCall &&
            (part.toolName == 'mcp_search' || part.toolName == 'tool_search')) {
          discoveryCallIds.add(part.callId);
        }
      }
    }

    for (final msg in request.messages) {
      if (msg.isDynamicContext) {
        for (final part in msg.parts) {
          if (part is ResolvedText) {
            dynamicMemory += estimateTextTokens(part.text);
          }
        }
        continue;
      }
      if (msg.isRuntimeContext) {
        for (final part in msg.parts) {
          if (part is ResolvedText) {
            runtimeEnv += estimateTextTokens(part.text);
          }
        }
        continue;
      }

      for (final part in msg.parts) {
        switch (part) {
          case ResolvedText(:final text):
            final tokens = estimateTextTokens(text);
            if (_isStructuredBlockText(text)) {
              structuredBlocks += tokens;
            } else {
              historyAndSummary += tokens;
            }
          case ResolvedReasoning(:final text):
            historyAndSummary += estimateTextTokens(text);
          case ResolvedImage():
            attachmentsAndResults += 1024;
          case ResolvedAudio(:final attachment):
            attachmentsAndResults += estimateAudioTokens(
              byteLength: attachment.size,
            );
          case ResolvedVideo(:final attachment):
            attachmentsAndResults += estimateVideoTokens(
              byteLength: attachment.size,
            );
          case ResolvedToolCall(:final toolName, :final arguments):
            final callTokens =
                estimateTextTokens(toolName) + estimateJsonTokens(arguments);
            if (toolName == 'mcp_search' || toolName == 'tool_search') {
              toolsAndDiscovery += callTokens;
            } else {
              historyAndSummary += callTokens;
            }
          case ResolvedToolResult(
            :final callId,
            :final content,
            :final images,
            :final audios,
            :final videos,
          ):
            final resTokens =
                estimateTextTokens(content) +
                images.length * 1024 +
                audios.fold<int>(
                  0,
                  (sum, a) => sum + estimateAudioTokens(byteLength: a.size),
                ) +
                videos.fold<int>(
                  0,
                  (sum, v) => sum + estimateVideoTokens(byteLength: v.size),
                );
            if (discoveryCallIds.contains(callId)) {
              toolsAndDiscovery += resTokens;
            } else {
              attachmentsAndResults += resTokens;
            }
        }
      }
    }

    return ContextTokenBreakdown(
      behaviorPromptTokens: behavior,
      assistantPersonaTokens: persona,
      userInstructionsTokens: userInstr,
      dynamicMemoryAndRecallTokens: dynamicMemory,
      toolDefinitionsAndDiscoveryTokens: toolsAndDiscovery,
      runtimeEnvironmentTokens: runtimeEnv,
      historyAndSummaryTokens: historyAndSummary,
      structuredBlocksTokens: structuredBlocks,
      attachmentsAndToolResultsTokens: attachmentsAndResults,
      outputAndReasoningReserveTokens: math.max(
        0,
        outputReserveTokens + marginTokens,
      ),
    );
  }

  /// 按 7 级受保护阶梯裁剪超窗消息（绝不裁剪受保护消息与正在编辑的冻结草稿，严格保持工具配对）。
  static ContextOverflowTrimResult applyOverflowTrimming({
    required List<ResolvedMessage> messages,
    required int fixedPrefixTokens,
    required int inputBudget,
    required Set<String> protectedMessageIds,
  }) {
    if (inputBudget <= 0) {
      return ContextOverflowTrimResult(
        messages: messages,
        appliedActions: const [ContextTrimAction.rejected],
        estimatedTokensAfter: fixedPrefixTokens + _estimateMessages(messages),
        fitsBudget: false,
        requiresCompaction: false,
        rejectionReason: '模型有效输入窗口不足（inputBudget <= 0），请调整上下文窗口或输出预留。',
      );
    }

    var current = List<ResolvedMessage>.of(messages);
    final applied = <ContextTrimAction>[];
    int total() => fixedPrefixTokens + _estimateMessages(current);

    if (total() <= inputBudget) {
      return ContextOverflowTrimResult(
        messages: current,
        appliedActions: applied,
        estimatedTokensAfter: total(),
        fitsBudget: true,
        requiresCompaction: false,
      );
    }

    // 1. 旧视觉截图与历史工具音视频降级
    final imgDowngraded = projectToolResultMedia(
      projectVisualToolImages(current),
    );
    if (_estimateMessages(imgDowngraded) < _estimateMessages(current)) {
      current = imgDowngraded;
      applied.add(ContextTrimAction.downgradeOldVisualImages);
      if (total() <= inputBudget) {
        return _done(current, applied, total(), true, false);
      }
    }

    // 2. 折叠较早历史助手轮中的过程性进度文本（保留最近 2 条消息与工具配对）
    final progressFolded = _foldHistoricalProgress(
      current,
      protectedMessageIds,
    );
    if (_estimateMessages(progressFolded) < _estimateMessages(current)) {
      current = progressFolded;
      applied.add(ContextTrimAction.foldHistoricalProgress);
      if (total() <= inputBudget) {
        return _done(current, applied, total(), true, false);
      }
    }

    // 3. 较早 UI / Writing Block 原文降摘要（绝对保护当前冻结草稿 `<writing_block_context>`）
    final blocksCompacted = _compactOlderStructuredBlocks(
      current,
      protectedMessageIds,
    );
    if (_estimateMessages(blocksCompacted) < _estimateMessages(current)) {
      current = blocksCompacted;
      applied.add(ContextTrimAction.summarizeOlderStructuredBlocks);
      if (total() <= inputBudget) {
        return _done(current, applied, total(), true, false);
      }
    }

    // 4. 收缩动态记忆快照（保留尾部 memory_delta 与受保护消息）
    final memoryShrunk = _shrinkDynamicMemory(current);
    if (_estimateMessages(memoryShrunk) < _estimateMessages(current)) {
      current = memoryShrunk;
      applied.add(ContextTrimAction.shrinkDynamicMemory);
      if (total() <= inputBudget) {
        return _done(current, applied, total(), true, false);
      }
    }

    // 5. 归档过期工具发现结果（保留 tool_result callId 配对）
    final discoveryArchived = _archiveStaleToolDiscovery(
      current,
      protectedMessageIds,
    );
    if (_estimateMessages(discoveryArchived) < _estimateMessages(current)) {
      current = discoveryArchived;
      applied.add(ContextTrimAction.archiveStaleToolDiscovery);
      if (total() <= inputBudget) {
        return _done(current, applied, total(), true, false);
      }
    }

    // 6. 仍超窗：标记需要增量上下文压缩（由 CompactionCoordinator 执行）
    applied.add(ContextTrimAction.requiresCompaction);
    return _done(current, applied, total(), false, true);
  }

  static ContextOverflowTrimResult _done(
    List<ResolvedMessage> messages,
    List<ContextTrimAction> applied,
    int tokens,
    bool fits,
    bool needsCompaction,
  ) => ContextOverflowTrimResult(
    messages: messages,
    appliedActions: List.unmodifiable(applied),
    estimatedTokensAfter: tokens,
    fitsBudget: fits,
    requiresCompaction: needsCompaction,
  );

  static int _estimateMessages(List<ResolvedMessage> messages) {
    var sum = 0;
    for (final msg in messages) {
      for (final part in msg.parts) {
        sum += switch (part) {
          ResolvedText(:final text) => estimateTextTokens(text),
          ResolvedReasoning(:final text) => estimateTextTokens(text),
          ResolvedImage() => 1024,
          ResolvedAudio(:final attachment) => estimateAudioTokens(
            byteLength: attachment.size,
          ),
          ResolvedVideo(:final attachment) => estimateVideoTokens(
            byteLength: attachment.size,
          ),
          ResolvedToolCall(:final toolName, :final arguments) =>
            estimateTextTokens(toolName) + estimateJsonTokens(arguments),
          ResolvedToolResult(
            :final content,
            :final images,
            :final audios,
            :final videos,
          ) =>
            estimateTextTokens(content) +
                images.length * 1024 +
                audios.fold<int>(
                  0,
                  (sum, a) => sum + estimateAudioTokens(byteLength: a.size),
                ) +
                videos.fold<int>(
                  0,
                  (sum, v) => sum + estimateVideoTokens(byteLength: v.size),
                ),
        };
      }
    }
    return sum;
  }

  static bool _isStructuredBlockText(String text) =>
      text.contains('<phase-ui') ||
      text.contains('<phase-draft') ||
      text.contains('<writing_block_context') ||
      text.contains('"type":"generated_ui"') ||
      text.contains('"type":"writing_block"');

  static bool _isProtected(
    ResolvedMessage msg,
    int index,
    int total,
    Set<String> protectedIds,
  ) {
    if (index >= total - 2) return true;
    if (msg.sourceMessageId != null &&
        protectedIds.contains(msg.sourceMessageId)) {
      return true;
    }
    // 绝对保护显式关联的冻结文案草稿与最新摘要
    for (final p in msg.parts) {
      if (p is ResolvedText && p.text.contains('<writing_block_context')) {
        return true;
      }
    }
    return false;
  }

  static List<ResolvedMessage> _foldHistoricalProgress(
    List<ResolvedMessage> messages,
    Set<String> protectedIds,
  ) {
    return [
      for (var i = 0; i < messages.length; i++)
        _foldSingleProgress(messages[i], i, messages.length, protectedIds),
    ];
  }

  static ResolvedMessage _foldSingleProgress(
    ResolvedMessage msg,
    int index,
    int total,
    Set<String> protectedIds,
  ) {
    if (msg.role != ChatRole.assistant ||
        _isProtected(msg, index, total, protectedIds)) {
      return msg;
    }
    final hasToolCalls = msg.parts.any((p) => p is ResolvedToolCall);
    if (!hasToolCalls) return msg;
    var changed = false;
    final nextParts = <ResolvedPart>[];
    for (final part in msg.parts) {
      if (part is ResolvedText &&
          part.providerData == null &&
          part.text.length > 120) {
        changed = true;
        nextParts.add(
          ResolvedText('${part.text.substring(0, 80).trim()}…（历史过程已折叠）'),
        );
      } else {
        nextParts.add(part);
      }
    }
    if (!changed) return msg;
    return ResolvedMessage(
      role: msg.role,
      parts: nextParts,
      sameModel: msg.sameModel,
      sourceMessageId: msg.sourceMessageId,
      runtimeContextSections: msg.runtimeContextSections,
      isDynamicContext: msg.isDynamicContext,
      snapshotVersion: msg.snapshotVersion,
    );
  }

  static List<ResolvedMessage> _compactOlderStructuredBlocks(
    List<ResolvedMessage> messages,
    Set<String> protectedIds,
  ) {
    return [
      for (var i = 0; i < messages.length; i++)
        _compactBlockMsg(messages[i], i, messages.length, protectedIds),
    ];
  }

  static ResolvedMessage _compactBlockMsg(
    ResolvedMessage msg,
    int index,
    int total,
    Set<String> protectedIds,
  ) {
    // 仅收缩历史助手输出的结构化块，不误伤宿主运行态规范（如 generative_ui / writing_block）或用户输入。
    if (msg.role != ChatRole.assistant ||
        msg.isRuntimeContext ||
        msg.isDynamicContext ||
        _isProtected(msg, index, total, protectedIds)) {
      return msg;
    }
    var changed = false;
    final nextParts = <ResolvedPart>[];
    for (final part in msg.parts) {
      if (part is ResolvedText &&
          !part.text.contains('<writing_block_context') &&
          (part.text.contains('<phase-ui') ||
              part.text.contains('<phase-draft')) &&
          part.text.length > 260) {
        changed = true;
        final kind = part.text.contains('<phase-ui')
            ? 'generated_ui'
            : 'writing_block';
        nextParts.add(
          ResolvedText(
            '{"type":"$kind","trimmed":true,"note":"历史块已收缩，可用 read_history 回读"}',
          ),
        );
      } else {
        nextParts.add(part);
      }
    }
    if (!changed) return msg;
    return ResolvedMessage(
      role: msg.role,
      parts: nextParts,
      sameModel: msg.sameModel,
      sourceMessageId: msg.sourceMessageId,
      runtimeContextSections: msg.runtimeContextSections,
      isDynamicContext: msg.isDynamicContext,
      snapshotVersion: msg.snapshotVersion,
    );
  }

  static List<ResolvedMessage> _shrinkDynamicMemory(
    List<ResolvedMessage> messages,
  ) {
    return [
      for (final msg in messages)
        if (msg.isDynamicContext &&
            !msg.runtimeContextSections.contains('memory_delta'))
          ResolvedMessage(
            role: msg.role,
            parts: [
              for (final part in msg.parts)
                if (part is ResolvedText && part.text.runes.length > 480)
                  ResolvedText(_shrinkDynamicSnapshotText(part.text))
                else
                  part,
            ],
            sameModel: msg.sameModel,
            sourceMessageId: msg.sourceMessageId,
            runtimeContextSections: msg.runtimeContextSections,
            isDynamicContext: msg.isDynamicContext,
            snapshotVersion: msg.snapshotVersion,
          )
        else
          msg,
    ];
  }

  static final _refContextOpenTagPattern = RegExp(
    r'^<phase_reference_context\b[^>]*>',
  );
  static const _refContextCloseTag = '</phase_reference_context>';
  static const _shrinkNoticeComment = '<!-- 已按上下文预算收缩低优先级记忆 -->';

  /// 按 `<phase_reference_context ...>` 段落优先级与 UTF-16 rune 边界安全收缩动态记忆快照，
  /// 避免截断代理对，并在存在包裹标签时始终保留完整闭合标签 `</phase_reference_context>`。
  static String _shrinkDynamicSnapshotText(String text, {int maxRunes = 420}) {
    final trimmed = text.trim();
    if (trimmed.runes.length <= 480) return text;

    final openMatch = _refContextOpenTagPattern.firstMatch(trimmed);
    if (openMatch == null) {
      final clipped = _takeRunes(trimmed, maxRunes).trimRight();
      return '$clipped\n$_shrinkNoticeComment';
    }

    final openTag = openMatch.group(0)!;
    final closeIdx = trimmed.lastIndexOf(_refContextCloseTag);
    final inner = closeIdx > openMatch.end
        ? trimmed.substring(openMatch.end, closeIdx).trim()
        : trimmed.substring(openMatch.end).trim();

    final overheadRunes =
        openTag.runes.length +
        _refContextCloseTag.runes.length +
        _shrinkNoticeComment.runes.length +
        6;
    final bodyBudget = math.max(120, maxRunes - overheadRunes);

    final rawSections = [
      for (final section in inner.split(RegExp(r'\n{2,}')))
        if (section.trim().isNotEmpty) section.trim(),
    ];
    if (rawSections.isEmpty) {
      return '$openTag\n$_shrinkNoticeComment\n$_refContextCloseTag';
    }

    // 按段落优先级排序保留（核心资料与摘要 > 项目 > 长期记忆 > UI 状态 > 近期会话 > 宿主环境）。
    final indexed =
        [
          for (var i = 0; i < rawSections.length; i++)
            (
              index: i,
              priority: _dynamicSectionPriority(rawSections[i]),
              text: rawSections[i],
            ),
        ]..sort((a, b) {
          final pDiff = a.priority.compareTo(b.priority);
          return pDiff != 0 ? pDiff : a.index.compareTo(b.index);
        });

    final kept = <({int index, String text})>[];
    var usedRunes = 0;
    for (final section in indexed) {
      final sepCost = kept.isEmpty ? 0 : 2;
      final remaining = bodyBudget - usedRunes - sepCost;
      if (remaining <= 0) break;

      final sectionRunes = section.text.runes.length;
      if (sectionRunes <= remaining) {
        kept.add((index: section.index, text: section.text));
        usedRunes += sepCost + sectionRunes;
      } else if (remaining >= 40) {
        final partial = _shrinkSectionByLines(section.text, remaining);
        if (partial.isNotEmpty) {
          kept.add((index: section.index, text: partial));
          usedRunes += sepCost + partial.runes.length;
        }
        break;
      } else {
        break;
      }
    }

    kept.sort((a, b) => a.index.compareTo(b.index));
    final body = kept.map((s) => s.text).join('\n\n');
    if (body.isEmpty) {
      return '$openTag\n$_shrinkNoticeComment\n$_refContextCloseTag';
    }
    return '$openTag\n$body\n$_shrinkNoticeComment\n$_refContextCloseTag';
  }

  static int _dynamicSectionPriority(String section) {
    if (section.startsWith('[用户资料与记忆摘要]')) return 0;
    if (section.startsWith('[项目资料与指令]')) return 1;
    if (section.startsWith('[长期记忆]')) return 2;
    if (section.startsWith('[生成式 UI 状态]')) return 3;
    if (section.startsWith('[近期其他会话]')) return 4;
    if (section.startsWith('[时间、时区与工作区]')) return 5;
    return 6;
  }

  static String _shrinkSectionByLines(String section, int maxRunes) {
    final lines = section.split('\n');
    final buffer = <String>[];
    var used = 0;
    for (final line in lines) {
      final sep = buffer.isEmpty ? 0 : 1;
      final remaining = maxRunes - used - sep;
      if (remaining <= 0) break;
      final lineRunes = line.runes.length;
      if (lineRunes <= remaining) {
        buffer.add(line);
        used += sep + lineRunes;
      } else if (remaining >= 12) {
        buffer.add('${_takeRunes(line, remaining - 1).trimRight()}…');
        break;
      } else {
        break;
      }
    }
    return buffer.join('\n').trimRight();
  }

  static String _takeRunes(String text, int maxRunes) {
    if (maxRunes <= 0) return '';
    final runes = text.runes;
    if (runes.length <= maxRunes) return text;
    return String.fromCharCodes(runes.take(maxRunes));
  }

  static List<ResolvedMessage> _archiveStaleToolDiscovery(
    List<ResolvedMessage> messages,
    Set<String> protectedIds,
  ) {
    final discoveryIds = <String>{};
    for (var i = 0; i < messages.length - 2; i++) {
      final msg = messages[i];
      if (_isProtected(msg, i, messages.length, protectedIds)) continue;
      for (final part in msg.parts) {
        if (part is ResolvedToolCall &&
            (part.toolName == 'mcp_search' || part.toolName == 'tool_search')) {
          discoveryIds.add(part.callId);
        }
      }
    }
    if (discoveryIds.isEmpty) return messages;
    return [
      for (var i = 0; i < messages.length; i++)
        _archiveDiscoveryMsg(
          messages[i],
          i,
          messages.length,
          discoveryIds,
          protectedIds,
        ),
    ];
  }

  static ResolvedMessage _archiveDiscoveryMsg(
    ResolvedMessage msg,
    int index,
    int total,
    Set<String> discoveryIds,
    Set<String> protectedIds,
  ) {
    if (_isProtected(msg, index, total, protectedIds)) return msg;
    var changed = false;
    final nextParts = <ResolvedPart>[];
    for (final part in msg.parts) {
      if (part is ResolvedToolResult &&
          discoveryIds.contains(part.callId) &&
          part.content.length > 260) {
        changed = true;
        nextParts.add(
          ResolvedToolResult(
            callId: part.callId,
            content: '{"archived":true,"note":"早期工具发现结果已归档，如需完整参数定义请重新调用 tool_search"}',
            isError: part.isError,
            recordId: part.recordId,
            status: part.status,
            closed: part.closed,
            artifactIds: part.artifactIds,
          ),
        );
      } else {
        nextParts.add(part);
      }
    }
    if (!changed) return msg;
    return ResolvedMessage(
      role: msg.role,
      parts: nextParts,
      sameModel: msg.sameModel,
      sourceMessageId: msg.sourceMessageId,
      runtimeContextSections: msg.runtimeContextSections,
      isDynamicContext: msg.isDynamicContext,
      snapshotVersion: msg.snapshotVersion,
    );
  }
}
