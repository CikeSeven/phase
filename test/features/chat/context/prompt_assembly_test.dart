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
    final idxIdentity = assembled.text.indexOf('助手名称：清月');
    final idxCustom = assembled.text.indexOf('回答 Flutter 问题时优先给出最小可复现示例。');
    final idxUserInst = assembled.text.indexOf('[用户自定义指令]');

    expect(idxShared, greaterThanOrEqualTo(0));
    expect(idxChat, greaterThan(idxShared));
    expect(idxIdentity, greaterThan(idxChat));
    expect(idxCustom, greaterThan(idxIdentity));
    expect(idxUserInst, greaterThan(idxCustom));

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

    expect(assembled.text, contains('助手名称：小月'));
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
    expect(afterReset.text, contains('人格特征：严谨细致'));
  });
}
