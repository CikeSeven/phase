import '../../../data/models/assistant.dart';
import '../../../data/models/behavior_template_config.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/personalization.dart';
import 'builtin_behavior_templates.dart';
import 'context_builder.dart';

/// 提示词装配模块的来源类别（供预览与上下文调试展示，不含凭据或真实记忆正文）。
enum PromptModuleSource {
  builtinTemplate,
  customTemplateAppend,
  customTemplateReplace,
  assistantIdentity,
  assistantSystemPrompt,
  userCustomInstructions,
  userStylePreference,
}

extension PromptModuleSourceLabel on PromptModuleSource {
  String get label => switch (this) {
    PromptModuleSource.builtinTemplate => '内置模板',
    PromptModuleSource.customTemplateAppend => '内置 + 助手补充',
    PromptModuleSource.customTemplateReplace => '助手自定义替换',
    PromptModuleSource.assistantIdentity => '助手身份与人格',
    PromptModuleSource.assistantSystemPrompt => '助手系统提示词',
    PromptModuleSource.userCustomInstructions => '用户全局指令',
    PromptModuleSource.userStylePreference => '用户交流风格',
  };
}

/// 提示词装配模块的生效状态。
enum PromptModuleStatus {
  active,
  overridden,
  inactiveMode,
  strippedByPrivacy,
  empty,
}

extension PromptModuleStatusLabel on PromptModuleStatus {
  String get label => switch (this) {
    PromptModuleStatus.active => '生效中',
    PromptModuleStatus.overridden => '已被覆盖',
    PromptModuleStatus.inactiveMode => '仅另一模式生效',
    PromptModuleStatus.strippedByPrivacy => '临时/隐私已剥离',
    PromptModuleStatus.empty => '未配置',
  };
}

/// 单个提示词装配模块的可观测元数据。
class PromptModuleTrace {
  const PromptModuleTrace({
    required this.id,
    required this.label,
    required this.source,
    required this.status,
    required this.estimatedTokens,
    this.templateVersion,
    this.baseBuiltinVersion,
    this.detail,
  });

  final String id;
  final String label;
  final PromptModuleSource source;
  final PromptModuleStatus status;
  final int estimatedTokens;
  final String? templateVersion;
  final String? baseBuiltinVersion;
  final String? detail;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'source': source.name,
    'status': status.name,
    'estimatedTokens': estimatedTokens,
    if (templateVersion != null) 'templateVersion': templateVersion,
    if (baseBuiltinVersion != null) 'baseBuiltinVersion': baseBuiltinVersion,
    if (detail != null && detail!.isNotEmpty) 'detail': detail,
  };

  factory PromptModuleTrace.fromJson(Map<String, Object?> json) =>
      PromptModuleTrace(
        id: (json['id'] as String?) ?? '',
        label: (json['label'] as String?) ?? '',
        source: PromptModuleSource.values.firstWhere(
          (v) => v.name == json['source'],
          orElse: () => PromptModuleSource.builtinTemplate,
        ),
        status: PromptModuleStatus.values.firstWhere(
          (v) => v.name == json['status'],
          orElse: () => PromptModuleStatus.active,
        ),
        estimatedTokens: (json['estimatedTokens'] as num?)?.toInt() ?? 0,
        templateVersion: json['templateVersion'] as String?,
        baseBuiltinVersion: json['baseBuiltinVersion'] as String?,
        detail: json['detail'] as String?,
      );
}

/// 统一提示词装配结果：稳定系统提示词正文 + 结构化模块来源与分项 Token 估算。
class AssembledSystemPrompt {
  const AssembledSystemPrompt({
    required this.text,
    required this.mode,
    required this.builtinVersion,
    required this.traces,
    required this.behaviorPromptTokens,
    required this.assistantPersonaTokens,
    required this.userInstructionsTokens,
  });

  final String text;
  final ConversationMode mode;
  final String builtinVersion;
  final List<PromptModuleTrace> traces;
  final int behaviorPromptTokens;
  final int assistantPersonaTokens;
  final int userInstructionsTokens;

  Map<String, Object?> toMetadataJson() => {
    'mode': mode.name,
    'builtinVersion': builtinVersion,
    'behaviorPromptTokens': behaviorPromptTokens,
    'assistantPersonaTokens': assistantPersonaTokens,
    'userInstructionsTokens': userInstructionsTokens,
    'modules': [for (final trace in traces) trace.toJson()],
  };
}

/// 无损合并旧版 `identity` 与 `persona`（先 `identity` 后 `persona`，两者相同只保留一份）。
String mergeAssistantIdentityAndPersona(String identity, String persona) {
  final idText = identity.trim();
  final personaText = persona.trim();
  if (idText.isEmpty) return personaText;
  if (personaText.isEmpty) return idText;
  if (idText == personaText) return idText;
  return '$idText\n\n$personaText';
}

/// 统一稳定提示词装配器（实际发送、助手预览与上下文调试唯一事实来源）。
///
/// 冲突仲裁与装配顺序：
/// 1. 共享对话规范（内置 / 补充 / 替换，只注入一次）；
/// 2. 当前模式差异文案（仅加载 Chat 或 Agent 其一，不重复共享段）；
/// 3. 助手身份、人格与风格覆盖（有名称即注入身份段；`avatar` 与 `bio` 仅展示不入词；
///    结构化 `AssistantStyleOverride` 仅覆盖指定维度，未指定维度继续继承全局；
///    旧版自由文本原样保留并屏蔽全局风格偏好，但绝不屏蔽已授权的全局自定义指令）；
/// 4. 助手高级自定义系统提示词（原文独立追加，不隐式替换 1–3）；
/// 5. 用户全局自定义指令（受 `policy.userInstructionsEnabled` 独立控制）；
/// 6. 用户交流风格偏好（受 `policy.userInstructionsEnabled` 控制，并按助手分项覆盖裁去已覆盖维度）。
///
/// 宿主权限、审批与数据隔离由代码强制执行，绝不可被可编辑模板替换。
abstract final class PromptAssembler {
  static const _stylePrecedencePrinciple = '默认风格仅作常规参考；用户本轮明确指定的语言、格式与读者优先。';

  static AssembledSystemPrompt assemble({
    required ConversationMode conversationMode,
    required Assistant? assistant,
    required GlobalPersonalizationSettings globalSettings,
    required EffectiveContextPolicy policy,
    String fallbackSystemPrompt = '',
  }) {
    final sections = <String>[];
    final traces = <PromptModuleTrace>[];
    final templateConfig =
        assistant?.behaviorTemplateConfig ??
        AssistantBehaviorTemplateConfig.inherited;

    var behaviorTokens = 0;
    var assistantTokens = 0;
    var userTokens = 0;

    // 1. 共享对话规范
    final sharedResolved = _resolveSlot(
      kind: BehaviorTemplateSlotKind.shared,
      slot: templateConfig.shared,
      active: true,
    );
    if (sharedResolved.text.isNotEmpty) {
      sections.add(sharedResolved.text);
      behaviorTokens += sharedResolved.trace.estimatedTokens;
    }
    traces.add(sharedResolved.trace);

    // 2. 当前模式行为文案（仅注入当前模式，另一模式仅在 traces 标注状态供预览）
    final activeModeKind = BehaviorTemplateSlotKindMeta.forConversationMode(
      conversationMode,
    );
    for (final kind in const [
      BehaviorTemplateSlotKind.chat,
      BehaviorTemplateSlotKind.agent,
    ]) {
      final isActive = kind == activeModeKind;
      final resolved = _resolveSlot(
        kind: kind,
        slot: templateConfig.slotFor(kind),
        active: isActive,
      );
      if (isActive && resolved.text.isNotEmpty) {
        sections.add(resolved.text);
        behaviorTokens += resolved.trace.estimatedTokens;
      }
      traces.add(resolved.trace);
    }

    // 3. 助手身份、人格与风格覆盖（名称始终进入身份段；avatar 与 bio 仅展示不拼入）
    final assistantName = assistant?.name.trim() ?? '';
    final mergedPersona = assistant == null
        ? ''
        : mergeAssistantIdentityAndPersona(
            assistant.identity,
            assistant.persona,
          );
    final parsedStyle = AssistantStyleOverride.parse(assistant?.styleOverride);
    final assistantStyleSummary = parsedStyle.assistantSummary().trim();
    if (assistantName.isNotEmpty ||
        mergedPersona.isNotEmpty ||
        assistantStyleSummary.isNotEmpty) {
      final lines = <String>[
        '[助手身份与人格]',
        if (assistantName.isNotEmpty) '你的名字是「$assistantName」。',
        if (mergedPersona.isNotEmpty) mergedPersona,
        if (assistantStyleSummary.isNotEmpty) ...[
          '助手交流风格：$assistantStyleSummary',
          _stylePrecedencePrinciple,
        ],
      ];
      final block = lines.join('\n');
      final tokens = ContextBudget.estimateText(block);
      sections.add(block);
      assistantTokens += tokens;
      final detail = parsedStyle.isLegacyFreeTextOnly
          ? '已使用旧版自由文本覆盖交流风格'
          : parsedStyle.hasStructuredOverride
          ? '已分项覆盖交流风格'
          : (mergedPersona.isEmpty ? '仅含助手名称' : null);
      traces.add(
        PromptModuleTrace(
          id: 'assistant_identity',
          label: '助手身份与人格',
          source: PromptModuleSource.assistantIdentity,
          status: PromptModuleStatus.active,
          estimatedTokens: tokens,
          detail: detail,
        ),
      );
    } else {
      traces.add(
        const PromptModuleTrace(
          id: 'assistant_identity',
          label: '助手身份与人格',
          source: PromptModuleSource.assistantIdentity,
          status: PromptModuleStatus.empty,
          estimatedTokens: 0,
        ),
      );
    }

    // 4. 助手高级自定义系统提示词（原文独立追加，不隐式替换行为模板）
    final customSystem = (assistant?.systemPrompt ?? fallbackSystemPrompt)
        .trim();
    if (customSystem.isNotEmpty) {
      final tokens = ContextBudget.estimateText(customSystem);
      sections.add(customSystem);
      assistantTokens += tokens;
      traces.add(
        PromptModuleTrace(
          id: 'assistant_system_prompt',
          label: '助手自定义提示词',
          source: PromptModuleSource.assistantSystemPrompt,
          status: PromptModuleStatus.active,
          estimatedTokens: tokens,
        ),
      );
    } else {
      traces.add(
        const PromptModuleTrace(
          id: 'assistant_system_prompt',
          label: '助手自定义提示词',
          source: PromptModuleSource.assistantSystemPrompt,
          status: PromptModuleStatus.empty,
          estimatedTokens: 0,
        ),
      );
    }

    // 5. 用户全局显式指令（独立受隐私/临时会话门控，不受助手风格覆盖影响）
    final customInstructions = globalSettings.preferences.customInstructions
        .trim();
    if (customInstructions.isNotEmpty) {
      if (policy.userInstructionsEnabled) {
        final block = '[用户自定义指令]\n$customInstructions';
        final tokens = ContextBudget.estimateText(block);
        sections.add(block);
        userTokens += tokens;
        traces.add(
          PromptModuleTrace(
            id: 'user_custom_instructions',
            label: '用户全局指令',
            source: PromptModuleSource.userCustomInstructions,
            status: PromptModuleStatus.active,
            estimatedTokens: tokens,
          ),
        );
      } else {
        traces.add(
          PromptModuleTrace(
            id: 'user_custom_instructions',
            label: '用户全局指令',
            source: PromptModuleSource.userCustomInstructions,
            status: PromptModuleStatus.strippedByPrivacy,
            estimatedTokens: 0,
            detail: policy.isTemporarySession ? '临时会话已隔离' : '已停用个性化',
          ),
        );
      }
    }

    // 6. 用户交流风格偏好（结构化覆盖仅屏蔽助手指定维度，未覆盖维度继续继承）
    final hasGlobalStyle = globalSettings.preferences.hasStylePreference;
    final fullGlobalStyle = hasGlobalStyle
        ? globalSettings.preferences.styleSummary().trim()
        : '';
    if (fullGlobalStyle.isNotEmpty) {
      if (!policy.userInstructionsEnabled) {
        traces.add(
          PromptModuleTrace(
            id: 'user_style_preference',
            label: '用户交流风格偏好',
            source: PromptModuleSource.userStylePreference,
            status: PromptModuleStatus.strippedByPrivacy,
            estimatedTokens: 0,
            detail: policy.isTemporarySession ? '临时会话已隔离' : '已停用个性化',
          ),
        );
      } else if (parsedStyle.isLegacyFreeTextOnly) {
        traces.add(
          const PromptModuleTrace(
            id: 'user_style_preference',
            label: '用户交流风格偏好',
            source: PromptModuleSource.userStylePreference,
            status: PromptModuleStatus.overridden,
            estimatedTokens: 0,
            detail: '已被助手自由文本交流风格覆盖',
          ),
        );
      } else {
        final remainingStyle = parsedStyle
            .remainingGlobalStyleSummary(globalSettings.preferences)
            .trim();
        if (remainingStyle.isEmpty) {
          traces.add(
            const PromptModuleTrace(
              id: 'user_style_preference',
              label: '用户交流风格偏好',
              source: PromptModuleSource.userStylePreference,
              status: PromptModuleStatus.overridden,
              estimatedTokens: 0,
              detail: '已全部由助手分项风格覆盖',
            ),
          );
        } else {
          final block = assistantStyleSummary.isEmpty
              ? '[用户交流风格偏好]\n$remainingStyle\n$_stylePrecedencePrinciple'
              : '[用户交流风格偏好]\n$remainingStyle';
          final tokens = ContextBudget.estimateText(block);
          sections.add(block);
          userTokens += tokens;
          traces.add(
            PromptModuleTrace(
              id: 'user_style_preference',
              label: '用户交流风格偏好',
              source: PromptModuleSource.userStylePreference,
              status: PromptModuleStatus.active,
              estimatedTokens: tokens,
              detail: parsedStyle.hasStructuredOverride ? '继承助手未覆盖维度' : null,
            ),
          );
        }
      }
    }

    return AssembledSystemPrompt(
      text: sections.join('\n\n'),
      mode: conversationMode,
      builtinVersion: BuiltinBehaviorTemplates.currentVersion,
      traces: List.unmodifiable(traces),
      behaviorPromptTokens: behaviorTokens,
      assistantPersonaTokens: assistantTokens,
      userInstructionsTokens: userTokens,
    );
  }

  static ({String text, PromptModuleTrace trace}) _resolveSlot({
    required BehaviorTemplateSlotKind kind,
    required BehaviorTemplateSlot slot,
    required bool active,
  }) {
    final builtin = BuiltinBehaviorTemplates.textForSlot(kind);
    final custom = slot.customText.trim();
    final (
      String text,
      PromptModuleSource source,
      String detail,
    ) = switch (slot.mode) {
      BehaviorTemplateMode.inherit => (
        builtin,
        PromptModuleSource.builtinTemplate,
        '内置 ${BuiltinBehaviorTemplates.currentVersion}',
      ),
      BehaviorTemplateMode.append => (
        custom.isEmpty ? builtin : '$builtin\n\n$custom',
        custom.isEmpty
            ? PromptModuleSource.builtinTemplate
            : PromptModuleSource.customTemplateAppend,
        custom.isEmpty
            ? '内置 ${BuiltinBehaviorTemplates.currentVersion}'
            : _customVersionDetail('内置后补充', slot.baseBuiltinVersion),
      ),
      BehaviorTemplateMode.replace => (
        custom.isEmpty ? builtin : custom,
        custom.isEmpty
            ? PromptModuleSource.builtinTemplate
            : PromptModuleSource.customTemplateReplace,
        custom.isEmpty
            ? '自定义内容为空，回退内置 ${BuiltinBehaviorTemplates.currentVersion}'
            : _customVersionDetail('完全替换行为文案', slot.baseBuiltinVersion),
      ),
    };
    return (
      text: active ? text : '',
      trace: PromptModuleTrace(
        id: 'behavior_${kind.name}',
        label: kind.label,
        source: source,
        status: active
            ? PromptModuleStatus.active
            : PromptModuleStatus.inactiveMode,
        estimatedTokens: active ? ContextBudget.estimateText(text) : 0,
        templateVersion: BuiltinBehaviorTemplates.currentVersion,
        baseBuiltinVersion: slot.baseBuiltinVersion,
        detail: detail,
      ),
    );
  }

  static String _customVersionDetail(String prefix, String? baseVersion) {
    if (baseVersion == null || baseVersion.isEmpty) return prefix;
    if (baseVersion == BuiltinBehaviorTemplates.currentVersion) {
      return '$prefix（基于 $baseVersion）';
    }
    return '$prefix（基于 $baseVersion，内置已更新至 ${BuiltinBehaviorTemplates.currentVersion}）';
  }
}

/// 检测稳定系统提示词中是否包含全局用户指令或风格段（用于避免临时会话每轮无效重建）。
bool containsUserPersonalizationSections(String prompt) {
  final trimmed = prompt.trim();
  return trimmed.contains('\n\n[用户自定义指令]\n') ||
      trimmed.contains('\n\n[用户交流风格偏好]\n') ||
      trimmed.startsWith('[用户自定义指令]\n') ||
      trimmed.startsWith('[用户交流风格偏好]\n');
}
