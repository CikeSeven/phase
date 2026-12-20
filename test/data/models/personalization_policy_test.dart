import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/tool_policy.dart';

void main() {
  group('三层个性化与隐私策略继承', () {
    test('子级只能收紧不能突破全局隐私与权限上限', () {
      const global = GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantOnly,
        memoryWriteScope: MemoryAccessScope.assistantOnly,
        memoryWriteApproval: ToolPolicy.ask,
        proactiveInjectionEnabled: true,
        recall: ConversationRecallPolicy(
          recentConversationsEnabled: false,
          crossConversationSearchEnabled: false,
        ),
        dreaming: DreamingConfig(enabled: false),
      );
      const wideAssistant = AssistantContextPolicy(
        personalizationEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
        proactiveInjectionEnabled: true,
        autoConsolidationEnabled: true,
        recentConversationsEnabled: true,
        crossConversationSearchEnabled: true,
      );

      final effective = resolveEffectiveContextPolicy(
        global: global,
        assistantPolicy: wideAssistant,
        hasProject: true,
      );

      expect(effective.memoryReadScope, MemoryAccessScope.assistantOnly);
      expect(effective.memoryWriteScope, MemoryAccessScope.assistantOnly);
      expect(effective.memoryWriteApproval, ToolPolicy.ask);
      expect(effective.recentConversationsEnabled, isFalse);
      expect(effective.crossConversationSearchEnabled, isFalse);
      expect(effective.autoConsolidationEnabled, isFalse);
    });

    test('全局总开关关闭时禁用所有个性化与记忆读写', () {
      const global = GlobalPersonalizationSettings(
        personalizationEnabled: false,
        memoryEnabled: true,
        dreaming: DreamingConfig(enabled: true),
      );
      final effective = resolveEffectiveContextPolicy(
        global: global,
        assistantPolicy: const AssistantContextPolicy(
          personalizationEnabled: true,
          memoryReadScope: MemoryAccessScope.assistantAndGlobal,
          memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
        ),
      );

      expect(effective.personalizationEnabled, isFalse);
      expect(effective.canReadMemory, isFalse);
      expect(effective.canWriteMemory, isFalse);
      expect(effective.proactiveInjectionEnabled, isFalse);
      expect(effective.recentConversationsEnabled, isFalse);
      expect(effective.crossConversationSearchEnabled, isFalse);
      expect(effective.autoConsolidationEnabled, isFalse);
    });

    test('临时会话强制不读不写记忆、不注入历史参考且不进入自动整理', () {
      const global = GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(enabled: true),
      );

      final effective = resolveEffectiveContextPolicy(
        global: global,
        isTemporarySession: true,
        hasProject: true,
      );

      expect(effective.isTemporarySession, isTrue);
      expect(effective.personalizationEnabled, isFalse);
      expect(effective.canReadMemory, isFalse);
      expect(effective.canWriteMemory, isFalse);
      expect(effective.memoryWriteApproval, ToolPolicy.deny);
      expect(effective.proactiveInjectionEnabled, isFalse);
      expect(effective.recentConversationsEnabled, isFalse);
      expect(effective.crossConversationSearchEnabled, isFalse);
      expect(effective.autoConsolidationEnabled, isFalse);
    });

    test('运行中途权限收紧通过 intersect 单调生效，放宽不影响当前运行', () {
      const global = GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.assistantAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
      );
      final frozen = resolveEffectiveContextPolicy(global: global);

      // 收紧：写范围收缩且审批收紧为 ask。
      final tightenedLive = resolveEffectiveContextPolicy(
        global: global.copyWith(
          memoryWriteScope: MemoryAccessScope.assistantOnly,
          memoryWriteApproval: ToolPolicy.ask,
        ),
      );
      expect(tightenedLive.isTightenedComparedTo(frozen), isTrue);
      final intersectedTight = frozen.intersect(tightenedLive);
      expect(
        intersectedTight.memoryWriteScope,
        MemoryAccessScope.assistantOnly,
      );
      expect(intersectedTight.memoryWriteApproval, ToolPolicy.ask);

      // 放宽：冻结策略为 assistantOnly 时，实时放宽到 assistantProjectAndGlobal 不应扩大当前运行。
      final narrowFrozen = resolveEffectiveContextPolicy(
        global: global.copyWith(
          memoryWriteScope: MemoryAccessScope.assistantOnly,
        ),
      );
      final widerLive = resolveEffectiveContextPolicy(
        global: global.copyWith(
          memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        ),
      );
      expect(widerLive.isTightenedComparedTo(narrowFrozen), isFalse);
      expect(
        narrowFrozen.intersect(widerLive).memoryWriteScope,
        MemoryAccessScope.assistantOnly,
      );
    });

    test('助手独立对话隐私进入生效策略、指纹变化且单调收紧，不连带关闭记忆读取', () {
      const global = GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
      );
      final openPolicy = resolveEffectiveContextPolicy(
        global: global,
        assistantConversationPrivacyEnabled: false,
        hasProject: true,
      );
      final privatePolicy = resolveEffectiveContextPolicy(
        global: global,
        assistantConversationPrivacyEnabled: true,
        hasProject: true,
      );

      expect(openPolicy.conversationPrivacyEnabled, isFalse);
      expect(privatePolicy.conversationPrivacyEnabled, isTrue);
      expect(
        privatePolicy.memoryReadScope,
        MemoryAccessScope.assistantProjectAndGlobal,
      );
      expect(privatePolicy.recentConversationsEnabled, isTrue);
      expect(privatePolicy.crossConversationSearchEnabled, isTrue);
      expect(
        privatePolicy.authorizationFingerprint,
        isNot(openPolicy.authorizationFingerprint),
      );
      expect(privatePolicy.isTightenedComparedTo(openPolicy), isTrue);
      expect(openPolicy.isTightenedComparedTo(privatePolicy), isFalse);

      // 运行中途收紧（false -> true）立即生效；放宽（true -> false）不影响冻结轮次。
      expect(
        openPolicy.intersect(privatePolicy).conversationPrivacyEnabled,
        isTrue,
      );
      expect(
        privatePolicy.intersect(openPolicy).conversationPrivacyEnabled,
        isTrue,
      );

      // JSON 快照往返保持准确，旧快照缺省字段安全回退为 false。
      final roundTrip = EffectiveContextPolicy.fromJson(privatePolicy.toJson());
      expect(roundTrip.conversationPrivacyEnabled, isTrue);
      expect(
        EffectiveContextPolicy.fromJson(openPolicy.toJson())
            .conversationPrivacyEnabled,
        isFalse,
      );
    });
  });

  group('动态上下文预算解析', () {
    test('默认按有效输入窗口 10% 并钳制在 2048–32768，且永不超出剩余空间', () {
      const cfg = PersonalizationBudgetConfig();

      // 8K 窗口 → 10% = 800 → 下限 2048，但受限于剩余空间 1200。
      expect(
        cfg.resolveBudget(
          effectiveInputWindow: 8000,
          availableRemainingTokens: 1200,
        ),
        1200,
      );

      // 8K 窗口且剩余充足 → 下限 2048。
      expect(
        cfg.resolveBudget(
          effectiveInputWindow: 8000,
          availableRemainingTokens: 6000,
        ),
        2048,
      );

      // 128K 窗口 → 10% = 12800。
      expect(
        cfg.resolveBudget(
          effectiveInputWindow: 128000,
          availableRemainingTokens: 80000,
        ),
        12800,
      );

      // 1M 窗口 → 10% = 100000 → 上限 32768。
      expect(
        cfg.resolveBudget(
          effectiveInputWindow: 1000000,
          availableRemainingTokens: 500000,
        ),
        32768,
      );

      // 自定义覆盖同样受剩余空间上限约束。
      expect(
        const PersonalizationBudgetConfig(
          autoBudget: false,
          customMaxTokens: 16000,
        ).resolveBudget(
          effectiveInputWindow: 128000,
          availableRemainingTokens: 4000,
        ),
        4000,
      );
    });
  });
}
