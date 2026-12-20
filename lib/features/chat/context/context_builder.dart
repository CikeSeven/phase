import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/media/media_input_spec.dart';
import '../../../core/utils/token_estimator.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/context_summary.dart';
import '../../../data/models/model_catalog.dart';
import '../../../providers/request_plan.dart';
import 'awareness/context_awareness_models.dart';
import 'context_meter.dart';

/// 请求预算；完整输入由 ContextMeter 按协议负载测量。
class ContextBudget {
  const ContextBudget({
    int? contextWindow,
    int? maxOutputTokens,
    this.margin = 1024,
  }) : window = contextWindow ?? defaultWindow,
       output = maxOutputTokens ?? defaultOutput;
  static const defaultWindow = ModelCatalog.localDefaultWindow;
  static const defaultOutput = ModelCatalog.localDefaultOutputReserve;
  final int window;
  final int output;
  final int margin;
  int get input => window - output - margin;

  /// 估算自然语言与代码的 Token 占用，统一复用 [TokenEstimator] 口径。
  static int estimateText(String text) => TokenEstimator.estimateText(text);

  /// 保守估算工具定义列表的 Token 占用。
  static int estimateTools(List<ToolDefinition> tools) {
    if (tools.isEmpty) return 0;
    var bytes = 24;
    for (final tool in tools) {
      bytes +=
          _utf8Len(tool.name) +
          _utf8Len(tool.description) +
          jsonUtf8ByteLength(tool.inputSchema) +
          32;
    }
    return (bytes / 3.2).ceil();
  }

  /// 仅用于历史组的软保留预算，与 [RequestPlan] 共用 [TokenEstimator] Token 口径。
  static int estimateMessage(ResolvedMessage m) {
    var total = 8;
    for (final p in m.parts) {
      total += switch (p) {
        ResolvedText(:final text) => TokenEstimator.estimateText(text),
        ResolvedReasoning(:final text, :final providerData) =>
          TokenEstimator.estimateText(text) +
              TokenEstimator.estimateJson(providerData),
        ResolvedImage(:final attachment) => estimateImageTokens(
          width: attachment.width,
          height: attachment.height,
          byteLength: attachment.size > 0 ? attachment.size : null,
        ),
        ResolvedAudio(:final attachment) => estimateAudioTokens(
          byteLength: attachment.size,
        ),
        ResolvedVideo(:final attachment) => estimateVideoTokens(
          byteLength: attachment.size,
        ),
        ResolvedToolCall(
          :final arguments,
          :final providerData,
          :final callId,
          :final toolName,
        ) =>
          TokenEstimator.estimateJson([
                callId,
                toolName,
                arguments,
                providerData,
              ]) +
              16,
        ResolvedToolResult(
          :final content,
          :final images,
          :final audios,
          :final videos,
        ) =>
          TokenEstimator.estimateText(content) +
              images.fold<int>(
                0,
                (sum, img) =>
                    sum +
                    estimateImageTokens(
                      width: img.width,
                      height: img.height,
                      byteLength: img.size > 0 ? img.size : null,
                    ),
              ) +
              audios.fold<int>(
                0,
                (sum, a) => sum + estimateAudioTokens(byteLength: a.size),
              ) +
              videos.fold<int>(
                0,
                (sum, v) => sum + estimateVideoTokens(byteLength: v.size),
              ) +
              16,
      };
    }
    return total;
  }

  static int _utf8Len(String s) {
    var total = 0;
    final len = s.length;
    for (var i = 0; i < len; i++) {
      final cu = s.codeUnitAt(i);
      if (cu < 0x80) {
        total += 1;
      } else if (cu < 0x800) {
        total += 2;
      } else if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len) {
        final next = s.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          total += 4;
          i++;
        } else {
          total += 3;
        }
      } else {
        total += 3;
      }
    }
    return total;
  }
}

class ContextBuild {
  const ContextBuild(
    this.messages,
    this.estimatedTokens,
    this.budget, {
    this.summaryId,
    this.measurement,
    this.preparedRequest,
    this.compactionNotice,
    this.personalizationDiagnostics,
  });
  final List<ResolvedMessage> messages;
  final int estimatedTokens;
  final ContextBudget budget;
  final String? summaryId;
  final ContextMeasurement? measurement;
  final ChatRequest? preparedRequest;
  final String? compactionNotice;
  final ContextAssemblyDiagnostics? personalizationDiagnostics;

  ContextBuild withPersonalizationDiagnostics(
    ContextAssemblyDiagnostics? diagnostics, {
    String? compactionNoticeOverride,
  }) => ContextBuild(
    messages,
    estimatedTokens,
    budget,
    summaryId: summaryId,
    measurement: measurement,
    preparedRequest: preparedRequest,
    compactionNotice: compactionNoticeOverride ?? compactionNotice,
    personalizationDiagnostics: diagnostics,
  );
}

/// 统一归类工具回执终态，供摘要证据与 `facts` 投影区分已完成、已取消、失败与结果不明的外部操作。
String toolResultTerminalCategory(ResolvedToolResult result) {
  final status = result.status;
  if (result.isUncertainOutcome ||
      !result.closed ||
      status == 'executing' ||
      status == 'prepared' ||
      status == 'unknown' ||
      status == 'uncertain') {
    return 'unknownOutcome';
  }
  if (status == 'cancelled') return 'cancelled';
  if (status == 'failed' || status == 'rejected' || result.isError) {
    return 'failed';
  }
  return 'completed';
}

Map<String, dynamic> messageEvidence(
  ResolvedMessage m, {
  bool includeState = true,
}) => {
  'messageId': m.sourceMessageId,
  'role': m.role.name,
  'sameModel': m.sameModel,
  if (m.isRuntimeContext)
    'runtimeContextSections': m.runtimeContextSections.toList()..sort(),
  'parts': [
    for (final p in m.parts)
      switch (p) {
        ResolvedText(:final text, :final providerData) => {
          'text': text,
          if (includeState && providerData != null) 'state': providerData,
        },
        ResolvedReasoning(:final text, :final providerData) => {
          'reasoning': text,
          if (includeState) 'state': providerData,
        },
        ResolvedImage(:final attachment) => {
          'image': attachment.id,
          'sha256': attachment.sha256,
        },
        ResolvedAudio(:final attachment) => {
          'audio': attachment.id,
          'sha256': attachment.sha256,
        },
        ResolvedVideo(:final attachment) => {
          'video': attachment.id,
          'sha256': attachment.sha256,
        },
        ResolvedToolCall(
          :final callId,
          :final toolName,
          :final arguments,
          :final providerData,
        ) =>
          {
            'call': callId,
            'sourceId': p.recordId,
            'tool': toolName,
            'arguments': arguments,
            if (includeState) 'state': providerData,
          },
        ResolvedToolResult(
          :final callId,
          :final content,
          :final isError,
          :final images,
          :final audios,
          :final videos,
          :final artifactIds,
        ) =>
          {
            'result': callId,
            'sourceId': p.recordId,
            'status': p.status,
            'closed': p.closed,
            'content': content,
            'isError': isError,
            'images': images.map((i) => i.id).toList(),
            if (audios.isNotEmpty) 'audios': audios.map((a) => a.id).toList(),
            if (videos.isNotEmpty) 'videos': videos.map((v) => v.id).toList(),
            'artifacts': artifactIds,
          },
      },
  ],
};

class ContextGroup {
  ContextGroup(this.messages, this.closed);
  final List<ResolvedMessage> messages;
  final bool closed;

  late final Set<String> ids = {
    for (final m in messages)
      if (m.sourceMessageId != null) m.sourceMessageId!,
  };

  late final List<ResolvedToolCall> calls = [
    for (final m in messages)
      for (final p in m.parts)
        if (p is ResolvedToolCall) p,
  ];

  late final bool readOnly = _computeReadOnly();

  bool _computeReadOnly() {
    for (final c in calls) {
      if (!c.historyReadOnly) return false;
    }
    for (final m in messages) {
      for (final p in m.parts) {
        if (p is ResolvedImage || p is ResolvedAudio || p is ResolvedVideo) {
          return false;
        }
        if (p is ResolvedToolResult && (p.isError || !p.closed)) return false;
      }
    }
    return true;
  }
}

class SummarySource {
  const SummarySource(
    this.groups,
    this.tail,
    this.coveredIds,
    this.fingerprint,
  );
  final List<ContextGroup> groups;
  final List<ResolvedMessage> tail;
  final List<String> coveredIds;
  final String fingerprint;
  List<ResolvedMessage> get prefix => groups.expand((g) => g.messages).toList();
  String get text => jsonEncode(
    prefix.map((m) => messageEvidence(m, includeState: false)).toList(),
  );
}

/// 只选择完整组；原始消息与工具记录始终不变。
class ContextBuilder {
  const ContextBuilder();

  Set<ResolvedMessage> _currentRuntimeContext(List<ResolvedMessage> messages) {
    final latest = <String, ResolvedMessage>{};
    for (final message in messages) {
      for (final section in message.runtimeContextSections) {
        latest[section] = message;
      }
    }
    return latest.values.toSet();
  }

  List<ContextGroup> groups(List<ResolvedMessage> messages) {
    final result = <ContextGroup>[];
    var current = <ResolvedMessage>[];
    final pending = <String>{};
    var valid = true;
    for (final message in messages) {
      current.add(message);
      for (final part in message.parts) {
        if (part is ResolvedToolCall) {
          valid &= pending.add(part.recordId ?? part.callId);
        } else if (part is ResolvedToolResult) {
          valid &= pending.remove(part.recordId ?? part.callId) && part.closed;
        }
      }
      if (pending.isEmpty) {
        result.add(ContextGroup(current, valid));
        current = [];
        valid = true;
      }
    }
    if (current.isNotEmpty) result.add(ContextGroup(current, false));
    return result;
  }

  /// Zero-copy streaming SHA-256 fingerprint preserving exact compatibility with
  /// `sha256.convert(utf8.encode(jsonEncode([...messageEvidence without sameModel])))`.
  String fingerprint(List<ResolvedMessage> messages) {
    final list = <Map<String, dynamic>>[
      for (final message in messages)
        messageEvidence(message, includeState: false)..remove('sameModel'),
    ];
    // Preserve original insertion-order JSON encoding to stay 100% compatible with
    // persisted `ContextSummary.fingerprint` rows already stored in SQLite!
    return _streamingJsonSha256(list);
  }

  Set<String>? coverage(
    ContextSummary summary,
    List<ContextSummary> summaries,
    List<ResolvedMessage> branch, [
    Set<String>? visited,
    List<ContextGroup>? precomputedGroups,
  ]) {
    final seen = visited ?? <String>{};
    if (!seen.add(summary.id) ||
        summary.version != 2 ||
        summary.status != SummaryStatus.completed ||
        summary.text.trim().isEmpty) {
      return null;
    }
    final ids = summary.coveredMessageIds.toSet();
    final selected = <ResolvedMessage>[];
    final selectedDistinctIds = <String>[];
    final seenSelectedIds = <String>{};
    for (final m in branch) {
      final mid = m.sourceMessageId;
      if (mid != null && ids.contains(mid)) {
        selected.add(m);
        if (seenSelectedIds.add(mid)) {
          selectedDistinctIds.add(mid);
        }
      }
    }
    if (!_stringListEquals(selectedDistinctIds, summary.coveredMessageIds) ||
        fingerprint(selected) != summary.fingerprint) {
      return null;
    }
    final branchGroups = precomputedGroups ?? groups(branch);
    final parentId = summary.parentSummaryId;
    if (parentId != null) {
      ContextSummary? parent;
      for (final s in summaries) {
        if (s.id == parentId) {
          parent = s;
          break;
        }
      }
      if (parent == null) return null;
      final parentIds = coverage(parent, summaries, branch, seen, branchGroups);
      if (parentIds == null || parentIds.any(ids.contains)) {
        return null;
      }
      ids.addAll(parentIds);
    }
    // 覆盖区间不允许只含同一工具组的一半。
    for (final group in branchGroups) {
      var anyIn = false;
      var allIn = true;
      for (final gid in group.ids) {
        if (ids.contains(gid)) {
          anyIn = true;
        } else {
          allIn = false;
        }
        if (anyIn && !allIn) break;
      }
      if (anyIn && (!group.closed || !allIn)) {
        return null;
      }
    }
    return ids;
  }

  /// Resolves the active applied summary AND its verified covered message ID set in a single pass.
  ({ContextSummary summary, Set<String> covered})? activeWithCoverage(
    List<ContextSummary> summaries,
    List<ResolvedMessage> branch, {
    List<ContextGroup>? precomputedGroups,
  }) {
    final branchGroups = precomputedGroups ?? groups(branch);
    for (final s in summaries) {
      if (s.adoption != SummaryAdoption.applied) continue;
      final cov = coverage(s, summaries, branch, null, branchGroups);
      if (cov != null) {
        return (summary: s, covered: cov);
      }
    }
    return null;
  }

  ContextSummary? active(
    List<ContextSummary> summaries,
    List<ResolvedMessage> branch,
  ) => activeWithCoverage(summaries, branch)?.summary;

  SummarySource? summarySource(
    List<ResolvedMessage> messages, {
    Set<String> alreadyCovered = const {},
    Set<String> protectedIds = const {},
    int recentTokens = 20000,
    bool canReadHistory = false,
    List<ContextGroup>? precomputedGroups,
  }) {
    final all = precomputedGroups ?? groups(messages);
    final currentRuntime = _currentRuntimeContext(messages);
    if (all.length < 2) return null;
    var cut = all.length - 1;
    var kept = all.last.messages.fold(
      0,
      (n, m) => n + ContextBudget.estimateMessage(m),
    );
    for (var i = all.length - 2; i >= 0; i--) {
      final size = all[i].messages.fold(
        0,
        (n, m) => n + ContextBudget.estimateMessage(m),
      );
      if (kept + size > recentTokens) break;
      kept += size;
      cut = i;
    }
    final lastAssistant = all.lastIndexWhere(
      (g) => g.messages.any((m) => m.role == ChatRole.assistant),
    );
    if (lastAssistant >= 0 && lastAssistant < cut) cut = lastAssistant;
    // 最新完整工具组仅在仍属于最近一轮助手交互（与 lastAssistant 之间无新用户轮次）时整体保留，
    // 避免多轮前的历史工具调用把压缩切点永久钉死在早期位置导致后续纯文本对话无法压缩而超窗。
    final lastTool = all.lastIndexWhere((g) => g.calls.isNotEmpty);
    final toolInLatestTurn =
        lastTool >= 0 &&
        (lastAssistant < 0 ||
            lastTool >= lastAssistant ||
            !all
                .sublist(lastTool + 1, lastAssistant)
                .any((g) => g.messages.any((m) => m.role == ChatRole.user)));
    if (toolInLatestTurn && lastTool < cut) cut = lastTool;
    final chosen = all
        .take(cut)
        .where(
          (g) =>
              g.closed &&
              !g.ids.any(alreadyCovered.contains) &&
              !g.ids.any(protectedIds.contains) &&
              !g.messages.any(currentRuntime.contains) &&
              !g.messages.any((m) => m.isDynamicContext) &&
              (canReadHistory
                  ? g.readOnly
                  : g.calls.isEmpty &&
                        g.messages.every((m) => m.role == ChatRole.assistant)),
        )
        .toList();
    if (chosen.isEmpty) return null;
    final prefix = [for (final g in chosen) ...g.messages];
    final ids = <String>[];
    final seenIds = <String>{};
    for (final m in prefix) {
      final mid = m.sourceMessageId;
      if (mid != null && seenIds.add(mid)) ids.add(mid);
    }
    return SummarySource(
      chosen,
      [for (var i = cut; i < all.length; i++) ...all[i].messages],
      ids,
      fingerprint(prefix),
    );
  }

  List<ResolvedMessage> select({
    required List<ResolvedMessage> messages,
    ContextSummary? summary,
    List<ContextSummary> summaries = const [],
    Set<String> protectedIds = const {},
    bool canReadHistory = false,
    Set<String>? precomputedCoverage,
    List<ContextGroup>? precomputedGroups,
  }) {
    final branchGroups = precomputedGroups ?? groups(messages);
    final covered = summary == null
        ? null
        : (precomputedCoverage ??
              coverage(summary, summaries, messages, null, branchGroups));
    if (covered == null) return messages;
    final currentRuntime = _currentRuntimeContext(messages);
    final kept = <ResolvedMessage>[];
    final facts = <Object>[];
    for (final group in branchGroups) {
      final eligible =
          group.closed &&
          covered.containsAll(group.ids) &&
          !group.ids.any(protectedIds.contains) &&
          !group.messages.any(currentRuntime.contains) &&
          !group.messages.any((m) => m.isDynamicContext) &&
          (canReadHistory
              ? group.readOnly
              : group.calls.isEmpty &&
                    group.messages.every((m) => m.role == ChatRole.assistant));
      if (!eligible) {
        kept.addAll(group.messages);
      } else {
        if (group.calls.isNotEmpty) {
          // O(1) result index instead of O(C^2) nested scan.
          final resultsByKey = <String, ResolvedToolResult>{};
          for (final m in group.messages) {
            for (final p in m.parts) {
              if (p is ResolvedToolResult) {
                resultsByKey.putIfAbsent(p.recordId ?? p.callId, () => p);
              }
            }
          }
          for (final call in group.calls) {
            final result = resultsByKey[call.recordId ?? call.callId]!;
            facts.add({
              'sourceId': call.recordId,
              'tool': call.toolName,
              'arguments': call.arguments,
              'status': result.status ?? 'succeeded',
              'terminalCategory': toolResultTerminalCategory(result),
              'artifacts': result.artifactIds,
            });
          }
        }
        for (final message in group.messages) {
          for (final media in message.parts) {
            final attachment = switch (media) {
              ResolvedImage(:final attachment) => attachment,
              ResolvedAudio(:final attachment) => attachment,
              ResolvedVideo(:final attachment) => attachment,
              _ => null,
            };
            if (attachment != null) {
              facts.add({
                'messageId': message.sourceMessageId,
                'attachmentId': attachment.id,
                'name': attachment.name,
              });
            }
          }
        }
      }
    }
    return [
      ResolvedMessage(
        role: ChatRole.user,
        parts: [
          ResolvedText(
            '[历史派生摘要；来源模型 ${summary!.sourceModel}；'
            '覆盖消息 ${covered.join(',')}。'
            '${canReadHistory ? '细节可用 read_history 按 sourceId 读取。' : ''}]\n'
            '${summary.text}\n[调用状态与附件引用]\n${jsonEncode(facts)}',
          ),
        ],
      ),
      ...kept,
    ];
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _streamingJsonSha256(Object? value) {
    // Uses chunked UTF-8 -> SHA-256 without allocating a full encoded Uint8List buffer
    // while preserving insertion-order JSON exact parity with `jsonEncode(value)`.
    final digestSink = _DigestCatcher();
    final shaSink = sha256.startChunkedConversion(digestSink);
    final utf8Sink = utf8.encoder.startChunkedConversion(shaSink);
    _writeInsertionOrderJson(value, utf8Sink);
    utf8Sink.close();
    return digestSink.digest.toString();
  }

  static void _writeInsertionOrderJson(
    Object? item,
    StringConversionSink sink,
  ) {
    if (item == null) {
      sink.add('null');
      return;
    }
    if (item is bool) {
      sink.add(item ? 'true' : 'false');
      return;
    }
    if (item is num || item is String) {
      sink.add(jsonEncode(item));
      return;
    }
    if (item is List) {
      sink.add('[');
      for (var i = 0; i < item.length; i++) {
        if (i > 0) sink.add(',');
        _writeInsertionOrderJson(item[i], sink);
      }
      sink.add(']');
      return;
    }
    if (item is Map) {
      sink.add('{');
      var first = true;
      for (final e in item.entries) {
        if (!first) sink.add(',');
        first = false;
        sink.add(jsonEncode(e.key.toString()));
        sink.add(':');
        _writeInsertionOrderJson(e.value, sink);
      }
      sink.add('}');
      return;
    }
    sink.add(jsonEncode(item));
  }
}

final class _DigestCatcher implements Sink<Digest> {
  late Digest digest;
  @override
  void add(Digest data) => digest = data;
  @override
  void close() {}
}
