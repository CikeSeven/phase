import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';

part 'generation_speed_display_controller.g.dart';

/// 聊天输入框生成速度（tok/s）展示开关：默认开启，修改后持久化到 shared_preferences。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class GenerationSpeedDisplayController
    extends _$GenerationSpeedDisplayController {
  @override
  bool build() {
    return ref
        .watch(settingsStorageProvider)
        .readGenerationSpeedDisplayEnabled();
  }

  Future<void> setEnabled(bool enabled) async {
    await ref
        .read(settingsStorageProvider)
        .writeGenerationSpeedDisplayEnabled(enabled);
    state = enabled;
  }
}
