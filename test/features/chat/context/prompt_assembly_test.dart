import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/behavior_template_config.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/features/chat/context/builtin_behavior_templates.dart';
import 'package:phase/features/chat/context/prompt_assembly.dart';

void main() {
  final now = DateTime(2026, 12, 18);

  EffectiveContextPolicy defaultPolicy({
    bool isTemporary = false,
    bool personalizationEnabled = true,
  }) => resolveEffectiveContextPolicy(
    global: GlobalPersonalizationSettings(
      personalizationEnabled: personalizationEnabled,
    ),
    isTemporarySession: isTemporary,
  );

  test('Chat 与 Agent 仅注入一次共享段和各自模式段，不重复拼接', () {
    final chat = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: null,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );
    final agent = PromptAssembler.assemble(
      conversationMode: ConversationMode.agent,
      assistant: null,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );

    expect(chat.text, contains(BuiltinBehaviorTemplates.sharedDialoguePrompt));
    expect(chat.text, contains(BuiltinBehaviorTemplates.chatModePrompt));
    expect(
      chat.text,
      isNot(contains(BuiltinBehaviorTemplates.agentModePrompt)),
    );
    expect(
      BuiltinBehaviorTemplates.sharedDialoguePrompt
          .allMatches(chat.text)
          .length,
      1,
    );

    expect(agent.text, contains(BuiltinBehaviorTemplates.sharedDialoguePrompt));
    expect(agent.text, contains(BuiltinBehaviorTemplates.agentModePrompt));
    expect(
      agent.text,
      isNot(contains(BuiltinBehaviorTemplates.chatModePrompt)),
    );
  });

  test('设置助手人格或自定义 systemPrompt 不会隐式丢弃共享与模式行为文案', () {
    final assistant = Assistant(
      id: 'a-1',
      name: '清月',
      identity: '前端架构师',
      persona: '沉稳克制',
      styleOverride: '先给结论再展开',
      systemPrompt: '回答 Flutter 问题时优先给出最小可复现示例。',
      createdAt: now,
    );
    final assembled = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: assistant,
      globalSettings: const GlobalPersonalizationSettings(
        preferences: UserPreferences(
          customInstructions: '中文回答，保留英文术语',
          tone: CommunicationTone.warm,
        ),
      ),
      policy: defaultPolicy(),
    );

    // 固定顺序：共享 → 当前模式 → 助手身份人格 → 助手系统提示词 → 用户全局指令
    final idxShared = assembled.text.indexOf(
      BuiltinBehaviorTemplates.sharedDialoguePrompt,
    );
    final idxChat = assembled.text.indexOf(
      BuiltinBehaviorTemplates.chatModePrompt,
    );
    final idxIdentity = assembled.text.indexOf('你的名字是「清月」。');
    final idxCustom = assembled.text.indexOf('回答 Flutter 问题时优先给出最小可复现示例。');
    final idxUserInst = assembled.text.indexOf('[用户自定义指令]');

    expect(idxShared, greaterThanOrEqualTo(0));
    expect(idxChat, greaterThan(idxShared));
    expect(idxIdentity, greaterThan(idxChat));
    expect(idxCustom, greaterThan(idxIdentity));
    expect(idxUserInst, greaterThan(idxCustom));
    expect(assembled.text, contains('前端架构师\n\n沉稳克制'));
    expect(assembled.text, contains('助手交流风格：先给结论再展开'));

    // styleOverride 仅覆盖全局交流风格，不屏蔽用户全局自定义指令。
    expect(assembled.text, isNot(contains('[用户交流风格偏好]')));
    expect(
      assembled.traces
          .firstWhere((t) => t.id == 'user_style_preference')
          .status,
      PromptModuleStatus.overridden,
    );
  });

  test('临时会话剥离用户全局指令与风格偏好，同时保留助手行为模板与身份', () {
    final assistant = Assistant(
      id: 'a-2',
      name: '小月',
      identity: '研究助理',
      systemPrompt: '',
      createdAt: now,
    );
    final assembled = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: assistant,
      globalSettings: const GlobalPersonalizationSettings(
        preferences: UserPreferences(
          customInstructions: '秘密指令',
          verbosity: ResponseVerbosity.concise,
        ),
      ),
      policy: defaultPolicy(isTemporary: true),
    );

    expect(assembled.text, contains('你的名字是「小月」。'));
    expect(assembled.text, contains('研究助理'));
    expect(assembled.text, contains(BuiltinBehaviorTemplates.chatModePrompt));
    expect(assembled.text, isNot(contains('秘密指令')));
    expect(assembled.text, isNot(contains('[用户交流风格偏好]')));
    expect(containsUserPersonalizationSections(assembled.text), isFalse);
  });

  test('3 槽位独立替换 Chat 行为模板时，共享与 Agent 槽位保持独立且恢复默认仅重置选中槽位', () {
    final config = const AssistantBehaviorTemplateConfig().withSlot(
      BehaviorTemplateSlotKind.chat,
      BehaviorTemplateSlot(
        mode: BehaviorTemplateMode.replace,
        customText: '自定义 Chat 规则：像老朋友聊天。',
        baseBuiltinVersion: BuiltinBehaviorTemplates.currentVersion,
        updatedAt: now,
      ),
    );
    final assistant = Assistant(
      id: 'a-3',
      name: '定制助手',
      persona: '严谨细致',
      systemPrompt: '',
      behaviorTemplateConfig: config,
      createdAt: now,
    );

    final chatResult = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: assistant,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );
    expect(chatResult.text, contains('自定义 Chat 规则：像老朋友聊天。'));
    expect(
      chatResult.text,
      isNot(contains(BuiltinBehaviorTemplates.chatModePrompt)),
    );
    expect(
      chatResult.text,
      contains(BuiltinBehaviorTemplates.sharedDialoguePrompt),
    );

    final agentResult = PromptAssembler.assemble(
      conversationMode: ConversationMode.agent,
      assistant: assistant,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );
    expect(
      agentResult.text,
      contains(BuiltinBehaviorTemplates.agentModePrompt),
    );
    expect(agentResult.text, isNot(contains('自定义 Chat 规则')));

    final resetAssistant = assistant.copyWith(
      behaviorTemplateConfig: config.resetSlot(BehaviorTemplateSlotKind.chat),
    );
    final afterReset = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: resetAssistant,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );
    expect(afterReset.text, contains(BuiltinBehaviorTemplates.chatModePrompt));
    expect(afterReset.text, contains('你的名字是「定制助手」。'));
    expect(afterReset.text, contains('严谨细致'));
    expect('严谨细致'.allMatches(afterReset.text).length, 1);
  });

  test('仅填名称的助手仍输出助手身份与人格段并包含名称', () {
    final assistant = Assistant(
      id: 'a-name-only',
      name: '墨云',
      identity: '',
      persona: '',
      styleOverride: null,
      systemPrompt: '',
      createdAt: now,
    );
    final assembled = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: assistant,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );

    expect(assembled.text, contains('[助手身份与人格]\n你的名字是「墨云」。'));
    expect(assembled.text, isNot(contains('助手交流风格：')));
    final trace = assembled.traces.firstWhere(
      (t) => t.id == 'assistant_identity',
    );
    expect(trace.status, PromptModuleStatus.active);
    expect(trace.detail, '仅含助手名称');
    expect(trace.estimatedTokens, greaterThan(0));
    expect(assembled.assistantPersonaTokens, greaterThan(0));
  });

  test('旧助手 identity 与 persona 无损合并且原文只出现一次，avatar 与 bio 绝不进入系统提示词', () {
    expect(mergeAssistantIdentityAndPersona('资深系统架构师', '资深系统架构师'), '资深系统架构师');
    expect(
      mergeAssistantIdentityAndPersona('资深系统架构师', '重视边界条件与可维护性'),
      '资深系统架构师\n\n重视边界条件与可维护性',
    );

    final assistant = Assistant(
      id: 'a-legacy-persona',
      name: '星衡',
      avatar: '星印',
      bio: '仅用于列表与选择器展示的助手简介文本',
      identity: '资深系统架构师',
      persona: '重视边界条件与可维护性',
      systemPrompt: '',
      createdAt: now,
    );
    final assembled = PromptAssembler.assemble(
      conversationMode: ConversationMode.agent,
      assistant: assistant,
      globalSettings: const GlobalPersonalizationSettings(),
      policy: defaultPolicy(),
    );

    expect(assembled.text, contains('[助手身份与人格]\n你的名字是「星衡」。'));
    expect(assembled.text, contains('资深系统架构师\n\n重视边界条件与可维护性'));
    expect('资深系统架构师'.allMatches(assembled.text).length, 1);
    expect('重视边界条件与可维护性'.allMatches(assembled.text).length, 1);
    expect(
      assembled.text.indexOf('资深系统架构师'),
      lessThan(assembled.text.indexOf('重视边界条件与可维护性')),
    );
    expect(assembled.text, isNot(contains('星印')));
    expect(assembled.text, isNot(contains('仅用于列表与选择器展示的助手简介文本')));
  });

  test('结构化 AssistantStyleOverride 仅覆盖指定维度并继承未覆盖全局偏好，旧自由文本屏蔽全局风格但保留全局指令', () {
    const globalSettings = GlobalPersonalizationSettings(
      preferences: UserPreferences(
        customInstructions: '重要结论附带依据',
        preferredLanguage: '简体中文',
        verbosity: ResponseVerbosity.detailed,
        tone: CommunicationTone.warm,
        styleNotes: '尽量用项目符号',
      ),
    );

    // 1. 分项覆盖仅指定 verbosity，其余语言/语气/补充说明继续继承全局。
    final partialOverride = Assistant(
      id: 'a-style-partial',
      name: '简明助手',
      styleOverride: const AssistantStyleOverride(
        verbosity: ResponseVerbosity.concise,
      ).encode(),
      systemPrompt: '',
      createdAt: now,
    );
    final partialResult = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: partialOverride,
      globalSettings: globalSettings,
      policy: defaultPolicy(),
    );

    expect(partialResult.text, contains('助手交流风格：详略：简洁'));
    expect(partialResult.text, contains('[用户自定义指令]\n重要结论附带依据'));
    expect(partialResult.text, contains('[用户交流风格偏好]\n'));
    expect(partialResult.text, contains('首选语言：简体中文'));
    expect(partialResult.text, contains('语气：温和细致'));
    expect(partialResult.text, contains('尽量用项目符号'));
    expect(partialResult.text, isNot(contains('详略：详细')));
    expect(
      '默认风格仅作常规参考；用户本轮明确指定的语言、格式与读者优先。'.allMatches(partialResult.text).length,
      1,
    );
    final partialStyleTrace = partialResult.traces.firstWhere(
      (t) => t.id == 'user_style_preference',
    );
    expect(partialStyleTrace.status, PromptModuleStatus.active);
    expect(partialStyleTrace.detail, '继承助手未覆盖维度');

    // 2. 结构化覆盖命中全部全局非默认维度时，用户风格段标记为已覆盖，全局指令仍保留。
    final fullOverride = Assistant(
      id: 'a-style-full',
      name: '全覆盖助手',
      styleOverride: const AssistantStyleOverride(
        preferredLanguage: 'English',
        verbosity: ResponseVerbosity.concise,
        tone: CommunicationTone.direct,
        styleNotes: '先列结论',
      ).encode(),
      systemPrompt: '',
      createdAt: now,
    );
    final fullResult = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: fullOverride,
      globalSettings: globalSettings,
      policy: defaultPolicy(),
    );
    expect(fullResult.text, contains('[用户自定义指令]\n重要结论附带依据'));
    expect(fullResult.text, isNot(contains('[用户交流风格偏好]')));
    expect(
      fullResult.traces
          .firstWhere((t) => t.id == 'user_style_preference')
          .status,
      PromptModuleStatus.overridden,
    );

    // 3. 旧版自由文本 styleOverride 原样保留并屏蔽全部全局风格，但仍保留全局自定义指令。
    final legacyOverride = Assistant(
      id: 'a-style-legacy',
      name: '旧风格助手',
      styleOverride: '先给三点要点，禁止使用感叹号',
      systemPrompt: '',
      createdAt: now,
    );
    final legacyResult = PromptAssembler.assemble(
      conversationMode: ConversationMode.chat,
      assistant: legacyOverride,
      globalSettings: globalSettings,
      policy: defaultPolicy(),
    );
    expect(legacyResult.text, contains('助手交流风格：先给三点要点，禁止使用感叹号'));
    expect(legacyResult.text, contains('[用户自定义指令]\n重要结论附带依据'));
    expect(legacyResult.text, isNot(contains('[用户交流风格偏好]')));
    expect(legacyResult.text, isNot(contains('首选语言：简体中文')));
    expect(legacyResult.text, isNot(contains('语气：温和细致')));
    final legacyStyleTrace = legacyResult.traces.firstWhere(
      (t) => t.id == 'user_style_preference',
    );
    expect(legacyStyleTrace.status, PromptModuleStatus.overridden);
    expect(legacyStyleTrace.detail, '已被助手自由文本交流风格覆盖');
  });

  test('暂停个性化或临时会话剥离用户指令与风格偏好，同时保留助手自身身份、风格与系统提示词', () {
    final assistant = Assistant(
      id: 'a-privacy',
      name: '静默审阅',
      persona: '专注安全审查与最小权限原则',
      styleOverride: const AssistantStyleOverride(
        tone: CommunicationTone.professional,
      ).encode(),
      systemPrompt: '所有审查意见按严重程度分级列出。',
      createdAt: now,
    );
    const globalSettings = GlobalPersonalizationSettings(
      preferences: UserPreferences(
        customInstructions: '仅在常规会话中使用的全局指令',
        preferredLanguage: '简体中文',
        verbosity: ResponseVerbosity.concise,
      ),
    );

    final scenarios = [
      (
        policy: defaultPolicy(personalizationEnabled: false),
        expectedDetail: '已停用个性化',
      ),
      (policy: defaultPolicy(isTemporary: true), expectedDetail: '临时会话已隔离'),
    ];

    for (final scenario in scenarios) {
      final assembled = PromptAssembler.assemble(
        conversationMode: ConversationMode.agent,
        assistant: assistant,
        globalSettings: globalSettings,
        policy: scenario.policy,
      );

      expect(assembled.text, contains('你的名字是「静默审阅」。'));
      expect(assembled.text, contains('专注安全审查与最小权限原则'));
      expect(assembled.text, contains('助手交流风格：语气：专业严谨'));
      expect(assembled.text, contains('所有审查意见按严重程度分级列出。'));

      expect(assembled.text, isNot(contains('仅在常规会话中使用的全局指令')));
      expect(assembled.text, isNot(contains('[用户自定义指令]')));
      expect(assembled.text, isNot(contains('[用户交流风格偏好]')));
      expect(containsUserPersonalizationSections(assembled.text), isFalse);
      expect(assembled.userInstructionsTokens, 0);

      final instTrace = assembled.traces.firstWhere(
        (t) => t.id == 'user_custom_instructions',
      );
      final styleTrace = assembled.traces.firstWhere(
        (t) => t.id == 'user_style_preference',
      );
      expect(instTrace.status, PromptModuleStatus.strippedByPrivacy);
      expect(instTrace.detail, scenario.expectedDetail);
      expect(instTrace.estimatedTokens, 0);
      expect(styleTrace.status, PromptModuleStatus.strippedByPrivacy);
      expect(styleTrace.detail, scenario.expectedDetail);
      expect(styleTrace.estimatedTokens, 0);
    }
  });
}
