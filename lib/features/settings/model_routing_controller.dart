import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/model_selection.dart';

part 'model_routing_controller.g.dart';

/// 按任务用途的模型路由状态（摘要与标题、子代理及默认轮次上限）。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class ModelRoutingController extends _$ModelRoutingController {
  @override
  ModelRoutingConfig build() {
    return ref.watch(settingsStorageProvider).readModelRouting();
  }

  Future<void> setRoleModel(
    ModelRoutingRole role,
    ModelSelection? selection,
  ) async {
    final storage = ref.read(settingsStorageProvider);
    final next = state.withBinding(role, selection);
    await storage.writeModelRouting(next);
    state = next;
  }

  Future<void> setSubagentDefaultMaxTurns(int maxTurns) async {
    final storage = ref.read(settingsStorageProvider);
    final next = state.copyWith(subagentDefaultMaxTurns: maxTurns);
    await storage.writeModelRouting(next);
    state = next;
  }
}
