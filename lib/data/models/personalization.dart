import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'memory_entry.dart';
import 'model_selection.dart';
import 'tool_policy.dart';

/// 回复详略偏好（属于普通偏好，不自动提升为硬指令）。
enum ResponseVerbosity {
  concise('简洁', '优先给结论和关键点'),
  balanced('均衡', '按问题复杂度自然展开'),
  detailed('详细', '展开步骤、背景与权衡');

  const ResponseVerbosity(this.label, this.description);

  final String label;
  final String description;

  static ResponseVerbosity fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? balanced;

  static ResponseVerbosity? tryParse(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull;
}

/// 交流语气偏好。
enum CommunicationTone {
  balanced('自然均衡', '平实清晰'),
  direct('直截了当', '少铺垫，直接切题'),
  warm('温和细致', '友好耐心，注重解释'),
  professional('专业严谨', '结构化、术语准确');

  const CommunicationTone(this.label, this.description);

  final String label;
  final String description;

  static CommunicationTone fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? balanced;

  static CommunicationTone? tryParse(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull;
}

/// 记忆读取/写入作用域档位（按权限宽窄有序，子级不可突破全局上限）。
enum MemoryAccessScope {
  none('关闭'),
  assistantOnly('仅当前助手'),
  assistantAndGlobal('当前助手与全局'),
  assistantProjectAndGlobal('助手、项目与全局');

  const MemoryAccessScope(this.label);

  final String label;

  bool get allowsAssistant => index >= assistantOnly.index;
  bool get allowsGlobal => index >= assistantAndGlobal.index;
  bool get allowsProject => index >= assistantProjectAndGlobal.index;

  /// 取两者中更严格（更窄）的作用域，防止子级突破全局限制。
  static MemoryAccessScope restrict(MemoryAccessScope a, MemoryAccessScope b) =>
      a.index <= b.index ? a : b;

  static MemoryAccessScope fromName(
    String? raw, {
    MemoryAccessScope fallback = none,
  }) => values.where((v) => v.name == raw).firstOrNull ?? fallback;

  static MemoryAccessScope fromLegacy(MemoryScope scope) => switch (scope) {
    MemoryScope.disabled => none,
    MemoryScope.assistant => assistantOnly,
    MemoryScope.assistantAndGlobal => assistantAndGlobal,
  };

  MemoryScope toLegacy() => switch (this) {
    none => MemoryScope.disabled,
    assistantOnly => MemoryScope.assistant,
    assistantAndGlobal ||
    assistantProjectAndGlobal => MemoryScope.assistantAndGlobal,
  };
}

/// 旧版后台整理写入策略（保留反序列化兼容，运行时由 [MemoryUpdateMode] 接管）。
enum DreamingWritePolicy {
  reviewOnly('仅生成待审批候选', '整理结果全部进入待审批清单，由你确认后写入'),
  approvalRequired('按审批策略确认', '遵循当前写入审批策略；需确认时进入待审批清单'),
  autoWrite('允许自动提交', '在写入审批策略允许时自动提交新记忆与摘要更新');

  const DreamingWritePolicy(this.label, this.description);

  final String label;
  final String description;

  static DreamingWritePolicy fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? approvalRequired;
}

/// 后台记忆更新方式（按收紧程度有序：autoUpdate < confirmBeforeUpdate < explicitOnly）。
enum MemoryUpdateMode {
  autoUpdate('自动更新', '常规新增、纠正推断、去重合并与摘要更新直接提交，仅冲突留待处理'),
  confirmBeforeUpdate('更新前确认', '后台生成可批量查看和处理的建议，批准前不参与注入'),
  explicitOnly('仅按明确要求记住', '关闭后台自动提取；明确的保存、修改与忘记走主会话策略');

  const MemoryUpdateMode(this.label, this.description);

  final String label;
  final String description;

  /// 取两者中更严格的模式（局部覆盖只允许收紧，不可突破全局上限）。
  static MemoryUpdateMode stricter(MemoryUpdateMode a, MemoryUpdateMode b) =>
      a.index >= b.index ? a : b;

  static MemoryUpdateMode? tryParse(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull;

  static MemoryUpdateMode fromName(
    String? raw, {
    MemoryUpdateMode fallback = explicitOnly,
  }) => tryParse(raw) ?? fallback;
}

/// 助手级分项交流风格覆盖（兼容量化分项覆盖与旧版自由文本覆盖，不静默改写旧值）。
class AssistantStyleOverride {
  const AssistantStyleOverride({
    this.preferredLanguage,
    this.verbosity,
    this.tone,
    this.styleNotes,
    this.legacyFreeText,
  });

  static const formatTag = 'phase.style_override.v1';

  final String? preferredLanguage;
  final ResponseVerbosity? verbosity;
  final CommunicationTone? tone;
  final String? styleNotes;

  /// 旧版自由文本风格覆盖；存在时保持原语义，仅经用户确认后转为分项覆盖。
  final String? legacyFreeText;

  bool get hasStructuredOverride =>
      (preferredLanguage?.trim().isNotEmpty ?? false) ||
      verbosity != null ||
      tone != null ||
      (styleNotes?.trim().isNotEmpty ?? false);

  bool get isLegacyFreeTextOnly =>
      !hasStructuredOverride && (legacyFreeText?.trim().isNotEmpty ?? false);

  bool get isEmpty => !hasStructuredOverride && !isLegacyFreeTextOnly;

  bool get isNotEmpty => !isEmpty;

  /// 面向助手身份段的风格覆写摘要。
  String assistantSummary() {
    if (isLegacyFreeTextOnly) return legacyFreeText!.trim();
    final parts = <String>[
      if (preferredLanguage != null && preferredLanguage!.trim().isNotEmpty)
        '首选语言：${preferredLanguage!.trim()}',
      if (verbosity != null) '详略：${verbosity!.label}',
      if (tone != null) '语气：${tone!.label}',
      if (styleNotes != null && styleNotes!.trim().isNotEmpty)
        styleNotes!.trim(),
    ];
    return parts.join('；');
  }

  /// 计算经助手覆盖后仍需继承的剩余全局风格偏好。
  ///
  /// - 旧版自由文本覆盖：沿用原语义屏蔽全局风格段（全局自定义指令不受影响）；
  /// - 分项覆盖：仅屏蔽助手明确指定的维度，其余维度继续继承全局偏好。
  String remainingGlobalStyleSummary(UserPreferences global) {
    if (isLegacyFreeTextOnly) return '';
    final overrideLang = preferredLanguage?.trim().isNotEmpty ?? false;
    final overrideVerbosity = verbosity != null;
    final overrideTone = tone != null;
    final overrideNotes = styleNotes?.trim().isNotEmpty ?? false;
    final parts = <String>[
      if (!overrideLang && global.preferredLanguage.trim().isNotEmpty)
        '首选语言：${global.preferredLanguage.trim()}',
      if (!overrideVerbosity && global.verbosity != ResponseVerbosity.balanced)
        '详略：${global.verbosity.label}',
      if (!overrideTone && global.tone != CommunicationTone.balanced)
        '语气：${global.tone.label}',
      if (!overrideNotes && global.styleNotes.trim().isNotEmpty)
        global.styleNotes.trim(),
    ];
    return parts.join('；');
  }

  String? encode() {
    if (isEmpty) return null;
    if (isLegacyFreeTextOnly) return legacyFreeText!.trim();
    return jsonEncode({
      '_format': formatTag,
      if (preferredLanguage != null && preferredLanguage!.trim().isNotEmpty)
        'preferredLanguage': preferredLanguage!.trim(),
      if (verbosity != null) 'verbosity': verbosity!.name,
      if (tone != null) 'tone': tone!.name,
      if (styleNotes != null && styleNotes!.trim().isNotEmpty)
        'styleNotes': styleNotes!.trim(),
    });
  }

  static AssistantStyleOverride parse(String? raw) {
    if (raw == null) return const AssistantStyleOverride();
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const AssistantStyleOverride();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic> &&
            decoded['_format'] == formatTag) {
          final lang = (decoded['preferredLanguage'] as String?)?.trim();
          final notes = (decoded['styleNotes'] as String?)?.trim();
          return AssistantStyleOverride(
            preferredLanguage: (lang == null || lang.isEmpty) ? null : lang,
            verbosity: ResponseVerbosity.tryParse(
              decoded['verbosity'] as String?,
            ),
            tone: CommunicationTone.tryParse(decoded['tone'] as String?),
            styleNotes: (notes == null || notes.isEmpty) ? null : notes,
          );
        }
      } on FormatException {
        // 非结构化 JSON 时按原自由文本兼容。
      }
    }
    return AssistantStyleOverride(legacyFreeText: trimmed);
  }

  AssistantStyleOverride copyWith({
    String? preferredLanguage,
    bool clearPreferredLanguage = false,
    ResponseVerbosity? verbosity,
    bool clearVerbosity = false,
    CommunicationTone? tone,
    bool clearTone = false,
    String? styleNotes,
    bool clearStyleNotes = false,
    String? legacyFreeText,
    bool clearLegacyFreeText = false,
  }) => AssistantStyleOverride(
    preferredLanguage: clearPreferredLanguage
        ? null
        : (preferredLanguage ?? this.preferredLanguage),
    verbosity: clearVerbosity ? null : (verbosity ?? this.verbosity),
    tone: clearTone ? null : (tone ?? this.tone),
    styleNotes: clearStyleNotes ? null : (styleNotes ?? this.styleNotes),
    legacyFreeText: clearLegacyFreeText
        ? null
        : (legacyFreeText ?? this.legacyFreeText),
  );

  @override
  bool operator ==(Object other) =>
      other is AssistantStyleOverride &&
      other.preferredLanguage == preferredLanguage &&
      other.verbosity == verbosity &&
      other.tone == tone &&
      other.styleNotes == styleNotes &&
      other.legacyFreeText == legacyFreeText;

  @override
  int get hashCode => Object.hash(
    preferredLanguage,
    verbosity,
    tone,
    styleNotes,
    legacyFreeText,
  );
}

/// 远端向量服务出站授权：严格独立于 Dreaming 的 `allowCrossProvider` 与 `semanticHybridEnabled`。
///
/// 按用途（查询文本、后续记忆、历史回填）、目标服务商/端点/模型与数据范围保存；
/// 切换目标或扩大范围需重新授权，撤销后递增 [configVersion] 阻止迟到任务写回。
class EmbeddingOutboundAuthorization {
  const EmbeddingOutboundAuthorization({
    this.authorized = false,
    this.profileId,
    this.endpointFingerprint,
    this.modelId,
    this.allowQueryEmbedding = false,
    this.allowNewMemoryEmbedding = false,
    this.allowHistoricalBackfill = false,
    this.authorizedScopes = const {},
    this.dailyCostLimitUsd = 0.20,
    this.dailyTokenLimit = 0,
    this.authorizedAt,
    this.configVersion = 1,
  });

  final bool authorized;
  final String? profileId;
  final String? endpointFingerprint;
  final String? modelId;
  final bool allowQueryEmbedding;
  final bool allowNewMemoryEmbedding;
  final bool allowHistoricalBackfill;
  final Set<MemoryScopeType> authorizedScopes;

  /// 向量服务每日参考费用上限（美元）；0 表示不限。
  final double dailyCostLimitUsd;

  /// 向量服务每日 Token 上限；0 表示不限。
  final int dailyTokenLimit;
  final DateTime? authorizedAt;

  /// 授权版本号：每次变更目标、收窄范围或撤权单调递增，用于拒绝过期异步写回。
  final int configVersion;

  bool matchesTarget({
    required String profileId,
    required String endpointFingerprint,
    required String modelId,
  }) =>
      authorized &&
      this.profileId == profileId &&
      this.endpointFingerprint == endpointFingerprint &&
      this.modelId == modelId;

  bool allowsScopes(Iterable<MemoryScopeType> scopes) {
    if (authorizedScopes.isEmpty) return false;
    for (final scope in scopes) {
      if (!authorizedScopes.contains(scope)) return false;
    }
    return true;
  }

  bool allowsQuery({
    required String profileId,
    required String endpointFingerprint,
    required String modelId,
    required Iterable<MemoryScopeType> scopes,
  }) =>
      allowQueryEmbedding &&
      matchesTarget(
        profileId: profileId,
        endpointFingerprint: endpointFingerprint,
        modelId: modelId,
      ) &&
      allowsScopes(scopes);

  bool allowsNewMemory({
    required String profileId,
    required String endpointFingerprint,
    required String modelId,
    required MemoryScopeType scope,
  }) =>
      allowNewMemoryEmbedding &&
      matchesTarget(
        profileId: profileId,
        endpointFingerprint: endpointFingerprint,
        modelId: modelId,
      ) &&
      authorizedScopes.contains(scope);

  bool allowsBackfill({
    required String profileId,
    required String endpointFingerprint,
    required String modelId,
    required MemoryScopeType scope,
  }) =>
      allowHistoricalBackfill &&
      matchesTarget(
        profileId: profileId,
        endpointFingerprint: endpointFingerprint,
        modelId: modelId,
      ) &&
      authorizedScopes.contains(scope);

  EmbeddingOutboundAuthorization revoke() => EmbeddingOutboundAuthorization(
    authorized: false,
    allowQueryEmbedding: false,
    allowNewMemoryEmbedding: false,
    allowHistoricalBackfill: false,
    authorizedScopes: const {},
    dailyCostLimitUsd: dailyCostLimitUsd,
    dailyTokenLimit: dailyTokenLimit,
    configVersion: configVersion + 1,
  );

  EmbeddingOutboundAuthorization copyWith({
    bool? authorized,
    String? profileId,
    bool clearProfileId = false,
    String? endpointFingerprint,
    bool clearEndpointFingerprint = false,
    String? modelId,
    bool clearModelId = false,
    bool? allowQueryEmbedding,
    bool? allowNewMemoryEmbedding,
    bool? allowHistoricalBackfill,
    Set<MemoryScopeType>? authorizedScopes,
    double? dailyCostLimitUsd,
    int? dailyTokenLimit,
    DateTime? authorizedAt,
    bool clearAuthorizedAt = false,
    int? configVersion,
  }) => EmbeddingOutboundAuthorization(
    authorized: authorized ?? this.authorized,
    profileId: clearProfileId ? null : (profileId ?? this.profileId),
    endpointFingerprint: clearEndpointFingerprint
        ? null
        : (endpointFingerprint ?? this.endpointFingerprint),
    modelId: clearModelId ? null : (modelId ?? this.modelId),
    allowQueryEmbedding: allowQueryEmbedding ?? this.allowQueryEmbedding,
    allowNewMemoryEmbedding:
        allowNewMemoryEmbedding ?? this.allowNewMemoryEmbedding,
    allowHistoricalBackfill:
        allowHistoricalBackfill ?? this.allowHistoricalBackfill,
    authorizedScopes: authorizedScopes ?? this.authorizedScopes,
    dailyCostLimitUsd: (dailyCostLimitUsd ?? this.dailyCostLimitUsd).clamp(
      0.0,
      1000.0,
    ),
    dailyTokenLimit: (dailyTokenLimit ?? this.dailyTokenLimit).clamp(
      0,
      100000000,
    ),
    authorizedAt: clearAuthorizedAt
        ? null
        : (authorizedAt ?? this.authorizedAt),
    configVersion: configVersion ?? this.configVersion,
  );

  Map<String, dynamic> toJson() => {
    'authorized': authorized,
    if (profileId != null) 'profileId': profileId,
    if (endpointFingerprint != null) 'endpointFingerprint': endpointFingerprint,
    if (modelId != null) 'modelId': modelId,
    'allowQueryEmbedding': allowQueryEmbedding,
    'allowNewMemoryEmbedding': allowNewMemoryEmbedding,
    'allowHistoricalBackfill': allowHistoricalBackfill,
    'authorizedScopes': [for (final s in authorizedScopes) s.name],
    'dailyCostLimitUsd': dailyCostLimitUsd,
    'dailyTokenLimit': dailyTokenLimit,
    if (authorizedAt != null) 'authorizedAt': authorizedAt!.toIso8601String(),
    'configVersion': configVersion,
  };

  factory EmbeddingOutboundAuthorization.fromJson(
    Map<String, dynamic> json,
  ) => EmbeddingOutboundAuthorization(
    authorized: json['authorized'] as bool? ?? false,
    profileId: json['profileId'] as String?,
    endpointFingerprint: json['endpointFingerprint'] as String?,
    modelId: json['modelId'] as String?,
    allowQueryEmbedding: json['allowQueryEmbedding'] as bool? ?? false,
    allowNewMemoryEmbedding: json['allowNewMemoryEmbedding'] as bool? ?? false,
    allowHistoricalBackfill: json['allowHistoricalBackfill'] as bool? ?? false,
    authorizedScopes: {
      for (final item in json['authorizedScopes'] as List? ?? const [])
        if (item is String) MemoryScopeType.fromName(item),
    },
    dailyCostLimitUsd: ((json['dailyCostLimitUsd'] as num?)?.toDouble() ?? 0.20)
        .clamp(0.0, 1000.0),
    dailyTokenLimit: ((json['dailyTokenLimit'] as num?)?.toInt() ?? 0).clamp(
      0,
      100000000,
    ),
    authorizedAt: json['authorizedAt'] is String
        ? DateTime.tryParse(json['authorizedAt'] as String)
        : null,
    configVersion: ((json['configVersion'] as num?)?.toInt() ?? 1).clamp(
      1,
      1000000000,
    ),
  );

  @override
  bool operator ==(Object other) =>
      other is EmbeddingOutboundAuthorization &&
      other.authorized == authorized &&
      other.profileId == profileId &&
      other.endpointFingerprint == endpointFingerprint &&
      other.modelId == modelId &&
      other.allowQueryEmbedding == allowQueryEmbedding &&
      other.allowNewMemoryEmbedding == allowNewMemoryEmbedding &&
      other.allowHistoricalBackfill == allowHistoricalBackfill &&
      other.authorizedScopes.length == authorizedScopes.length &&
      other.authorizedScopes.containsAll(authorizedScopes) &&
      other.dailyCostLimitUsd == dailyCostLimitUsd &&
      other.dailyTokenLimit == dailyTokenLimit &&
      other.authorizedAt == authorizedAt &&
      other.configVersion == configVersion;

  @override
  int get hashCode => Object.hash(
    authorized,
    profileId,
    endpointFingerprint,
    modelId,
    allowQueryEmbedding,
    allowNewMemoryEmbedding,
    allowHistoricalBackfill,
    Object.hashAllUnordered(authorizedScopes),
    dailyCostLimitUsd,
    dailyTokenLimit,
    authorizedAt,
    configVersion,
  );
}

/// 旧版用户档案结构（v27 起已迁移至长期记忆单一事实源，仅保留反序列化兼容与兼容字段标识）。
class UserProfile {
  const UserProfile({
    this.nickname = '',
    this.aboutUser = '',
    this.occupation = '',
    this.location = '',
    this.timezone = '',
    this.notes = '',
  });

  final String nickname;
  final String aboutUser;
  final String occupation;
  final String location;
  final String timezone;
  final String notes;

  bool get isEmpty =>
      nickname.trim().isEmpty &&
      aboutUser.trim().isEmpty &&
      occupation.trim().isEmpty &&
      location.trim().isEmpty &&
      timezone.trim().isEmpty &&
      notes.trim().isEmpty;

  bool get isNotEmpty => !isEmpty;

  /// 供上下文装配使用的精简文本摘要。
  String toContextText() {
    final lines = <String>[
      if (nickname.trim().isNotEmpty) '称呼：${nickname.trim()}',
      if (occupation.trim().isNotEmpty) '职业/身份：${occupation.trim()}',
      if (location.trim().isNotEmpty) '所在地：${location.trim()}',
      if (timezone.trim().isNotEmpty) '常用时区：${timezone.trim()}',
      if (aboutUser.trim().isNotEmpty) '关于用户：${aboutUser.trim()}',
      if (notes.trim().isNotEmpty) '补充资料：${notes.trim()}',
    ];
    return lines.join('\n');
  }

  UserProfile copyWith({
    String? nickname,
    String? aboutUser,
    String? occupation,
    String? location,
    String? timezone,
    String? notes,
  }) => UserProfile(
    nickname: nickname ?? this.nickname,
    aboutUser: aboutUser ?? this.aboutUser,
    occupation: occupation ?? this.occupation,
    location: location ?? this.location,
    timezone: timezone ?? this.timezone,
    notes: notes ?? this.notes,
  );

  Map<String, dynamic> toJson() => {
    'nickname': nickname,
    'aboutUser': aboutUser,
    'occupation': occupation,
    'location': location,
    'timezone': timezone,
    'notes': notes,
  };

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
    nickname: json['nickname'] as String? ?? '',
    aboutUser: json['aboutUser'] as String? ?? '',
    occupation: json['occupation'] as String? ?? '',
    location: json['location'] as String? ?? '',
    timezone: json['timezone'] as String? ?? '',
    notes: json['notes'] as String? ?? '',
  );

  @override
  bool operator ==(Object other) =>
      other is UserProfile &&
      other.nickname == nickname &&
      other.aboutUser == aboutUser &&
      other.occupation == occupation &&
      other.location == location &&
      other.timezone == timezone &&
      other.notes == notes;

  @override
  int get hashCode =>
      Object.hash(nickname, aboutUser, occupation, location, timezone, notes);
}

/// 用户全局偏好与显式自定义指令（明确指令与普通交流偏好分离）。
class UserPreferences {
  const UserPreferences({
    this.customInstructions = '',
    this.preferredLanguage = '',
    this.verbosity = ResponseVerbosity.balanced,
    this.tone = CommunicationTone.balanced,
    this.styleNotes = '',
  });

  /// 显式全局指令（作为配置指令注入稳定前缀）。
  final String customInstructions;

  /// 首选交流语言；留空表示跟随当前对话语言。
  final String preferredLanguage;
  final ResponseVerbosity verbosity;
  final CommunicationTone tone;
  final String styleNotes;

  bool get hasStylePreference =>
      preferredLanguage.trim().isNotEmpty ||
      verbosity != ResponseVerbosity.balanced ||
      tone != CommunicationTone.balanced ||
      styleNotes.trim().isNotEmpty;

  String styleSummary() {
    final parts = <String>[
      if (preferredLanguage.trim().isNotEmpty)
        '首选语言：${preferredLanguage.trim()}',
      if (verbosity != ResponseVerbosity.balanced) '详略：${verbosity.label}',
      if (tone != CommunicationTone.balanced) '语气：${tone.label}',
      if (styleNotes.trim().isNotEmpty) styleNotes.trim(),
    ];
    return parts.join('；');
  }

  UserPreferences copyWith({
    String? customInstructions,
    String? preferredLanguage,
    ResponseVerbosity? verbosity,
    CommunicationTone? tone,
    String? styleNotes,
  }) => UserPreferences(
    customInstructions: customInstructions ?? this.customInstructions,
    preferredLanguage: preferredLanguage ?? this.preferredLanguage,
    verbosity: verbosity ?? this.verbosity,
    tone: tone ?? this.tone,
    styleNotes: styleNotes ?? this.styleNotes,
  );

  Map<String, dynamic> toJson() => {
    'customInstructions': customInstructions,
    'preferredLanguage': preferredLanguage,
    'verbosity': verbosity.name,
    'tone': tone.name,
    'styleNotes': styleNotes,
  };

  factory UserPreferences.fromJson(Map<String, dynamic> json) =>
      UserPreferences(
        customInstructions: json['customInstructions'] as String? ?? '',
        preferredLanguage: json['preferredLanguage'] as String? ?? '',
        verbosity: ResponseVerbosity.fromName(json['verbosity'] as String?),
        tone: CommunicationTone.fromName(json['tone'] as String?),
        styleNotes: json['styleNotes'] as String? ?? '',
      );

  @override
  bool operator ==(Object other) =>
      other is UserPreferences &&
      other.customInstructions == customInstructions &&
      other.preferredLanguage == preferredLanguage &&
      other.verbosity == verbosity &&
      other.tone == tone &&
      other.styleNotes == styleNotes;

  @override
  int get hashCode => Object.hash(
    customInstructions,
    preferredLanguage,
    verbosity,
    tone,
    styleNotes,
  );
}

/// 历史会话参考配置（独立于长期记忆开关）。
class ConversationRecallPolicy {
  const ConversationRecallPolicy({
    this.recentConversationsEnabled = true,
    this.crossConversationSearchEnabled = true,
    this.recentConversationLimit = defaultRecentConversationLimit,
    this.lookbackDays = 30,
  });

  /// 新配置默认从近 30 天最多 40 个获准会话中挑选（手动上限 100），旧配置在升级时显式保留原设置。
  static const int defaultRecentConversationLimit = 40;
  static const int maxRecentConversationLimit = 100;

  final bool recentConversationsEnabled;
  final bool crossConversationSearchEnabled;
  final int recentConversationLimit;
  final int lookbackDays;

  ConversationRecallPolicy copyWith({
    bool? recentConversationsEnabled,
    bool? crossConversationSearchEnabled,
    int? recentConversationLimit,
    int? lookbackDays,
  }) => ConversationRecallPolicy(
    recentConversationsEnabled:
        recentConversationsEnabled ?? this.recentConversationsEnabled,
    crossConversationSearchEnabled:
        crossConversationSearchEnabled ?? this.crossConversationSearchEnabled,
    recentConversationLimit:
        (recentConversationLimit ?? this.recentConversationLimit).clamp(
          1,
          maxRecentConversationLimit,
        ),
    lookbackDays: (lookbackDays ?? this.lookbackDays).clamp(1, 365),
  );

  Map<String, dynamic> toJson() => {
    'recentConversationsEnabled': recentConversationsEnabled,
    'crossConversationSearchEnabled': crossConversationSearchEnabled,
    'recentConversationLimit': recentConversationLimit,
    'lookbackDays': lookbackDays,
  };

  factory ConversationRecallPolicy.fromJson(Map<String, dynamic> json) =>
      ConversationRecallPolicy(
        recentConversationsEnabled:
            json['recentConversationsEnabled'] as bool? ?? true,
        crossConversationSearchEnabled:
            json['crossConversationSearchEnabled'] as bool? ?? true,
        recentConversationLimit:
            ((json['recentConversationLimit'] as num?)?.toInt() ??
                    defaultRecentConversationLimit)
                .clamp(1, maxRecentConversationLimit),
        lookbackDays: ((json['lookbackDays'] as num?)?.toInt() ?? 30).clamp(
          1,
          365,
        ),
      );

  @override
  bool operator ==(Object other) =>
      other is ConversationRecallPolicy &&
      other.recentConversationsEnabled == recentConversationsEnabled &&
      other.crossConversationSearchEnabled == crossConversationSearchEnabled &&
      other.recentConversationLimit == recentConversationLimit &&
      other.lookbackDays == lookbackDays;

  @override
  int get hashCode => Object.hash(
    recentConversationsEnabled,
    crossConversationSearchEnabled,
    recentConversationLimit,
    lookbackDays,
  );
}

/// 额外个性化上下文预算配置：
/// 默认以有效输入窗口 10% 为目标，软范围 2048–32768 Tokens，最终不超过实际剩余空间。
class PersonalizationBudgetConfig {
  const PersonalizationBudgetConfig({
    this.autoBudget = true,
    this.targetRatio = 0.10,
    this.minAutoTokens = 2048,
    this.maxAutoTokens = 32768,
    this.customMaxTokens,
    this.profileAndSummaryWeight = 0.25,
    this.longTermMemoryWeight = 0.25,
    this.recentConversationsWeight = 0.35,
    this.projectAndEnvironmentWeight = 0.15,
  });

  final bool autoBudget;
  final double targetRatio;
  final int minAutoTokens;
  final int maxAutoTokens;
  final int? customMaxTokens;
  final double profileAndSummaryWeight;
  final double longTermMemoryWeight;
  final double recentConversationsWeight;
  final double projectAndEnvironmentWeight;

  /// 计算本次请求的额外个性化上下文最大 Token 预算。
  int resolveBudget({
    required int effectiveInputWindow,
    required int availableRemainingTokens,
    int? assistantOverrideTokens,
  }) {
    if (effectiveInputWindow <= 0 || availableRemainingTokens <= 0) return 0;
    final int desired;
    if (assistantOverrideTokens != null && assistantOverrideTokens > 0) {
      desired = assistantOverrideTokens;
    } else if (!autoBudget && customMaxTokens != null && customMaxTokens! > 0) {
      desired = customMaxTokens!;
    } else {
      final proportional = (effectiveInputWindow * targetRatio).floor();
      desired = proportional.clamp(minAutoTokens, maxAutoTokens);
    }
    return desired > availableRemainingTokens
        ? availableRemainingTokens
        : desired;
  }

  PersonalizationBudgetConfig copyWith({
    bool? autoBudget,
    double? targetRatio,
    int? minAutoTokens,
    int? maxAutoTokens,
    int? customMaxTokens,
    bool clearCustomMaxTokens = false,
    double? profileAndSummaryWeight,
    double? longTermMemoryWeight,
    double? recentConversationsWeight,
    double? projectAndEnvironmentWeight,
  }) => PersonalizationBudgetConfig(
    autoBudget: autoBudget ?? this.autoBudget,
    targetRatio: targetRatio ?? this.targetRatio,
    minAutoTokens: minAutoTokens ?? this.minAutoTokens,
    maxAutoTokens: maxAutoTokens ?? this.maxAutoTokens,
    customMaxTokens: clearCustomMaxTokens
        ? null
        : (customMaxTokens ?? this.customMaxTokens),
    profileAndSummaryWeight:
        profileAndSummaryWeight ?? this.profileAndSummaryWeight,
    longTermMemoryWeight: longTermMemoryWeight ?? this.longTermMemoryWeight,
    recentConversationsWeight:
        recentConversationsWeight ?? this.recentConversationsWeight,
    projectAndEnvironmentWeight:
        projectAndEnvironmentWeight ?? this.projectAndEnvironmentWeight,
  );

  Map<String, dynamic> toJson() => {
    'autoBudget': autoBudget,
    'targetRatio': targetRatio,
    'minAutoTokens': minAutoTokens,
    'maxAutoTokens': maxAutoTokens,
    if (customMaxTokens != null) 'customMaxTokens': customMaxTokens,
    'profileAndSummaryWeight': profileAndSummaryWeight,
    'longTermMemoryWeight': longTermMemoryWeight,
    'recentConversationsWeight': recentConversationsWeight,
    'projectAndEnvironmentWeight': projectAndEnvironmentWeight,
  };

  factory PersonalizationBudgetConfig.fromJson(Map<String, dynamic> json) =>
      PersonalizationBudgetConfig(
        autoBudget: json['autoBudget'] as bool? ?? true,
        targetRatio: ((json['targetRatio'] as num?)?.toDouble() ?? 0.10).clamp(
          0.02,
          0.35,
        ),
        minAutoTokens: ((json['minAutoTokens'] as num?)?.toInt() ?? 2048).clamp(
          256,
          16384,
        ),
        maxAutoTokens: ((json['maxAutoTokens'] as num?)?.toInt() ?? 32768)
            .clamp(2048, 131072),
        customMaxTokens: (json['customMaxTokens'] as num?)?.toInt(),
        profileAndSummaryWeight:
            ((json['profileAndSummaryWeight'] as num?)?.toDouble() ?? 0.25)
                .clamp(0.0, 1.0),
        longTermMemoryWeight:
            ((json['longTermMemoryWeight'] as num?)?.toDouble() ?? 0.40).clamp(
              0.0,
              1.0,
            ),
        recentConversationsWeight:
            ((json['recentConversationsWeight'] as num?)?.toDouble() ?? 0.20)
                .clamp(0.0, 1.0),
        projectAndEnvironmentWeight:
            ((json['projectAndEnvironmentWeight'] as num?)?.toDouble() ?? 0.15)
                .clamp(0.0, 1.0),
      );

  @override
  bool operator ==(Object other) =>
      other is PersonalizationBudgetConfig &&
      other.autoBudget == autoBudget &&
      other.targetRatio == targetRatio &&
      other.minAutoTokens == minAutoTokens &&
      other.maxAutoTokens == maxAutoTokens &&
      other.customMaxTokens == customMaxTokens &&
      other.profileAndSummaryWeight == profileAndSummaryWeight &&
      other.longTermMemoryWeight == longTermMemoryWeight &&
      other.recentConversationsWeight == recentConversationsWeight &&
      other.projectAndEnvironmentWeight == projectAndEnvironmentWeight;

  @override
  int get hashCode => Object.hash(
    autoBudget,
    targetRatio,
    minAutoTokens,
    maxAutoTokens,
    customMaxTokens,
    profileAndSummaryWeight,
    longTermMemoryWeight,
    recentConversationsWeight,
    projectAndEnvironmentWeight,
  );
}

/// 异步增量记忆整理（Dreaming）配置。
class DreamingConfig {
  const DreamingConfig({
    bool? enabled,
    MemoryUpdateMode? updateMode,
    this.modelSelection,
    this.allowCrossProvider = false,
    this.messageThreshold = 20,
    this.idleMinutes = 10,
    this.dailyCostLimitUsd = 0.50,
    this.dailyTokenLimit = 0,
    this.writePolicy = DreamingWritePolicy.approvalRequired,
    this.migratedFromBlockedAutoWrite = false,
  }) : updateMode =
           updateMode ??
           ((enabled ?? false)
               ? (writePolicy == DreamingWritePolicy.autoWrite
                     ? MemoryUpdateMode.autoUpdate
                     : MemoryUpdateMode.confirmBeforeUpdate)
               : MemoryUpdateMode.explicitOnly),
       enabled = updateMode != null
           ? updateMode != MemoryUpdateMode.explicitOnly
           : (enabled ?? false);

  final bool enabled;

  /// v27 后台记忆更新方式（与主会话工具审批完全解耦）。
  final MemoryUpdateMode updateMode;

  /// 旧版独立配置的整理模型（v27 起已归入 `ModelRoutingRole.memoryConsolidation`，仅作首次迁移回退）。
  final ModelSelection? modelSelection;

  /// 是否允许整理任务将对话增量发送至与主会话不同的其他模型服务商；默认关闭，不授予向量服务。
  final bool allowCrossProvider;
  final int messageThreshold;
  final int idleMinutes;

  /// 每日参考费用上限（美元）；0 表示不设费用上限。
  final double dailyCostLimitUsd;

  /// 每日 Token 上限；0 表示不设 Token 上限。
  final int dailyTokenLimit;
  final DreamingWritePolicy writePolicy;

  /// v26 曾选择 `autoWrite` 但受主会话 `ask` 限制而实际走审批的用户标记；用于 UI 提示可一键切至自动更新。
  final bool migratedFromBlockedAutoWrite;

  DreamingConfig copyWith({
    bool? enabled,
    MemoryUpdateMode? updateMode,
    ModelSelection? modelSelection,
    bool clearModelSelection = false,
    bool? allowCrossProvider,
    int? messageThreshold,
    int? idleMinutes,
    double? dailyCostLimitUsd,
    int? dailyTokenLimit,
    DreamingWritePolicy? writePolicy,
    bool? migratedFromBlockedAutoWrite,
  }) {
    final nextWritePolicy = writePolicy ?? this.writePolicy;
    final MemoryUpdateMode nextMode;
    if (updateMode != null) {
      nextMode = updateMode;
    } else if (enabled != null) {
      if (!enabled) {
        nextMode = MemoryUpdateMode.explicitOnly;
      } else if (this.updateMode != MemoryUpdateMode.explicitOnly) {
        nextMode = this.updateMode;
      } else {
        nextMode = nextWritePolicy == DreamingWritePolicy.reviewOnly
            ? MemoryUpdateMode.confirmBeforeUpdate
            : MemoryUpdateMode.autoUpdate;
      }
    } else {
      nextMode = this.updateMode;
    }
    return DreamingConfig(
      updateMode: nextMode,
      modelSelection: clearModelSelection
          ? null
          : (modelSelection ?? this.modelSelection),
      allowCrossProvider: allowCrossProvider ?? this.allowCrossProvider,
      messageThreshold: (messageThreshold ?? this.messageThreshold).clamp(
        5,
        200,
      ),
      idleMinutes: (idleMinutes ?? this.idleMinutes).clamp(1, 1440),
      dailyCostLimitUsd: (dailyCostLimitUsd ?? this.dailyCostLimitUsd).clamp(
        0.0,
        1000.0,
      ),
      dailyTokenLimit: (dailyTokenLimit ?? this.dailyTokenLimit).clamp(
        0,
        100000000,
      ),
      writePolicy: nextWritePolicy,
      migratedFromBlockedAutoWrite:
          migratedFromBlockedAutoWrite ?? this.migratedFromBlockedAutoWrite,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'updateMode': updateMode.name,
    if (modelSelection != null) 'modelSelection': modelSelection!.toJson(),
    'allowCrossProvider': allowCrossProvider,
    'messageThreshold': messageThreshold,
    'idleMinutes': idleMinutes,
    'dailyCostLimitUsd': dailyCostLimitUsd,
    'dailyTokenLimit': dailyTokenLimit,
    'writePolicy': writePolicy.name,
    if (migratedFromBlockedAutoWrite) 'migratedFromBlockedAutoWrite': true,
  };

  factory DreamingConfig.fromJson(Map<String, dynamic> json) {
    ModelSelection? selection;
    final rawSelection = json['modelSelection'];
    if (rawSelection is Map) {
      final map = Map<String, dynamic>.from(rawSelection);
      if (map['profileId'] is String && map['modelId'] is String) {
        selection = ModelSelection.fromJson(map);
      }
    }
    final parsedEnabled = json['enabled'] as bool? ?? false;
    final parsedWritePolicy = DreamingWritePolicy.fromName(
      json['writePolicy'] as String?,
    );
    final explicitMode = MemoryUpdateMode.tryParse(
      json['updateMode'] as String?,
    );
    // 旧 JSON 缺少 updateMode 时保守落到 confirmBeforeUpdate，防止未迁移配置静默提权。
    final resolvedMode =
        explicitMode ??
        (parsedEnabled
            ? MemoryUpdateMode.confirmBeforeUpdate
            : MemoryUpdateMode.explicitOnly);
    return DreamingConfig(
      updateMode: resolvedMode,
      modelSelection: selection,
      allowCrossProvider: json['allowCrossProvider'] as bool? ?? false,
      messageThreshold: ((json['messageThreshold'] as num?)?.toInt() ?? 20)
          .clamp(5, 200),
      idleMinutes: ((json['idleMinutes'] as num?)?.toInt() ?? 10).clamp(
        1,
        1440,
      ),
      dailyCostLimitUsd:
          ((json['dailyCostLimitUsd'] as num?)?.toDouble() ?? 0.50).clamp(
            0.0,
            1000.0,
          ),
      dailyTokenLimit: ((json['dailyTokenLimit'] as num?)?.toInt() ?? 0).clamp(
        0,
        100000000,
      ),
      writePolicy: parsedWritePolicy,
      migratedFromBlockedAutoWrite:
          json['migratedFromBlockedAutoWrite'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DreamingConfig &&
      other.enabled == enabled &&
      other.updateMode == updateMode &&
      other.modelSelection?.profileId == modelSelection?.profileId &&
      other.modelSelection?.modelId == modelSelection?.modelId &&
      other.modelSelection?.reasoningEffort ==
          modelSelection?.reasoningEffort &&
      other.allowCrossProvider == allowCrossProvider &&
      other.messageThreshold == messageThreshold &&
      other.idleMinutes == idleMinutes &&
      other.dailyCostLimitUsd == dailyCostLimitUsd &&
      other.dailyTokenLimit == dailyTokenLimit &&
      other.writePolicy == writePolicy &&
      other.migratedFromBlockedAutoWrite == migratedFromBlockedAutoWrite;

  @override
  int get hashCode => Object.hash(
    enabled,
    updateMode,
    modelSelection?.profileId,
    modelSelection?.modelId,
    modelSelection?.reasoningEffort,
    allowCrossProvider,
    messageThreshold,
    idleMinutes,
    dailyCostLimitUsd,
    dailyTokenLimit,
    writePolicy,
    migratedFromBlockedAutoWrite,
  );
}

/// 全局个性化与上下文策略配置（加密库持久化）。
class GlobalPersonalizationSettings {
  const GlobalPersonalizationSettings({
    this.personalizationEnabled = true,
    this.profile = const UserProfile(),
    this.preferences = const UserPreferences(),
    this.memoryEnabled = true,
    this.memoryReadScope = MemoryAccessScope.assistantProjectAndGlobal,
    this.memoryWriteScope = MemoryAccessScope.assistantProjectAndGlobal,
    this.memoryWriteDisabled = false,
    this.memoryWriteApproval = ToolPolicy.ask,
    this.proactiveInjectionEnabled = true,
    this.recall = const ConversationRecallPolicy(),
    this.projectContextEnabled = true,
    this.environmentContextEnabled = true,
    this.uiPerceptionEnabled = true,
    this.semanticHybridEnabled = true,
    this.budget = const PersonalizationBudgetConfig(),
    this.dreaming = const DreamingConfig(),
    this.embeddingAuthorization = const EmbeddingOutboundAuthorization(),
    this.profileCompatEntryIds = const {},
    this.profileMigratedToMemory = false,
    this.schemaMigrationVersion = 0,
    this.updatedAt,
  });

  /// 个性化总开关；关闭后停止使用个性化来源，不删除任何已有数据，也不影响独立功能感知开关。
  final bool personalizationEnabled;
  final UserProfile profile;
  final UserPreferences preferences;

  /// 全局长期记忆总开关。
  final bool memoryEnabled;
  final MemoryAccessScope memoryReadScope;
  final MemoryAccessScope memoryWriteScope;

  /// 独立的全局记忆写禁令：开启时同时阻止主会话写入工具与后台自动整理/候选生成。
  final bool memoryWriteDisabled;

  /// 主会话记忆写入工具审批策略（与后台 [DreamingConfig.updateMode] 解耦）。
  final ToolPolicy memoryWriteApproval;
  final bool proactiveInjectionEnabled;
  final ConversationRecallPolicy recall;
  final bool projectContextEnabled;
  final bool environmentContextEnabled;
  final bool uiPerceptionEnabled;
  final bool semanticHybridEnabled;
  final PersonalizationBudgetConfig budget;
  final DreamingConfig dreaming;

  /// 远端向量服务独立出站授权。
  final EmbeddingOutboundAuthorization embeddingAuthorization;

  /// 旧版档案字段与当前迁移后 `MemoryEntry.id` 的兼容映射（供记忆关闭或窄范围时只沿原档案通道读取）。
  final Map<String, String> profileCompatEntryIds;

  /// 旧版 `profile` 字段是否已完成幂等迁移（防止删除后重启重建）。
  final bool profileMigratedToMemory;

  /// 已完成的配置迁移版本（v27 迁移提交后置 27）。
  final int schemaMigrationVersion;
  final DateTime? updatedAt;

  GlobalPersonalizationSettings copyWith({
    bool? personalizationEnabled,
    UserProfile? profile,
    UserPreferences? preferences,
    bool? memoryEnabled,
    MemoryAccessScope? memoryReadScope,
    MemoryAccessScope? memoryWriteScope,
    bool? memoryWriteDisabled,
    ToolPolicy? memoryWriteApproval,
    bool? proactiveInjectionEnabled,
    ConversationRecallPolicy? recall,
    bool? projectContextEnabled,
    bool? environmentContextEnabled,
    bool? uiPerceptionEnabled,
    bool? semanticHybridEnabled,
    PersonalizationBudgetConfig? budget,
    DreamingConfig? dreaming,
    EmbeddingOutboundAuthorization? embeddingAuthorization,
    Map<String, String>? profileCompatEntryIds,
    bool? profileMigratedToMemory,
    int? schemaMigrationVersion,
    DateTime? updatedAt,
  }) => GlobalPersonalizationSettings(
    personalizationEnabled:
        personalizationEnabled ?? this.personalizationEnabled,
    profile: profile ?? this.profile,
    preferences: preferences ?? this.preferences,
    memoryEnabled: memoryEnabled ?? this.memoryEnabled,
    memoryReadScope: memoryReadScope ?? this.memoryReadScope,
    memoryWriteScope: memoryWriteScope ?? this.memoryWriteScope,
    memoryWriteDisabled: memoryWriteDisabled ?? this.memoryWriteDisabled,
    memoryWriteApproval: memoryWriteApproval ?? this.memoryWriteApproval,
    proactiveInjectionEnabled:
        proactiveInjectionEnabled ?? this.proactiveInjectionEnabled,
    recall: recall ?? this.recall,
    projectContextEnabled: projectContextEnabled ?? this.projectContextEnabled,
    environmentContextEnabled:
        environmentContextEnabled ?? this.environmentContextEnabled,
    uiPerceptionEnabled: uiPerceptionEnabled ?? this.uiPerceptionEnabled,
    semanticHybridEnabled: semanticHybridEnabled ?? this.semanticHybridEnabled,
    budget: budget ?? this.budget,
    dreaming: dreaming ?? this.dreaming,
    embeddingAuthorization:
        embeddingAuthorization ?? this.embeddingAuthorization,
    profileCompatEntryIds: profileCompatEntryIds ?? this.profileCompatEntryIds,
    profileMigratedToMemory:
        profileMigratedToMemory ?? this.profileMigratedToMemory,
    schemaMigrationVersion:
        schemaMigrationVersion ?? this.schemaMigrationVersion,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'personalizationEnabled': personalizationEnabled,
    'profile': profile.toJson(),
    'preferences': preferences.toJson(),
    'memoryEnabled': memoryEnabled,
    'memoryReadScope': memoryReadScope.name,
    'memoryWriteScope': memoryWriteScope.name,
    'memoryWriteDisabled': memoryWriteDisabled,
    'memoryWriteApproval': memoryWriteApproval.name,
    'proactiveInjectionEnabled': proactiveInjectionEnabled,
    'recall': recall.toJson(),
    'projectContextEnabled': projectContextEnabled,
    'environmentContextEnabled': environmentContextEnabled,
    'uiPerceptionEnabled': uiPerceptionEnabled,
    'semanticHybridEnabled': semanticHybridEnabled,
    'budget': budget.toJson(),
    'dreaming': dreaming.toJson(),
    'embeddingAuthorization': embeddingAuthorization.toJson(),
    if (profileCompatEntryIds.isNotEmpty)
      'profileCompatEntryIds': profileCompatEntryIds,
    if (profileMigratedToMemory) 'profileMigratedToMemory': true,
    if (schemaMigrationVersion > 0)
      'schemaMigrationVersion': schemaMigrationVersion,
  };

  factory GlobalPersonalizationSettings.fromJson(
    Map<String, dynamic> json, {
    DateTime? updatedAt,
  }) {
    final approval = toolPolicyFromName(json['memoryWriteApproval'] as String?);
    final hasExplicitWriteDisabled = json.containsKey('memoryWriteDisabled');
    return GlobalPersonalizationSettings(
      personalizationEnabled: json['personalizationEnabled'] as bool? ?? true,
      profile: json['profile'] is Map<String, dynamic>
          ? UserProfile.fromJson(json['profile'] as Map<String, dynamic>)
          : const UserProfile(),
      preferences: json['preferences'] is Map<String, dynamic>
          ? UserPreferences.fromJson(
              json['preferences'] as Map<String, dynamic>,
            )
          : const UserPreferences(),
      memoryEnabled: json['memoryEnabled'] as bool? ?? true,
      memoryReadScope: MemoryAccessScope.fromName(
        json['memoryReadScope'] as String?,
        fallback: MemoryAccessScope.assistantProjectAndGlobal,
      ),
      memoryWriteScope: MemoryAccessScope.fromName(
        json['memoryWriteScope'] as String?,
        fallback: MemoryAccessScope.assistantProjectAndGlobal,
      ),
      // 未迁移旧 JSON 若为 deny，保守视为全局写禁令开启，确保后台不生成或提交候选。
      memoryWriteDisabled: hasExplicitWriteDisabled
          ? (json['memoryWriteDisabled'] as bool? ?? false)
          : approval == ToolPolicy.deny,
      memoryWriteApproval: approval,
      proactiveInjectionEnabled:
          json['proactiveInjectionEnabled'] as bool? ?? true,
      recall: json['recall'] is Map<String, dynamic>
          ? ConversationRecallPolicy.fromJson(
              json['recall'] as Map<String, dynamic>,
            )
          : const ConversationRecallPolicy(),
      projectContextEnabled: json['projectContextEnabled'] as bool? ?? true,
      environmentContextEnabled:
          json['environmentContextEnabled'] as bool? ?? true,
      uiPerceptionEnabled: json['uiPerceptionEnabled'] as bool? ?? true,
      semanticHybridEnabled: json['semanticHybridEnabled'] as bool? ?? true,
      budget: json['budget'] is Map<String, dynamic>
          ? PersonalizationBudgetConfig.fromJson(
              json['budget'] as Map<String, dynamic>,
            )
          : const PersonalizationBudgetConfig(),
      dreaming: json['dreaming'] is Map<String, dynamic>
          ? DreamingConfig.fromJson(json['dreaming'] as Map<String, dynamic>)
          : const DreamingConfig(),
      embeddingAuthorization:
          json['embeddingAuthorization'] is Map<String, dynamic>
          ? EmbeddingOutboundAuthorization.fromJson(
              json['embeddingAuthorization'] as Map<String, dynamic>,
            )
          : const EmbeddingOutboundAuthorization(),
      profileCompatEntryIds: {
        for (final entry
            in (json['profileCompatEntryIds'] as Map? ?? const {}).entries)
          if (entry.key is String &&
              entry.value is String &&
              (entry.value as String).isNotEmpty)
            entry.key as String: entry.value as String,
      },
      profileMigratedToMemory:
          json['profileMigratedToMemory'] as bool? ?? false,
      schemaMigrationVersion:
          (json['schemaMigrationVersion'] as num?)?.toInt() ?? 0,
      updatedAt: updatedAt,
    );
  }
}

/// 助手级上下文与记忆策略覆盖；null 表示继承全局默认，但永远不能突破全局隐私限制。
class AssistantContextPolicy {
  const AssistantContextPolicy({
    this.personalizationEnabled,
    this.memoryReadScope,
    this.memoryWriteScope,
    this.memoryWriteDisabled,
    this.memoryWriteApproval,
    this.proactiveInjectionEnabled,
    this.autoConsolidationEnabled,
    this.backgroundUpdateMode,
    this.recentConversationsEnabled,
    this.crossConversationSearchEnabled,
    this.projectContextEnabled,
    this.environmentContextEnabled,
    this.uiPerceptionEnabled,
    this.customBudgetTokens,
  });

  final bool? personalizationEnabled;
  final MemoryAccessScope? memoryReadScope;
  final MemoryAccessScope? memoryWriteScope;

  /// 助手级独立写禁令（null 继承全局；true 时禁止主会话写入与后台整理）。
  final bool? memoryWriteDisabled;
  final ToolPolicy? memoryWriteApproval;
  final bool? proactiveInjectionEnabled;
  final bool? autoConsolidationEnabled;

  /// 助手级后台记忆更新方式覆盖（null 继承全局；局部只允许收紧）。
  final MemoryUpdateMode? backgroundUpdateMode;
  final bool? recentConversationsEnabled;
  final bool? crossConversationSearchEnabled;
  final bool? projectContextEnabled;
  final bool? environmentContextEnabled;
  final bool? uiPerceptionEnabled;
  final int? customBudgetTokens;

  /// 旧版单列 `memoryScope` 升级与兼容映射：不默认扩大原访问权限。
  factory AssistantContextPolicy.fromLegacyScope(MemoryScope scope) {
    final access = MemoryAccessScope.fromLegacy(scope);
    if (scope == MemoryScope.disabled) {
      return const AssistantContextPolicy(
        memoryReadScope: MemoryAccessScope.none,
        memoryWriteScope: MemoryAccessScope.none,
        memoryWriteDisabled: true,
        proactiveInjectionEnabled: false,
        autoConsolidationEnabled: false,
        backgroundUpdateMode: MemoryUpdateMode.explicitOnly,
      );
    }
    return AssistantContextPolicy(
      memoryReadScope: access,
      memoryWriteScope: access,
      memoryWriteApproval: ToolPolicy.ask,
      proactiveInjectionEnabled: true,
      backgroundUpdateMode: MemoryUpdateMode.confirmBeforeUpdate,
    );
  }

  bool get hasAnyOverride =>
      personalizationEnabled != null ||
      memoryReadScope != null ||
      memoryWriteScope != null ||
      memoryWriteDisabled != null ||
      memoryWriteApproval != null ||
      proactiveInjectionEnabled != null ||
      autoConsolidationEnabled != null ||
      backgroundUpdateMode != null ||
      recentConversationsEnabled != null ||
      crossConversationSearchEnabled != null ||
      projectContextEnabled != null ||
      environmentContextEnabled != null ||
      uiPerceptionEnabled != null ||
      customBudgetTokens != null;

  AssistantContextPolicy copyWith({
    bool? personalizationEnabled,
    bool clearPersonalizationEnabled = false,
    MemoryAccessScope? memoryReadScope,
    bool clearMemoryReadScope = false,
    MemoryAccessScope? memoryWriteScope,
    bool clearMemoryWriteScope = false,
    bool? memoryWriteDisabled,
    bool clearMemoryWriteDisabled = false,
    ToolPolicy? memoryWriteApproval,
    bool clearMemoryWriteApproval = false,
    bool? proactiveInjectionEnabled,
    bool clearProactiveInjectionEnabled = false,
    bool? autoConsolidationEnabled,
    bool clearAutoConsolidationEnabled = false,
    MemoryUpdateMode? backgroundUpdateMode,
    bool clearBackgroundUpdateMode = false,
    bool? recentConversationsEnabled,
    bool clearRecentConversationsEnabled = false,
    bool? crossConversationSearchEnabled,
    bool clearCrossConversationSearchEnabled = false,
    bool? projectContextEnabled,
    bool clearProjectContextEnabled = false,
    bool? environmentContextEnabled,
    bool clearEnvironmentContextEnabled = false,
    bool? uiPerceptionEnabled,
    bool clearUiPerceptionEnabled = false,
    int? customBudgetTokens,
    bool clearCustomBudgetTokens = false,
  }) => AssistantContextPolicy(
    personalizationEnabled: clearPersonalizationEnabled
        ? null
        : (personalizationEnabled ?? this.personalizationEnabled),
    memoryReadScope: clearMemoryReadScope
        ? null
        : (memoryReadScope ?? this.memoryReadScope),
    memoryWriteScope: clearMemoryWriteScope
        ? null
        : (memoryWriteScope ?? this.memoryWriteScope),
    memoryWriteDisabled: clearMemoryWriteDisabled
        ? null
        : (memoryWriteDisabled ?? this.memoryWriteDisabled),
    memoryWriteApproval: clearMemoryWriteApproval
        ? null
        : (memoryWriteApproval ?? this.memoryWriteApproval),
    proactiveInjectionEnabled: clearProactiveInjectionEnabled
        ? null
        : (proactiveInjectionEnabled ?? this.proactiveInjectionEnabled),
    autoConsolidationEnabled: clearAutoConsolidationEnabled
        ? null
        : (autoConsolidationEnabled ?? this.autoConsolidationEnabled),
    backgroundUpdateMode: clearBackgroundUpdateMode
        ? null
        : (backgroundUpdateMode ?? this.backgroundUpdateMode),
    recentConversationsEnabled: clearRecentConversationsEnabled
        ? null
        : (recentConversationsEnabled ?? this.recentConversationsEnabled),
    crossConversationSearchEnabled: clearCrossConversationSearchEnabled
        ? null
        : (crossConversationSearchEnabled ??
              this.crossConversationSearchEnabled),
    projectContextEnabled: clearProjectContextEnabled
        ? null
        : (projectContextEnabled ?? this.projectContextEnabled),
    environmentContextEnabled: clearEnvironmentContextEnabled
        ? null
        : (environmentContextEnabled ?? this.environmentContextEnabled),
    uiPerceptionEnabled: clearUiPerceptionEnabled
        ? null
        : (uiPerceptionEnabled ?? this.uiPerceptionEnabled),
    customBudgetTokens: clearCustomBudgetTokens
        ? null
        : (customBudgetTokens ?? this.customBudgetTokens),
  );

  Map<String, dynamic> toJson() => {
    if (personalizationEnabled != null)
      'personalizationEnabled': personalizationEnabled,
    if (memoryReadScope != null) 'memoryReadScope': memoryReadScope!.name,
    if (memoryWriteScope != null) 'memoryWriteScope': memoryWriteScope!.name,
    if (memoryWriteDisabled != null) 'memoryWriteDisabled': memoryWriteDisabled,
    if (memoryWriteApproval != null)
      'memoryWriteApproval': memoryWriteApproval!.name,
    if (proactiveInjectionEnabled != null)
      'proactiveInjectionEnabled': proactiveInjectionEnabled,
    if (autoConsolidationEnabled != null)
      'autoConsolidationEnabled': autoConsolidationEnabled,
    if (backgroundUpdateMode != null)
      'backgroundUpdateMode': backgroundUpdateMode!.name,
    if (recentConversationsEnabled != null)
      'recentConversationsEnabled': recentConversationsEnabled,
    if (crossConversationSearchEnabled != null)
      'crossConversationSearchEnabled': crossConversationSearchEnabled,
    if (projectContextEnabled != null)
      'projectContextEnabled': projectContextEnabled,
    if (environmentContextEnabled != null)
      'environmentContextEnabled': environmentContextEnabled,
    if (uiPerceptionEnabled != null) 'uiPerceptionEnabled': uiPerceptionEnabled,
    if (customBudgetTokens != null) 'customBudgetTokens': customBudgetTokens,
  };

  factory AssistantContextPolicy.fromJson(Map<String, dynamic> json) =>
      AssistantContextPolicy(
        personalizationEnabled: json['personalizationEnabled'] as bool?,
        memoryReadScope: json['memoryReadScope'] is String
            ? MemoryAccessScope.fromName(json['memoryReadScope'] as String)
            : null,
        memoryWriteScope: json['memoryWriteScope'] is String
            ? MemoryAccessScope.fromName(json['memoryWriteScope'] as String)
            : null,
        memoryWriteDisabled: json['memoryWriteDisabled'] as bool?,
        memoryWriteApproval: json['memoryWriteApproval'] is String
            ? toolPolicyFromName(json['memoryWriteApproval'] as String)
            : null,
        proactiveInjectionEnabled: json['proactiveInjectionEnabled'] as bool?,
        autoConsolidationEnabled: json['autoConsolidationEnabled'] as bool?,
        backgroundUpdateMode: MemoryUpdateMode.tryParse(
          json['backgroundUpdateMode'] as String?,
        ),
        recentConversationsEnabled: json['recentConversationsEnabled'] as bool?,
        crossConversationSearchEnabled:
            json['crossConversationSearchEnabled'] as bool?,
        projectContextEnabled: json['projectContextEnabled'] as bool?,
        environmentContextEnabled: json['environmentContextEnabled'] as bool?,
        uiPerceptionEnabled: json['uiPerceptionEnabled'] as bool?,
        customBudgetTokens: (json['customBudgetTokens'] as num?)?.toInt(),
      );

  @override
  bool operator ==(Object other) =>
      other is AssistantContextPolicy &&
      other.personalizationEnabled == personalizationEnabled &&
      other.memoryReadScope == memoryReadScope &&
      other.memoryWriteScope == memoryWriteScope &&
      other.memoryWriteDisabled == memoryWriteDisabled &&
      other.memoryWriteApproval == memoryWriteApproval &&
      other.proactiveInjectionEnabled == proactiveInjectionEnabled &&
      other.autoConsolidationEnabled == autoConsolidationEnabled &&
      other.backgroundUpdateMode == backgroundUpdateMode &&
      other.recentConversationsEnabled == recentConversationsEnabled &&
      other.crossConversationSearchEnabled == crossConversationSearchEnabled &&
      other.projectContextEnabled == projectContextEnabled &&
      other.environmentContextEnabled == environmentContextEnabled &&
      other.uiPerceptionEnabled == uiPerceptionEnabled &&
      other.customBudgetTokens == customBudgetTokens;

  @override
  int get hashCode => Object.hash(
    personalizationEnabled,
    memoryReadScope,
    memoryWriteScope,
    memoryWriteDisabled,
    memoryWriteApproval,
    proactiveInjectionEnabled,
    autoConsolidationEnabled,
    backgroundUpdateMode,
    recentConversationsEnabled,
    crossConversationSearchEnabled,
    projectContextEnabled,
    environmentContextEnabled,
    uiPerceptionEnabled,
    customBudgetTokens,
  );
}

/// 会话级临时限制（只可收紧，不可突破全局与助手边界）。
class SessionContextPolicy {
  const SessionContextPolicy({
    this.personalizationDisabled = false,
    this.disableMemory = false,
    this.disableConversationRecall = false,
    this.disableUserProfile = false,
    this.disableProjectContext = false,
    this.disableEnvironmentContext = false,
    this.disableUiPerception = false,
  });

  final bool personalizationDisabled;
  final bool disableMemory;
  final bool disableConversationRecall;
  final bool disableUserProfile;
  final bool disableProjectContext;
  final bool disableEnvironmentContext;
  final bool disableUiPerception;

  bool get isDefault =>
      !personalizationDisabled &&
      !disableMemory &&
      !disableConversationRecall &&
      !disableUserProfile &&
      !disableProjectContext &&
      !disableEnvironmentContext &&
      !disableUiPerception;

  SessionContextPolicy copyWith({
    bool? personalizationDisabled,
    bool? disableMemory,
    bool? disableConversationRecall,
    bool? disableUserProfile,
    bool? disableProjectContext,
    bool? disableEnvironmentContext,
    bool? disableUiPerception,
  }) => SessionContextPolicy(
    personalizationDisabled:
        personalizationDisabled ?? this.personalizationDisabled,
    disableMemory: disableMemory ?? this.disableMemory,
    disableConversationRecall:
        disableConversationRecall ?? this.disableConversationRecall,
    disableUserProfile: disableUserProfile ?? this.disableUserProfile,
    disableProjectContext: disableProjectContext ?? this.disableProjectContext,
    disableEnvironmentContext:
        disableEnvironmentContext ?? this.disableEnvironmentContext,
    disableUiPerception: disableUiPerception ?? this.disableUiPerception,
  );

  Map<String, dynamic> toJson() => {
    if (personalizationDisabled) 'personalizationDisabled': true,
    if (disableMemory) 'disableMemory': true,
    if (disableConversationRecall) 'disableConversationRecall': true,
    if (disableUserProfile) 'disableUserProfile': true,
    if (disableProjectContext) 'disableProjectContext': true,
    if (disableEnvironmentContext) 'disableEnvironmentContext': true,
    if (disableUiPerception) 'disableUiPerception': true,
  };

  factory SessionContextPolicy.fromJson(Map<String, dynamic> json) =>
      SessionContextPolicy(
        personalizationDisabled:
            json['personalizationDisabled'] as bool? ?? false,
        disableMemory: json['disableMemory'] as bool? ?? false,
        disableConversationRecall:
            json['disableConversationRecall'] as bool? ?? false,
        disableUserProfile: json['disableUserProfile'] as bool? ?? false,
        disableProjectContext: json['disableProjectContext'] as bool? ?? false,
        disableEnvironmentContext:
            json['disableEnvironmentContext'] as bool? ?? false,
        disableUiPerception: json['disableUiPerception'] as bool? ?? false,
      );

  @override
  bool operator ==(Object other) =>
      other is SessionContextPolicy &&
      other.personalizationDisabled == personalizationDisabled &&
      other.disableMemory == disableMemory &&
      other.disableConversationRecall == disableConversationRecall &&
      other.disableUserProfile == disableUserProfile &&
      other.disableProjectContext == disableProjectContext &&
      other.disableEnvironmentContext == disableEnvironmentContext &&
      other.disableUiPerception == disableUiPerception;

  @override
  int get hashCode => Object.hash(
    personalizationDisabled,
    disableMemory,
    disableConversationRecall,
    disableUserProfile,
    disableProjectContext,
    disableEnvironmentContext,
    disableUiPerception,
  );
}

/// 请求开始时冻结的最终生效上下文与记忆授权快照。
class EffectiveContextPolicy {
  const EffectiveContextPolicy({
    required this.personalizationEnabled,
    required this.isTemporarySession,
    required this.userProfileEnabled,
    required this.userInstructionsEnabled,
    required this.memoryReadScope,
    required this.memoryWriteScope,
    required this.memoryWriteApproval,
    required this.proactiveInjectionEnabled,
    required this.autoConsolidationEnabled,
    required this.recentConversationsEnabled,
    required this.crossConversationSearchEnabled,
    this.conversationPrivacyEnabled = false,
    required this.projectContextEnabled,
    required this.environmentContextEnabled,
    required this.uiPerceptionEnabled,
    required this.semanticHybridEnabled,
    required this.recentConversationLimit,
    required this.lookbackDays,
    required this.budgetConfig,
    this.memoryWriteDisabled = false,
    MemoryUpdateMode? backgroundUpdateMode,
    this.legacyProfileCompatOnly = false,
    this.restrictionReasons = const [],
    this.assistantBudgetOverrideTokens,
  }) : backgroundUpdateMode =
           backgroundUpdateMode ??
           (autoConsolidationEnabled
               ? MemoryUpdateMode.confirmBeforeUpdate
               : MemoryUpdateMode.explicitOnly);

  final bool personalizationEnabled;
  final bool isTemporarySession;
  final bool userProfileEnabled;
  final bool userInstructionsEnabled;
  final MemoryAccessScope memoryReadScope;
  final MemoryAccessScope memoryWriteScope;

  /// 是否命中独立写禁令（全局/助手写禁令、临时会话、暂停个性化或写范围为 none）。
  final bool memoryWriteDisabled;

  /// 主会话记忆工具审批策略（`allow` / `ask` / `deny`）。
  final ToolPolicy memoryWriteApproval;
  final bool proactiveInjectionEnabled;
  final bool autoConsolidationEnabled;

  /// 最终生效的后台记忆更新方式（与主会话工具审批完全解耦）。
  final MemoryUpdateMode backgroundUpdateMode;

  /// 旧档案可用但全局记忆未开放时为 true：仅沿原档案兼容通道读取已迁移字段，不开放全局记忆检索。
  final bool legacyProfileCompatOnly;

  /// 权限受限说明（供界面与调试面板解释为何某项能力未生效）。
  final List<String> restrictionReasons;
  final bool recentConversationsEnabled;
  final bool crossConversationSearchEnabled;

  /// 当前助手是否开启独立对话隐私（仅允许读写归属该助手的其他会话，不与其他助手互通）。
  final bool conversationPrivacyEnabled;
  final bool projectContextEnabled;
  final bool environmentContextEnabled;
  final bool uiPerceptionEnabled;
  final bool semanticHybridEnabled;
  final int recentConversationLimit;
  final int lookbackDays;
  final PersonalizationBudgetConfig budgetConfig;
  final int? assistantBudgetOverrideTokens;

  /// 主会话工具审批别名（与 [memoryWriteApproval] 一致）。
  ToolPolicy get mainSessionWriteApproval => memoryWriteApproval;

  bool get canReadMemory => memoryReadScope != MemoryAccessScope.none;

  /// 主会话工具是否允许写入（受写禁令、写范围与主会话工具审批共同约束）。
  bool get canWriteMemoryByTool =>
      !memoryWriteDisabled &&
      memoryWriteScope != MemoryAccessScope.none &&
      memoryWriteApproval != ToolPolicy.deny;

  /// 兼容旧调用点（等同主会话工具可写）。
  bool get canWriteMemory => canWriteMemoryByTool;

  /// 后台整理是否允许入队与生成候选（独立于主会话 `memoryWriteApproval`）。
  bool get canRunBackgroundConsolidation =>
      !memoryWriteDisabled &&
      autoConsolidationEnabled &&
      memoryWriteScope != MemoryAccessScope.none &&
      backgroundUpdateMode != MemoryUpdateMode.explicitOnly;

  /// 后台整理是否允许直接自动提交常规变更（独立于主会话 `allow / ask / deny`）。
  bool get canAutoCommitBackground =>
      canRunBackgroundConsolidation &&
      backgroundUpdateMode == MemoryUpdateMode.autoUpdate;

  /// 是否允许人工审批提交待审候选（只受写禁令与写范围约束，不被主会话工具 `deny` 封死）。
  bool get canApproveBackgroundCandidates =>
      !memoryWriteDisabled && memoryWriteScope != MemoryAccessScope.none;

  /// 判断 [next] 相比当前冻结快照是否在任意权限维度上发生了收紧。
  bool isTightenedComparedTo(EffectiveContextPolicy previous) {
    if (previous.personalizationEnabled && !personalizationEnabled) return true;
    if (!previous.isTemporarySession && isTemporarySession) return true;
    if (previous.userProfileEnabled && !userProfileEnabled) return true;
    if (previous.userInstructionsEnabled && !userInstructionsEnabled) {
      return true;
    }
    if (memoryReadScope.index < previous.memoryReadScope.index) return true;
    if (memoryWriteScope.index < previous.memoryWriteScope.index) return true;
    if (!previous.memoryWriteDisabled && memoryWriteDisabled) return true;
    if (_approvalRank(memoryWriteApproval) >
        _approvalRank(previous.memoryWriteApproval)) {
      return true;
    }
    if (backgroundUpdateMode.index > previous.backgroundUpdateMode.index) {
      return true;
    }
    if (previous.proactiveInjectionEnabled && !proactiveInjectionEnabled) {
      return true;
    }
    if (previous.autoConsolidationEnabled && !autoConsolidationEnabled) {
      return true;
    }
    if (previous.recentConversationsEnabled && !recentConversationsEnabled) {
      return true;
    }
    if (previous.crossConversationSearchEnabled &&
        !crossConversationSearchEnabled) {
      return true;
    }
    if (!previous.conversationPrivacyEnabled && conversationPrivacyEnabled) {
      return true;
    }
    if (previous.projectContextEnabled && !projectContextEnabled) return true;
    if (previous.environmentContextEnabled && !environmentContextEnabled) {
      return true;
    }
    if (previous.uiPerceptionEnabled && !uiPerceptionEnabled) return true;
    return false;
  }

  /// 权限单调交集：用于运行中途与后台任务取冻结快照和实时策略的更严格边界。
  EffectiveContextPolicy intersect(EffectiveContextPolicy live) {
    final mergedWriteDisabled = memoryWriteDisabled || live.memoryWriteDisabled;
    final mergedWriteScope = MemoryAccessScope.restrict(
      memoryWriteScope,
      live.memoryWriteScope,
    );
    final mergedBgMode =
        (mergedWriteDisabled || mergedWriteScope == MemoryAccessScope.none)
        ? MemoryUpdateMode.explicitOnly
        : MemoryUpdateMode.stricter(
            backgroundUpdateMode,
            live.backgroundUpdateMode,
          );
    final mergedAutoConsolidation =
        autoConsolidationEnabled &&
        live.autoConsolidationEnabled &&
        !mergedWriteDisabled &&
        mergedWriteScope != MemoryAccessScope.none &&
        mergedBgMode != MemoryUpdateMode.explicitOnly;
    final mergedReadScope = MemoryAccessScope.restrict(
      memoryReadScope,
      live.memoryReadScope,
    );
    final mergedUserProfile = userProfileEnabled && live.userProfileEnabled;
    return EffectiveContextPolicy(
      personalizationEnabled:
          personalizationEnabled && live.personalizationEnabled,
      isTemporarySession: isTemporarySession || live.isTemporarySession,
      userProfileEnabled: mergedUserProfile,
      userInstructionsEnabled:
          userInstructionsEnabled && live.userInstructionsEnabled,
      memoryReadScope: mergedReadScope,
      memoryWriteScope: mergedWriteScope,
      memoryWriteDisabled: mergedWriteDisabled,
      memoryWriteApproval: mergedWriteDisabled
          ? ToolPolicy.deny
          : _stricterApproval(memoryWriteApproval, live.memoryWriteApproval),
      proactiveInjectionEnabled:
          proactiveInjectionEnabled && live.proactiveInjectionEnabled,
      autoConsolidationEnabled: mergedAutoConsolidation,
      backgroundUpdateMode: mergedBgMode,
      legacyProfileCompatOnly:
          mergedUserProfile && !mergedReadScope.allowsGlobal,
      restrictionReasons: {
        ...restrictionReasons,
        ...live.restrictionReasons,
      }.toList(growable: false),
      recentConversationsEnabled:
          recentConversationsEnabled && live.recentConversationsEnabled,
      crossConversationSearchEnabled:
          crossConversationSearchEnabled && live.crossConversationSearchEnabled,
      conversationPrivacyEnabled:
          conversationPrivacyEnabled || live.conversationPrivacyEnabled,
      projectContextEnabled:
          projectContextEnabled && live.projectContextEnabled,
      environmentContextEnabled:
          environmentContextEnabled && live.environmentContextEnabled,
      uiPerceptionEnabled: uiPerceptionEnabled && live.uiPerceptionEnabled,
      semanticHybridEnabled:
          semanticHybridEnabled && live.semanticHybridEnabled,
      recentConversationLimit:
          recentConversationLimit < live.recentConversationLimit
          ? recentConversationLimit
          : live.recentConversationLimit,
      lookbackDays: lookbackDays < live.lookbackDays
          ? lookbackDays
          : live.lookbackDays,
      budgetConfig: live.budgetConfig,
      assistantBudgetOverrideTokens:
          assistantBudgetOverrideTokens ?? live.assistantBudgetOverrideTokens,
    );
  }

  /// 稳定的授权指纹，用于判断权限收紧与快照失效。
  String get authorizationFingerprint => sha256
      .convert(utf8.encode(jsonEncode(toJson())))
      .toString()
      .substring(0, 16);

  Map<String, dynamic> toJson() => {
    'personalizationEnabled': personalizationEnabled,
    'isTemporarySession': isTemporarySession,
    'userProfileEnabled': userProfileEnabled,
    'userInstructionsEnabled': userInstructionsEnabled,
    'memoryReadScope': memoryReadScope.name,
    'memoryWriteScope': memoryWriteScope.name,
    'memoryWriteDisabled': memoryWriteDisabled,
    'memoryWriteApproval': memoryWriteApproval.name,
    'proactiveInjectionEnabled': proactiveInjectionEnabled,
    'autoConsolidationEnabled': autoConsolidationEnabled,
    'backgroundUpdateMode': backgroundUpdateMode.name,
    if (legacyProfileCompatOnly) 'legacyProfileCompatOnly': true,
    'recentConversationsEnabled': recentConversationsEnabled,
    'crossConversationSearchEnabled': crossConversationSearchEnabled,
    if (conversationPrivacyEnabled) 'conversationPrivacyEnabled': true,
    'projectContextEnabled': projectContextEnabled,
    'environmentContextEnabled': environmentContextEnabled,
    'uiPerceptionEnabled': uiPerceptionEnabled,
    'semanticHybridEnabled': semanticHybridEnabled,
    'recentConversationLimit': recentConversationLimit,
    'lookbackDays': lookbackDays,
    'budgetConfig': budgetConfig.toJson(),
    if (assistantBudgetOverrideTokens != null)
      'assistantBudgetOverrideTokens': assistantBudgetOverrideTokens,
  };

  /// 从持久化快照恢复授权边界；旧快照缺少 v27 新字段时按旧权限保守映射，不自动放宽为自动提交。
  factory EffectiveContextPolicy.fromJson(Map<String, dynamic> json) {
    final readScope = MemoryAccessScope.fromName(
      json['memoryReadScope'] as String?,
    );
    final writeScope = MemoryAccessScope.fromName(
      json['memoryWriteScope'] as String?,
    );
    final approval = toolPolicyFromName(json['memoryWriteApproval'] as String?);
    final autoConsolidation =
        json['autoConsolidationEnabled'] as bool? ?? false;
    final hasWriteDisabled = json.containsKey('memoryWriteDisabled');
    final writeDisabled = hasWriteDisabled
        ? (json['memoryWriteDisabled'] as bool? ?? false)
        : (writeScope == MemoryAccessScope.none || approval == ToolPolicy.deny);
    final parsedBgMode = MemoryUpdateMode.tryParse(
      json['backgroundUpdateMode'] as String?,
    );
    final bgMode =
        parsedBgMode ??
        ((!autoConsolidation ||
                writeDisabled ||
                writeScope == MemoryAccessScope.none)
            ? MemoryUpdateMode.explicitOnly
            : MemoryUpdateMode.confirmBeforeUpdate);
    final userProfileOn = json['userProfileEnabled'] as bool? ?? false;
    return EffectiveContextPolicy(
      personalizationEnabled: json['personalizationEnabled'] as bool? ?? false,
      isTemporarySession: json['isTemporarySession'] as bool? ?? false,
      userProfileEnabled: userProfileOn,
      userInstructionsEnabled:
          json['userInstructionsEnabled'] as bool? ?? false,
      memoryReadScope: readScope,
      memoryWriteScope: writeScope,
      memoryWriteDisabled: writeDisabled,
      memoryWriteApproval: approval,
      proactiveInjectionEnabled:
          json['proactiveInjectionEnabled'] as bool? ?? false,
      autoConsolidationEnabled:
          autoConsolidation &&
          !writeDisabled &&
          bgMode != MemoryUpdateMode.explicitOnly,
      backgroundUpdateMode: bgMode,
      legacyProfileCompatOnly:
          json['legacyProfileCompatOnly'] as bool? ??
          (userProfileOn && !readScope.allowsGlobal),
      recentConversationsEnabled:
          json['recentConversationsEnabled'] as bool? ?? false,
      crossConversationSearchEnabled:
          json['crossConversationSearchEnabled'] as bool? ?? false,
      conversationPrivacyEnabled:
          json['conversationPrivacyEnabled'] as bool? ?? false,
      projectContextEnabled: json['projectContextEnabled'] as bool? ?? true,
      environmentContextEnabled:
          json['environmentContextEnabled'] as bool? ?? true,
      uiPerceptionEnabled: json['uiPerceptionEnabled'] as bool? ?? true,
      semanticHybridEnabled: json['semanticHybridEnabled'] as bool? ?? true,
      recentConversationLimit:
          (json['recentConversationLimit'] as num?)?.toInt() ?? 5,
      lookbackDays: (json['lookbackDays'] as num?)?.toInt() ?? 30,
      budgetConfig: json['budgetConfig'] is Map<String, dynamic>
          ? PersonalizationBudgetConfig.fromJson(
              json['budgetConfig'] as Map<String, dynamic>,
            )
          : const PersonalizationBudgetConfig(),
      assistantBudgetOverrideTokens:
          (json['assistantBudgetOverrideTokens'] as num?)?.toInt(),
    );
  }
}

int _approvalRank(ToolPolicy policy) => switch (policy) {
  ToolPolicy.allow => 0,
  ToolPolicy.ask => 1,
  ToolPolicy.deny => 2,
};

ToolPolicy _stricterApproval(ToolPolicy a, ToolPolicy b) =>
    _approvalRank(a) >= _approvalRank(b) ? a : b;

/// 三级策略解析：全局默认 → 助手覆盖 → 会话临时限制；子级永远不可突破全局隐私边界。
EffectiveContextPolicy resolveEffectiveContextPolicy({
  required GlobalPersonalizationSettings global,
  AssistantContextPolicy? assistantPolicy,
  MemoryScope? legacyAssistantMemoryScope,
  bool assistantConversationPrivacyEnabled = false,
  bool isTemporarySession = false,
  SessionContextPolicy? sessionPolicy,
  bool hasProject = false,
}) {
  final session = sessionPolicy ?? const SessionContextPolicy();
  final assistant =
      assistantPolicy ??
      (legacyAssistantMemoryScope != null
          ? AssistantContextPolicy.fromLegacyScope(legacyAssistantMemoryScope)
          : const AssistantContextPolicy());

  final reasons = <String>[];
  if (isTemporarySession) reasons.add('临时会话已暂停个性化与记忆');
  if (!global.personalizationEnabled) reasons.add('全局已暂停个性化');
  if (assistant.personalizationEnabled == false) reasons.add('当前助手已暂停个性化');
  if (session.personalizationDisabled) reasons.add('当前会话已暂停个性化');

  final personalizationOn =
      !isTemporarySession &&
      global.personalizationEnabled &&
      (assistant.personalizationEnabled ?? true) &&
      !session.personalizationDisabled;

  final userProfileOn =
      personalizationOn && !isTemporarySession && !session.disableUserProfile;
  if (session.disableUserProfile) reasons.add('当前会话已禁用个人资料');
  final userInstructionsOn = personalizationOn && !isTemporarySession;

  if (!global.memoryEnabled) reasons.add('全局已关闭长期记忆');
  if (session.disableMemory) reasons.add('当前会话已禁用记忆');

  final globalRead = (personalizationOn && global.memoryEnabled)
      ? global.memoryReadScope
      : MemoryAccessScope.none;
  final globalWrite = (personalizationOn && global.memoryEnabled)
      ? global.memoryWriteScope
      : MemoryAccessScope.none;

  final assistantRead = assistant.memoryReadScope ?? globalRead;
  final assistantWrite = assistant.memoryWriteScope ?? globalWrite;

  final effectiveRead = (isTemporarySession || session.disableMemory)
      ? MemoryAccessScope.none
      : MemoryAccessScope.restrict(globalRead, assistantRead);
  final effectiveWrite = (isTemporarySession || session.disableMemory)
      ? MemoryAccessScope.none
      : MemoryAccessScope.restrict(globalWrite, assistantWrite);

  if (assistant.memoryReadScope != null &&
      assistant.memoryReadScope!.index < globalRead.index) {
    reasons.add('当前助手收窄了记忆读取范围');
  }
  if (assistant.memoryWriteScope != null &&
      assistant.memoryWriteScope!.index < globalWrite.index) {
    reasons.add('当前助手收窄了记忆写入范围');
  }

  final writeDisabled =
      isTemporarySession ||
      !personalizationOn ||
      session.disableMemory ||
      !global.memoryEnabled ||
      global.memoryWriteDisabled ||
      (assistant.memoryWriteDisabled ?? false) ||
      effectiveWrite == MemoryAccessScope.none;
  if (global.memoryWriteDisabled) reasons.add('全局已禁止记忆写入');
  if (assistant.memoryWriteDisabled == true) reasons.add('当前助手已禁止记忆写入');

  final effectiveApproval = writeDisabled
      ? ToolPolicy.deny
      : _stricterApproval(
          global.memoryWriteApproval,
          assistant.memoryWriteApproval ?? global.memoryWriteApproval,
        );
  if (!writeDisabled && effectiveApproval == ToolPolicy.deny) {
    reasons.add('主会话记忆写入工具已禁止');
  } else if (!writeDisabled &&
      assistant.memoryWriteApproval != null &&
      _approvalRank(assistant.memoryWriteApproval!) >
          _approvalRank(global.memoryWriteApproval)) {
    reasons.add('当前助手收紧了主会话写入审批');
  }

  var effectiveBgMode = writeDisabled
      ? MemoryUpdateMode.explicitOnly
      : global.dreaming.updateMode;
  if (!writeDisabled && assistant.autoConsolidationEnabled == false) {
    effectiveBgMode = MemoryUpdateMode.explicitOnly;
    reasons.add('当前助手已关闭后台自动整理');
  }
  if (!writeDisabled && assistant.backgroundUpdateMode != null) {
    final nextMode = MemoryUpdateMode.stricter(
      effectiveBgMode,
      assistant.backgroundUpdateMode!,
    );
    if (nextMode != effectiveBgMode) {
      reasons.add('当前助手收紧了后台记忆更新方式');
    }
    effectiveBgMode = nextMode;
  }

  final proactiveOn =
      personalizationOn &&
      !isTemporarySession &&
      !session.disableMemory &&
      global.memoryEnabled &&
      global.proactiveInjectionEnabled &&
      (assistant.proactiveInjectionEnabled ?? true) &&
      effectiveRead != MemoryAccessScope.none;

  final autoConsolidationOn =
      !writeDisabled &&
      effectiveWrite != MemoryAccessScope.none &&
      effectiveBgMode != MemoryUpdateMode.explicitOnly;

  final recentOn =
      personalizationOn &&
      !isTemporarySession &&
      !session.disableConversationRecall &&
      global.recall.recentConversationsEnabled &&
      (assistant.recentConversationsEnabled ?? true);

  final crossSearchOn =
      personalizationOn &&
      !isTemporarySession &&
      !session.disableConversationRecall &&
      global.recall.crossConversationSearchEnabled &&
      (assistant.crossConversationSearchEnabled ?? true);

  final projectOn =
      hasProject &&
      global.projectContextEnabled &&
      (assistant.projectContextEnabled ?? true) &&
      !session.disableProjectContext;

  final envOn =
      global.environmentContextEnabled &&
      (assistant.environmentContextEnabled ?? true) &&
      !session.disableEnvironmentContext;

  final uiOn =
      global.uiPerceptionEnabled &&
      (assistant.uiPerceptionEnabled ?? true) &&
      !session.disableUiPerception;

  return EffectiveContextPolicy(
    personalizationEnabled: personalizationOn,
    isTemporarySession: isTemporarySession,
    userProfileEnabled: userProfileOn,
    userInstructionsEnabled: userInstructionsOn,
    memoryReadScope: effectiveRead,
    memoryWriteScope: effectiveWrite,
    memoryWriteDisabled: writeDisabled,
    memoryWriteApproval: effectiveApproval,
    proactiveInjectionEnabled: proactiveOn,
    autoConsolidationEnabled: autoConsolidationOn,
    backgroundUpdateMode: effectiveBgMode,
    legacyProfileCompatOnly: userProfileOn && !effectiveRead.allowsGlobal,
    restrictionReasons: List.unmodifiable(reasons),
    recentConversationsEnabled: recentOn,
    crossConversationSearchEnabled: crossSearchOn,
    conversationPrivacyEnabled: assistantConversationPrivacyEnabled,
    projectContextEnabled: projectOn,
    environmentContextEnabled: envOn,
    uiPerceptionEnabled: uiOn,
    semanticHybridEnabled: global.semanticHybridEnabled,
    recentConversationLimit: global.recall.recentConversationLimit,
    lookbackDays: global.recall.lookbackDays,
    budgetConfig: global.budget,
    assistantBudgetOverrideTokens: assistant.customBudgetTokens,
  );
}
