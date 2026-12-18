import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import '../../tools/tool.dart';
import '../../web_search/web_search_controller.dart';
import '../../workspace/workspace_controller.dart';
import '../chat_controller.dart';
import '../model_selection.dart';
import 'chat_context_coordinator.dart';
import 'context_builder.dart';

part 'context_preview.g.dart';

@Riverpod(
  dependencies: [
    ChatController,
    ModelSelection,
    currentAssistant,
    conversationPermissions,
    conversationMode,
    modelCatalog,
    WebSearchController,
    chatContextCoordinator,
  ],
)
Future<ContextBuild?> contextPreview(Ref ref, String conversationId) async {
  final active = ref.watch(activeConversationProvider);
  ref.watch(conversationPermissionsProvider);
  ref.watch(conversationModeProvider);
  ref.watch(personalizationSettingsProvider);
  if (active.conversationId != conversationId) return null;
  final running = ref.watch(
    chatControllerProvider.select(
      (s) => (
        s.isGenerating,
        s.runningConversationId,
        s.contextBuild,
        s.contextConversationId,
      ),
    ),
  );
  if (running.$1) {
    return running.$2 == conversationId && running.$4 == conversationId
        ? running.$3
        : null;
  }
  // 仅空闲时重建；正文流式期间不逐字符测量、读附件或扫描统计表。
  ref.watch(
    webSearchControllerProvider.select((state) => state.value?.settings),
  );
  final selected = await ref.watch(modelSelectionProvider.future);
  if (!ref.mounted) return null;
  final thread = await ref.watch(
    conversationThreadProvider(conversationId).future,
  );
  if (!ref.mounted) return null;
  final assistant = ref.watch(currentAssistantProvider(active));
  if (selected == null || thread == null) return null;
  ref.watch(runtimeEnvironmentProvider);
  // 目录刷新后空闲预览与输入条标签随解析结果重建。
  await ref.watch(modelCatalogProvider.future);
  if (!ref.mounted) return null;
  if (assistant?.skillIds.isNotEmpty ?? false) {
    ref.watch(skillInstallationsProvider);
  }
  if (assistant?.mcpServerIds.isNotEmpty ?? false) {
    ref.watch(mcpServersProvider);
  }
  // 延迟 350ms 再执行全量上下文预算与 tiktoken 估算，且销毁时立即取消计时器：
  // 让抽屉关闭动画与新会话首帧渲染零竞争，快速连续切换会话时自动丢弃过期的预览计算。
  final defer = Completer<void>();
  final deferTimer = Timer(const Duration(milliseconds: 350), () {
    if (!defer.isCompleted) defer.complete();
  });
  ref.onDispose(() {
    deferTimer.cancel();
    if (!defer.isCompleted) defer.complete();
  });
  await defer.future;
  if (!ref.mounted) return null;
  final prepared = await ref
      .read(chatControllerProvider.notifier)
      .prepareContext(conversationId, prefetchedThread: thread);
  if (!ref.mounted || prepared == null) return null;
  final cancellation = RunCancellation();
  ref.onDispose(cancellation.cancel);
  final contexts = await ref.watch(chatContextCoordinatorProvider.future);
  if (!ref.mounted || cancellation.isCancelled) return null;
  return contexts.measure(prepared, cancellation);
}

/// 供「上下文调试 → 下一轮预览」使用的严格只读预览 Provider（不写库、不调模型、不崩预算异常）。
@Riverpod(
  dependencies: [
    ChatController,
    ModelSelection,
    conversationPermissions,
    conversationMode,
    modelCatalog,
    WebSearchController,
    chatContextCoordinator,
  ],
)
Future<NextTurnContextPreview?> nextTurnContextPreview(
  Ref ref,
  String conversationId,
) async {
  ref.watch(conversationPermissionsProvider);
  ref.watch(conversationModeProvider);
  ref.watch(personalizationSettingsProvider);
  ref.watch(
    webSearchControllerProvider.select((state) => state.value?.settings),
  );
  final selected = await ref.watch(modelSelectionProvider.future);
  if (!ref.mounted || selected == null) return null;
  final thread = await ref.watch(
    conversationThreadProvider(conversationId).future,
  );
  if (!ref.mounted || thread == null || thread.currentMessageId == null) {
    return null;
  }
  await ref.watch(modelCatalogProvider.future);
  if (!ref.mounted) return null;
  final prepared = await ref
      .read(chatControllerProvider.notifier)
      .prepareContext(conversationId, prefetchedThread: thread);
  if (!ref.mounted || prepared == null) return null;
  final cancellation = RunCancellation();
  ref.onDispose(cancellation.cancel);
  final contexts = await ref.watch(chatContextCoordinatorProvider.future);
  if (!ref.mounted || cancellation.isCancelled) return null;
  return contexts.previewNextTurn(prepared, cancellation);
}
