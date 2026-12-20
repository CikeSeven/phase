import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'media_player_api.g.dart';

/// 本地视频/音频提取统一边界（OpenAI Responses `video_read` 客户端执行 + 音频容器转码）。
///
/// 职责边界：
/// - 输入：本地可读视频/音频路径、时间区间与采样选项；
/// - 输出：视频展示元数据、带时间戳的 JPEG 帧字节或 24 kHz 单声道 WAV 字节；
/// - 副作用：Android 走原生 Pigeon `MediaExtractHostApi`（免 PRoot）；桌面端调用宿主机 `ffprobe`/`ffmpeg`，
///   并在 [Directory.systemTemp] 内创建一次性临时目录，完成后立即清理。
class VideoMetadataInfo {
  const VideoMetadataInfo({
    required this.durationSeconds,
    required this.width,
    required this.height,
    required this.sourceFps,
    required this.hasAudio,
  });

  final double durationSeconds;
  final int width;
  final int height;
  final double sourceFps;
  final bool hasAudio;

  Map<String, dynamic> toOpenAiOutput() => {
    'duration_seconds': durationSeconds,
    'width': width,
    'height': height,
    'source_fps': sourceFps,
    'has_audio': hasAudio,
  };
}

class VideoFrameCrop {
  const VideoFrameCrop({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int x;
  final int y;
  final int width;
  final int height;
}

class VideoFrameSize {
  const VideoFrameSize({required this.width, required this.height});

  final int width;
  final int height;
}

class VideoSegmentReadOptions {
  const VideoSegmentReadOptions({
    required this.startSeconds,
    required this.endSeconds,
    required this.includeFrames,
    this.fps,
    this.crop,
    this.size,
    required this.includeAudio,
    this.maxFrames = 128,
  });

  final double startSeconds;
  final double endSeconds;
  final bool includeFrames;
  final double? fps;
  final VideoFrameCrop? crop;
  final VideoFrameSize? size;
  final bool includeAudio;
  final int maxFrames;
}

class ExtractedVideoFrame {
  const ExtractedVideoFrame({
    required this.timestampSeconds,
    required this.jpegBytes,
  });

  final double timestampSeconds;
  final Uint8List jpegBytes;
}

class ExtractedVideoAudio {
  const ExtractedVideoAudio({
    required this.startSeconds,
    required this.wavBytes,
  });

  final double startSeconds;
  final Uint8List wavBytes;
}

class VideoSegmentReadResult {
  const VideoSegmentReadResult({
    this.frames = const [],
    this.audio,
    this.errorMessage,
  });

  final List<ExtractedVideoFrame> frames;
  final ExtractedVideoAudio? audio;
  final String? errorMessage;

  bool get hasMedia => frames.isNotEmpty || audio != null;
}

class TranscodedAudioResult {
  const TranscodedAudioResult({
    this.wavBytes,
    this.durationSeconds,
    this.errorMessage,
  });

  final Uint8List? wavBytes;
  final double? durationSeconds;
  final String? errorMessage;
}

/// 可注入测试替身的本地音视频提取器接口。
abstract class LocalMediaExtractorBackend {
  Future<VideoMetadataInfo> probeVideoMetadata(String path);

  Future<VideoSegmentReadResult> extractVideoSegment(
    String path,
    VideoSegmentReadOptions options,
  );

  Future<TranscodedAudioResult> transcodeAudioToWav(String path);
}

class LocalMediaExtractor {
  LocalMediaExtractor._();

  static LocalMediaExtractorBackend? _override;
  static final _defaultBackend = _PlatformLocalMediaExtractor();

  @visibleForTesting
  static void setOverrideForTest(LocalMediaExtractorBackend? backend) {
    _override = backend;
  }

  static LocalMediaExtractorBackend get _active => _override ?? _defaultBackend;

  static Future<VideoMetadataInfo> probeVideoMetadata(String path) =>
      _active.probeVideoMetadata(path);

  static Future<VideoSegmentReadResult> extractVideoSegment(
    String path,
    VideoSegmentReadOptions options,
  ) => _active.extractVideoSegment(path, options);

  static Future<TranscodedAudioResult> transcodeAudioToWav(String path) =>
      _active.transcodeAudioToWav(path);
}

class _PlatformLocalMediaExtractor implements LocalMediaExtractorBackend {
  static const _maxFramesCap = 16384;
  static const _maxJpegBytes = 50 * 1024 * 1024;
  static const _maxAudioRawBytes = 36 * 1024 * 1024;

  MediaExtractHostApi? _androidApi;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  MediaExtractHostApi get _api => _androidApi ??= MediaExtractHostApi();

  @override
  Future<VideoMetadataInfo> probeVideoMetadata(String path) async {
    if (_isAndroid) {
      final raw = await _api.probeVideoMetadata(path);
      return VideoMetadataInfo(
        durationSeconds: raw.durationSeconds,
        width: raw.width,
        height: raw.height,
        sourceFps: raw.sourceFps,
        hasAudio: raw.hasAudio,
      );
    }
    return _probeWithFfprobe(path);
  }

  @override
  Future<VideoSegmentReadResult> extractVideoSegment(
    String path,
    VideoSegmentReadOptions options,
  ) async {
    final tempDir = await Directory.systemTemp.createTemp('phase_video_read_');
    try {
      if (_isAndroid) {
        final response = await _api.extractVideoSegment(
          NativeVideoReadRequest(
            path: path,
            outputDir: tempDir.path,
            startSeconds: options.startSeconds,
            endSeconds: options.endSeconds,
            includeFrames: options.includeFrames,
            fps: options.fps,
            cropX: options.crop?.x,
            cropY: options.crop?.y,
            cropWidth: options.crop?.width,
            cropHeight: options.crop?.height,
            targetWidth: options.size?.width,
            targetHeight: options.size?.height,
            includeAudio: options.includeAudio,
            maxFrames: options.maxFrames,
          ),
        );
        if (response.errorMessage != null &&
            response.errorMessage!.isNotEmpty) {
          return VideoSegmentReadResult(errorMessage: response.errorMessage);
        }
        final frames = <ExtractedVideoFrame>[];
        for (final item in response.frames) {
          if (item == null || item.filePath.isEmpty) continue;
          final f = File(item.filePath);
          if (!await f.exists()) continue;
          frames.add(
            ExtractedVideoFrame(
              timestampSeconds: item.timestampSeconds,
              jpegBytes: await f.readAsBytes(),
            ),
          );
        }
        ExtractedVideoAudio? audio;
        if (response.audioPath case final audioPath?
            when audioPath.isNotEmpty) {
          final f = File(audioPath);
          if (await f.exists()) {
            audio = ExtractedVideoAudio(
              startSeconds: response.audioStartSeconds ?? options.startSeconds,
              wavBytes: await f.readAsBytes(),
            );
          }
        }
        return VideoSegmentReadResult(frames: frames, audio: audio);
      }
      return await _extractWithFfmpeg(path, options, tempDir);
    } finally {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } on Object {
        // 忽略临时目录清理错误。
      }
    }
  }

  @override
  Future<TranscodedAudioResult> transcodeAudioToWav(String path) async {
    final tempDir = await Directory.systemTemp.createTemp('phase_audio_conv_');
    final outPath = p.join(tempDir.path, 'audio.wav');
    try {
      if (_isAndroid) {
        final res = await _api.transcodeAudioToWav(path, outPath);
        if (res.errorMessage != null && res.errorMessage!.isNotEmpty) {
          return TranscodedAudioResult(errorMessage: res.errorMessage);
        }
        if (res.filePath.isEmpty) {
          return const TranscodedAudioResult(errorMessage: '音频转码未生成输出文件');
        }
        final outFile = File(res.filePath);
        if (!await outFile.exists()) {
          return const TranscodedAudioResult(errorMessage: '音频转码输出文件丢失');
        }
        final bytes = await outFile.readAsBytes();
        return TranscodedAudioResult(
          wavBytes: bytes,
          durationSeconds: res.durationSeconds,
        );
      }
      final result = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-y',
        '-i',
        path,
        '-vn',
        '-ac',
        '1',
        '-ar',
        '24000',
        '-c:a',
        'pcm_s16le',
        '-f',
        'wav',
        outPath,
      ]);
      if (result.exitCode != 0) {
        return const TranscodedAudioResult(errorMessage: 'ffmpeg 无法解码该音频文件');
      }
      final outFile = File(outPath);
      if (!await outFile.exists()) {
        return const TranscodedAudioResult(errorMessage: '音频转码未生成文件');
      }
      final len = await outFile.length();
      if (len <= 44 || len > _maxAudioRawBytes) {
        return const TranscodedAudioResult(errorMessage: '转码后音频为空或超出内联大小上限');
      }
      final bytes = await outFile.readAsBytes();
      final duration = (bytes.length - 44) / (24000.0 * 2.0);
      return TranscodedAudioResult(wavBytes: bytes, durationSeconds: duration);
    } on ProcessException {
      return const TranscodedAudioResult(
        errorMessage: '当前环境未安装 ffmpeg，无法自动转码该音频格式',
      );
    } finally {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } on Object {
        // 忽略临时目录清理错误。
      }
    }
  }

  Future<VideoMetadataInfo> _probeWithFfprobe(String path) async {
    final ProcessResult result;
    try {
      result = await Process.run('ffprobe', [
        '-v',
        'error',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        path,
      ]);
    } on ProcessException {
      throw const FormatException(
        'ffprobe is not installed in this environment.',
      );
    }
    if (result.exitCode != 0) {
      throw const FormatException('Cannot decode this file.');
    }
    final decoded = jsonDecode(result.stdout as String);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid ffprobe metadata.');
    }
    final streams = (decoded['streams'] as List?)?.whereType<Map>() ?? const [];
    Map? videoStream;
    var hasAudio = false;
    for (final stream in streams) {
      final codecType = stream['codec_type'];
      final disp = stream['disposition'];
      final isAttachedPic = disp is Map && disp['attached_pic'] == 1;
      if (codecType == 'video' && !isAttachedPic && videoStream == null) {
        videoStream = stream;
      } else if (codecType == 'audio') {
        hasAudio = true;
      }
    }
    if (videoStream == null) {
      throw const FormatException('The file has no video stream.');
    }
    final format = decoded['format'] as Map?;
    final duration =
        double.tryParse('${format?['duration'] ?? ''}') ??
        double.tryParse('${videoStream['duration'] ?? ''}') ??
        0.0;
    final rawWidth = (videoStream['width'] as num?)?.toInt() ?? 0;
    final rawHeight = (videoStream['height'] as num?)?.toInt() ?? 0;
    if (duration <= 0 || rawWidth <= 0 || rawHeight <= 0) {
      throw const FormatException(
        'The file needs a duration and valid dimensions.',
      );
    }
    var rotation = 0;
    final tags = videoStream['tags'];
    if (tags is Map && tags['rotate'] != null) {
      rotation = int.tryParse('${tags['rotate']}') ?? 0;
    }
    final sideData = videoStream['side_data_list'];
    if (rotation == 0 && sideData is List) {
      for (final item in sideData.whereType<Map>()) {
        final rawRot = item['rotation'];
        if (rawRot is num) {
          rotation = rawRot.round();
          break;
        }
      }
    }
    final normRot = ((rotation % 360) + 360) % 360;
    final width = (normRot == 90 || normRot == 270) ? rawHeight : rawWidth;
    final height = (normRot == 90 || normRot == 270) ? rawWidth : rawHeight;
    final fps =
        _parseFraction(videoStream['avg_frame_rate']) ??
        _parseFraction(videoStream['r_frame_rate']) ??
        30.0;
    return VideoMetadataInfo(
      durationSeconds: duration,
      width: width,
      height: height,
      sourceFps: fps > 0 ? fps : 30.0,
      hasAudio: hasAudio,
    );
  }

  double? _parseFraction(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    final parts = raw.split('/');
    if (parts.length == 2) {
      final numVal = double.tryParse(parts[0]);
      final denVal = double.tryParse(parts[1]);
      if (numVal != null && denVal != null && denVal > 0 && numVal > 0) {
        return numVal / denVal;
      }
      return null;
    }
    final parsed = double.tryParse(raw);
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  Future<VideoSegmentReadResult> _extractWithFfmpeg(
    String path,
    VideoSegmentReadOptions options,
    Directory tempDir,
  ) async {
    final VideoMetadataInfo meta;
    try {
      meta = await _probeWithFfprobe(path);
    } on FormatException catch (e) {
      return VideoSegmentReadResult(errorMessage: e.message);
    }

    final start = options.startSeconds;
    final end = options.endSeconds > meta.durationSeconds
        ? meta.durationSeconds
        : options.endSeconds;
    if (!start.isFinite || !end.isFinite || start < 0 || start >= end) {
      return const VideoSegmentReadResult(
        errorMessage: 'Choose a nonempty interval inside the video.',
      );
    }

    final frames = <ExtractedVideoFrame>[];
    if (options.includeFrames) {
      final fps = options.fps ?? 1.0;
      if (!fps.isFinite || fps <= 0) {
        return const VideoSegmentReadResult(
          errorMessage: 'Choose a positive frame rate.',
        );
      }
      final crop = options.crop;
      final cx = crop?.x ?? 0;
      final cy = crop?.y ?? 0;
      final cw = crop?.width ?? meta.width;
      final ch = crop?.height ?? meta.height;
      if (cx < 0 ||
          cy < 0 ||
          cw <= 0 ||
          ch <= 0 ||
          cx + cw > meta.width ||
          cy + ch > meta.height) {
        return const VideoSegmentReadResult(
          errorMessage: 'Choose a crop inside the display dimensions.',
        );
      }
      final targetW = options.size?.width ?? cw;
      final targetH = options.size?.height ?? ch;
      if (targetW <= 0 || targetH <= 0) {
        return const VideoSegmentReadResult(
          errorMessage: 'Choose positive frame dimensions.',
        );
      }
      final maxFrames = options.maxFrames.clamp(1, _maxFramesCap);
      final expectedCount = ((end - start) * fps).ceil();
      if (expectedCount > maxFrames) {
        return VideoSegmentReadResult(
          errorMessage:
              'The read exceeds $maxFrames frames. Try a shorter interval or lower frame rate.',
        );
      }
      final filters = <String>[
        'fps=$fps:start_time=0',
        if (crop != null) 'crop=$cw:$ch:$cx:$cy',
        if (targetW != cw || targetH != ch) 'scale=$targetW:$targetH',
      ];
      final pattern = p.join(tempDir.path, 'frame_%04d.jpg');
      final duration = end - start;
      final ProcessResult proc;
      try {
        proc = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-y',
          '-ss',
          start.toStringAsFixed(6),
          '-t',
          duration.toStringAsFixed(6),
          '-i',
          path,
          '-vf',
          filters.join(','),
          '-q:v',
          '4',
          '-frames:v',
          '$maxFrames',
          pattern,
        ]);
      } on ProcessException {
        return const VideoSegmentReadResult(
          errorMessage: 'ffmpeg is not installed in this environment.',
        );
      }
      if (proc.exitCode != 0) {
        return const VideoSegmentReadResult(
          errorMessage: 'The decoder could not read this interval.',
        );
      }
      final files =
          tempDir
              .listSync()
              .whereType<File>()
              .where((f) => p.basename(f.path).startsWith('frame_'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      for (var i = 0; i < files.length; i++) {
        final stamp = start + i / fps;
        if (stamp >= end) break;
        final bytes = await files[i].readAsBytes();
        if (bytes.length > _maxJpegBytes) {
          return const VideoSegmentReadResult(
            errorMessage: 'An image exceeds 50 MiB. Try smaller frames.',
          );
        }
        frames.add(
          ExtractedVideoFrame(
            timestampSeconds: double.parse(stamp.toStringAsFixed(4)),
            jpegBytes: bytes,
          ),
        );
      }
      if (frames.isEmpty) {
        return const VideoSegmentReadResult(
          errorMessage:
              'No frame falls inside this interval. Try a wider interval.',
        );
      }
    }

    ExtractedVideoAudio? audio;
    if (options.includeAudio && meta.hasAudio) {
      final dur = end - start;
      if (dur < 0.0125) {
        if (!options.includeFrames) {
          return const VideoSegmentReadResult(
            errorMessage: 'Request at least 12.5 milliseconds of audio.',
          );
        }
      } else {
        final wavPath = p.join(tempDir.path, 'audio.wav');
        final proc = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-y',
          '-ss',
          start.toStringAsFixed(6),
          '-t',
          dur.toStringAsFixed(6),
          '-i',
          path,
          '-vn',
          '-ac',
          '1',
          '-ar',
          '24000',
          '-c:a',
          'pcm_s16le',
          '-f',
          'wav',
          wavPath,
        ]);
        final wavFile = File(wavPath);
        if (proc.exitCode == 0 && await wavFile.exists()) {
          final bytes = await wavFile.readAsBytes();
          if (bytes.length > 44 && bytes.length <= _maxAudioRawBytes) {
            audio = ExtractedVideoAudio(startSeconds: start, wavBytes: bytes);
          }
        } else if (!options.includeFrames) {
          return const VideoSegmentReadResult(
            errorMessage: 'The decoder could not read audio for this interval.',
          );
        }
      }
    } else if (options.includeAudio &&
        !options.includeFrames &&
        !meta.hasAudio) {
      return const VideoSegmentReadResult(
        errorMessage: 'This video has no audio track.',
      );
    }

    return VideoSegmentReadResult(frames: frames, audio: audio);
  }
}
