import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/media/local_video_player.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_media_preview_route.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/features/content/external_file_opener.dart';
import 'package:phase/features/content/video_artifact_preview.dart';
import 'package:phase/features/content/video_playback_controls.dart';

class _ControllableVideoBackend implements LocalVideoPlayerBackend {
  _ControllableVideoBackend({
    this.width = 1920,
    this.height = 1080,
    this.rotationDegrees = 0,
    this.durationMs = 90000,
    this.failFirstOpen = false,
  });

  final int width;
  final int height;
  final int rotationDegrees;
  final int durationMs;
  bool failFirstOpen;

  int openCount = 0;
  int playCount = 0;
  int pauseCount = 0;
  int disposeCount = 0;
  final List<int> seekTargets = [];
  final List<bool> muteHistory = [];
  final List<double> speedHistory = [];

  final Map<String, StreamController<VideoPlayerState>> _streams = {};
  final Map<String, VideoPlayerState> _states = {};

  void emit(VideoPlayerState next) {
    _states[next.playerId] = next;
    _streams[next.playerId]?.add(next);
  }

  @override
  Future<VideoPlayerState> openVideo(
    String path, {
    bool autoPlay = true,
  }) async {
    openCount++;
    if (failFirstOpen) {
      failFirstOpen = false;
      throw const OperationFailure('此视频编码暂不受支持，请使用其他应用打开');
    }
    final id = 'player_$openCount';
    _streams[id] = StreamController<VideoPlayerState>.broadcast();
    final initial = VideoPlayerState(
      playerId: id,
      status: autoPlay
          ? VideoPlaybackStatus.playing
          : VideoPlaybackStatus.paused,
      textureId: 40 + openCount,
      width: width,
      height: height,
      rotationDegrees: rotationDegrees,
      durationMs: durationMs,
      positionMs: 0,
      speed: 1.0,
      muted: false,
    );
    _states[id] = initial;
    return initial;
  }

  @override
  Future<void> play(String playerId) async {
    playCount++;
    final current = _states[playerId]!;
    emit(
      VideoPlayerState(
        playerId: playerId,
        status: VideoPlaybackStatus.playing,
        textureId: current.textureId,
        width: current.width,
        height: current.height,
        rotationDegrees: current.rotationDegrees,
        durationMs: current.durationMs,
        positionMs: current.positionMs,
        speed: current.speed,
        muted: current.muted,
      ),
    );
  }

  @override
  Future<void> pause(String playerId) async {
    pauseCount++;
    final current = _states[playerId]!;
    emit(
      VideoPlayerState(
        playerId: playerId,
        status: VideoPlaybackStatus.paused,
        textureId: current.textureId,
        width: current.width,
        height: current.height,
        rotationDegrees: current.rotationDegrees,
        durationMs: current.durationMs,
        positionMs: current.positionMs,
        speed: current.speed,
        muted: current.muted,
      ),
    );
  }

  @override
  Future<VideoPlayerState> seekTo(String playerId, int positionMs) async {
    seekTargets.add(positionMs);
    final current = _states[playerId]!;
    final updated = VideoPlayerState(
      playerId: playerId,
      status: current.status,
      textureId: current.textureId,
      width: current.width,
      height: current.height,
      rotationDegrees: current.rotationDegrees,
      durationMs: current.durationMs,
      positionMs: positionMs,
      speed: current.speed,
      muted: current.muted,
    );
    emit(updated);
    return updated;
  }

  @override
  Future<void> setMuted(String playerId, bool muted) async {
    muteHistory.add(muted);
    final current = _states[playerId]!;
    emit(
      VideoPlayerState(
        playerId: playerId,
        status: current.status,
        textureId: current.textureId,
        width: current.width,
        height: current.height,
        rotationDegrees: current.rotationDegrees,
        durationMs: current.durationMs,
        positionMs: current.positionMs,
        speed: current.speed,
        muted: muted,
      ),
    );
  }

  @override
  Future<void> setSpeed(String playerId, double speed) async {
    speedHistory.add(speed);
    final current = _states[playerId]!;
    emit(
      VideoPlayerState(
        playerId: playerId,
        status: current.status,
        textureId: current.textureId,
        width: current.width,
        height: current.height,
        rotationDegrees: current.rotationDegrees,
        durationMs: current.durationMs,
        positionMs: current.positionMs,
        speed: speed,
        muted: current.muted,
      ),
    );
  }

  @override
  Stream<VideoPlayerState> stateStream(String playerId) =>
      _streams[playerId]?.stream ?? const Stream.empty();

  @override
  Future<void> disposePlayer(String playerId) async {
    disposeCount++;
    _states.remove(playerId);
    await _streams.remove(playerId)?.close();
  }
}

class _StubExternalOpener implements ExternalFileOpenerPlatform {
  int callCount = 0;

  @override
  Future<ExternalFileOpenOutcome> openFile({
    required File file,
    required String fileName,
    required String mimeType,
  }) async {
    callCount++;
    return const ExternalFileOpenOutcome(status: ExternalFileOpenStatus.opened);
  }
}

Widget _wrapApp(Widget home, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      home: home,
    );

void main() {
  late Directory tempDir;
  late File mp4File;
  late Attachment videoAttachment;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_video_preview_test_');
    mp4File = File(p.join(tempDir.path, 'Still-in-motion_Play.mp4'))
      ..writeAsBytesSync(List<int>.filled(4096, 1));
    videoAttachment = Attachment(
      id: 'vid_1',
      kind: AttachmentKind.video,
      name: 'Still-in-motion_Play.mp4',
      mimeType: 'video/mp4',
      size: 34 * 1024 * 1024,
      localPath: mp4File.path,
      createdAt: DateTime(2026),
    );
  });

  tearDown(() {
    debugLocalVideoPlayerBackendOverride = null;
    debugExternalFileOpenerOverride = null;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('formatVideoDuration 与 formatPlaybackSpeed 格式化准确', () {
    expect(formatVideoDuration(0), '00:00');
    expect(formatVideoDuration(65000), '01:05');
    expect(formatVideoDuration(3661000), '1:01:01');
    expect(formatPlaybackSpeed(1.0), '1×');
    expect(formatPlaybackSpeed(1.25), '1.25×');
    expect(formatPlaybackSpeed(1.5), '1.5×');
    expect(formatPlaybackSpeed(2.0), '2×');
  });

  testWidgets('视频预览页支持播放/暂停、静音、倍速、全屏切换并在关闭时释放播放器（浅深主题）', (tester) async {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      final backend = _ControllableVideoBackend(
        width: 1080,
        height: 1920,
        rotationDegrees: 90,
        durationMs: 90000,
      );
      debugLocalVideoPlayerBackendOverride = backend;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showAppMediaPreview<void>(
                    context: context,
                    builder: (_) =>
                        VideoArtifactPreviewPage(attachment: videoAttachment),
                  ),
                  child: const Text('打开视频'),
                ),
              ),
            ),
          ),
          brightness: brightness,
        ),
      );

      await tester.tap(find.text('打开视频'));
      await tester.pumpAndSettle();

      expect(find.text('Still-in-motion_Play.mp4'), findsOneWidget);
      expect(find.text('1920×1080 · 34.0 MB'), findsOneWidget);
      expect(find.byType(Texture), findsOneWidget);
      expect(find.text('01:30'), findsOneWidget);

      // 旋转角度 90° 对应 1 个 quarterTurn。
      final rotated = tester.widget<RotatedBox>(
        find.ancestor(
          of: find.byType(Texture),
          matching: find.byType(RotatedBox),
        ),
      );
      expect(rotated.quarterTurns, 1);

      // 暂停 -> 恢复播放。
      await tester.tap(find.byKey(const ValueKey('video-play-pause')));
      await tester.pump();
      expect(backend.pauseCount, 1);
      expect(find.byKey(const ValueKey('video-center-play')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-play-pause')));
      await tester.pump();
      expect(backend.playCount, 1);

      // 静音切换。
      await tester.tap(find.byKey(const ValueKey('video-mute-toggle')));
      await tester.pump();
      expect(backend.muteHistory, [true]);

      // 倍速切换：1× -> 1.25×。
      await tester.tap(find.byKey(const ValueKey('video-speed-button')));
      await tester.pump();
      expect(backend.speedHistory, [1.25]);
      expect(find.text('1.25×'), findsOneWidget);

      // 进入全屏再退出，全程复用同一个底层播放器实例。
      await tester.tap(find.byKey(const ValueKey('video-fullscreen-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('video-fullscreen-back')),
        findsOneWidget,
      );
      expect(backend.openCount, 1);

      await tester.tap(find.byKey(const ValueKey('video-fullscreen-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('media-preview-close')), findsOneWidget);

      // 关闭预览页 -> 释放原生播放器资源。
      await tester.tap(find.byKey(const ValueKey('media-preview-close')));
      await tester.pumpAndSettle();
      expect(backend.disposeCount, 1);
    }
  });

  testWidgets('视频解码失败时展示错误说明、支持用其他应用打开或重试恢复播放', (tester) async {
    final backend = _ControllableVideoBackend(failFirstOpen: true);
    final opener = _StubExternalOpener();
    debugLocalVideoPlayerBackendOverride = backend;
    debugExternalFileOpenerOverride = opener;

    await tester.pumpWidget(
      _wrapApp(
        Scaffold(body: VideoArtifactPreviewPage(attachment: videoAttachment)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('此视频编码暂不受支持，请使用其他应用打开'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('video-error-open-external')));
    await tester.pump();
    expect(opener.callCount, 1);

    // 点击重试后第二次打开成功。
    await tester.tap(find.byKey(const ValueKey('video-error-retry')));
    await tester.pumpAndSettle();
    expect(backend.openCount, 2);
    expect(find.byType(Texture), findsOneWidget);
  });
}
