import 'dart:convert';

import 'behavior_template_config.dart';
import 'memory_entry.dart';
import 'model_selection.dart';
import 'personalization.dart';

/// 一个助手：身份、人格、系统提示词、默认模型、扩展与记忆/上下文策略覆盖。
///
/// 删除助手不删除已有会话，会话之后可以重新选择助手；
/// 切换底层模型不丢失助手身份与人格。
class Assistant {
  const Assistant({
    required this.id,
    required this.name,
    required this.systemPrompt,
    this.avatar,
    this.bio = '',
    this.identity = '',
    this.persona = '',
    this.styleOverride,
    this.defaultModelSelection,
    this.mcpServerIds = const {},
    this.skillIds = const {},
    this.memoryScope = MemoryScope.disabled,
    this.contextPolicy,
    this.generativeUiEnabled = true,
    this.behaviorTemplateConfig,
    this.writingBlockEnabled = true,
    this.conversationPrivacyEnabled = false,
    required this.createdAt,
  });

  final String id;
  final String name;

  /// 可选头像标识（巧月色板/单字或本地路径）。
  final String? avatar;

  /// 助手简介（列表与选择底板展示，不强行拼入系统提示词）。
  final String bio;

  /// 助手身份描述（与模型实际身份分离，切换模型保持连续）。
  final String identity;

  /// 助手人格特征与角色边界。
  final String persona;

  /// 可选交流风格覆盖；null 表示继承全局交流风格。
  final String? styleOverride;

  /// 高级自定义系统提示词入口。
  final String systemPrompt;
  final ModelSelection? defaultModelSelection;
  final Set<String> mcpServerIds;
  final Set<String> skillIds;

  /// 兼容旧版单枚举记忆范围；与 [contextPolicy] 保持同步。
  final MemoryScope memoryScope;

  /// 助手级精细记忆与上下文策略覆盖；null 表示按 [memoryScope] 兼容映射并继承其余全局项。
  final AssistantContextPolicy? contextPolicy;
  final bool generativeUiEnabled;

  /// 助手级三槽位行为模板配置；null 表示全部继承内置默认版本。
  final AssistantBehaviorTemplateConfig? behaviorTemplateConfig;

  /// 助手级原生可编辑文案块开关；默认开启，Chat / Agent 均支持。
  final bool writingBlockEnabled;

  /// 助手级独立对话隐私开关；开启后仅读写该助手会话，不与其他助手或未绑定助手会话互通。
  final bool conversationPrivacyEnabled;
  final DateTime createdAt;

  /// 解析当前助手的策略覆盖（兼容老数据仅设置 [memoryScope] 的场景）。
  AssistantContextPolicy get resolvedContextPolicy =>
      contextPolicy ?? AssistantContextPolicy.fromLegacyScope(memoryScope);

  Assistant copyWith({
    String? name,
    String? avatar,
    bool clearAvatar = false,
    String? bio,
    String? identity,
    String? persona,
    String? styleOverride,
    bool clearStyleOverride = false,
    String? systemPrompt,
    ModelSelection? defaultModelSelection,
    bool clearDefaultModel = false,
    Set<String>? mcpServerIds,
    Set<String>? skillIds,
    MemoryScope? memoryScope,
    AssistantContextPolicy? contextPolicy,
    bool clearContextPolicy = false,
    bool? generativeUiEnabled,
    AssistantBehaviorTemplateConfig? behaviorTemplateConfig,
    bool clearBehaviorTemplateConfig = false,
    bool? writingBlockEnabled,
    bool? conversationPrivacyEnabled,
  }) {
    final nextScope =
        memoryScope ??
        (contextPolicy?.memoryReadScope != null
            ? contextPolicy!.memoryReadScope!.toLegacy()
            : this.memoryScope);
    final AssistantContextPolicy? nextPolicy;
    if (clearContextPolicy) {
      nextPolicy = null;
    } else if (contextPolicy != null) {
      nextPolicy = contextPolicy;
    } else if (memoryScope != null && this.contextPolicy != null) {
      final access = MemoryAccessScope.fromLegacy(memoryScope);
      nextPolicy = this.contextPolicy!.copyWith(
        memoryReadScope: access,
        memoryWriteScope: access,
        proactiveInjectionEnabled: memoryScope != MemoryScope.disabled,
      );
    } else {
      nextPolicy = this.contextPolicy;
    }
    return Assistant(
      id: id,
      name: name ?? this.name,
      avatar: clearAvatar ? null : (avatar ?? this.avatar),
      bio: bio ?? this.bio,
      identity: identity ?? this.identity,
      persona: persona ?? this.persona,
      styleOverride: clearStyleOverride
          ? null
          : (styleOverride ?? this.styleOverride),
      systemPrompt: systemPrompt ?? this.systemPrompt,
      defaultModelSelection: clearDefaultModel
          ? null
          : (defaultModelSelection ?? this.defaultModelSelection),
      mcpServerIds: mcpServerIds ?? this.mcpServerIds,
      skillIds: skillIds ?? this.skillIds,
      memoryScope: nextScope,
      contextPolicy: nextPolicy,
      generativeUiEnabled: generativeUiEnabled ?? this.generativeUiEnabled,
      behaviorTemplateConfig: clearBehaviorTemplateConfig
          ? null
          : (behaviorTemplateConfig ?? this.behaviorTemplateConfig),
      writingBlockEnabled: writingBlockEnabled ?? this.writingBlockEnabled,
      conversationPrivacyEnabled:
          conversationPrivacyEnabled ?? this.conversationPrivacyEnabled,
      createdAt: createdAt,
    );
  }
}

/// 内置助手使用固定身份，改名后仍不可删除。
const defaultAssistantId = 'assistant-default';

/// 初始助手：首次创建数据库时写入，未配置模型时由界面引导去配置。
const defaultAssistantName = '相月';

String encodeModelSelection(ModelSelection? selection) =>
    selection == null ? '' : jsonEncode(selection.toJson());

ModelSelection? decodeModelSelection(String? json) {
  if (json == null || json.isEmpty) return null;
  try {
    final decoded = jsonDecode(json);
    if (decoded is! Map<String, dynamic>) return null;
    return ModelSelection.fromJson(decoded);
  } on FormatException {
    return null;
  }
}
