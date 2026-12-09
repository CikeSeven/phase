import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/generating_send_mode.dart';

part 'generating_send_mode_controller.g.dart';

/// 消息生成期间的发送按钮模式：默认单击排队、长按引导，持久化到 shared_preferences。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class GeneratingSendModeController extends _$GeneratingSendModeController {
  @override
  GeneratingSendMode build() {
    return ref.watch(settingsStorageProvider).readGeneratingSendMode();
  }

  Future<void> setMode(GeneratingSendMode mode) async {
    await ref.read(settingsStorageProvider).writeGeneratingSendMode(mode);
    state = mode;
  }
}
