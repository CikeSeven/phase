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

/// 后台自动整理（Dreaming）的写入策略。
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

/// 用户档案：由用户手动维护，自动整理不得覆盖。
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
    this.recentConversationLimit = 5,
    this.lookbackDays = 30,
  });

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
        (recentConversationLimit ?? this.recentConversationLimit).clamp(1, 20),
    lookbackDays: (lookbackDays ?? this.lookbackDays).clamp(1, 365),
  );

  Map<String, dynamic> toJson() => {
    'recentConversationsEnabled': recentConversationsEnabled,
    'crossConversationSearchEnabled': crossConversationSearchEnabled,
    'recentConversationLimit': recentConversationLimit,
    'lookbackDays': lookbackDays,
  };

  factory ConversationRecallPolicy.fromJson(
    Map<String, dynamic> json,
  ) => ConversationRecallPolicy(
    recentConversationsEnabled:
        json['recentConversationsEnabled'] as bool? ?? true,
    crossConversationSearchEnabled:
        json['crossConversationSearchEnabled'] as bool? ?? true,
    recentConversationLimit:
        ((json['recentConversationLimit'] as num?)?.toInt() ?? 5).clamp(1, 20),
    lookbackDays: ((json['lookbackDays'] as num?)?.toInt() ?? 30).clamp(1, 365),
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
    this.longTermMemoryWeight = 0.40,
    this.recentConversationsWeight = 0.20,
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
    this.enabled = false,
    this.modelSelection,
    this.allowCrossProvider = false,
    this.messageThreshold = 20,
    this.idleMinutes = 10,
    this.dailyCostLimitUsd = 0.50,
    this.dailyTokenLimit = 0,
    this.writePolicy = DreamingWritePolicy.approvalRequired,
  });

  final bool enabled;

  /// 独立配置的整理模型；null 时沿用会话最近使用的同服务商模型。
  final ModelSelection? modelSelection;

  /// 是否允许将对话增量发送至与主会话不同的其他模型服务商；默认关闭。
  final bool allowCrossProvider;
  final int messageThreshold;
  final int idleMinutes;

  /// 每日参考费用上限（美元）；0 表示不设费用上限。
  final double dailyCostLimitUsd;

  /// 每日 Token 上限；0 表示不设 Token 上限。
  final int dailyTokenLimit;
  final DreamingWritePolicy writePolicy;

  DreamingConfig copyWith({
    bool? enabled,
    ModelSelection? modelSelection,
    bool clearModelSelection = false,
    bool? allowCrossProvider,
    int? messageThreshold,
    int? idleMinutes,
    double? dailyCostLimitUsd,
    int? dailyTokenLimit,
    DreamingWritePolicy? writePolicy,
  }) => DreamingConfig(
    enabled: enabled ?? this.enabled,
    modelSelection: clearModelSelection
        ? null
        : (modelSelection ?? this.modelSelection),
    allowCrossProvider: allowCrossProvider ?? this.allowCrossProvider,
    messageThreshold: (messageThreshold ?? this.messageThreshold).clamp(5, 200),
    idleMinutes: (idleMinutes ?? this.idleMinutes).clamp(1, 1440),
    dailyCostLimitUsd: (dailyCostLimitUsd ?? this.dailyCostLimitUsd).clamp(
      0.0,
      1000.0,
    ),
    dailyTokenLimit: (dailyTokenLimit ?? this.dailyTokenLimit).clamp(
      0,
      100000000,
    ),
    writePolicy: writePolicy ?? this.writePolicy,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    if (modelSelection != null) 'modelSelection': modelSelection!.toJson(),
    'allowCrossProvider': allowCrossProvider,
    'messageThreshold': messageThreshold,
    'idleMinutes': idleMinutes,
    'dailyCostLimitUsd': dailyCostLimitUsd,
    'dailyTokenLimit': dailyTokenLimit,
    'writePolicy': writePolicy.name,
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
    return DreamingConfig(
      enabled: json['enabled'] as bool? ?? false,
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
      writePolicy: DreamingWritePolicy.fromName(json['writePolicy'] as String?),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DreamingConfig &&
      other.enabled == enabled &&
      other.modelSelection?.profileId == modelSelection?.profileId &&
      other.modelSelection?.modelId == modelSelection?.modelId &&
      other.modelSelection?.reasoningEffort ==
          modelSelection?.reasoningEffort &&
      other.allowCrossProvider == allowCrossProvider &&
      other.messageThreshold == messageThreshold &&
      other.idleMinutes == idleMinutes &&
      other.dailyCostLimitUsd == dailyCostLimitUsd &&
      other.dailyTokenLimit == dailyTokenLimit &&
      other.writePolicy == writePolicy;

  @override
  int get hashCode => Object.hash(
    enabled,
    modelSelection?.profileId,
    modelSelection?.modelId,
    modelSelection?.reasoningEffort,
    allowCrossProvider,
    messageThreshold,
    idleMinutes,
    dailyCostLimitUsd,
    dailyTokenLimit,
    writePolicy,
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
    this.memoryWriteApproval = ToolPolicy.ask,
    this.proactiveInjectionEnabled = true,
    this.recall = const ConversationRecallPolicy(),
    this.projectContextEnabled = true,
    this.environmentContextEnabled = true,
    this.uiPerceptionEnabled = true,
    this.semanticHybridEnabled = true,
    this.budget = const PersonalizationBudgetConfig(),
    this.dreaming = const DreamingConfig(),
    this.updatedAt,
  });

  /// 个性化总开关；关闭后停止使用个性化来源，不删除任何已有数据。
  final bool personalizationEnabled;
  final UserProfile profile;
  final UserPreferences preferences;

  /// 全局长期记忆总开关。
  final bool memoryEnabled;
  final MemoryAccessScope memoryReadScope;
  final MemoryAccessScope memoryWriteScope;
  final ToolPolicy memoryWriteApproval;
  final bool proactiveInjectionEnabled;
  final ConversationRecallPolicy recall;
  final bool projectContextEnabled;
  final bool environmentContextEnabled;
  final bool uiPerceptionEnabled;
  final bool semanticHybridEnabled;
  final PersonalizationBudgetConfig budget;
  final DreamingConfig dreaming;
  final DateTime? updatedAt;

  GlobalPersonalizationSettings copyWith({
    bool? personalizationEnabled,
    UserProfile? profile,
    UserPreferences? preferences,
    bool? memoryEnabled,
    MemoryAccessScope? memoryReadScope,
    MemoryAccessScope? memoryWriteScope,
    ToolPolicy? memoryWriteApproval,
    bool? proactiveInjectionEnabled,
    ConversationRecallPolicy? recall,
    bool? projectContextEnabled,
    bool? environmentContextEnabled,
    bool? uiPerceptionEnabled,
    bool? semanticHybridEnabled,
    PersonalizationBudgetConfig? budget,
    DreamingConfig? dreaming,
    DateTime? updatedAt,
  }) => GlobalPersonalizationSettings(
    personalizationEnabled:
        personalizationEnabled ?? this.personalizationEnabled,
    profile: profile ?? this.profile,
    preferences: preferences ?? this.preferences,
    memoryEnabled: memoryEnabled ?? this.memoryEnabled,
    memoryReadScope: memoryReadScope ?? this.memoryReadScope,
    memoryWriteScope: memoryWriteScope ?? this.memoryWriteScope,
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
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'personalizationEnabled': personalizationEnabled,
    'profile': profile.toJson(),
    'preferences': preferences.toJson(),
    'memoryEnabled': memoryEnabled,
    'memoryReadScope': memoryReadScope.name,
    'memoryWriteScope': memoryWriteScope.name,
    'memoryWriteApproval': memoryWriteApproval.name,
    'proactiveInjectionEnabled': proactiveInjectionEnabled,
    'recall': recall.toJson(),
    'projectContextEnabled': projectContextEnabled,
    'environmentContextEnabled': environmentContextEnabled,
    'uiPerceptionEnabled': uiPerceptionEnabled,
    'semanticHybridEnabled': semanticHybridEnabled,
    'budget': budget.toJson(),
    'dreaming': dreaming.toJson(),
  };

  factory GlobalPersonalizationSettings.fromJson(
    Map<String, dynamic> json, {
    DateTime? updatedAt,
  }) => GlobalPersonalizationSettings(
    personalizationEnabled: json['personalizationEnabled'] as bool? ?? true,
    profile: json['profile'] is Map<String, dynamic>
        ? UserProfile.fromJson(json['profile'] as Map<String, dynamic>)
        : const UserProfile(),
    preferences: json['preferences'] is Map<String, dynamic>
        ? UserPreferences.fromJson(json['preferences'] as Map<String, dynamic>)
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
    memoryWriteApproval: toolPolicyFromName(
      json['memoryWriteApproval'] as String?,
    ),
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
    updatedAt: updatedAt,
  );
}

/// 助手级上下文与记忆策略覆盖；null 表示继承全局默认，但永远不能突破全局隐私限制。
class AssistantContextPolicy {
  const AssistantContextPolicy({
    this.personalizationEnabled,
    this.memoryReadScope,
    this.memoryWriteScope,
    this.memoryWriteApproval,
    this.proactiveInjectionEnabled,
    this.autoConsolidationEnabled,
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
  final ToolPolicy? memoryWriteApproval;
  final bool? proactiveInjectionEnabled;
  final bool? autoConsolidationEnabled;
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
        proactiveInjectionEnabled: false,
        autoConsolidationEnabled: false,
      );
    }
    return AssistantContextPolicy(
      memoryReadScope: access,
      memoryWriteScope: access,
      memoryWriteApproval: ToolPolicy.ask,
      proactiveInjectionEnabled: true,
    );
  }

  bool get hasAnyOverride =>
      personalizationEnabled != null ||
      memoryReadScope != null ||
      memoryWriteScope != null ||
      memoryWriteApproval != null ||
      proactiveInjectionEnabled != null ||
      autoConsolidationEnabled != null ||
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
    ToolPolicy? memoryWriteApproval,
    bool clearMemoryWriteApproval = false,
    bool? proactiveInjectionEnabled,
    bool clearProactiveInjectionEnabled = false,
    bool? autoConsolidationEnabled,
    bool clearAutoConsolidationEnabled = false,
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
    memoryWriteApproval: clearMemoryWriteApproval
        ? null
        : (memoryWriteApproval ?? this.memoryWriteApproval),
    proactiveInjectionEnabled: clearProactiveInjectionEnabled
        ? null
        : (proactiveInjectionEnabled ?? this.proactiveInjectionEnabled),
    autoConsolidationEnabled: clearAutoConsolidationEnabled
        ? null
        : (autoConsolidationEnabled ?? this.autoConsolidationEnabled),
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
    if (memoryWriteApproval != null)
      'memoryWriteApproval': memoryWriteApproval!.name,
    if (proactiveInjectionEnabled != null)
      'proactiveInjectionEnabled': proactiveInjectionEnabled,
    if (autoConsolidationEnabled != null)
      'autoConsolidationEnabled': autoConsolidationEnabled,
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
        memoryWriteApproval: json['memoryWriteApproval'] is String
            ? toolPolicyFromName(json['memoryWriteApproval'] as String)
            : null,
        proactiveInjectionEnabled: json['proactiveInjectionEnabled'] as bool?,
        autoConsolidationEnabled: json['autoConsolidationEnabled'] as bool?,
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
      other.memoryWriteApproval == memoryWriteApproval &&
      other.proactiveInjectionEnabled == proactiveInjectionEnabled &&
      other.autoConsolidationEnabled == autoConsolidationEnabled &&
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
    memoryWriteApproval,
    proactiveInjectionEnabled,
    autoConsolidationEnabled,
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
    required this.projectContextEnabled,
    required this.environmentContextEnabled,
    required this.uiPerceptionEnabled,
    required this.semanticHybridEnabled,
    required this.recentConversationLimit,
    required this.lookbackDays,
    required this.budgetConfig,
    this.assistantBudgetOverrideTokens,
  });

  final bool personalizationEnabled;
  final bool isTemporarySession;
  final bool userProfileEnabled;
  final bool userInstructionsEnabled;
  final MemoryAccessScope memoryReadScope;
  final MemoryAccessScope memoryWriteScope;
  final ToolPolicy memoryWriteApproval;
  final bool proactiveInjectionEnabled;
  final bool autoConsolidationEnabled;
  final bool recentConversationsEnabled;
  final bool crossConversationSearchEnabled;
  final bool projectContextEnabled;
  final bool environmentContextEnabled;
  final bool uiPerceptionEnabled;
  final bool semanticHybridEnabled;
  final int recentConversationLimit;
  final int lookbackDays;
  final PersonalizationBudgetConfig budgetConfig;
  final int? assistantBudgetOverrideTokens;

  bool get canReadMemory => memoryReadScope != MemoryAccessScope.none;
  bool get canWriteMemory =>
      memoryWriteScope != MemoryAccessScope.none &&
      memoryWriteApproval != ToolPolicy.deny;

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
    if (_approvalRank(memoryWriteApproval) >
        _approvalRank(previous.memoryWriteApproval)) {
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
    if (previous.projectContextEnabled && !projectContextEnabled) return true;
    if (previous.environmentContextEnabled && !environmentContextEnabled) {
      return true;
    }
    if (previous.uiPerceptionEnabled && !uiPerceptionEnabled) return true;
    return false;
  }

  /// 权限单调交集：用于运行中途取冻结快照与实时策略的更严格边界。
  EffectiveContextPolicy intersect(
    EffectiveContextPolicy live,
  ) => EffectiveContextPolicy(
    personalizationEnabled:
        personalizationEnabled && live.personalizationEnabled,
    isTemporarySession: isTemporarySession || live.isTemporarySession,
    userProfileEnabled: userProfileEnabled && live.userProfileEnabled,
    userInstructionsEnabled:
        userInstructionsEnabled && live.userInstructionsEnabled,
    memoryReadScope: MemoryAccessScope.restrict(
      memoryReadScope,
      live.memoryReadScope,
    ),
    memoryWriteScope: MemoryAccessScope.restrict(
      memoryWriteScope,
      live.memoryWriteScope,
    ),
    memoryWriteApproval: _stricterApproval(
      memoryWriteApproval,
      live.memoryWriteApproval,
    ),
    proactiveInjectionEnabled:
        proactiveInjectionEnabled && live.proactiveInjectionEnabled,
    autoConsolidationEnabled:
        autoConsolidationEnabled && live.autoConsolidationEnabled,
    recentConversationsEnabled:
        recentConversationsEnabled && live.recentConversationsEnabled,
    crossConversationSearchEnabled:
        crossConversationSearchEnabled && live.crossConversationSearchEnabled,
    projectContextEnabled: projectContextEnabled && live.projectContextEnabled,
    environmentContextEnabled:
        environmentContextEnabled && live.environmentContextEnabled,
    uiPerceptionEnabled: uiPerceptionEnabled && live.uiPerceptionEnabled,
    semanticHybridEnabled: semanticHybridEnabled && live.semanticHybridEnabled,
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
    'memoryWriteApproval': memoryWriteApproval.name,
    'proactiveInjectionEnabled': proactiveInjectionEnabled,
    'autoConsolidationEnabled': autoConsolidationEnabled,
    'recentConversationsEnabled': recentConversationsEnabled,
    'crossConversationSearchEnabled': crossConversationSearchEnabled,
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

  factory EffectiveContextPolicy.fromJson(
    Map<String, dynamic> json,
  ) => EffectiveContextPolicy(
    personalizationEnabled: json['personalizationEnabled'] as bool? ?? false,
    isTemporarySession: json['isTemporarySession'] as bool? ?? false,
    userProfileEnabled: json['userProfileEnabled'] as bool? ?? false,
    userInstructionsEnabled: json['userInstructionsEnabled'] as bool? ?? false,
    memoryReadScope: MemoryAccessScope.fromName(
      json['memoryReadScope'] as String?,
    ),
    memoryWriteScope: MemoryAccessScope.fromName(
      json['memoryWriteScope'] as String?,
    ),
    memoryWriteApproval: toolPolicyFromName(
      json['memoryWriteApproval'] as String?,
    ),
    proactiveInjectionEnabled:
        json['proactiveInjectionEnabled'] as bool? ?? false,
    autoConsolidationEnabled:
        json['autoConsolidationEnabled'] as bool? ?? false,
    recentConversationsEnabled:
        json['recentConversationsEnabled'] as bool? ?? false,
    crossConversationSearchEnabled:
        json['crossConversationSearchEnabled'] as bool? ?? false,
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

  final personalizationOn =
      !isTemporarySession &&
      global.personalizationEnabled &&
      (assistant.personalizationEnabled ?? true) &&
      !session.personalizationDisabled;

  final userProfileOn =
      personalizationOn && !isTemporarySession && !session.disableUserProfile;
  final userInstructionsOn = personalizationOn && !isTemporarySession;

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

  final effectiveApproval =
      (isTemporarySession || !personalizationOn || session.disableMemory)
      ? ToolPolicy.deny
      : _stricterApproval(
          global.memoryWriteApproval,
          assistant.memoryWriteApproval ?? global.memoryWriteApproval,
        );

  final proactiveOn =
      personalizationOn &&
      !isTemporarySession &&
      !session.disableMemory &&
      global.memoryEnabled &&
      global.proactiveInjectionEnabled &&
      (assistant.proactiveInjectionEnabled ?? true) &&
      effectiveRead != MemoryAccessScope.none;

  final autoConsolidationOn =
      personalizationOn &&
      !isTemporarySession &&
      !session.disableMemory &&
      global.memoryEnabled &&
      global.dreaming.enabled &&
      (assistant.autoConsolidationEnabled ?? true) &&
      effectiveWrite != MemoryAccessScope.none &&
      effectiveApproval != ToolPolicy.deny;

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
    memoryWriteApproval: effectiveApproval,
    proactiveInjectionEnabled: proactiveOn,
    autoConsolidationEnabled: autoConsolidationOn,
    recentConversationsEnabled: recentOn,
    crossConversationSearchEnabled: crossSearchOn,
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
