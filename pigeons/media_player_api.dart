import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/media/media_player_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/app/xiangyue/phase/bridge/MediaPlayerApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.xiangyue.phase.bridge.media'),
    dartPackageName: 'phase',
  ),
)
/// 本地视频播放器生命周期与播放状态。
enum VideoPlaybackStatus {
  idle,
  preparing,
  ready,
  playing,
  paused,
  completed,
  error,
}

/// 单个本地视频播放器实例的实时状态快照。
class VideoPlayerState {
  VideoPlayerState({
    required this.playerId,
    required this.status,
    this.textureId,
    this.width = 0,
    this.height = 0,
    this.rotationDegrees = 0,
    this.durationMs = 0,
    this.positionMs = 0,
    this.speed = 1.0,
    this.muted = false,
    this.errorMessage,
  });

  String playerId;
  VideoPlaybackStatus status;
  int? textureId;
  int width;
  int height;
  int rotationDegrees;
  int durationMs;
  int positionMs;
  double speed;
  bool muted;
  String? errorMessage;
}

@HostApi()
abstract class MediaPlayerHostApi {
  /// 打开允许目录内的本地视频，分配零拷贝硬件纹理并完成解码器准备。
  @async
  VideoPlayerState openVideo(String path, bool autoPlay);

  void play(String playerId);
  void pause(String playerId);

  @async
  VideoPlayerState seekTo(String playerId, int positionMs);

  void setMuted(String playerId, bool muted);
  void setSpeed(String playerId, double speed);
  VideoPlayerState? getState(String playerId);
  void disposePlayer(String playerId);
}

@FlutterApi()
abstract class MediaPlayerFlutterApi {
  void onStateChanged(VideoPlayerState state);
}
