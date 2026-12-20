import 'dart:async';
import 'dart:convert';

import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/model_routing.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/provider_factory.dart';
import '../tools/tool.dart';
import 'chat_model_selection.dart';
import 'context/summary_request.dart';

class ConversationTitleGenerator {
  const ConversationTitleGenerator({
    required this.conversations,
    required this.requests,
    required this.keys,
    required this.buildProvider,
    this.credentials,
    this.settings,
    this.profiles,
    this.loadModelCatalog,
  });

  final ConversationRepository conversations;
  final ModelRequestRepository requests;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final SettingsStorage? settings;
  final ProviderProfileRepository? profiles;
  final Future<ModelCatalog> Function()? loadModelCatalog;
  final AiProvider Function(ProviderProfile profile, String apiKey)
  buildProvider;

  Future<void> generate({
    required AgentRun run,
    required ChatModelSelection selection,
    RunCancellation? cancellation,
  }) async {
    final ownsCancellation = cancellation == null;
    final activeCancellation = cancellation ?? RunCancellation();
    try {
      if (activeCancellation.isCancelled) return;
      final thread = await conversations.getThread(run.conversationId);
      if (thread == null || activeCancellation.isCancelled) return;
      // 临时会话或首轮任一消息带有临时标记时，严禁把临时内容发给模型生成跨会话可见标题。
      if (thread.conversation.isTemporary) return;
      final input = _firstTurnMessages(thread.branch, run.inputMessageId);
      if (input == null || input.$1.text.trim().isEmpty) return;
      if (input.$1.wasTemporary || input.$2.wasTemporary) return;

      final expectedTitle = ConversationRepository.defaultTitleForMessage(
        input.$1,
      );
      if (thread.conversation.title != expectedTitle) return;

      ModelCatalog? catalog;
      if (loadModelCatalog != null) {
        try {
          catalog = await loadModelCatalog!();
        } on Object {
          catalog = null;
        }
      }
      var targetSelection = selection;
      if (settings != null && profiles != null) {
        final routing = settings!.readModelRouting();
        if (routing.summaryAndTitle != null) {
          final allProfiles = await profiles!.listProfiles();
          final routed = resolveModelRole(
            role: ModelRoutingRole.summaryAndTitle,
            routing: routing,
            profiles: allProfiles,
            mainSelection: selection,
            catalog: catalog,
          );
          if (routed.isUnavailable) {
            AppLogger.warning(
              '会话标题指定模型不可用（${routed.unavailableReason ?? '配置失效'}），已跳过生成',
            );
            return;
          }
          if (routed.selection != null) {
            targetSelection = routed.selection!;
          }
        }
      }

      final resolver = credentials ?? ProviderCredentialResolver(keys);
      final resolved = await resolver.resolve(targetSelection.profile);
      if (activeCancellation.isCancelled) return;
      final provider = buildAiProviderWithCredentials(
        buildProvider,
        targetSelection.profile,
        resolved,
      );
      final requestId = generateId();
      final catalogEfforts = catalog?.lookupReasoningEfforts(
        targetSelection.profile.presetId,
        targetSelection.model,
      );
      final modelConfig = targetSelection.profile.models
          .where((m) => m.id == targetSelection.model)
          .firstOrNull;
      final supportedEfforts = !targetSelection.supportsReasoning
          ? const <ReasoningEffort>[]
          : modelConfig?.reasoningEfforts != null
          ? normalizeReasoningEfforts(modelConfig!.reasoningEfforts!)
          : catalogEfforts ?? targetSelection.supportedReasoningEfforts;
      final titleEffort = targetSelection.supportsReasoning
          ? clampReasoningEffort(ReasoningEffort.off, supportedEfforts)
          : ReasoningEffort.off;
      final request = ChatRequest(
        modelId: targetSelection.model,
        systemPrompt:
            '为这段对话生成简洁标题，只总结主题。'
            '使用用户主要使用的语言，最多 40 个字符，只输出标题，不加引号或解释。',
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [
              ResolvedText(
                jsonEncode({
                  'user': _excerpt(input.$1.text, 1000),
                  'assistant': _excerpt(input.$2.text, 1200),
                }),
              ),
            ],
          ),
        ],
        reasoningEffort: titleEffort,
        temperature: 0.2,
        // 不支持关闭思考的模型需要为推理过程预留额外输出预算，避免 96 token 被思考耗尽。
        maxOutputTokens: titleEffort == ReasoningEffort.off ? 96 : 512,
        cacheScope: 'title:${run.conversationId}',
      );
      await requests.prepare(
        ModelRequestRecord(
          id: requestId,
          conversationId: run.conversationId,
          runId: run.id,
          profileId: targetSelection.profile.id,
          protocol: targetSelection.profile.protocol.name,
          requestedModelId: targetSelection.model,
          purpose: ModelRequestPurpose.conversationTitle,
          contextSnapshot: {
            'source': 'firstTurn',
            'messageIds': [input.$1.id, input.$2.id],
          },
          createdAt: DateTime.now(),
        ),
      );

      TokenUsage? usage;
      String? responseModel;
      var revision = 0;
      try {
        final response = await requestSummary(
          provider,
          request,
          activeCancellation,
          onStart: () async {
            if (activeCancellation.isCancelled) return false;
            await requests.start(requestId);
            return true;
          },
          onProgress: (_, nextUsage, nextRevision, nextModel) async {
            usage = nextUsage;
            revision = nextRevision;
            responseModel = nextModel;
            await requests.sample(
              requestId,
              nextUsage,
              nextRevision,
              responseModelId: nextModel,
            );
          },
        );
        final title = response.completed && !response.cancelled
            ? _normalizeTitle(response.text)
            : null;
        final succeeded = title != null;
        await requests.settle(
          requestId,
          status: succeeded
              ? ModelRequestStatus.completed
              : response.cancelled
              ? ModelRequestStatus.cancelled
              : ModelRequestStatus.failed,
          usage: usage,
          revision: revision,
          usageComplete: succeeded && usage != null,
          responseModelId: responseModel,
          errorCode: succeeded
              ? null
              : response.cancelled
              ? 'cancelled'
              : 'titleGenerationFailed',
        );
        if (title != null) {
          await conversations.setGeneratedTitleIfUnchanged(
            run.conversationId,
            expectedTitle: expectedTitle,
            title: title,
          );
        }
      } catch (_) {
        try {
          await requests.settle(
            requestId,
            status: ModelRequestStatus.failed,
            usage: usage,
            revision: revision,
            responseModelId: responseModel,
            errorCode: 'titleRequestFailed',
          );
        } on Object {
          // Preserve the original failure; a storage failure may also block cleanup.
        }
        rethrow;
      } finally {
        closeAiProvider(provider);
        if (ownsCancellation) activeCancellation.cancel();
      }
    } on Object {
      AppLogger.warning('自动生成会话标题失败');
    }
  }

  (ChatMessage, ChatMessage)? _firstTurnMessages(
    List<ChatMessage> branch,
    String inputMessageId,
  ) {
    final userIndex = branch.indexWhere(
      (message) => message.id == inputMessageId,
    );
    if (userIndex < 0) return null;
    final user = branch[userIndex];
    if (user.role != ChatRole.user || user.parentId != null) return null;

    final nextUser = branch.indexWhere(
      (message) => message.role == ChatRole.user,
      userIndex + 1,
    );
    final end = nextUser < 0 ? branch.length : nextUser;
    for (var i = end - 1; i > userIndex; i--) {
      final message = branch[i];
      if (message.role == ChatRole.assistant &&
          message.status == MessageStatus.completed &&
          message.text.trim().isNotEmpty) {
        return (user, message);
      }
    }
    return null;
  }

  String _excerpt(String value, int limit) {
    final normalized = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    final runes = normalized.runes;
    if (runes.length <= limit) return normalized;
    return String.fromCharCodes(runes.take(limit));
  }

  String? _normalizeTitle(String value) {
    var title = value.trim().split(RegExp(r'\r?\n')).first.trim();
    title = title
        .replaceFirst(
          RegExp(r'^(?:title|标题)\s*[:：]\s*', caseSensitive: false),
          '',
        )
        .replaceFirst(RegExp(r'^#+\s*'), '')
        .trim();
    if (title.length >= 2 &&
        ((title.startsWith('"') && title.endsWith('"')) ||
            (title.startsWith("'") && title.endsWith("'")) ||
            (title.startsWith('`') && title.endsWith('`')))) {
      title = title.substring(1, title.length - 1).trim();
    }
    if (title.isEmpty) return null;
    final runes = title.runes;
    if (runes.length <= 40) return title;
    return String.fromCharCodes(runes.take(40));
  }
}
