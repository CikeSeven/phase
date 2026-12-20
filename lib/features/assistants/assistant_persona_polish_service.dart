import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/model_selection.dart' as model;
import '../../data/models/reasoning_effort.dart';
import '../../data/repositories/provider_credential_resolver.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../providers/provider_factory.dart';
import '../chat/context/summary_request.dart';
import '../chat/model_selection.dart';
import '../tools/tool.dart';

/// 助手「身份与人格」按需润色服务。
///
/// 职责边界：
/// - 输入：当前助手名称、简介、身份与人格草稿，以及可选助手默认模型；
/// - 模型选择：优先使用助手已选默认模型，其次回退当前主模型；
/// - 副作用：仅发起单次可取消的模型文本润色请求，不修改数据库，不自动覆盖调用方草稿。
abstract final class AssistantPersonaPolishService {
  static const _systemPrompt =
      '将用户提供的助手草稿润色为自然克制、结构清晰的「身份与人格」设定。\n'
      '要求：\n'
      '1. 忠实保留原有角色定位、专长领域与协作边界，不虚构未提及的能力或隐私规则；\n'
      '2. 不输出系统提示词模板、工具调用说明、标题包装或多余解释，只输出润色后的正文；\n'
      '3. 控制在 200 字以内，可直接作为助手身份与人格使用。';

  /// 返回润色后的草稿正文；若调用方取消则返回 `null`；失败统一抛出 [Failure]。
  static Future<String?> polish(
    WidgetRef ref, {
    required String name,
    required String draft,
    String bio = '',
    model.ModelSelection? preferredModel,
    required RunCancellation cancellation,
  }) async {
    final trimmedName = name.trim();
    final trimmedDraft = draft.trim();
    final trimmedBio = bio.trim();
    if (trimmedName.isEmpty && trimmedDraft.isEmpty) {
      throw const OperationFailure('请先填写助手名称或身份与人格草稿');
    }

    final target = await _resolveTargetModel(ref, preferredModel);
    if (cancellation.isCancelled) return null;
    if (target == null) {
      throw const OperationFailure('请先在设置中配置可用模型，或为助手选择默认模型');
    }

    final resolver = ref.read(providerCredentialResolverProvider);
    final resolvedCredentials = await resolver.resolve(target.profile);
    if (cancellation.isCancelled) return null;

    final buildProvider = ref.read(aiProviderFactoryProvider);
    final provider = buildAiProviderWithCredentials(
      buildProvider,
      target.profile,
      resolvedCredentials,
    );
    try {
      final userLines = <String>[
        if (trimmedName.isNotEmpty) '助手名称：$trimmedName',
        if (trimmedBio.isNotEmpty) '简介：$trimmedBio',
        if (trimmedDraft.isNotEmpty)
          '当前「身份与人格」草稿：\n$trimmedDraft'
        else
          '当前草稿为空，请根据助手名称与简介起草一段简洁的身份与人格设定。',
      ];
      final polishEffort = target.supportsReasoning
          ? clampReasoningEffort(
              ReasoningEffort.off,
              target.supportedReasoningEfforts,
            )
          : ReasoningEffort.off;
      final request = ChatRequest(
        modelId: target.model,
        systemPrompt: _systemPrompt,
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedText(userLines.join('\n'))],
          ),
        ],
        reasoningEffort: polishEffort,
        temperature: 0.4,
        maxOutputTokens: polishEffort == ReasoningEffort.off ? 512 : 1024,
        cacheScope: 'polish:${generateId()}',
      );
      final response = await requestSummary(provider, request, cancellation);
      if (response.cancelled || cancellation.isCancelled) return null;
      final polished = response.text.trim();
      if (!response.completed || polished.isEmpty) {
        throw const OperationFailure('未能生成润色建议，请检查模型连接后重试');
      }
      return polished;
    } on Failure {
      rethrow;
    } catch (error) {
      throw UnknownFailure('润色请求失败，请稍后重试', cause: error);
    } finally {
      closeAiProvider(provider);
    }
  }

  static Future<ChatModelSelection?> _resolveTargetModel(
    WidgetRef ref,
    model.ModelSelection? preferred,
  ) async {
    if (preferred != null) {
      final profiles = await ref.read(providerProfilesProvider.future);
      final catalog = ref.read(modelCatalogProvider).value;
      for (final profile in profiles) {
        if (profile.id == preferred.profileId) {
          return describeChatModelSelection(
            profile: profile,
            model: preferred.modelId,
            effort: ReasoningEffort.off,
            catalog: catalog,
          );
        }
      }
    }
    return ref.read(modelSelectionProvider.future);
  }
}
