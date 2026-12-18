import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/conversation_mode.dart';

part 'default_conversation_mode_controller.g.dart';

/// 普通新会话的默认对话模式：默认 Agent，修改后持久化到 shared_preferences。
///
/// 项目内新建会话独立默认 Agent；已有会话保留各自持久化的模式。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class DefaultConversationModeController
    extends _$DefaultConversationModeController {
  @override
  ConversationMode build() {
    return ref.watch(settingsStorageProvider).readDefaultConversationMode();
  }

  Future<void> setDefaultMode(ConversationMode mode) async {
    await ref.read(settingsStorageProvider).writeDefaultConversationMode(mode);
    state = mode;
  }
}
