import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final mainProfile = ProviderProfile(
    id: 'p-main',
    name: '主力服务商',
    protocol: ApiProtocol.anthropicMessages,
    baseUrl: 'https://api.anthropic.com',
    models: const [
      ProfileModel(
        id: 'claude-sonnet-4',
        displayName: 'Claude Sonnet 4',
        supportsReasoning: true,
        supportsTools: true,
        supportsImages: true,
      ),
    ],
    createdAt: DateTime(2026, 12, 1),
  );

  final fastProfile = ProviderProfile(
    id: 'p-fast',
    name: '轻量服务商',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.example.com/v1',
    models: const [
      ProfileModel(
        id: 'fast-mini',
        displayName: 'Fast Mini',
        supportsReasoning: false,
        supportsTools: true,
        supportsImages: false,
      ),
      ProfileModel(
        id: 'reason-pro',
        displayName: 'Reason Pro',
        supportsReasoning: true,
        supportsTools: true,
        supportsImages: true,
      ),
      ProfileModel(
        id: 'disabled-model',
        displayName: '已停用模型',
        enabled: false,
        supportsTools: true,
      ),
    ],
    createdAt: DateTime(2026, 12, 1),
  );

  final mainSelection = describeChatModelSelection(
    profile: mainProfile,
    model: 'claude-sonnet-4',
    effort: ReasoningEffort.high,
  );

  group('ModelRoutingConfig 序列化与边界收敛', () {
    test('默认跟随主模型且轮次安全阀默认为 0（不限），正数上限收敛至 200', () {
      const defaults = ModelRoutingConfig();
      expect(defaults.isAllFollowingMain, isTrue);
      expect(defaults.subagentDefaultMaxTurns, 0);

      final negative = defaults.copyWith(subagentDefaultMaxTurns: -5);
      expect(negative.subagentDefaultMaxTurns, 0);

      final valve = defaults.copyWith(subagentDefaultMaxTurns: 60);
      expect(valve.subagentDefaultMaxTurns, 60);

      final tooHigh = defaults.copyWith(subagentDefaultMaxTurns: 999);
      expect(tooHigh.subagentDefaultMaxTurns, 200);
    });

    test('SettingsStorage 持久化与读回保持原子三元组', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = SettingsStorage(prefs);

      expect(storage.readModelRouting(), const ModelRoutingConfig());

      const target = ModelRoutingConfig(
        summaryAndTitle: ModelSelection(
          profileId: 'p-fast',
          modelId: 'fast-mini',
          reasoningEffort: ReasoningEffort.off,
        ),
        subagent: ModelSelection(
          profileId: 'p-fast',
          modelId: 'reason-pro',
          reasoningEffort: ReasoningEffort.medium,
        ),
        subagentDefaultMaxTurns: 60,
      );
      await storage.writeModelRouting(target);
      expect(storage.readModelRouting(), target);
    });
  });

  group('resolveModelRole 角色路由解析', () {
    test('未配置时显式跟随主模型', () {
      final resolved = resolveModelRole(
        role: ModelRoutingRole.subagent,
        routing: const ModelRoutingConfig(),
        profiles: [mainProfile, fastProfile],
        mainSelection: mainSelection,
      );
      expect(resolved.isFollowingMain, isTrue);
      expect(resolved.selection?.profile.id, 'p-main');
      expect(resolved.selection?.model, 'claude-sonnet-4');
    });

    test('已配置模型按目标模型重算能力并截断不支持的推理等级', () {
      const routing = ModelRoutingConfig(
        summaryAndTitle: ModelSelection(
          profileId: 'p-fast',
          modelId: 'fast-mini',
          reasoningEffort: ReasoningEffort.high,
        ),
      );
      final resolved = resolveModelRole(
        role: ModelRoutingRole.summaryAndTitle,
        routing: routing,
        profiles: [mainProfile, fastProfile],
        mainSelection: mainSelection,
      );
      expect(resolved.isResolved, isTrue);
      expect(resolved.selection?.profile.id, 'p-fast');
      expect(resolved.selection?.model, 'fast-mini');
      expect(resolved.selection?.supportsReasoning, isFalse);
      expect(resolved.selection?.supportsImages, isFalse);
      expect(resolved.selection?.supportsTools, isTrue);
      // 目标模型不支持推理时必须归零，禁止沿用旧的 high 等级。
      expect(resolved.selection?.effort, ReasoningEffort.off);
    });

    test('服务商已删除、模型被移除或停用时返回 unavailable 且不隐式降级', () {
      final deletedProfile = resolveModelRole(
        role: ModelRoutingRole.subagent,
        routing: const ModelRoutingConfig(
          subagent: ModelSelection(profileId: 'p-gone', modelId: 'any'),
        ),
        profiles: [mainProfile, fastProfile],
        mainSelection: mainSelection,
      );
      expect(deletedProfile.isUnavailable, isTrue);
      expect(deletedProfile.selection, isNull);
      expect(deletedProfile.unavailableReason, contains('不存在'));

      final removedModel = resolveModelRole(
        role: ModelRoutingRole.subagent,
        routing: const ModelRoutingConfig(
          subagent: ModelSelection(profileId: 'p-fast', modelId: 'ghost-model'),
        ),
        profiles: [mainProfile, fastProfile],
        mainSelection: mainSelection,
      );
      expect(removedModel.isUnavailable, isTrue);
      expect(removedModel.selection, isNull);
      expect(removedModel.unavailableReason, contains('移除'));

      final disabledModel = resolveModelRole(
        role: ModelRoutingRole.summaryAndTitle,
        routing: const ModelRoutingConfig(
          summaryAndTitle: ModelSelection(
            profileId: 'p-fast',
            modelId: 'disabled-model',
          ),
        ),
        profiles: [mainProfile, fastProfile],
        mainSelection: mainSelection,
      );
      expect(disabledModel.isUnavailable, isTrue);
      expect(disabledModel.selection, isNull);
      expect(disabledModel.unavailableReason, contains('停用'));
    });

    test('记忆整理槽位尊重配置的思考强度，且按目录对不支持 off 的模型自动收敛至最低支持档位', () {
      final openAiProfile = ProviderProfile(
        id: 'p-gpt',
        name: 'OpenAI',
        protocol: ApiProtocol.openaiResponses,
        baseUrl: 'https://api.openai.com/v1',
        presetId: 'openai',
        models: const [
          ProfileModel(id: 'gpt-5', supportsReasoning: true),
          ProfileModel(
            id: 'gpt-5-custom',
            supportsReasoning: true,
            reasoningEfforts: [ReasoningEffort.medium, ReasoningEffort.high],
          ),
        ],
        createdAt: DateTime(2026, 12, 1),
      );
      const catalog = ModelCatalog(
        providers: {
          'openai': {
            'gpt-5': ModelCatalogEntry(
              reasoningEfforts: [
                ReasoningEffort.low,
                ReasoningEffort.medium,
                ReasoningEffort.high,
              ],
            ),
          },
        },
      );

      final clampedGpt = resolveModelRole(
        role: ModelRoutingRole.memoryConsolidation,
        routing: const ModelRoutingConfig(
          memoryConsolidation: ModelSelection(
            profileId: 'p-gpt',
            modelId: 'gpt-5',
            reasoningEffort: ReasoningEffort.off,
          ),
        ),
        profiles: [openAiProfile],
        catalog: catalog,
      );
      expect(clampedGpt.isResolved, isTrue);
      expect(clampedGpt.selection?.effort, ReasoningEffort.low);
      expect(clampedGpt.selection?.supportedReasoningEfforts, const [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ]);

      final configuredCustom = resolveModelRole(
        role: ModelRoutingRole.memoryConsolidation,
        routing: const ModelRoutingConfig(
          memoryConsolidation: ModelSelection(
            profileId: 'p-gpt',
            modelId: 'gpt-5-custom',
            reasoningEffort: ReasoningEffort.high,
          ),
        ),
        profiles: [openAiProfile],
        catalog: catalog,
      );
      expect(configuredCustom.isResolved, isTrue);
      expect(configuredCustom.selection?.effort, ReasoningEffort.high);
    });
  });
}
