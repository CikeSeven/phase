import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/settings_storage.dart';
import '../execution/channel_driver.dart';

part 'live_island_controller.g.dart';

/// 灵动岛（Android 16+ 实时动态）应用内开关：默认开启，变更后同步持久化与原生宿主。
@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class LiveIslandController extends _$LiveIslandController {
  @override
  bool build() {
    return ref.watch(settingsStorageProvider).readLiveIslandEnabled();
  }

  Future<void> setEnabled(bool enabled) async {
    await ref.read(settingsStorageProvider).writeLiveIslandEnabled(enabled);
    state = enabled;
    syncToNative(enabled);
  }

  void syncToNative([bool? value]) {
    final driver = ref.read(channelDriverProvider);
    if ((kIsWeb || !Platform.isAndroid) && driver is PigeonChannelDriver) {
      return;
    }
    unawaited(
      driver.setLiveIslandEnabled(value ?? state).catchError((Object _) {}),
    );
  }
}
