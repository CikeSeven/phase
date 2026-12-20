import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/model_selection.dart' as model;
import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';
import '../../data/repositories/conversation_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import 'active_conversation.dart';
import 'chat_model_selection.dart';
import 'chat_providers.dart';
import 'conversation_providers.dart';
export 'chat_model_selection.dart';

part 'model_selection.g.dart';

/// 模型选择：会话显式覆盖优先于助手默认，再取「最近使用」，
/// 否则回退到第一个服务商的默认模型 / 候选模型第一个。
///
/// 推理等级独立绑定在 `(profileId, modelId)` 模型维度上，与助手和会话解耦。
@Riverpod(
  keepAlive: true,
  dependencies: [
    settingsStorage,
    providerProfiles,
    assistants,
    conversationThread,
    ActiveConversation,
    modelCatalog,
  ],
)
class ModelSelection extends _$ModelSelection {
  Future<void> _pendingSave = Future.value();
  int _saveRevision = 0;
  int _effortSeq = 0;
  final Map<(String, String), ReasoningEffort> _pendingEfforts = {};
  final Map<(String, String), int> _effortRevisions = {};

  /// 读取指定模型当前生效的推理等级（包含队列中尚未落盘的最新变更）。
  ReasoningEffort effortFor({
    required String profileId,
    required String modelId,
  }) =>
      _pendingEfforts[(profileId, modelId)] ??
      ref
          .read(settingsStorageProvider)
          .readModelReasoningEffort(profileId: profileId, model: modelId);

  @override
  Future<ChatModelSelection?> build() async {
    // 关闭面板后立即发送，也要等待本次选择落库再解析运行配置。
    await _pendingSave;
    if (!ref.mounted) return null;
    final active = ref.watch(activeConversationProvider);
    final profiles = await ref.watch(providerProfilesProvider.future);
    if (!ref.mounted) return null;
    if (profiles.isEmpty) {
      return null;
    }
    final settings = ref.watch(settingsStorageProvider);
    final catalog = ref.watch(modelCatalogProvider).value;
    final lastProfileId = settings.readLastProfileId();
    final lastModel = settings.readLastModel();

    // 等待会话和助手就绪，避免把加载中的覆盖配置误判为未设置。
    final assistants = await ref.watch(assistantsProvider.future);
    if (!ref.mounted) return null;
    final conversationId = active.conversationId;
    // 只订阅用到的两个字段：线程流在生成期间每落一次库就更新一次，
    // 整条订阅会把模型选择反复重建（标题栏在模型名与加载态之间跳）。
    final boundState = conversationId == null
        ? null
        : ref.watch(
            conversationThreadProvider(conversationId).select(
              (value) => value.whenData(
                (thread) => (
                  thread?.conversation.assistantId,
                  thread?.conversation.modelSelectionOverride,
                ),
              ),
            ),
          );
    // 删除会话可在首次线程读取完成前取消订阅；只在加载时等待原始 Future。
    final loadingThread =
        boundState != null && (boundState.isLoading || !boundState.hasValue);
    final initialThread = loadingThread
        ? await ref.watch(conversationThreadProvider(conversationId!).future)
        : null;
    if (!ref.mounted) return null;
    final bound = loadingThread
        ? (
            initialThread?.conversation.assistantId,
            initialThread?.conversation.modelSelectionOverride,
          )
        : boundState?.value ?? (null, null);
    final assistant = resolveAssistant(
      assistants,
      draftAssistantId: active.draftAssistantId,
      boundAssistantId: bound.$1,
    );
    final override = conversationId == null
        ? active.draftModelSelection
        : bound.$2;
    var profile = profiles.first;
    for (final selection in [override, assistant?.defaultModelSelection]) {
      if (selection == null) continue;
      for (final candidate in profiles) {
        if (candidate.id == selection.profileId) {
          return _describe(
            profile: candidate,
            model: selection.modelId,
            effort: settings.readModelReasoningEffort(
              profileId: candidate.id,
              model: selection.modelId,
            ),
            catalog: catalog,
          );
        }
      }
    }

    for (final candidate in profiles) {
      if (candidate.id == lastProfileId) {
        profile = candidate;
        break;
      }
    }

    // 上次手输的模型未必在候选列表里，仍然尊重。
    String? model;
    if (profile.id == lastProfileId &&
        lastModel != null &&
        lastModel.isNotEmpty) {
      model = lastModel;
    } else {
      // 回退顺序：启用的默认模型 → 第一个启用的模型 → 列表外的默认模型
      // （默认模型被停用时不再直接采用它）。
      final enabled = profile.enabledModels;
      final fallback = profile.defaultModel;
      if (fallback != null && enabled.any((entry) => entry.id == fallback)) {
        model = fallback;
      } else if (enabled.isNotEmpty) {
        model = enabled.first.id;
      } else {
        model = (fallback != null && fallback.isNotEmpty) ? fallback : null;
      }
    }
    if (model == null) {
      return null;
    }

    return _describe(
      profile: profile,
      model: model,
      effort: settings.readModelReasoningEffort(
        profileId: profile.id,
        model: model,
      ),
      catalog: catalog,
    );
  }

  /// 组装一次选择：能力以模型配置为准，已登记但与所选模型无关时不影响。
  ///
  /// 未登记的（手输或列表外）模型保留原型的宽松默认：默认支持推理、图片与
  /// 工具调用，是否合规交给服务商服务器判断。
  ChatModelSelection _describe({
    required ProviderProfile profile,
    required String model,
    required ReasoningEffort effort,
    ModelCatalog? catalog,
  }) => describeChatModelSelection(
    profile: profile,
    model: model,
    effort: effort,
    catalog: catalog,
  );

  /// 切换当前会话（或新会话草稿）使用的模型，不覆盖目标模型绑定的推理等级。
  Future<void> selectModel({
    required String profileId,
    required String modelId,
  }) {
    final active = ref.read(activeConversationProvider);
    final revision = ++_saveRevision;
    final save = _pendingSave.then((_) async {
      if (!ref.mounted) return;
      await _persistModelSelection(
        profileId: profileId,
        modelId: modelId,
        active: active,
        revision: revision,
      );
    });
    // 错误交给本次调用者；队列继续处理后续选择或重试。
    _pendingSave = save.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    ref.invalidateSelf();
    return save;
  }

  /// 更新指定模型绑定的推理等级；不锁定会话模型覆盖，也不改写助手配置。
  Future<void> setReasoningEffort({
    required String profileId,
    required String modelId,
    required ReasoningEffort effort,
  }) {
    final key = (profileId, modelId);
    final seq = ++_effortSeq;
    _pendingEfforts[key] = effort;
    _effortRevisions[key] = seq;
    final save = _pendingSave.then((_) async {
      if (!ref.mounted) {
        if (_effortRevisions[key] == seq) {
          _pendingEfforts.remove(key);
          _effortRevisions.remove(key);
        }
        return;
      }
      try {
        await ref
            .read(settingsStorageProvider)
            .writeModelReasoningEffort(
              profileId: profileId,
              model: modelId,
              effort: effort,
            );
      } finally {
        if (_effortRevisions[key] == seq) {
          _pendingEfforts.remove(key);
          _effortRevisions.remove(key);
        }
      }
    });
    _pendingSave = save.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    ref.invalidateSelf();
    return save;
  }

  Future<void> _persistModelSelection({
    required String profileId,
    required String modelId,
    required ActiveConversationState active,
    required int revision,
  }) async {
    final selection = model.ModelSelection(
      profileId: profileId,
      modelId: modelId,
    );
    final conversationId = active.conversationId;
    if (conversationId != null) {
      // 已有会话的模型切换仅写入当前会话，不改写全局「新会话最近使用」配置，
      // 防止切到其他会话或未发送新会话时出现跨会话串模型。
      final repository = await ref.read(conversationRepositoryProvider.future);
      await repository.setModelSelection(conversationId, selection);
      if (!ref.mounted) return;
      ref.invalidate(conversationThreadProvider(conversationId));
      return;
    }
    final settings = ref.read(settingsStorageProvider);
    await settings.writeLastModelSelection(
      profileId: profileId,
      model: modelId,
    );
    if (!ref.mounted) return;
    final current = ref.read(activeConversationProvider);
    if (revision == _saveRevision &&
        current.conversationId == null &&
        current.projectId == active.projectId &&
        current.draftTemporary == active.draftTemporary &&
        current.draftAssistantId == active.draftAssistantId) {
      ref.read(activeConversationProvider.notifier).draftModel(selection);
    }
  }
}
