import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../error/failure.dart';
import 'media_player_api.g.dart';

export 'media_player_api.g.dart' show VideoPlaybackStatus, VideoPlayerState;

/// 跨端本地视频播放后端抽象：Android 走 Pigeon 硬件纹理播放器，测试可注入确定性假实现。
///
/// - 输入：允许访问的本地视频文件路径与播放控制指令；
/// - 输出：实时 [VideoPlayerState] 快照流与对应控制结果；
/// - 副作用：在 Android 端分配/释放 `SurfaceProducer` 纹理、解码器与音频焦点。
abstract interface class LocalVideoPlayerBackend {
  Future<VideoPlayerState> openVideo(String path, {bool autoPlay = true});
  Future<void> play(String playerId);
  Future<void> pause(String playerId);
  Future<VideoPlayerState> seekTo(String playerId, int positionMs);
  Future<void> setMuted(String playerId, bool muted);
  Future<void> setSpeed(String playerId, double speed);
  Stream<VideoPlayerState> stateStream(String playerId);
  Future<void> disposePlayer(String playerId);
}

@visibleForTesting
LocalVideoPlayerBackend? debugLocalVideoPlayerBackendOverride;

LocalVideoPlayerBackend get localVideoPlayerBackend =>
    debugLocalVideoPlayerBackendOverride ??
    _PigeonLocalVideoPlayerBackend.instance;

class _PigeonLocalVideoPlayerBackend
    implements LocalVideoPlayerBackend, MediaPlayerFlutterApi {
  _PigeonLocalVideoPlayerBackend._() {
    MediaPlayerFlutterApi.setUp(this);
  }

  static final _PigeonLocalVideoPlayerBackend instance =
      _PigeonLocalVideoPlayerBackend._();

  final MediaPlayerHostApi _host = MediaPlayerHostApi();
  final Map<String, StreamController<VideoPlayerState>> _controllers = {};

  StreamController<VideoPlayerState> _controllerFor(String playerId) =>
      _controllers.putIfAbsent(
        playerId,
        () => StreamController<VideoPlayerState>.broadcast(),
      );

  @override
  void onStateChanged(VideoPlayerState state) {
    final controller = _controllers[state.playerId];
    if (controller != null && !controller.isClosed) {
      controller.add(state);
    }
  }

  @override
  Future<VideoPlayerState> openVideo(
    String path, {
    bool autoPlay = true,
  }) async {
    if (!Platform.isAndroid) {
      throw const OperationFailure('当前平台暂不支持应用内视频播放，可使用其他应用打开');
    }
    try {
      final state = await _host.openVideo(path, autoPlay);
      _controllerFor(state.playerId);
      return state;
    } on PlatformException catch (error) {
      throw OperationFailure(
        error.message?.trim().isNotEmpty == true
            ? error.message!
            : '无法加载该视频，可尝试使用其他应用打开',
      );
    } on MissingPluginException {
      throw const OperationFailure('当前设备暂不支持应用内视频播放，可使用其他应用打开');
    }
  }

  @override
  Future<void> play(String playerId) async {
    if (!Platform.isAndroid) return;
    try {
      await _host.play(playerId);
    } on PlatformException {
      // 状态流会回传错误或当前态。
    }
  }

  @override
  Future<void> pause(String playerId) async {
    if (!Platform.isAndroid) return;
    try {
      await _host.pause(playerId);
    } on PlatformException {
      // 忽略已释放播放器的暂停调用。
    }
  }

  @override
  Future<VideoPlayerState> seekTo(String playerId, int positionMs) async {
    if (!Platform.isAndroid) {
      throw const OperationFailure('当前平台不支持进度定位');
    }
    try {
      return await _host.seekTo(playerId, positionMs);
    } on PlatformException catch (error) {
      throw OperationFailure(
        error.message?.trim().isNotEmpty == true ? error.message! : '定位进度失败',
      );
    }
  }

  @override
  Future<void> setMuted(String playerId, bool muted) async {
    if (!Platform.isAndroid) return;
    try {
      await _host.setMuted(playerId, muted);
    } on PlatformException {
      // 忽略已释放播放器调用。
    }
  }

  @override
  Future<void> setSpeed(String playerId, double speed) async {
    if (!Platform.isAndroid) return;
    try {
      await _host.setSpeed(playerId, speed);
    } on PlatformException {
      // 忽略已释放播放器调用。
    }
  }

  @override
  Stream<VideoPlayerState> stateStream(String playerId) =>
      _controllerFor(playerId).stream;

  @override
  Future<void> disposePlayer(String playerId) async {
    final controller = _controllers.remove(playerId);
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
    if (!Platform.isAndroid) return;
    try {
      await _host.disposePlayer(playerId);
    } on Object {
      // 销毁阶段忽略宿主通道异常，避免阻塞路由退出。
    }
  }
}
