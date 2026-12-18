import '../../../../data/datasources/local/memory_search_fts.dart';
import '../../../../data/models/memory_entry.dart';
import 'context_awareness_models.dart';

/// 长期记忆与上下文候选的统一去重与冲突消歧器。
///
/// 职责边界：
/// - 输入：[MemoryEntry] 集合或 [ContextCandidate] 列表；
/// - 输出：保留列表与淘汰轨迹（准确区分 `deduplicated` 与 `conflict` 并记录 `winnerId`）；
/// - 副作用：无。
///
/// 核心原则：
/// - 相似度仅用于找候选；`pinned` 只影响展示与预算优先级，绝不作为覆写规则；
/// - 不同适用条件（如「通常喜欢简短回答」与「架构评审要详细」）或不同作用域必须共存；
/// - 同作用域、同适用条件的单值冲突按 `locked > userExplicit/userEdited > confirmedAt 较新 >
///   legacyConfirmationUnknown > modelExplicitTool > modelInferred/consolidated` 及 `revision / updatedAt` 裁决。
abstract final class MemoryDisambiguator {
  /// 计算单条记忆的权威来源优先级档位（与 `pinned` 完全解耦）。
  static int sourcePriorityOf(MemoryEntry entry) {
    if (entry.locked) return 600;
    if (entry.sourceType == MemorySourceType.userExplicit ||
        entry.sourceType == MemorySourceType.userEdited) {
      return 500;
    }
    if (entry.isUserConfirmed) return 400;
    if (entry.legacyConfirmationUnknown) return 300;
    if (entry.sourceType == MemorySourceType.modelExplicitTool) return 200;
    if (entry.sourceType == MemorySourceType.imported) return 150;
    return 100; // modelInferred / consolidated
  }

  /// 剥离主动注入行首的元数据前缀（如 `- [全局·长期事实·#m12·v2] `），返回纯事实正文。
  static String stripLinePrefix(String raw) {
    final trimmed = raw.trim();
    final match = _injectedLinePrefixPattern.firstMatch(trimmed);
    if (match != null) {
      return trimmed.substring(match.end).trim();
    }
    return trimmed;
  }

  /// 提取条目的规范化适用条件；默认/常规语境（如「通常」「平时」）返回 `null` 表示通用范围。
  static String? extractCondition(
    String rawContent, {
    String? explicitCondition,
  }) {
    final explicit = explicitCondition?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      final normExplicit = _normalizeConditionKey(explicit);
      if (normExplicit != null) return normExplicit;
    }

    final content = stripLinePrefix(rawContent);
    if (content.isEmpty) return null;

    // 1. 优先识别显式场景/项目/时机状语（如「在 Phase 项目中」「架构评审时」「写代码时」）。
    final inScopeMatch = _inScopeConditionPattern.firstMatch(content);
    if (inScopeMatch != null) {
      final key = _normalizeConditionKey(inScopeMatch.group(1) ?? '');
      if (key != null) return key;
    }

    final whenCnMatch = _whenCnConditionPattern.firstMatch(content);
    if (whenCnMatch != null) {
      final key = _normalizeConditionKey(whenCnMatch.group(1) ?? '');
      if (key != null) return key;
    }

    final forTopicMatch = _forTopicConditionPattern.firstMatch(content);
    if (forTopicMatch != null) {
      final key = _normalizeConditionKey(forTopicMatch.group(1) ?? '');
      if (key != null) return key;
    }

    final whenEnMatch = _whenEnConditionPattern.firstMatch(content);
    if (whenEnMatch != null) {
      final key = _normalizeConditionKey(whenEnMatch.group(1) ?? '');
      if (key != null) return key;
    }

    // 2. 识别常见无「时」字的工作场景限定（如「架构评审要详细」「代码审查要严格」）。
    final namedSceneMatch = _namedSceneConditionPattern.firstMatch(content);
    if (namedSceneMatch != null) {
      final key = _normalizeConditionKey(namedSceneMatch.group(1) ?? '');
      if (key != null) return key;
    }

    // 3. 仅有「平时/通常/一般/默认」等修饰词时视为无特定条件的通用默认范围。
    return null;
  }

  /// 识别单值属性维度（如 `称呼`/`职业`/`所在地`/`常用时区`/`首选语言`/`回复详略`）。
  static String? inferSingleValuedDimension(
    String rawContent, {
    String? topic,
    String? legacyProfileField,
  }) {
    final fromField = _dimensionFromLegacyField(legacyProfileField);
    if (fromField != null) return fromField;

    final fromTopic = _dimensionFromTopic(topic);
    if (fromTopic != null) return fromTopic;

    final content = stripLinePrefix(rawContent);
    if (content.isEmpty) return null;

    if (_nicknameValuePattern.hasMatch(content)) return '称呼';
    if (_occupationValuePattern.hasMatch(content)) return '职业';
    if (_locationValuePattern.hasMatch(content)) return '所在地';
    if (_timezoneValuePattern.hasMatch(content)) return '常用时区';
    if (_languageValuePattern.hasMatch(content)) return '首选语言';
    if (_verbosityConcisePattern.hasMatch(content) ||
        _verbosityDetailedPattern.hasMatch(content)) {
      return '回复详略';
    }
    return null;
  }

  /// 统一对 [ContextCandidate] 列表执行去重与单值冲突消歧（供来源层与编排器共用）。
  static CandidateDisambiguationResult disambiguateCandidates(
    List<ContextCandidate> candidates,
  ) {
    final kept = <ContextCandidate>[];
    final droppedTraces = <ContextTraceItem>[];

    for (final candidate in candidates) {
      if (candidate.content.trim().isEmpty) continue;

      final candKey = _CandidateKey.from(candidate);
      var handled = false;

      for (var i = 0; i < kept.length; i++) {
        final existing = kept[i];
        final existKey = _CandidateKey.from(existing);

        // 1. 相同候选 ID 或同一底层记忆条目 ID → 直接去重。
        if (existing.id == candidate.id ||
            (candKey.memoryEntryId != null &&
                candKey.memoryEntryId == existKey.memoryEntryId)) {
          final candWins = _compareAuthority(candidate, existing) < 0;
          if (candWins) {
            kept[i] = candidate;
            droppedTraces.add(
              _droppedTrace(
                existing,
                status: ContextTraceStatus.deduplicated,
                winnerId: candidate.id,
                reason: '重复来源已去重',
              ),
            );
          } else {
            droppedTraces.add(
              _droppedTrace(
                candidate,
                status: ContextTraceStatus.deduplicated,
                winnerId: existing.id,
                reason: '重复来源已去重',
              ),
            );
          }
          handled = true;
          break;
        }

        // 不同来源类型不做正文去重或冲突覆盖（如核心信息与详细记忆/项目资料各自独立）。
        if (existing.sourceKind != candidate.sourceKind) continue;

        final isMemoryKind =
            candidate.sourceKind == ContextSourceKind.longTermMemory;
        if (isMemoryKind) {
          // 2. 长期记忆：必须作用域一致且适用条件一致才比较重复或冲突；不同条件/作用域必须共存！
          if (!_sameScope(existKey, candKey)) continue;
          if (existKey.condition != candKey.condition) continue;

          // 2a. 规范化正文一致，或无条件差异且词元高度等价（无单值矛盾）→ 合并去重。
          final sameNormalizedText =
              existKey.normalizedBody.isNotEmpty &&
              existKey.normalizedBody == candKey.normalizedBody;
          final sameSingleValue =
              existKey.singleValueDimension != null &&
              existKey.singleValueDimension == candKey.singleValueDimension &&
              existKey.normalizedValue == candKey.normalizedValue;
          final nearIdenticalNoConflict =
              !sameNormalizedText &&
              !_hasSingleValueConflict(existKey, candKey) &&
              lexicalSemanticSimilarity(
                    existKey.plainBody,
                    candKey.plainBody,
                  ) >=
                  0.92;

          if (sameNormalizedText ||
              sameSingleValue ||
              nearIdenticalNoConflict) {
            final candWins = _compareAuthority(candidate, existing) < 0;
            if (candWins) {
              kept[i] = candidate;
              droppedTraces.add(
                _droppedTrace(
                  existing,
                  status: ContextTraceStatus.deduplicated,
                  winnerId: candidate.id,
                  reason: '同作用域且适用条件一致的重复记忆已去重',
                ),
              );
            } else {
              droppedTraces.add(
                _droppedTrace(
                  candidate,
                  status: ContextTraceStatus.deduplicated,
                  winnerId: existing.id,
                  reason: '同作用域且适用条件一致的重复记忆已去重',
                ),
              );
            }
            handled = true;
            break;
          }

          // 2b. 同作用域、同适用条件下的单值冲突 → 按来源优先级与确认/修订裁决胜者。
          if (_hasSingleValueConflict(existKey, candKey)) {
            final candWins = _compareAuthority(candidate, existing) < 0;
            final dimLabel = candKey.singleValueDimension ?? '同主题';
            if (candWins) {
              kept[i] = candidate;
              droppedTraces.add(
                _droppedTrace(
                  existing,
                  status: ContextTraceStatus.conflict,
                  winnerId: candidate.id,
                  reason: '同适用范围「$dimLabel」冲突，已优先采用高优先级版本',
                ),
              );
            } else {
              droppedTraces.add(
                _droppedTrace(
                  candidate,
                  status: ContextTraceStatus.conflict,
                  winnerId: existing.id,
                  reason: '同适用范围「$dimLabel」冲突，已优先采用高优先级版本',
                ),
              );
            }
            handled = true;
            break;
          }
        } else {
          // 3. 非记忆来源：仅当同来源规范化正文完全一致时去重，避免高相似度误删不同会话/条目。
          if (existKey.normalizedBody.isNotEmpty &&
              existKey.normalizedBody == candKey.normalizedBody) {
            droppedTraces.add(
              _droppedTrace(
                candidate,
                status: ContextTraceStatus.deduplicated,
                winnerId: existing.id,
                reason: '与已入选候选正文完全一致已去重',
              ),
            );
            handled = true;
            break;
          }
        }
      }

      if (!handled) {
        kept.add(candidate);
      }
    }

    return CandidateDisambiguationResult(
      kept: kept,
      droppedTraces: droppedTraces,
    );
  }

  /// 对 [MemoryEntry] 列表执行同口径消歧（供核心信息、时区覆盖等非候选结构调用）。
  static EntryDisambiguationResult disambiguateEntries(
    List<MemoryEntry> entries,
  ) {
    final ordered = [...entries]..sort(_compareEntriesByAuthority);
    final candidates = [
      for (final entry in ordered)
        ContextCandidate(
          id: 'memory:${entry.id}',
          sourceKind: ContextSourceKind.longTermMemory,
          bucket: ContextBudgetBucket.longTermMemory,
          title: '${entry.scopeType.label}记忆',
          content: entry.content,
          relevance: 1.0,
          version: 'm:${entry.id}:v${entry.revision}',
          selectionReason: '记忆条目',
          estimatedTokens: 1,
          memoryEntryId: entry.id,
          memoryTopic: entry.topic.isNotEmpty
              ? entry.topic
              : _dimensionFromLegacyField(entry.legacyProfileField),
          memoryCondition: extractCondition(entry.content),
          memoryScopeType: entry.scopeType,
          memoryOwnerId: entry.ownerId,
          memorySourcePriority: sourcePriorityOf(entry),
          isLocked: entry.locked,
          isUserConfirmed: entry.isUserConfirmed,
          memoryConfirmedAt: entry.confirmedAt,
          memoryRevision: entry.revision,
          memoryUpdatedAt: entry.updatedAt,
        ),
    ];
    final byId = {for (final entry in ordered) 'memory:${entry.id}': entry};
    final result = disambiguateCandidates(candidates);
    return EntryDisambiguationResult(
      kept: [
        for (final c in result.kept)
          if (byId[c.id] != null) byId[c.id]!,
      ],
      droppedTraces: result.droppedTraces,
    );
  }

  static int _compareEntriesByAuthority(MemoryEntry a, MemoryEntry b) {
    final prioDiff = sourcePriorityOf(b).compareTo(sourcePriorityOf(a));
    if (prioDiff != 0) return prioDiff;
    final confA = a.isUserConfirmed ? a.confirmedAt : null;
    final confB = b.isUserConfirmed ? b.confirmedAt : null;
    if (confA != null || confB != null) {
      if (confA == null) return 1;
      if (confB == null) return -1;
      final confDiff = confB.compareTo(confA);
      if (confDiff != 0) return confDiff;
    }
    final revDiff = b.revision.compareTo(a.revision);
    if (revDiff != 0) return revDiff;
    final updDiff = b.updatedAt.compareTo(a.updatedAt);
    if (updDiff != 0) return updDiff;
    return a.id.compareTo(b.id);
  }

  /// 比较两条候选的权威优先级：返回值 `< 0` 表示 `a` 优先于 `b`。
  /// 严格不以 `pinned` 作为覆写依据。
  static int _compareAuthority(ContextCandidate a, ContextCandidate b) {
    if (a.isLocked != b.isLocked) {
      return a.isLocked ? -1 : 1;
    }
    final prioA = a.memorySourcePriority ?? (a.isUserConfirmed ? 400 : 100);
    final prioB = b.memorySourcePriority ?? (b.isUserConfirmed ? 400 : 100);
    if (prioA != prioB) {
      return prioB.compareTo(prioA);
    }
    final confA = a.isUserConfirmed ? a.memoryConfirmedAt : null;
    final confB = b.isUserConfirmed ? b.memoryConfirmedAt : null;
    if (confA != null || confB != null) {
      if (confA == null) return 1;
      if (confB == null) return -1;
      final confDiff = confB.compareTo(confA);
      if (confDiff != 0) return confDiff;
    }
    final revA = a.memoryRevision ?? 0;
    final revB = b.memoryRevision ?? 0;
    if (revA != revB) {
      return revB.compareTo(revA);
    }
    if (a.memoryUpdatedAt != null || b.memoryUpdatedAt != null) {
      if (a.memoryUpdatedAt == null) return 1;
      if (b.memoryUpdatedAt == null) return -1;
      final updDiff = b.memoryUpdatedAt!.compareTo(a.memoryUpdatedAt!);
      if (updDiff != 0) return updDiff;
    }
    final relDiff = b.relevance.compareTo(a.relevance);
    if (relDiff != 0) return relDiff;
    return a.id.compareTo(b.id);
  }

  static bool _sameScope(_CandidateKey a, _CandidateKey b) {
    if (a.scopeType != b.scopeType) return false;
    return (a.ownerId ?? '') == (b.ownerId ?? '');
  }

  static bool _hasSingleValueConflict(_CandidateKey a, _CandidateKey b) {
    final dimA = a.singleValueDimension;
    final dimB = b.singleValueDimension;
    if (dimA == null || dimB == null || dimA != dimB) return false;
    if (dimA == '回复详略') {
      return a.verbosityPolarity != null &&
          b.verbosityPolarity != null &&
          a.verbosityPolarity != b.verbosityPolarity;
    }
    // 同一单值维度下规范化值不同即为冲突。
    return a.normalizedValue.isNotEmpty &&
        b.normalizedValue.isNotEmpty &&
        a.normalizedValue != b.normalizedValue;
  }

  static ContextTraceItem _droppedTrace(
    ContextCandidate candidate, {
    required ContextTraceStatus status,
    required String winnerId,
    required String reason,
  }) => ContextTraceItem(
    candidateId: candidate.id,
    sourceKind: candidate.sourceKind,
    bucket: candidate.bucket,
    title: candidate.title,
    version: candidate.version,
    estimatedTokens: candidate.estimatedTokens,
    relevance: candidate.relevance,
    selected: false,
    status: status,
    winnerId: winnerId,
    reason: reason,
    metadata: {
      if (candidate.memoryScopeType != null)
        'scope': candidate.memoryScopeType!.name,
      if (candidate.memoryCondition != null)
        'condition': candidate.memoryCondition!,
      if (candidate.isLocked) 'locked': true,
      if (candidate.sourceRef != null) 'sourceRef': candidate.sourceRef!,
    },
  );
}

class CandidateDisambiguationResult {
  const CandidateDisambiguationResult({
    required this.kept,
    required this.droppedTraces,
  });

  final List<ContextCandidate> kept;
  final List<ContextTraceItem> droppedTraces;
}

class EntryDisambiguationResult {
  const EntryDisambiguationResult({
    required this.kept,
    required this.droppedTraces,
  });

  final List<MemoryEntry> kept;
  final List<ContextTraceItem> droppedTraces;
}

class _CandidateKey {
  const _CandidateKey({
    required this.memoryEntryId,
    required this.scopeType,
    required this.ownerId,
    required this.condition,
    required this.plainBody,
    required this.normalizedBody,
    required this.singleValueDimension,
    required this.normalizedValue,
    required this.verbosityPolarity,
  });

  factory _CandidateKey.from(ContextCandidate c) {
    final plainBody = MemoryDisambiguator.stripLinePrefix(c.content);
    final condition = MemoryDisambiguator.extractCondition(
      plainBody,
      explicitCondition: c.memoryCondition,
    );
    final dim = MemoryDisambiguator.inferSingleValuedDimension(
      plainBody,
      topic: c.memoryTopic,
    );
    final verbosityPolarity = dim == '回复详略'
        ? _detectVerbosityPolarity(plainBody)
        : null;
    final normalizedValue = dim != null
        ? _extractSingleValueNormalized(plainBody, dim, verbosityPolarity)
        : '';
    return _CandidateKey(
      memoryEntryId: c.memoryEntryId,
      scopeType: c.memoryScopeType,
      ownerId: c.memoryOwnerId,
      condition: condition,
      plainBody: plainBody,
      normalizedBody: _normalizeText(plainBody),
      singleValueDimension: dim,
      normalizedValue: normalizedValue,
      verbosityPolarity: verbosityPolarity,
    );
  }

  final String? memoryEntryId;
  final MemoryScopeType? scopeType;
  final String? ownerId;
  final String? condition;
  final String plainBody;
  final String normalizedBody;
  final String? singleValueDimension;
  final String normalizedValue;
  final String? verbosityPolarity;
}

String? _normalizeConditionKey(String raw) {
  var cleaned = raw
      .trim()
      .toLowerCase()
      .replaceAll(_punctAndSpacePattern, '')
      .replaceAll(RegExp(r'^(?:在|当|做|写|进行|处理|针对|对于|关于)'), '');
  if (cleaned.isEmpty) return null;
  if (_defaultConditionKeywords.contains(cleaned)) return null;
  if (cleaned.length > 24) {
    cleaned = String.fromCharCodes(cleaned.runes.take(24));
  }
  return cleaned;
}

String _normalizeText(String text) =>
    text.trim().toLowerCase().replaceAll(_punctAndSpacePattern, '');

String? _dimensionFromLegacyField(String? field) => switch (field?.trim()) {
  'nickname' => '称呼',
  'occupation' => '职业',
  'location' => '所在地',
  'timezone' => '常用时区',
  _ => null,
};

String? _dimensionFromTopic(String? topic) {
  final t = topic?.trim().toLowerCase();
  if (t == null || t.isEmpty) return null;
  return switch (t) {
    '称呼' || '名字' || '姓名' || '昵称' || 'name' || 'nickname' => '称呼',
    '职业' || '身份' || '岗位' || '职业/身份' || 'occupation' || 'role' => '职业',
    '所在地' || '地区' || '居住地' || '城市' || 'location' => '所在地',
    '常用时区' || '时区' || 'timezone' => '常用时区',
    '首选语言' || '语言偏好' || 'language' => '首选语言',
    '回复详略' || '详略偏好' || '回答长度' || 'verbosity' => '回复详略',
    _ => null,
  };
}

String? _detectVerbosityPolarity(String content) {
  final hasConcise = _verbosityConcisePattern.hasMatch(content);
  final hasDetailed = _verbosityDetailedPattern.hasMatch(content);
  if (hasConcise && !hasDetailed) return 'concise';
  if (hasDetailed && !hasConcise) return 'detailed';
  return null;
}

String _extractSingleValueNormalized(
  String content,
  String dimension,
  String? verbosityPolarity,
) {
  if (dimension == '回复详略' && verbosityPolarity != null) {
    return verbosityPolarity;
  }
  var value = content.trim();
  final colonIdx = value.indexOf(RegExp(r'[:：]'));
  if (colonIdx >= 0 && colonIdx < 12) {
    value = value.substring(colonIdx + 1).trim();
  } else {
    value = value.replaceFirst(_singleValuePrefixStripPattern, '').trim();
  }
  return _normalizeText(value);
}

final _injectedLinePrefixPattern = RegExp(r'^-\s*\[[^\]]+\]\s*');

final _punctAndSpacePattern = RegExp(
  r'[\s\u3000.,!?。，！？、；;：:~～…\-"'
  "'"
  r'()（）【】\[\]「」『』]+',
);

final _inScopeConditionPattern = RegExp(
  r'在([\u4e00-\u9fffA-Za-z0-9_-]{1,16}(?:项目|仓库|模块|环境|系统|团队)?)中',
);

final _whenCnConditionPattern = RegExp(
  r'(?:在|当|做|写|进行|处理)?([\u4e00-\u9fffA-Za-z0-9_-]{2,14})(?:时|的时候|期间|场景下?|阶段|模式下?)',
);

final _forTopicConditionPattern = RegExp(
  r'^(?:针对|对于)([\u4e00-\u9fffA-Za-z0-9_-]{2,12})',
);

final _whenEnConditionPattern = RegExp(
  r'\b(?:when|during|while|for|in)\s+([a-z0-9][a-z0-9_-]{1,20}(?:\s+[a-z0-9_-]{1,14})?)',
  caseSensitive: false,
);

final _namedSceneConditionPattern = RegExp(
  r'(架构评审|代码审查|代码评审|需求评审|技术方案|方案评审|写代码|编码|调试|排障|线上故障|紧急情况|紧急|写文档|写报告|周报|日报|汇报|开会|会议|面试|翻译|头脑风暴|code review|architecture review|debugging|coding|writing docs|incident|urgent)',
  caseSensitive: false,
);

const _defaultConditionKeywords = <String>{
  '平时',
  '通常',
  '一般',
  '默认',
  '常规',
  '日常',
  '大多数情况',
  '大多情况',
  '一般情况',
  'normally',
  'usually',
  'default',
  'bydefault',
  'general',
  'ingeneral',
};

final _nicknameValuePattern = RegExp(
  r'(?:^(?:称呼|名字|姓名|昵称|用户称呼|用户名字|用户叫|叫我|称呼我为?|my name is|call me)[:：\s]|(?:称呼|名字|姓名|昵称)(?:是|为|[:：]))',
  caseSensitive: false,
);

final _occupationValuePattern = RegExp(
  r'(?:^(?:职业|职业/身份|岗位|职位|我是做)[:：\s]|(?:职业|岗位|职位)(?:是|为|[:：]))',
);

final _locationValuePattern = RegExp(
  r'(?:^(?:所在地|居住地|常住地|城市|地区|我住在|住在)[:：\s]|(?:所在地|居住地|常住地)(?:是|为|[:：]))',
);

final _timezoneValuePattern = RegExp(
  r'(?:^(?:常用时区|时区|timezone)[:：\s]|(?:常用时区|时区)(?:是|为|[:：]))',
  caseSensitive: false,
);

final _languageValuePattern = RegExp(
  r'(?:^(?:首选语言|语言偏好|preferred language)[:：\s]|(?:首选语言|语言偏好)(?:是|为|[:：]))',
  caseSensitive: false,
);

final _verbosityConcisePattern = RegExp(
  r'(简短|简洁|精简|言简意赅|不要太长|少废话|concise|brief|short answers?)',
  caseSensitive: false,
);

final _verbosityDetailedPattern = RegExp(
  r'(详细|详尽|展开说明|展开权衡|深入分析|尽量细|detailed|thorough|in-depth)',
  caseSensitive: false,
);

final _singleValuePrefixStripPattern = RegExp(
  r'^(?:用户的?|我的?|请|叫我|称呼我为?|用户叫|我是做?|我住在|住在|my name is|call me)\s*',
  caseSensitive: false,
);
