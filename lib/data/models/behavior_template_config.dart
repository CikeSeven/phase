import 'dart:convert';

import 'conversation_mode.dart';

/// 单个行为模板槽位的定制方式。
enum BehaviorTemplateMode {
  /// 继承当前内置模板，自动跟随内置版本升级。
  inherit,

  /// 在内置模板之后补充自定义规则。
  append,

  /// 完全替换该槽位的行为文案（宿主规则、工具协议与实时权限仍由宿主强执）。
  replace,
}

BehaviorTemplateMode behaviorTemplateModeFromName(String? name) =>
    switch (name) {
      'append' => BehaviorTemplateMode.append,
      'replace' => BehaviorTemplateMode.replace,
      _ => BehaviorTemplateMode.inherit,
    };

/// 行为模板三个独立槽位：共享对话规范、Chat 专属行为、Agent 专属行为。
enum BehaviorTemplateSlotKind { shared, chat, agent }

extension BehaviorTemplateSlotKindMeta on BehaviorTemplateSlotKind {
  String get label => switch (this) {
    BehaviorTemplateSlotKind.shared => '共享对话规范',
    BehaviorTemplateSlotKind.chat => 'Chat 专属行为',
    BehaviorTemplateSlotKind.agent => 'Agent 专属行为',
  };

  String get subtitle => switch (this) {
    BehaviorTemplateSlotKind.shared => 'Chat 与 Agent 共用的衔接、语气与判断原则',
    BehaviorTemplateSlotKind.chat => '仅在 Chat 模式生效的自然交流与交付差异规则',
    BehaviorTemplateSlotKind.agent => '仅在 Agent 模式生效的规划、推进与验证规则',
  };

  static BehaviorTemplateSlotKind forConversationMode(ConversationMode mode) =>
      switch (mode) {
        ConversationMode.chat => BehaviorTemplateSlotKind.chat,
        ConversationMode.agent => BehaviorTemplateSlotKind.agent,
      };
}

/// 单个模板槽位的持久化配置。
class BehaviorTemplateSlot {
  const BehaviorTemplateSlot({
    this.mode = BehaviorTemplateMode.inherit,
    this.customText = '',
    this.baseBuiltinVersion,
    this.updatedAt,
  });

  static const inherited = BehaviorTemplateSlot();

  final BehaviorTemplateMode mode;
  final String customText;

  /// 创建自定义副本时的内置模板版本号（如 `v0.5`），用于内置升级时提示而不覆盖用户修改。
  final String? baseBuiltinVersion;
  final DateTime? updatedAt;

  bool get isCustomized => mode != BehaviorTemplateMode.inherit;

  BehaviorTemplateSlot copyWith({
    BehaviorTemplateMode? mode,
    String? customText,
    String? baseBuiltinVersion,
    bool clearBaseBuiltinVersion = false,
    DateTime? updatedAt,
    bool clearUpdatedAt = false,
  }) {
    return BehaviorTemplateSlot(
      mode: mode ?? this.mode,
      customText: customText ?? this.customText,
      baseBuiltinVersion: clearBaseBuiltinVersion
          ? null
          : (baseBuiltinVersion ?? this.baseBuiltinVersion),
      updatedAt: clearUpdatedAt ? null : (updatedAt ?? this.updatedAt),
    );
  }

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'customText': customText,
    if (baseBuiltinVersion != null) 'baseBuiltinVersion': baseBuiltinVersion,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };

  factory BehaviorTemplateSlot.fromJson(Object? raw) {
    if (raw is! Map) return BehaviorTemplateSlot.inherited;
    final map = Map<String, Object?>.from(raw);
    final updatedRaw = map['updatedAt'];
    return BehaviorTemplateSlot(
      mode: behaviorTemplateModeFromName(map['mode'] as String?),
      customText: (map['customText'] as String?) ?? '',
      baseBuiltinVersion: map['baseBuiltinVersion'] as String?,
      updatedAt: updatedRaw is String ? DateTime.tryParse(updatedRaw) : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BehaviorTemplateSlot &&
      other.mode == mode &&
      other.customText == customText &&
      other.baseBuiltinVersion == baseBuiltinVersion &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode =>
      Object.hash(mode, customText, baseBuiltinVersion, updatedAt);
}

/// 助手级三槽位行为模板配置。
///
/// 仅当用户显式在高级设置中定制模板时才覆盖对应槽位；编辑助手人格或 `systemPrompt`
/// 不会隐式修改此配置。
class AssistantBehaviorTemplateConfig {
  const AssistantBehaviorTemplateConfig({
    this.shared = BehaviorTemplateSlot.inherited,
    this.chat = BehaviorTemplateSlot.inherited,
    this.agent = BehaviorTemplateSlot.inherited,
  });

  static const inherited = AssistantBehaviorTemplateConfig();

  final BehaviorTemplateSlot shared;
  final BehaviorTemplateSlot chat;
  final BehaviorTemplateSlot agent;

  bool get hasAnyCustomization =>
      shared.isCustomized || chat.isCustomized || agent.isCustomized;

  BehaviorTemplateSlot slotFor(BehaviorTemplateSlotKind kind) => switch (kind) {
    BehaviorTemplateSlotKind.shared => shared,
    BehaviorTemplateSlotKind.chat => chat,
    BehaviorTemplateSlotKind.agent => agent,
  };

  AssistantBehaviorTemplateConfig withSlot(
    BehaviorTemplateSlotKind kind,
    BehaviorTemplateSlot slot,
  ) => switch (kind) {
    BehaviorTemplateSlotKind.shared => AssistantBehaviorTemplateConfig(
      shared: slot,
      chat: chat,
      agent: agent,
    ),
    BehaviorTemplateSlotKind.chat => AssistantBehaviorTemplateConfig(
      shared: shared,
      chat: slot,
      agent: agent,
    ),
    BehaviorTemplateSlotKind.agent => AssistantBehaviorTemplateConfig(
      shared: shared,
      chat: chat,
      agent: slot,
    ),
  };

  /// 仅恢复指定槽位为继承默认，保留其余槽位。
  AssistantBehaviorTemplateConfig resetSlot(BehaviorTemplateSlotKind kind) =>
      withSlot(kind, BehaviorTemplateSlot.inherited);

  Map<String, Object?> toJson() => {
    'shared': shared.toJson(),
    'chat': chat.toJson(),
    'agent': agent.toJson(),
  };

  factory AssistantBehaviorTemplateConfig.fromJson(Object? raw) {
    if (raw is! Map) return AssistantBehaviorTemplateConfig.inherited;
    final map = Map<String, Object?>.from(raw);
    return AssistantBehaviorTemplateConfig(
      shared: BehaviorTemplateSlot.fromJson(map['shared']),
      chat: BehaviorTemplateSlot.fromJson(map['chat']),
      agent: BehaviorTemplateSlot.fromJson(map['agent']),
    );
  }

  static String? encodeNullable(AssistantBehaviorTemplateConfig? config) {
    if (config == null || !config.hasAnyCustomization) return null;
    return jsonEncode(config.toJson());
  }

  static AssistantBehaviorTemplateConfig? decodeNullable(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      final config = AssistantBehaviorTemplateConfig.fromJson(decoded);
      return config.hasAnyCustomization ? config : null;
    } on FormatException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AssistantBehaviorTemplateConfig &&
      other.shared == shared &&
      other.chat == chat &&
      other.agent == agent;

  @override
  int get hashCode => Object.hash(shared, chat, agent);
}
