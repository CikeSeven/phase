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

/// 本地视频元数据探测结果（对应 OpenAI Responses `video_metadata_call_output`）。
class NativeVideoMetadata {
  NativeVideoMetadata({
    required this.durationSeconds,
    required this.width,
    required this.height,
    required this.sourceFps,
    required this.hasAudio,
  });

  double durationSeconds;
  int width;
  int height;
  double sourceFps;
  bool hasAudio;
}

/// 本地视频区间读取请求（对应 OpenAI Responses `video_read_call`）。
class NativeVideoReadRequest {
  NativeVideoReadRequest({
    required this.path,
    required this.outputDir,
    required this.startSeconds,
    required this.endSeconds,
    required this.includeFrames,
    this.fps,
    this.cropX,
    this.cropY,
    this.cropWidth,
    this.cropHeight,
    this.targetWidth,
    this.targetHeight,
    required this.includeAudio,
    this.maxFrames = 128,
  });

  String path;
  String outputDir;
  double startSeconds;
  double endSeconds;
  bool includeFrames;
  double? fps;
  int? cropX;
  int? cropY;
  int? cropWidth;
  int? cropHeight;
  int? targetWidth;
  int? targetHeight;
  bool includeAudio;
  int maxFrames;
}

/// 单帧抽帧产物（已落盘为 JPEG 文件）。
class NativeExtractedFrame {
  NativeExtractedFrame({
    required this.timestampSeconds,
    required this.filePath,
    required this.byteLength,
  });

  double timestampSeconds;
  String filePath;
  int byteLength;
}

/// 本地视频区间提取结果。
class NativeVideoReadResponse {
  NativeVideoReadResponse({
    required this.frames,
    this.audioPath,
    this.audioStartSeconds,
    this.audioByteLength,
    this.errorMessage,
  });

  List<NativeExtractedFrame?> frames;
  String? audioPath;
  double? audioStartSeconds;
  int? audioByteLength;
  String? errorMessage;
}

/// 音频转码输出（24 kHz 单声道 PCM16 WAV）。
class NativeTranscodedAudio {
  NativeTranscodedAudio({
    required this.filePath,
    required this.byteLength,
    this.durationSeconds,
    this.errorMessage,
  });

  String filePath;
  int byteLength;
  double? durationSeconds;
  String? errorMessage;
}

/// Android 原生媒体解析与抽取桥接（免 PRoot，直接走 MediaMetadataRetriever / MediaExtractor + MediaCodec）。
@HostApi()
abstract class MediaExtractHostApi {
  @async
  NativeVideoMetadata probeVideoMetadata(String path);

  @async
  NativeVideoReadResponse extractVideoSegment(NativeVideoReadRequest request);

  @async
  NativeTranscodedAudio transcodeAudioToWav(String path, String outputPath);
}
