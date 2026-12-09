import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'virtual_display_api.g.dart';

part 'virtual_display_driver.g.dart';

/// 虚拟屏实时预览宿主事件流契约。
sealed class VirtualDisplayDriverEvent {
  const VirtualDisplayDriverEvent();
}

final class VirtualDisplayStateChangedEvent extends VirtualDisplayDriverEvent {
  const VirtualDisplayStateChangedEvent(this.state);
  final VirtualDisplayPreviewState state;
}

final class VirtualDisplayActionCueEvent extends VirtualDisplayDriverEvent {
  const VirtualDisplayActionCueEvent(this.cue);
  final VirtualDisplayActionCue cue;
}

final class VirtualDisplayReturnToWorkbenchEvent
    extends VirtualDisplayDriverEvent {
  const VirtualDisplayReturnToWorkbenchEvent();
}

/// 虚拟屏实时预览跨端桥接边界，支持测试注入内存实现。
abstract interface class VirtualDisplayDriver {
  Stream<VirtualDisplayDriverEvent> get events;

  Future<VirtualDisplayPreviewState> getState();

  Future<VirtualDisplayReply> setWorkbenchVisible({
    required bool visible,
    required bool darkTheme,
  });

  Future<VirtualDisplayReply> enterFloating({required bool darkTheme});

  Future<VirtualDisplayReply> exitFloating({required bool returnToWorkbench});

  Future<VirtualDisplayReply> launchApp({
    required String ownerId,
    required String packageName,
  });

  Future<VirtualDisplayReply> closeInteractive({String? ownerId});

  void injectTouch({required int action, required double x, required double y});

  void injectKey(String key);

  void setTheme({required bool darkTheme});

  Future<void> dispose();
}

/// 基于 Pigeon 的 Android 虚拟屏实时预览驱动。
///
/// 职责边界：
/// - 输入：Flutter UI 的预览可见性、悬浮窗切换、应用启动、实时触控/按键与主题同步请求；
/// - 输出：类型化的 [VirtualDisplayReply] 与广播事件流 [events]；
/// - 副作用：在 Android 宿主通过 `VirtualDisplayHostApi` 调度零拷贝 GPU Surface，非支持平台安全降级。
class PigeonVirtualDisplayDriver
    implements VirtualDisplayDriver, VirtualDisplayFlutterApi {
  PigeonVirtualDisplayDriver({
    VirtualDisplayHostApi? host,
    BinaryMessenger? messenger,
    bool bindFlutterApi = true,
  }) : _host = host ?? VirtualDisplayHostApi(binaryMessenger: messenger),
       _messenger = messenger {
    if (bindFlutterApi) {
      try {
        VirtualDisplayFlutterApi.setUp(this, binaryMessenger: messenger);
        _flutterApiBound = true;
      } on Error {
        // 纯 Dart 单测无 Flutter ServicesBinding 时跳过原生回调通道绑定。
      }
    }
  }

  final VirtualDisplayHostApi _host;
  final BinaryMessenger? _messenger;
  final _events = StreamController<VirtualDisplayDriverEvent>.broadcast();
  bool _flutterApiBound = false;
  bool _disposed = false;

  @override
  Stream<VirtualDisplayDriverEvent> get events => _events.stream;

  @override
  Future<VirtualDisplayPreviewState> getState() async {
    if (_disposed || !Platform.isAndroid) return VirtualDisplayPreviewState();
    try {
      return await _host.getState();
    } on MissingPluginException {
      return VirtualDisplayPreviewState();
    } on PlatformException {
      return VirtualDisplayPreviewState();
    }
  }

  Future<VirtualDisplayReply> _guardReply(
    Future<VirtualDisplayReply> Function() call,
  ) async {
    if (_disposed) {
      return VirtualDisplayReply(ok: false, errorCode: 'disposed');
    }
    if (!Platform.isAndroid) {
      return VirtualDisplayReply(
        ok: false,
        errorCode: 'unsupported',
        message: '当前平台不支持 Android 虚拟屏实时预览',
      );
    }
    try {
      return await call();
    } on MissingPluginException {
      return VirtualDisplayReply(
        ok: false,
        errorCode: 'unsupported',
        message: '当前平台不支持 Android 虚拟屏实时预览',
      );
    } on PlatformException catch (error) {
      return VirtualDisplayReply(
        ok: false,
        errorCode: error.code,
        message: error.message ?? '虚拟屏服务暂不可用',
      );
    }
  }

  @override
  Future<VirtualDisplayReply> setWorkbenchVisible({
    required bool visible,
    required bool darkTheme,
  }) => _guardReply(() => _host.setWorkbenchVisible(visible, darkTheme));

  @override
  Future<VirtualDisplayReply> enterFloating({required bool darkTheme}) =>
      _guardReply(() => _host.enterFloating(darkTheme));

  @override
  Future<VirtualDisplayReply> exitFloating({required bool returnToWorkbench}) =>
      _guardReply(() => _host.exitFloating(returnToWorkbench));

  @override
  Future<VirtualDisplayReply> launchApp({
    required String ownerId,
    required String packageName,
  }) => _guardReply(() => _host.launchApp(ownerId, packageName));

  @override
  Future<VirtualDisplayReply> closeInteractive({String? ownerId}) =>
      _guardReply(() => _host.closeInteractive(ownerId));

  @override
  void injectTouch({
    required int action,
    required double x,
    required double y,
  }) {
    if (_disposed) return;
    unawaited(
      _host
          .injectTouch(action, x, y)
          .catchError((Object _) {}, test: (_) => true),
    );
  }

  @override
  void injectKey(String key) {
    if (_disposed) return;
    unawaited(
      _host.injectKey(key).catchError((Object _) {}, test: (_) => true),
    );
  }

  @override
  void setTheme({required bool darkTheme}) {
    if (_disposed) return;
    unawaited(
      _host.setTheme(darkTheme).catchError((Object _) {}, test: (_) => true),
    );
  }

  @override
  void onStateChanged(VirtualDisplayPreviewState state) {
    if (!_disposed && !_events.isClosed) {
      _events.add(VirtualDisplayStateChangedEvent(state));
    }
  }

  @override
  void onActionCue(VirtualDisplayActionCue cue) {
    if (!_disposed && !_events.isClosed) {
      _events.add(VirtualDisplayActionCueEvent(cue));
    }
  }

  @override
  void onReturnToWorkbenchRequested() {
    if (!_disposed && !_events.isClosed) {
      _events.add(const VirtualDisplayReturnToWorkbenchEvent());
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_flutterApiBound) {
      VirtualDisplayFlutterApi.setUp(null, binaryMessenger: _messenger);
    }
    await _events.close();
  }
}

@Riverpod(keepAlive: true)
VirtualDisplayDriver virtualDisplayDriver(Ref ref) {
  final driver = PigeonVirtualDisplayDriver();
  ref.onDispose(() => unawaited(driver.dispose()));
  return driver;
}
