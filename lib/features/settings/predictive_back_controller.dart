import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';

part 'predictive_back_controller.g.dart';

/// 设置与助手页预测性返回预览开关：默认关闭（保持松手后水平退出），
/// 开启后恢复跟手缩略预览与向右滑出，修改后持久化到 shared_preferences。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class SettingsPredictiveBackController
    extends _$SettingsPredictiveBackController {
  @override
  bool build() {
    return ref
        .watch(settingsStorageProvider)
        .readSettingsPredictiveBackEnabled();
  }

  Future<void> setEnabled(bool enabled) async {
    await ref
        .read(settingsStorageProvider)
        .writeSettingsPredictiveBackEnabled(enabled);
    state = enabled;
  }
}
