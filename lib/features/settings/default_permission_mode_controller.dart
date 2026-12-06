import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/permission_mode.dart';

part 'default_permission_mode_controller.g.dart';

/// 新建会话的默认权限模式：默认审批，修改后持久化到 shared_preferences。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class DefaultPermissionModeController
    extends _$DefaultPermissionModeController {
  @override
  PermissionMode build() {
    return ref.watch(settingsStorageProvider).readDefaultPermissionMode();
  }

  Future<void> setDefaultMode(PermissionMode mode) async {
    await ref.read(settingsStorageProvider).writeDefaultPermissionMode(mode);
    state = mode;
  }
}
