import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'local_media_extractor.dart';

/// 本地视频封面缩略图与基础元信息快照。
@immutable
class VideoPreviewMetadata {
  const VideoPreviewMetadata({
    this.thumbnailPath,
    this.durationSeconds,
    this.width,
    this.height,
    this.hasAudio,
  });

  final String? thumbnailPath;
  final double? durationSeconds;
  final int? width;
  final int? height;
  final bool? hasAudio;
}

/// 本地视频首帧封面与元信息提取缓存服务。
///
/// - 输入：本地可读视频文件路径。
/// - 输出：[VideoPreviewMetadata]（缓存的首帧 JPEG 路径、时长、像素尺寸与音轨标记）。
/// - 副作用：在系统临时缓存目录（独立于会话 artifacts 目录，不污染附件列表）按路径+体积+修改时间缓存封面，
///   底层复用 [LocalMediaExtractor]（Android 原生 Pigeon / 桌面 ffprobe + ffmpeg）。
class VideoThumbnailCache {
  VideoThumbnailCache._();

  static final Map<String, VideoPreviewMetadata> _memory = {};
  static final Map<String, Future<VideoPreviewMetadata>> _inflight = {};
  static const int _maxMemoryEntries = 64;

  static VideoPreviewMetadata? peek(String videoPath) => _memory[videoPath];

  static Future<VideoPreviewMetadata> resolve(String videoPath) {
    final cached = _memory[videoPath];
    if (cached != null) {
      final thumb = cached.thumbnailPath;
      if (thumb == null || File(thumb).existsSync()) {
        return Future.value(cached);
      }
      _memory.remove(videoPath);
    }
    return _inflight.putIfAbsent(videoPath, () async {
      try {
        final result = await _load(videoPath);
        _remember(videoPath, result);
        return result;
      } finally {
        unawaited(Future<void>.microtask(() => _inflight.remove(videoPath)));
      }
    });
  }

  static void _remember(String key, VideoPreviewMetadata value) {
    if (_memory.length >= _maxMemoryEntries) {
      _memory.remove(_memory.keys.first);
    }
    _memory[key] = value;
  }

  @visibleForTesting
  static void clearMemoryForTest() {
    _memory.clear();
    _inflight.clear();
  }

  static Future<VideoPreviewMetadata> _load(String videoPath) async {
    final file = File(videoPath);
    if (!await file.exists()) return const VideoPreviewMetadata();
    FileStat stat;
    try {
      stat = await file.stat();
    } on FileSystemException {
      return const VideoPreviewMetadata();
    }
    if (stat.size <= 0) return const VideoPreviewMetadata();

    final digest = sha1
        .convert(
          utf8.encode(
            '$videoPath|${stat.size}|${stat.modified.millisecondsSinceEpoch}',
          ),
        )
        .toString();

    Directory cacheDir;
    try {
      final temp = await getTemporaryDirectory();
      cacheDir = Directory(p.join(temp.path, 'phase_video_thumbs'));
    } on Object {
      cacheDir = Directory(
        p.join(Directory.systemTemp.path, 'phase_video_thumbs'),
      );
    }
    final thumbFile = File(p.join(cacheDir.path, '$digest.jpg'));
    final metaFile = File(p.join(cacheDir.path, '$digest.json'));

    if (await thumbFile.exists() && await metaFile.exists()) {
      try {
        final decoded = jsonDecode(await metaFile.readAsString());
        if (decoded is Map<String, dynamic>) {
          return VideoPreviewMetadata(
            thumbnailPath: thumbFile.path,
            durationSeconds: (decoded['durationSeconds'] as num?)?.toDouble(),
            width: (decoded['width'] as num?)?.toInt(),
            height: (decoded['height'] as num?)?.toInt(),
            hasAudio: decoded['hasAudio'] as bool?,
          );
        }
      } on Object {
        // 损坏的缓存静默重建。
      }
    }

    VideoMetadataInfo? info;
    try {
      info = await LocalMediaExtractor.probeVideoMetadata(videoPath);
    } on Object {
      info = null;
    }

    String? savedThumb;
    try {
      final endSeconds = info != null && info.durationSeconds > 0
          ? (info.durationSeconds < 0.5 ? info.durationSeconds : 0.5)
          : 0.5;
      final seg = await LocalMediaExtractor.extractVideoSegment(
        videoPath,
        VideoSegmentReadOptions(
          startSeconds: 0,
          endSeconds: endSeconds,
          includeFrames: true,
          fps: 1.0,
          includeAudio: false,
          maxFrames: 1,
        ),
      );
      if (seg.frames.isNotEmpty) {
        await cacheDir.create(recursive: true);
        await thumbFile.writeAsBytes(seg.frames.first.jpegBytes, flush: true);
        savedThumb = thumbFile.path;
        try {
          await metaFile.writeAsString(
            jsonEncode({
              if (info != null) 'durationSeconds': info.durationSeconds,
              if (info != null) 'width': info.width,
              if (info != null) 'height': info.height,
              if (info != null) 'hasAudio': info.hasAudio,
            }),
            flush: true,
          );
        } on Object {
          // 元数据落盘失败不影响内存返回。
        }
      }
    } on Object {
      savedThumb = null;
    }

    return VideoPreviewMetadata(
      thumbnailPath: savedThumb,
      durationSeconds: info?.durationSeconds,
      width: info?.width,
      height: info?.height,
      hasAudio: info?.hasAudio,
    );
  }
}
