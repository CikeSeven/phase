import '../models/ui_document.dart';
import '../models/ui_state_record.dart';
import 'ui_expression_engine.dart';
import 'ui_limits.dart';

/// 候选界面状态条目（由当前分支的活跃最新版 UI 块与持久化状态拼装）。
class UiPerceptionCandidate {
  const UiPerceptionCandidate({
    required this.doc,
    required this.blockId,
    required this.messageId,
    required this.currentState,
    required this.updatedAt,
    this.replacedRevision,
    this.submitted = false,
    this.dataSnapshots = const {},
    this.extraDataScope = const {},
  });

  final UiDocument doc;
  final String blockId;
  final String messageId;
  final Map<String, Object?> currentState;
  final DateTime updatedAt;
  final int? replacedRevision;
  final bool submitted;
  final Map<String, UiDataSnapshot> dataSnapshots;
  final Map<String, Object?> extraDataScope;
}

/// 多界面状态感知选择器与 `<host_observation>` 冻结器（严格对齐规范 08 与场景 ⑫）。
///
/// 挑选优先级：
/// 1. 显式引用（手动附上或问题中点名标题）
/// 2. 与问题相关（问题命中界面标题、语义字段名或当前值）
/// 3. 最近调整（输入框为空时仅默认候选最近一次调整过的界面）
/// 4. 预算裁剪（超预算按相关性裁掉整块，不截断字段）
class UiStatePerceptionEngine {
  UiStatePerceptionEngine({UiExpressionEngine? expr})
    : _expr = expr ?? UiExpressionEngine();

  final UiExpressionEngine _expr;

  /// 根据当前输入文本与用户手动覆盖，实时计算所有活跃界面的感知状态。
  List<UiPerceivedBlock> evaluate({
    required List<UiPerceptionCandidate> candidates,
    required String draftText,
    Map<String, bool> manualOverrides = const {},
    Set<String> excludedFieldKeys = const {},
    bool droppedAll = false,
    int maxChars = UiResourceLimits.maxPerceptionSnapshotChars,
    DateTime? now,
  }) {
    if (candidates.isEmpty) return const [];
    final currentTime = now ?? DateTime.now();
    final query = draftText.trim().toLowerCase();

    // 按更新时间降序找最近一次用户有改动的界面
    UiPerceptionCandidate? mostRecentChanged;
    for (final c in candidates) {
      if (c.submitted) continue;
      if (!_hasChangedPerceivableField(c)) continue;
      if (mostRecentChanged == null ||
          c.updatedAt.isAfter(mostRecentChanged.updatedAt)) {
        mostRecentChanged = c;
      }
    }

    final scored = <_ScoredCandidate>[];
    for (final c in candidates) {
      final fields = _buildFields(c, excludedFieldKeys);
      final hasVisibleFields = fields.any((f) => !f.derived);
      final stale = _staleLabel(c.dataSnapshots, currentTime);

      if (c.submitted) {
        scored.add(
          _ScoredCandidate(
            candidate: c,
            fields: fields,
            reason: UiPerceptionReason.unrelated,
            included: false,
            priority: -1,
            staleLabel: stale,
          ),
        );
        continue;
      }

      if (!hasVisibleFields) continue;

      final manual = manualOverrides[c.doc.id];
      final titleMatch =
          query.isNotEmpty &&
          (c.doc.title ?? '').trim().isNotEmpty &&
          query.contains(c.doc.title!.trim().toLowerCase());
      final keywordScore = query.isEmpty ? 0 : _relevanceScore(c, query);
      final isRecent =
          query.isEmpty &&
          mostRecentChanged != null &&
          mostRecentChanged.blockId == c.blockId;

      late final UiPerceptionReason reason;
      late final bool wantInclude;
      var priority = 0;

      if (droppedAll) {
        reason = UiPerceptionReason.manualExcluded;
        wantInclude = false;
      } else if (manual == true) {
        reason = UiPerceptionReason.manual;
        wantInclude = true;
        priority = 1000;
      } else if (manual == false) {
        reason = UiPerceptionReason.manualExcluded;
        wantInclude = false;
      } else if (titleMatch) {
        reason = UiPerceptionReason.manual;
        wantInclude = true;
        priority = 900;
      } else if (stale != null) {
        // 规范 08：数据快照过期仍可手动附上，但不自动选
        reason = UiPerceptionReason.staleSnapshot;
        wantInclude = false;
      } else if (keywordScore > 0) {
        reason = UiPerceptionReason.relevant;
        wantInclude = true;
        priority = 500 + keywordScore;
      } else if (isRecent) {
        reason = UiPerceptionReason.recent;
        wantInclude = true;
        priority = 200;
      } else {
        reason = UiPerceptionReason.unrelated;
        wantInclude = false;
      }

      scored.add(
        _ScoredCandidate(
          candidate: c,
          fields: fields,
          reason: reason,
          included: wantInclude,
          priority: priority,
          staleLabel: stale,
        ),
      );
    }

    return _applyBudgetAndBuildBlocks(scored, maxChars: maxChars);
  }

  /// 筛选「自上次发送后有新更新」或「手动引用」的界面（用于发送瞬间静默附带）。
  ///
  /// 规则：
  /// 1. 显式手动引用（`manualOverrides[uiId] == true`）优先纳入；
  /// 2. 未提交、快照未过期且在 [updatedAfter] 之后发生过可感知字段改动的界面直接纳入；
  /// 3. 未产生新改动且未手动引用的旧界面不再重复附带。
  List<UiPerceivedBlock> evaluateUpdatesForSend({
    required List<UiPerceptionCandidate> candidates,
    DateTime? updatedAfter,
    Map<String, bool> manualOverrides = const {},
    Set<String> excludedFieldKeys = const {},
    int maxChars = UiResourceLimits.maxPerceptionSnapshotChars,
    DateTime? now,
  }) {
    if (candidates.isEmpty) return const [];
    final currentTime = now ?? DateTime.now();

    final scored = <_ScoredCandidate>[];
    for (final c in candidates) {
      final fields = _buildFields(c, excludedFieldKeys);
      final hasVisibleFields = fields.any((f) => !f.derived);
      final stale = _staleLabel(c.dataSnapshots, currentTime);

      if (c.submitted || !hasVisibleFields) continue;

      final manual = manualOverrides[c.doc.id];
      final hasNewUpdate =
          updatedAfter == null || c.updatedAt.isAfter(updatedAfter);

      late final UiPerceptionReason reason;
      late final bool wantInclude;
      var priority = 0;

      if (manual == true) {
        reason = UiPerceptionReason.manual;
        wantInclude = true;
        // 显式手动引用优先级始终高于自动更新（远大于当前毫秒时间戳且在安全整数范围内）。
        priority = 100000000000000;
      } else if (manual == false) {
        reason = UiPerceptionReason.manualExcluded;
        wantInclude = false;
      } else if (stale != null) {
        reason = UiPerceptionReason.staleSnapshot;
        wantInclude = false;
      } else if (hasNewUpdate) {
        reason = UiPerceptionReason.recent;
        wantInclude = true;
        // 多张刚更新的界面按更新时间倒序优先保留，避免超预算时优先裁掉最近一次操作。
        priority = c.updatedAt.millisecondsSinceEpoch;
      } else {
        reason = UiPerceptionReason.unrelated;
        wantInclude = false;
      }

      scored.add(
        _ScoredCandidate(
          candidate: c,
          fields: fields,
          reason: reason,
          included: wantInclude,
          priority: priority,
          staleLabel: stale,
        ),
      );
    }

    return _applyBudgetAndBuildBlocks(scored, maxChars: maxChars);
  }

  List<UiPerceivedBlock> _applyBudgetAndBuildBlocks(
    List<_ScoredCandidate> scored, {
    required int maxChars,
  }) {
    // 按预算整块裁剪（保留顺序，优先满足高优先级）
    final includeIndices = [
      for (var i = 0; i < scored.length; i++)
        if (scored[i].included) i,
    ]..sort((a, b) => scored[b].priority.compareTo(scored[a].priority));

    var usedChars = 0;
    final trimmed = <int>{};
    for (final idx in includeIndices) {
      final blockText = _formatBlockObservation(
        scored[idx].candidate,
        scored[idx].fields,
      );
      if (usedChars > 0 && usedChars + blockText.length > maxChars) {
        trimmed.add(idx);
      } else {
        usedChars += blockText.length;
      }
    }

    return [
      for (var i = 0; i < scored.length; i++)
        UiPerceivedBlock(
          uiId: scored[i].candidate.doc.id,
          blockId: scored[i].candidate.blockId,
          messageId: scored[i].candidate.messageId,
          title: scored[i].candidate.doc.title?.trim().isNotEmpty == true
              ? scored[i].candidate.doc.title!.trim()
              : scored[i].candidate.doc.id,
          formLabel: switch (scored[i].candidate.doc.form) {
            UiForm.inline => 'Inline',
            UiForm.panel => 'Panel',
            UiForm.card => 'Card',
          },
          revision: scored[i].candidate.doc.revision,
          replacedRevision: scored[i].candidate.replacedRevision,
          reason: trimmed.contains(i)
              ? UiPerceptionReason.budgetTrimmed
              : scored[i].reason,
          included: scored[i].included && !trimmed.contains(i),
          fields: scored[i].fields,
          submitted: scored[i].candidate.submitted,
          staleLabel: scored[i].staleLabel,
          updatedAt: scored[i].candidate.updatedAt,
        ),
    ];
  }

  /// 发送那一刻冻结选中的界面状态，生成独立的 `<host_observation>` 文本。
  UiFrozenSnapshot freeze(List<UiPerceivedBlock> blocks, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    final included = [
      for (final b in blocks)
        if (b.included && !b.submitted && b.activeFieldCount > 0) b,
    ];
    if (included.isEmpty) {
      return UiFrozenSnapshot(
        frozenAt: ts,
        blocks: const [],
        observationText: '',
        uiCount: 0,
        fieldCount: 0,
      );
    }

    final hh = ts.hour.toString().padLeft(2, '0');
    final mm = ts.minute.toString().padLeft(2, '0');
    final ss = ts.second.toString().padLeft(2, '0');
    final buf = StringBuffer(
      '<host_observation kind="ui_state" frozen_at="$hh:$mm:$ss">\n',
    );
    var totalFields = 0;
    for (final b in included) {
      final active = [
        for (final f in b.fields)
          if (!f.excluded) f,
      ];
      final regularCount = active.where((f) => !f.derived).length;
      if (regularCount == 0) continue;
      totalFields += regularCount;
      final verSuffix = b.replacedRevision != null
          ? ' v${b.revision}（替换 v${b.replacedRevision}）'
          : (b.revision > 1 ? ' v${b.revision}' : '');
      buf.writeln('ui ${b.uiId}$verSuffix');
      final fieldChunks = <String>[];
      for (final f in active) {
        if (f.derived) {
          fieldChunks.add('${f.label} ${f.currentText}（派生）');
        } else if (f.changed && f.initialText != null) {
          fieldChunks.add('${f.label} ${f.initialText} → ${f.currentText}');
        } else {
          fieldChunks.add('${f.label} ${f.currentText}');
        }
      }
      buf.writeln('  ${fieldChunks.join('；')}');
    }
    buf.write('</host_observation>');
    return UiFrozenSnapshot(
      frozenAt: ts,
      blocks: included,
      observationText: buf.toString(),
      uiCount: included.length,
      fieldCount: totalFields,
    );
  }

  List<UiPerceivedField> _buildFields(
    UiPerceptionCandidate c,
    Set<String> excludedKeys,
  ) {
    final fields = <UiPerceivedField>[];
    final scope = <String, Object?>{
      ...c.doc.initialStateMap(),
      ...c.currentState,
      ...c.extraDataScope,
    };

    for (final decl in c.doc.states) {
      if (!decl.isPerceivable) continue;
      final cur = scope[decl.name];
      final init = decl.initial;
      final curText = _formatFieldValue(cur, decl.unit);
      final initText = _formatFieldValue(init, decl.unit);
      final changed = !_valuesEqual(cur, init);
      if (!changed) continue;
      final key = '${c.doc.id}.${decl.name}';
      fields.add(
        UiPerceivedField(
          name: decl.name,
          label: decl.perceive!,
          initialText: initText,
          currentText: curText,
          excluded: excludedKeys.contains(key),
        ),
      );
    }

    if (fields.isNotEmpty) {
      for (final comp in c.doc.computeds) {
        if (!comp.isPerceivable) continue;
        try {
          final val = _expr.evaluate(comp.expr, scope);
          if (val == null) continue;
          if (val is num && !val.isFinite) continue;
          fields.add(
            UiPerceivedField(
              name: comp.name,
              label: comp.perceive ?? comp.label ?? comp.name,
              currentText: _formatFieldValue(val, comp.unit),
              derived: true,
            ),
          );
        } on UiExprException {
          // 单个派生失败不阻塞快照构造
        }
      }
    }
    return fields;
  }

  bool _hasChangedPerceivableField(UiPerceptionCandidate c) {
    for (final decl in c.doc.states) {
      if (!decl.isPerceivable) continue;
      if (c.currentState.containsKey(decl.name) &&
          !_valuesEqual(c.currentState[decl.name], decl.initial)) {
        return true;
      }
    }
    return false;
  }

  int _relevanceScore(UiPerceptionCandidate c, String query) {
    var score = 0;
    final tokens = <String>[
      if (c.doc.title != null) c.doc.title!,
      c.doc.id,
      for (final s in c.doc.states)
        if (s.isPerceivable) ...[
          s.perceive!,
          if (c.currentState[s.name] != null) c.currentState[s.name].toString(),
        ],
      for (final comp in c.doc.computeds)
        if (comp.isPerceivable) comp.perceive!,
    ];

    for (final raw in tokens) {
      final token = raw.trim().toLowerCase();
      if (token.length < 2) continue;
      if (query.contains(token)) {
        score += 10;
        continue;
      }
      // 拆出中文双字片段与英文词做轻量双向匹配，避免无关误伤
      for (final part in _extractKeywords(token)) {
        if (part.length >= 2 && query.contains(part)) {
          score += 4;
        }
      }
    }
    return score;
  }

  static Iterable<String> _extractKeywords(String text) sync* {
    final wordRe = RegExp(r'[a-z0-9]{2,}|[\u4e00-\u9fff]{2,}');
    for (final m in wordRe.allMatches(text)) {
      final s = m.group(0)!;
      yield s;
      if (s.length >= 4 && RegExp(r'^[\u4e00-\u9fff]+$').hasMatch(s)) {
        for (var i = 0; i + 2 <= s.length; i += 2) {
          yield s.substring(i, i + 2);
        }
      }
    }
  }

  static String? _staleLabel(
    Map<String, UiDataSnapshot> snapshots,
    DateTime now,
  ) {
    for (final snap in snapshots.values) {
      if (snap.isStale(now)) return snap.staleLabel(now);
    }
    return null;
  }

  static String _formatBlockObservation(
    UiPerceptionCandidate c,
    List<UiPerceivedField> fields,
  ) {
    final buf = StringBuffer('ui ${c.doc.id}\n');
    for (final f in fields) {
      if (f.excluded) continue;
      buf.write('  ${f.label} ${f.currentText}');
    }
    return buf.toString();
  }

  static bool _valuesEqual(Object? a, Object? b) {
    if (a == b) return true;
    if (a is num && b is num) return (a - b).abs() < 1e-9;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_valuesEqual(a[i], b[i])) return false;
      }
      return true;
    }
    return a?.toString() == b?.toString();
  }

  static String _formatFieldValue(Object? value, String? unit) {
    if (value == null) return '未设';
    String text;
    if (value is bool) {
      text = value ? '是' : '否';
    } else if (value is List) {
      text = value.isEmpty ? '未选' : value.map((e) => e.toString()).join('、');
    } else if (value is double) {
      if (!value.isFinite) {
        text = '—';
      } else if (value == value.truncateToDouble() && value.abs() < 1e12) {
        text = value.truncate().toString();
      } else {
        text = value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
      }
    } else {
      text = value.toString();
    }
    if (unit != null && unit.isNotEmpty && !text.endsWith(unit)) {
      final sep = unit == '%' || unit == '°' ? '' : ' ';
      return '$text$sep$unit';
    }
    return text;
  }
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.candidate,
    required this.fields,
    required this.reason,
    required this.included,
    required this.priority,
    required this.staleLabel,
  });

  final UiPerceptionCandidate candidate;
  final List<UiPerceivedField> fields;
  final UiPerceptionReason reason;
  final bool included;
  final int priority;
  final String? staleLabel;
}
