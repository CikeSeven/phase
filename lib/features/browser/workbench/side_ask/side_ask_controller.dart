import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../core/error/failure.dart';
import '../../../../core/error/provider_error.dart';
import '../../../../core/utils/logger.dart';
import '../../../../data/models/chat_chunk.dart';
import '../../../../data/models/chat_message.dart';
import '../../../../data/models/chat_request.dart';
import '../../../../data/models/message_part.dart';
import '../../../../data/models/provider_gateway.dart';
import '../../../../data/models/reasoning_effort.dart';
import '../../../../data/models/side_ask.dart';
import '../../../../data/repositories/conversation_repository.dart';
import '../../../../data/repositories/provider_credential_resolver.dart';
import '../../../../data/repositories/side_ask_repository.dart';
import '../../../../providers/ai_provider.dart';
import '../../../../providers/provider_factory.dart';
import '../../../chat/chat_model_selection.dart';

part 'side_ask_controller.g.dart';

/// 正在流式输出的侧问回复实时快照（仅驻留内存，收口后统一落库）。
@immutable
class SideAskLiveStream {
  const SideAskLiveStream({
    required this.threadId,
    required this.conversationId,
    required this.assistantMessageId,
    this.content = '',
    this.reasoning = '',
  });

  final String threadId;
  final String conversationId;
  final String assistantMessageId;
  final String content;
  final String reasoning;

  SideAskLiveStream copyWith({String? content, String? reasoning}) =>
      SideAskLiveStream(
        threadId: threadId,
        conversationId: conversationId,
        assistantMessageId: assistantMessageId,
        content: content ?? this.content,
        reasoning: reasoning ?? this.reasoning,
      );
}

class _ActiveSideAskRun {
  _ActiveSideAskRun({
    required this.threadId,
    required this.conversationId,
    required this.assistantMessageId,
  });

  final String threadId;
  final String conversationId;
  final String assistantMessageId;
  final Completer<void> done = Completer<void>();
  final Completer<void> cancelSignal = Completer<void>();
  StreamSubscription<ChatChunk>? subscription;
  Timer? flushTimer;
  bool cancelled = false;
  bool finished = false;

  void requestCancel() {
    cancelled = true;
    if (!cancelSignal.isCompleted) {
      cancelSignal.complete();
    }
  }
}

/// 侧问流式会话控制器：按 `threadId` 独立调度请求、取消与持久化，
/// 绝不打断主对话流，也不向主线 `messages` 表写入任何记录。
///
/// 职责边界：
/// - 输入：所属 `conversationId`、用户输入、当前模型选择与可选的既有 `threadId`；
/// - 输出：每个流式运行中侧问的实时 [SideAskLiveStream] 状态；
/// - 副作用：读写 [SideAskRepository]、只读提取主对话节选、调用 `AiProvider.streamChat`。
@Riverpod(keepAlive: true)
class SideAskController extends _$SideAskController {
  static const _maxMainTurns = 10;
  static const _maxTurnChars = 1200;
  static const _maxExcerptChars = 6000;
  static const _flushInterval = Duration(milliseconds: 32);

  final Map<String, _ActiveSideAskRun> _runs = {};
  final Set<String> _startingThreads = {};

  @override
  Map<String, SideAskLiveStream> build() {
    ref.onDispose(() {
      final active = _runs.values.toList();
      _runs.clear();
      _startingThreads.clear();
      for (final run in active) {
        run.requestCancel();
        run.flushTimer?.cancel();
        unawaited(run.subscription?.cancel());
        if (!run.done.isCompleted) run.done.complete();
      }
    });
    return const {};
  }

  bool isStreaming(String threadId) =>
      _runs.containsKey(threadId) || _startingThreads.contains(threadId);

  Future<void> waitForIdle(String threadId) async {
    final run = _runs[threadId];
    if (run != null) {
      await run.done.future;
    }
  }

  /// 发送侧问消息：若 `threadId == null` 则自动建线程并立即返回新线程，
  /// 以便界面即刻绑定标签页并展示实时流式回复。
  Future<SideAskThread> sendMessage({
    required String conversationId,
    required String text,
    required ChatModelSelection selection,
    String? threadId,
    bool includeMainContext = true,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const OperationFailure('请输入侧问内容');
    }
    if (threadId != null &&
        (_runs.containsKey(threadId) || _startingThreads.contains(threadId))) {
      throw const OperationFailure('当前侧问正在回复中，请稍候或先停止');
    }
    if (threadId != null) _startingThreads.add(threadId);
    try {
      final credentials = await _resolveRequiredCredentials(selection);
      final sideAskRepo = await ref.read(sideAskRepositoryProvider.future);

      late SideAskThread thread;
      if (threadId == null) {
        thread = await sideAskRepo.createThread(
          conversationId: conversationId,
          title: SideAskRepository.deriveTitle(trimmed),
          includeMainContext: includeMainContext,
          lastPreview: trimmed,
        );
      } else {
        final existing = await sideAskRepo.getThread(threadId);
        if (existing == null) {
          throw const OperationFailure('该侧问已不存在');
        }
        if (existing.includeMainContext != includeMainContext) {
          await sideAskRepo.setIncludeMainContext(threadId, includeMainContext);
          thread = existing.copyWith(includeMainContext: includeMainContext);
        } else {
          thread = existing;
        }
      }

      await sideAskRepo.insertMessage(
        threadId: thread.id,
        role: SideAskRole.user,
        content: trimmed,
        status: SideAskMessageStatus.completed,
      );

      final assistantPlaceholder = await sideAskRepo.insertMessage(
        threadId: thread.id,
        role: SideAskRole.assistant,
        content: '',
        status: SideAskMessageStatus.streaming,
        touchPreview: false,
      );

      _startRun(
        thread: thread,
        assistantMessageId: assistantPlaceholder.id,
        selection: selection,
        credentials: credentials,
        sideAskRepo: sideAskRepo,
      );
      return thread;
    } finally {
      if (threadId != null) _startingThreads.remove(threadId);
    }
  }

  /// 对失败或已取消的最后一条助手回复发起重试，不重复插入用户提问。
  Future<void> retryLast({
    required String threadId,
    required ChatModelSelection selection,
  }) async {
    if (_runs.containsKey(threadId) || !_startingThreads.add(threadId)) return;
    try {
      final credentials = await _resolveRequiredCredentials(selection);
      final sideAskRepo = await ref.read(sideAskRepositoryProvider.future);
      final thread = await sideAskRepo.getThread(threadId);
      if (thread == null) {
        throw const OperationFailure('该侧问已不存在');
      }
      final messages = await sideAskRepo.getMessages(threadId);
      if (messages.isEmpty) return;

      String assistantMessageId;
      final last = messages.last;
      if (last.isAssistant &&
          (last.status == SideAskMessageStatus.failed ||
              last.status == SideAskMessageStatus.cancelled)) {
        assistantMessageId = last.id;
        await sideAskRepo.updateMessage(
          assistantMessageId,
          threadId: threadId,
          content: '',
          reasoning: null,
          status: SideAskMessageStatus.streaming,
          errorMessage: null,
        );
      } else {
        final inserted = await sideAskRepo.insertMessage(
          threadId: threadId,
          role: SideAskRole.assistant,
          content: '',
          status: SideAskMessageStatus.streaming,
          touchPreview: false,
        );
        assistantMessageId = inserted.id;
      }

      _startRun(
        thread: thread,
        assistantMessageId: assistantMessageId,
        selection: selection,
        credentials: credentials,
        sideAskRepo: sideAskRepo,
      );
    } finally {
      _startingThreads.remove(threadId);
    }
  }

  Future<void> setIncludeMainContext(
    String threadId,
    bool includeMainContext,
  ) async {
    final sideAskRepo = await ref.read(sideAskRepositoryProvider.future);
    await sideAskRepo.setIncludeMainContext(threadId, includeMainContext);
  }

  /// 停止单条侧问的流式生成并保留已输出内容。
  Future<void> stop(String threadId) async {
    final run = _runs[threadId];
    if (run == null) return;
    run.requestCancel();
    run.flushTimer?.cancel();
    run.flushTimer = null;
    try {
      await run.subscription?.cancel();
    } catch (_) {
      // 忽略取消底层流时的传输异常。
    }
    if (!run.done.isCompleted) {
      await run.done.future;
    }
  }

  /// 停止指定主会话下的全部运行中侧问（删除会话前调用，避免写入竞态）。
  Future<void> stopConversation(String conversationId) async {
    final targets = _runs.values
        .where((run) => run.conversationId == conversationId)
        .map((run) => run.threadId)
        .toList();
    for (final threadId in targets) {
      await stop(threadId);
    }
  }

  Future<void> deleteThread(String threadId) async {
    await stop(threadId);
    final sideAskRepo = await ref.read(sideAskRepositoryProvider.future);
    await sideAskRepo.deleteThread(threadId);
  }

  Future<ProviderRuntimeCredentials> _resolveRequiredCredentials(
    ChatModelSelection selection,
  ) async {
    final credentials = await ref
        .read(providerCredentialResolverProvider)
        .resolve(selection.profile);
    if (selection.profile.requiresKey && credentials.apiKey.trim().isEmpty) {
      throw const OperationFailure('当前服务商尚未配置 API Key，请先前往设置填写');
    }
    return credentials;
  }

  void _startRun({
    required SideAskThread thread,
    required String assistantMessageId,
    required ChatModelSelection selection,
    required ProviderRuntimeCredentials credentials,
    required SideAskRepository sideAskRepo,
  }) {
    final run = _ActiveSideAskRun(
      threadId: thread.id,
      conversationId: thread.conversationId,
      assistantMessageId: assistantMessageId,
    );
    _runs[thread.id] = run;
    if (ref.mounted) {
      state = {
        ...state,
        thread.id: SideAskLiveStream(
          threadId: thread.id,
          conversationId: thread.conversationId,
          assistantMessageId: assistantMessageId,
        ),
      };
    }
    unawaited(
      _executeStream(
        run: run,
        thread: thread,
        selection: selection,
        credentials: credentials,
        sideAskRepo: sideAskRepo,
      ),
    );
  }

  Future<void> _executeStream({
    required _ActiveSideAskRun run,
    required SideAskThread thread,
    required ChatModelSelection selection,
    required ProviderRuntimeCredentials credentials,
    required SideAskRepository sideAskRepo,
  }) async {
    final texts = <String, StringBuffer>{};
    final reasonings = <String, StringBuffer>{};
    var streamComplete = false;
    String? errorMessage;
    Object? createdProvider;

    String currentText() => texts.values.map((b) => b.toString()).join('\n');
    String currentReasoning() =>
        reasonings.values.map((b) => b.toString()).join('\n');

    void publishLive({bool immediate = false}) {
      if (!ref.mounted || run.finished) return;
      void commit() {
        run.flushTimer?.cancel();
        run.flushTimer = null;
        if (!ref.mounted || run.finished) return;
        final existing = state[run.threadId];
        if (existing == null) return;
        state = {
          ...state,
          run.threadId: existing.copyWith(
            content: currentText(),
            reasoning: currentReasoning(),
          ),
        };
      }

      if (immediate) {
        commit();
      } else {
        run.flushTimer ??= Timer(_flushInterval, commit);
      }
    }

    try {
      final history = await sideAskRepo.getMessages(thread.id);
      if (run.cancelled || !ref.mounted) return;

      final mainExcerpt = thread.includeMainContext
          ? await _buildMainConversationExcerpt(thread.conversationId)
          : null;
      if (run.cancelled || !ref.mounted) return;

      final requestMessages = <ResolvedMessage>[];
      for (final msg in history) {
        if (msg.id == run.assistantMessageId) continue;
        final body = msg.content.trim();
        if (body.isEmpty) continue;
        requestMessages.add(
          ResolvedMessage(
            role: msg.isUser ? ChatRole.user : ChatRole.assistant,
            parts: [ResolvedText(body)],
          ),
        );
      }

      final systemPrompt = _buildSystemPrompt(mainExcerpt);
      final configuredModel = selection.profile.models
          .where((m) => m.id == selection.model)
          .firstOrNull;
      final request = ChatRequest(
        cacheScope: 'side:${thread.id}',
        modelId: selection.model,
        systemPrompt: systemPrompt,
        messages: requestMessages,
        reasoningEffort: selection.supportsReasoning
            ? selection.effort
            : ReasoningEffort.off,
        temperature: configuredModel?.temperature,
        topP: configuredModel?.topP,
        maxOutputTokens: configuredModel?.maxOutputTokens,
        extraBody: configuredModel?.extraBody,
      );

      final provider = buildAiProviderWithCredentials(
        ref.read(aiProviderFactoryProvider),
        selection.profile,
        credentials,
      );
      createdProvider = provider;

      final streamEnded = Completer<void>();
      var emittedFirstToken = false;

      void completeStream() {
        if (!streamEnded.isCompleted) streamEnded.complete();
      }

      unawaited(run.cancelSignal.future.then((_) => completeStream()));

      run.subscription = provider
          .streamChat(request)
          .listen(
            (chunk) {
              if (run.cancelled) {
                completeStream();
                return;
              }
              var changed = false;
              switch (chunk) {
                case PartStart(
                  :final partId,
                  kind: PartKind.text,
                  :final initialContent,
                ):
                  texts.putIfAbsent(
                    partId,
                    () => StringBuffer(initialContent ?? ''),
                  );
                  changed = initialContent != null && initialContent.isNotEmpty;
                case TextDelta(:final partId, :final text):
                  texts.putIfAbsent(partId, StringBuffer.new).write(text);
                  changed = text.isNotEmpty;
                case PartEnd(:final partId, part: TextPart(:final text)):
                  texts[partId] = StringBuffer(text);
                  changed = true;
                case PartStart(
                  :final partId,
                  kind: PartKind.reasoning,
                  :final initialContent,
                ):
                  reasonings.putIfAbsent(
                    partId,
                    () => StringBuffer(initialContent ?? ''),
                  );
                  changed = initialContent != null && initialContent.isNotEmpty;
                case ReasoningDelta(:final partId, :final text):
                  reasonings.putIfAbsent(partId, StringBuffer.new).write(text);
                  changed = text.isNotEmpty;
                case PartEnd(
                  :final partId,
                  part: ReasoningPart(:final publicText),
                ):
                  reasonings[partId] = StringBuffer(publicText);
                  changed = true;
                case ResponseError(:final error):
                  errorMessage = error.displayMessage(
                    apiKey: credentials.apiKey,
                    extraSecrets: credentials.redactionSecrets,
                  );
                  completeStream();
                case ResponseEnd(:final complete):
                  streamComplete = complete;
                  completeStream();
                case UsageChunk():
                case ResponseModel():
                case ToolCallDelta():
                case ProviderDelta():
                case PartStart():
                case PartEnd():
                  break;
              }
              if (changed) {
                if (!emittedFirstToken) {
                  emittedFirstToken = true;
                  publishLive(immediate: true);
                } else {
                  publishLive();
                }
              }
            },
            onError: (Object error, StackTrace _) {
              errorMessage = switch (error) {
                ProviderError() => error.displayMessage(
                  apiKey: credentials.apiKey,
                  extraSecrets: credentials.redactionSecrets,
                ),
                Failure() => error.userMessage,
                _ => '请求失败，请检查网络或服务商配置',
              };
              completeStream();
            },
            onDone: completeStream,
            cancelOnError: true,
          );

      await streamEnded.future;
    } catch (error) {
      errorMessage = error is Failure ? error.userMessage : '请求失败，请重试';
    } finally {
      run.finished = true;
      run.flushTimer?.cancel();
      run.flushTimer = null;
      try {
        await run.subscription?.cancel();
      } catch (_) {}
      run.subscription = null;
      if (createdProvider is AiProvider) {
        closeAiProvider(createdProvider);
      }

      final finalText = currentText();
      final finalReasoning = currentReasoning();
      late SideAskMessageStatus finalStatus;
      String? persistedError;

      if (run.cancelled) {
        finalStatus = SideAskMessageStatus.cancelled;
      } else if (errorMessage != null) {
        finalStatus = SideAskMessageStatus.failed;
        persistedError = errorMessage;
      } else if (finalText.trim().isEmpty && finalReasoning.trim().isEmpty) {
        finalStatus = SideAskMessageStatus.failed;
        persistedError = '模型未返回可见回复内容';
      } else if (!streamComplete && finalText.trim().isEmpty) {
        finalStatus = SideAskMessageStatus.failed;
        persistedError = '回复意外中断，请重试';
      } else {
        finalStatus = SideAskMessageStatus.completed;
      }

      try {
        await sideAskRepo.updateMessage(
          run.assistantMessageId,
          threadId: run.threadId,
          content: finalText,
          reasoning: finalReasoning.trim().isEmpty ? null : finalReasoning,
          status: finalStatus,
          errorMessage: persistedError,
        );
      } catch (error) {
        AppLogger.warning('落盘侧问结果失败（可能所属会话已删除，${error.runtimeType}）');
      }

      if (identical(_runs[run.threadId], run)) {
        _runs.remove(run.threadId);
        if (ref.mounted && state.containsKey(run.threadId)) {
          final next = {...state}..remove(run.threadId);
          state = next;
        }
      }
      if (!run.done.isCompleted) {
        run.done.complete();
      }
    }
  }

  String _buildSystemPrompt(String? mainExcerpt) {
    final buffer = StringBuffer('你正在主对话旁的独立侧问标签中回答用户追问。回答直接围绕当前侧问展开，保持清晰简洁。');
    if (mainExcerpt != null && mainExcerpt.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln()
        ..writeln('当前主对话的最近节选（仅供参考）：')
        ..write(mainExcerpt);
    }
    return buffer.toString();
  }

  /// 只读提取主对话当前分支的最近文本节选，供侧问参考，绝不修改主对话数据。
  Future<String?> _buildMainConversationExcerpt(String conversationId) async {
    try {
      final conversations = await ref.read(
        conversationRepositoryProvider.future,
      );
      final thread = await conversations.getThread(conversationId);
      if (thread == null || thread.branch.isEmpty) return null;

      final visibleTurns = <ChatMessage>[];
      for (final msg in thread.branch) {
        if (msg.role != ChatRole.user && msg.role != ChatRole.assistant) {
          continue;
        }
        if (msg.text.trim().isEmpty) continue;
        visibleTurns.add(msg);
      }
      if (visibleTurns.isEmpty) return null;

      final recent = visibleTurns.length > _maxMainTurns
          ? visibleTurns.sublist(visibleTurns.length - _maxMainTurns)
          : visibleTurns;
      final lines = <String>[];
      var remaining = _maxExcerptChars;
      for (final msg in recent) {
        if (remaining <= 0) break;
        final speaker = msg.role == ChatRole.user ? '用户' : '助手';
        final raw = msg.text.trim();
        final limit = remaining < _maxTurnChars ? remaining : _maxTurnChars;
        final clipped = _clipRunes(raw, limit);
        final line = '$speaker：$clipped';
        lines.add(line);
        remaining -= line.length + 1;
      }
      return lines.isEmpty ? null : lines.join('\n');
    } catch (error) {
      AppLogger.warning('读取主对话节选失败，将按无上下文继续侧问 (${error.runtimeType})');
      return null;
    }
  }

  String _clipRunes(String text, int maxRunes) {
    final runes = text.runes.toList();
    if (runes.length <= maxRunes) return text;
    return '${String.fromCharCodes(runes.take(maxRunes))}…';
  }
}
