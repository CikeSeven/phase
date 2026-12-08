import 'dart:convert';

import '../../../data/models/tool_call_record.dart';
import 'tool.dart';
import 'tool_presentation.dart';

/// `delegate_task` 工具的语义展示投影与脱敏工具。
///
/// 输入：单条 [ToolCallRecord]（及其入参/回执 JSON）。
/// 输出：供工具卡片标题、右侧摘要、纯文本复制与巧月结构化面板消费的 [SubAgentCardViewModel]。
/// 副作用：无。

String subagentProfileLabel(String? id) => switch (id?.trim().toLowerCase()) {
  'explore' => '只读调研',
  'research' => '联网调研',
  'worker' => '通用执行',
  _ => '通用执行',
};

String subagentProfileShortLabel(String? id) =>
    switch (id?.trim().toLowerCase()) {
      'explore' => '只读',
      'research' => '联网',
      'worker' => '执行',
      _ => '子任务',
    };

String subagentStatusLabel(String? status) => switch (status) {
  'completed' => '已完成',
  'partial' => '部分完成',
  'cancelled' => '已取消',
  'failed' => '已失败',
  _ => '已完成',
};

String subagentToolRecordLabel(ToolCallRecord record) {
  final rawProfile = record.arguments['profile'] as String?;
  return switch (rawProfile?.trim().toLowerCase()) {
    'explore' => '只读调研子任务',
    'research' => '联网调研子任务',
    _ => '委派子任务',
  };
}

String? subagentToolDetail(ToolCallRecord record) {
  final desc = readToolDescription(record.arguments);
  if (desc != null && desc.isNotEmpty) return sanitizeSubagentText(desc);
  final task = (record.arguments['task'] as String? ?? '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (task.isEmpty) return null;
  final sanitized = sanitizeSubagentText(task);
  return sanitized.length <= 36 ? sanitized : '${sanitized.substring(0, 36)}…';
}

String? subagentToolRightSummary(ToolCallRecord record) {
  if (record.toolName != 'delegate_task') return null;
  final data = SubAgentCardViewModel.fromRecord(record);
  if (!data.hasResult) return null;
  if (data.isCancelled) return '已取消';
  if (data.isPartial) {
    return data.turns > 0 ? '部分完成 · ${data.turns} 轮' : '部分完成';
  }
  if (data.turns > 0 && data.toolCount > 0) {
    return '${data.turns} 轮 · ${data.toolCount} 步';
  }
  if (data.turns > 0) {
    return '${data.turns} 轮';
  }
  if (data.durationLabel != null) return data.durationLabel;
  return '已完成';
}

/// 复制输出与纯文本降级视图：解包回执 JSON 为可读中文，不倾倒原始 JSON。
String? presentSubagentToolOutput(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  final data = SubAgentCardViewModel.fromDecoded(record, decoded);
  final lines = <String>[];
  final meta = <String>[
    data.profileLabel,
    if (data.modelDisplayLabel.isNotEmpty) data.modelDisplayLabel,
    data.statusLabel,
    if (data.turns > 0) '${data.turns} 轮',
    if (data.toolCount > 0) '${data.toolCount} 步工具',
    if (data.durationLabel != null) data.durationLabel!,
  ];
  lines.add(meta.join(' · '));
  if (data.error != null && data.error!.isNotEmpty) {
    lines.add('失败原因：${data.error}');
  }
  if (data.summary.isNotEmpty) {
    lines.add(data.summary);
  }
  if (data.steps.isNotEmpty) {
    final stepLines = <String>['执行步骤：'];
    for (var i = 0; i < data.steps.length; i++) {
      final step = data.steps[i];
      final detail = step.detail.isEmpty ? '' : ' · ${step.detail}';
      stepLines.add('${i + 1}. ${step.label}$detail（${step.statusLabel}）');
    }
    lines.add(stepLines.join('\n'));
  }
  if (data.summaryArtifactId != null) {
    lines.add('完整报告已保存为附件。');
  }
  return lines.join('\n\n');
}

/// 剥离 URL 查询参数与凭据字段，防止未脱敏令牌或查询密钥落入面板文本。
String sanitizeSubagentText(String raw) {
  if (raw.isEmpty) return raw;
  var out = raw.replaceAllMapped(_urlPattern, (match) {
    final rawUrl = match.group(0)!;
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null || parsed.host.isEmpty) return rawUrl;
    final clean = Uri(
      scheme: parsed.scheme,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: parsed.path,
    );
    return clean.toString();
  });
  out = out.replaceAll(_bearerPattern, 'Bearer ***');
  out = out.replaceAll(_skKeyPattern, '***');
  out = out.replaceAllMapped(
    _secretAssignPattern,
    (match) => '${match.group(1)}=***',
  );
  return out;
}

final _urlPattern = RegExp(r'https?://[^\s<>)"\]}]+');
final _bearerPattern = RegExp(
  r'Bearer\s+[A-Za-z0-9._~+/=-]{8,}',
  caseSensitive: false,
);
final _skKeyPattern = RegExp(r'\bsk-[A-Za-z0-9_\-]{10,}\b');
final _secretAssignPattern = RegExp(
  r'\b(api[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret|password|secret)\s*[:=]\s*[^\s,;]+',
  caseSensitive: false,
);

/// 子代理回执中的单条步骤摘要。
class SubAgentCardStep {
  const SubAgentCardStep({
    required this.toolName,
    required this.label,
    required this.detail,
    required this.status,
    required this.statusLabel,
    this.error,
  });

  final String toolName;
  final String label;
  final String detail;
  final String status;
  final String statusLabel;
  final String? error;

  bool get isFailed => status == 'failed';
  bool get isMuted => status == 'rejected' || status == 'cancelled';
}

/// 子代理用量摘要（仅展示汇总指标，不重复计费）。
class SubAgentCardUsage {
  const SubAgentCardUsage({
    required this.inputTokens,
    required this.outputTokens,
    required this.totalTokens,
    required this.requestCount,
  });

  final int inputTokens;
  final int outputTokens;
  final int totalTokens;
  final int requestCount;
}

/// 巧月子代理面板的结构化视图模型。
class SubAgentCardViewModel {
  const SubAgentCardViewModel({
    required this.profileId,
    required this.profileLabel,
    required this.description,
    required this.task,
    required this.hasResult,
    required this.status,
    required this.statusLabel,
    required this.modelProfileName,
    required this.modelId,
    required this.turns,
    required this.maxTurns,
    required this.toolCount,
    required this.failedToolCount,
    required this.durationMs,
    required this.summary,
    required this.steps,
    required this.artifacts,
    this.extraContext,
    this.requestedMaxTurns,
    this.error,
    this.summaryArtifactId,
    this.usage,
  });

  final String profileId;
  final String profileLabel;
  final String description;
  final String task;
  final String? extraContext;
  final int? requestedMaxTurns;
  final bool hasResult;
  final String status;
  final String statusLabel;
  final String modelProfileName;
  final String modelId;
  final int turns;
  final int maxTurns;
  final int toolCount;
  final int failedToolCount;
  final int durationMs;
  final String summary;
  final String? error;
  final List<SubAgentCardStep> steps;
  final List<String> artifacts;
  final String? summaryArtifactId;
  final SubAgentCardUsage? usage;

  bool get isPartial => status == 'partial';
  bool get isCancelled => status == 'cancelled';
  bool get isFailed => status == 'failed';

  String get modelDisplayLabel {
    if (modelProfileName.isNotEmpty && modelId.isNotEmpty) {
      return '$modelProfileName · $modelId';
    }
    return modelId.isNotEmpty ? modelId : modelProfileName;
  }

  String? get durationLabel {
    if (durationMs < 100) return null;
    if (durationMs < 60000) {
      return '${(durationMs / 1000).toStringAsFixed(1)} 秒';
    }
    final totalSeconds = (durationMs / 1000).round();
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return seconds == 0 ? '$minutes 分' : '$minutes 分 $seconds 秒';
  }

  static final Expando<SubAgentCardViewModel> _recordCache =
      Expando<SubAgentCardViewModel>('SubAgentCardViewModel.recordCache');

  factory SubAgentCardViewModel.fromRecord(ToolCallRecord record) {
    final cached = _recordCache[record];
    if (cached != null) return cached;
    final built = _buildFromRecord(record);
    _recordCache[record] = built;
    return built;
  }

  static SubAgentCardViewModel _buildFromRecord(ToolCallRecord record) {
    Map<String, dynamic>? decoded;
    final raw = record.result;
    if (raw != null && raw.trim().startsWith('{')) {
      try {
        final parsed = jsonDecode(raw);
        if (parsed is Map<String, dynamic>) decoded = parsed;
      } on FormatException {
        decoded = null;
      }
    }
    if (decoded != null) {
      return SubAgentCardViewModel.fromDecoded(record, decoded);
    }
    final args = record.arguments;
    final profileId = (args['profile'] as String? ?? 'worker').trim();
    final desc = readToolDescription(args) ?? '';
    final task = sanitizeSubagentText((args['task'] as String? ?? '').trim());
    final rawContext = (args['context'] as String?)?.trim();
    final requestedMax = args['maxTurns'] is int
        ? args['maxTurns'] as int
        : (args['maxTurns'] is num ? (args['maxTurns'] as num).toInt() : null);
    final rawError = record.status == ToolCallStatus.failed && raw != null
        ? sanitizeSubagentText(raw.trim())
        : null;
    return SubAgentCardViewModel(
      profileId: profileId,
      profileLabel: subagentProfileLabel(profileId),
      description: sanitizeSubagentText(desc),
      task: task,
      extraContext: rawContext != null && rawContext.isNotEmpty
          ? sanitizeSubagentText(rawContext)
          : null,
      requestedMaxTurns: requestedMax,
      hasResult: raw != null && raw.trim().isNotEmpty,
      status: switch (record.status) {
        ToolCallStatus.failed => 'failed',
        ToolCallStatus.cancelled => 'cancelled',
        _ => 'completed',
      },
      statusLabel: switch (record.status) {
        ToolCallStatus.failed => '已失败',
        ToolCallStatus.cancelled => '已取消',
        ToolCallStatus.rejected => '已拒绝',
        _ => ToolPresentation.statusLabel(record.status),
      },
      modelProfileName: '',
      modelId: '',
      turns: 0,
      maxTurns: requestedMax ?? 0,
      toolCount: 0,
      failedToolCount: 0,
      durationMs: 0,
      summary: raw != null && record.status != ToolCallStatus.failed
          ? sanitizeSubagentText(raw.trim())
          : '',
      error: rawError,
      steps: const [],
      artifacts: record.artifacts,
    );
  }

  factory SubAgentCardViewModel.fromDecoded(
    ToolCallRecord record,
    Map<String, dynamic> decoded,
  ) {
    final args = record.arguments;
    final profileId =
        (decoded['profile'] as String? ??
                args['profile'] as String? ??
                'worker')
            .trim();
    final desc =
        (decoded['description'] as String?)?.trim() ??
        readToolDescription(args) ??
        '';
    final task = sanitizeSubagentText((args['task'] as String? ?? '').trim());
    final rawContext = (args['context'] as String?)?.trim();
    final requestedMax = args['maxTurns'] is int
        ? args['maxTurns'] as int
        : (args['maxTurns'] is num ? (args['maxTurns'] as num).toInt() : null);

    final modelMap = decoded['model'] is Map
        ? Map<String, dynamic>.from(decoded['model'] as Map)
        : const <String, dynamic>{};
    final status =
        decoded['status'] as String? ??
        (record.status == ToolCallStatus.failed ? 'failed' : 'completed');
    final rawSteps = decoded['steps'] as List? ?? const [];
    final steps = <SubAgentCardStep>[
      for (final item in rawSteps)
        if (item is Map) _parseStep(Map<String, dynamic>.from(item)),
    ];
    final turns = (decoded['turns'] as num? ?? 0).toInt();
    final usageMap = decoded['usage'] is Map
        ? Map<String, dynamic>.from(decoded['usage'] as Map)
        : null;
    final usage = usageMap == null
        ? null
        : SubAgentCardUsage(
            inputTokens:
                ((usageMap['inputTokens'] ?? usageMap['promptTokens'])
                            as num? ??
                        0)
                    .toInt(),
            outputTokens: (usageMap['outputTokens'] as num? ?? 0).toInt(),
            totalTokens: (usageMap['totalTokens'] as num? ?? 0).toInt(),
            // 兼容旧版未写入 requestCount 的历史回执：缺省时回退展示实际执行轮次。
            requestCount: usageMap['requestCount'] is num
                ? (usageMap['requestCount'] as num).toInt()
                : turns,
          );
    final rawError = (decoded['error'] as String?)?.trim();
    final rawSummary = (decoded['summary'] as String?)?.trim() ?? '';

    return SubAgentCardViewModel(
      profileId: profileId,
      profileLabel: subagentProfileLabel(profileId),
      description: sanitizeSubagentText(desc),
      task: task,
      extraContext: rawContext != null && rawContext.isNotEmpty
          ? sanitizeSubagentText(rawContext)
          : null,
      requestedMaxTurns: requestedMax,
      hasResult: true,
      status: status,
      statusLabel: subagentStatusLabel(status),
      modelProfileName: (modelMap['profileName'] as String? ?? '').trim(),
      modelId: (modelMap['modelId'] as String? ?? '').trim(),
      turns: turns,
      maxTurns: (decoded['maxTurns'] as num? ?? requestedMax ?? 0).toInt(),
      toolCount: (decoded['toolCount'] as num? ?? steps.length).toInt(),
      failedToolCount: (decoded['failedToolCount'] as num? ?? 0).toInt(),
      durationMs: (decoded['durationMs'] as num? ?? 0).toInt(),
      summary: sanitizeSubagentText(rawSummary),
      error: rawError != null && rawError.isNotEmpty
          ? sanitizeSubagentText(rawError)
          : null,
      steps: steps,
      artifacts: [
        for (final id in (decoded['artifacts'] as List? ?? record.artifacts))
          if (id is String && id.isNotEmpty) id,
      ],
      summaryArtifactId: (decoded['summaryArtifactId'] as String?)?.trim(),
      usage: usage,
    );
  }

  static SubAgentCardStep _parseStep(Map<String, dynamic> map) {
    final toolName = (map['toolName'] as String? ?? '').trim();
    final rawLabel = (map['label'] as String? ?? '').trim();
    final label = rawLabel.isNotEmpty
        ? rawLabel
        : ToolPresentation.toolLabel(toolName);
    final detail = sanitizeSubagentText(
      (map['detail'] as String? ?? '').trim(),
    );
    final status = (map['status'] as String? ?? 'succeeded').trim();
    final statusLabel = switch (status) {
      'succeeded' => '已完成',
      'failed' => '失败',
      'rejected' => '已拒绝',
      'cancelled' => '已取消',
      'executing' => '执行中',
      _ => '已完成',
    };
    final rawError = (map['error'] as String?)?.trim();
    return SubAgentCardStep(
      toolName: toolName,
      label: label,
      detail: detail,
      status: status,
      statusLabel: statusLabel,
      error: rawError != null && rawError.isNotEmpty
          ? sanitizeSubagentText(rawError)
          : null,
    );
  }
}
