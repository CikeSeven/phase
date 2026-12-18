import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/model_selection.dart';
import '../memory/memory_embedding_service.dart';

part 'model_routing_controller.g.dart';

/// 按任务用途的模型路由状态（摘要与标题、子代理、记忆整理、记忆向量及默认轮次上限）。
@Riverpod(
  keepAlive: true,
  dependencies: [settingsStorage, memoryEmbeddingService],
)
class ModelRoutingController extends _$ModelRoutingController {
  @override
  ModelRoutingConfig build() {
    return ref.watch(settingsStorageProvider).readModelRouting();
  }

  Future<void> setRoleModel(
    ModelRoutingRole role,
    ModelSelection? selection,
  ) async {
    if (role == ModelRoutingRole.memoryEmbedding) {
      await setMemoryEmbedding(
        selection: selection,
        outputDimension: selection == null
            ? null
            : state.memoryEmbeddingOutputDimension,
      );
      return;
    }
    final storage = ref.read(settingsStorageProvider);
    final next = state.withBinding(role, selection);
    await storage.writeModelRouting(next);
    state = next;
  }

  /// 更新或清空记忆向量模型与可选输出维度；变更时递增配置版本并使查询缓存与在途回填失效。
  Future<void> setMemoryEmbedding({
    required ModelSelection? selection,
    int? outputDimension,
  }) async {
    final normalizedSelection = selection == null
        ? null
        : ModelSelection(
            profileId: selection.profileId.trim(),
            modelId: selection.modelId.trim(),
          );
    final effectiveSelection =
        (normalizedSelection == null ||
            normalizedSelection.profileId.isEmpty ||
            normalizedSelection.modelId.isEmpty)
        ? null
        : normalizedSelection;
    final effectiveDim =
        (effectiveSelection == null ||
            outputDimension == null ||
            outputDimension <= 0)
        ? null
        : outputDimension;

    final prev = state.memoryEmbedding;
    final selectionChanged =
        prev?.profileId != effectiveSelection?.profileId ||
        prev?.modelId != effectiveSelection?.modelId;
    final dimChanged = state.memoryEmbeddingOutputDimension != effectiveDim;
    if (!selectionChanged && !dimChanged) return;

    final storage = ref.read(settingsStorageProvider);
    final next = state.copyWith(
      memoryEmbedding: effectiveSelection,
      clearMemoryEmbedding: effectiveSelection == null,
      memoryEmbeddingOutputDimension: effectiveDim,
      clearMemoryEmbeddingOutputDimension: effectiveDim == null,
      embeddingConfigVersion: state.embeddingConfigVersion + 1,
    );
    await storage.writeModelRouting(next);
    state = next;
    _invalidateEmbeddingCacheAndPending();
  }

  Future<void> setSubagentDefaultMaxTurns(int maxTurns) async {
    final storage = ref.read(settingsStorageProvider);
    final next = state.copyWith(subagentDefaultMaxTurns: maxTurns);
    await storage.writeModelRouting(next);
    state = next;
  }

  /// 路由切换或清空后立即取消在途向量请求、清空查询缓存并递增代次，拒绝迟到结果写回。
  void _invalidateEmbeddingCacheAndPending() {
    if (!ref.exists(memoryEmbeddingServiceProvider)) return;
    final loaded = ref.read(memoryEmbeddingServiceProvider).value;
    if (loaded != null) {
      loaded.invalidateCacheAndCancelPending(
        reason: 'embedding_routing_changed',
      );
      return;
    }
    unawaited(
      ref
          .read(memoryEmbeddingServiceProvider.future)
          .then(
            (service) => service.invalidateCacheAndCancelPending(
              reason: 'embedding_routing_changed',
            ),
            onError: (_, _) {},
          ),
    );
  }
}
