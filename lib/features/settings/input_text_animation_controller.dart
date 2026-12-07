import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';

part 'input_text_animation_controller.g.dart';

/// 聊天输入框文字输入与删除动效开关：默认开启，修改后持久化到 shared_preferences。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class InputTextAnimationController extends _$InputTextAnimationController {
  @override
  bool build() {
    return ref.watch(settingsStorageProvider).readInputTextAnimationEnabled();
  }

  Future<void> setEnabled(bool enabled) async {
    await ref
        .read(settingsStorageProvider)
        .writeInputTextAnimationEnabled(enabled);
    state = enabled;
  }
}
