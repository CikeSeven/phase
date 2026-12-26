import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 原生音频 / 视频输入的格式校验、MIME 归一化、容器魔数探测与 Token 估算。
///
/// 职责边界：
/// - 输入：文件路径 / 扩展名、声明的 MIME、文件头字节或完整字节；
/// - 输出：规范化 MIME、协议格式名、时长估算及保守 Token 预算；
/// - 副作用：无 IO，纯内存判断，供附件编码器、`read_file`、MCP 工具与 `RequestPlan` 共用。

/// 对齐 Codex `MAX_PROMPT_AUDIO_INPUT_BYTES`（50 MiB）的单段音频输入上限。
const int maxPromptAudioInputBytes = 50 * 1024 * 1024;

/// OpenAI Responses `input_audio` data URL 字节上限（官方 OpenAPI 规范 50 MiB，含前缀与 base64）。
const int maxResponsesAudioDataUrlBytes = 50 * 1024 * 1024;

/// 原生内联视频输入上限（20 MiB），兼顾 Gemini 内联负载限制与移动端内存安全；
/// 超过上限时回退为路径引用，由 Agent 工具按需处理。
const int maxPromptVideoInputBytes = 20 * 1024 * 1024;

/// 历史工具结果内保留的音频与视频总字节高水位（与 Codex 合并音频预算思路一致）。
const int maxRetainedToolMediaBytes = 32 * 1024 * 1024;

/// 历史工具结果超限淘汰时的回落目标总字节。
const int targetRetainedToolMediaBytes = 24 * 1024 * 1024;

/// 对齐 Codex `AUDIO_TOKENS_PER_SECOND`（10 tokens/s）与 20 分钟单段上限。
const int audioTokensPerSecond = 10;
const int maxPromptAudioSeconds = 20 * 60;
const int maxSingleAudioTokens = maxPromptAudioSeconds * audioTokensPerSecond;

/// 探测文件头所需的字节上限。
const int mediaHeaderProbeBytes = 4100;

/// 将声明的音频 MIME 归一化为规范值；不支持时返回 null。
String? canonicalAudioMime(String? rawMime) {
  final clean = _normalizeMime(rawMime);
  return switch (clean) {
    'audio/wav' ||
    'audio/x-wav' ||
    'audio/wave' ||
    'audio/vnd.wave' => 'audio/wav',
    'audio/mpeg' || 'audio/mp3' || 'audio/mpga' => 'audio/mpeg',
    'audio/mp4' || 'audio/m4a' || 'audio/x-m4a' => 'audio/mp4',
    'audio/webm' => 'audio/webm',
    'audio/ogg' || 'audio/opus' || 'application/ogg' => 'audio/ogg',
    'audio/flac' || 'audio/x-flac' => 'audio/flac',
    'audio/aac' || 'audio/x-aac' => 'audio/aac',
    _ => null,
  };
}

/// 按路径扩展名推断规范音频 MIME；不支持时返回 null。
String? audioMimeForPath(String path) {
  final ext = _cleanExtension(path);
  return switch (ext) {
    '.wav' => 'audio/wav',
    '.mp3' => 'audio/mpeg',
    '.m4a' => 'audio/mp4',
    '.ogg' || '.opus' => 'audio/ogg',
    '.flac' => 'audio/flac',
    '.aac' => 'audio/aac',
    _ => null,
  };
}

/// 将声明的视频 MIME 归一化为规范值；不支持时返回 null。
String? canonicalVideoMime(String? rawMime) {
  final clean = _normalizeMime(rawMime);
  return switch (clean) {
    'video/mp4' || 'video/m4v' => 'video/mp4',
    'video/webm' => 'video/webm',
    'video/quicktime' || 'video/mov' => 'video/quicktime',
    'video/mpeg' || 'video/mpg' => 'video/mpeg',
    'video/x-msvideo' || 'video/avi' => 'video/x-msvideo',
    'video/3gpp' => 'video/3gpp',
    'video/x-matroska' => 'video/x-matroska',
    'video/x-flv' => 'video/x-flv',
    'video/x-ms-wmv' || 'video/wmv' => 'video/x-ms-wmv',
    _ => null,
  };
}

/// 按路径扩展名推断规范视频 MIME（排除 `.ts` 以避免与 TypeScript 源码混淆）。
String? videoMimeForPath(String path) {
  final ext = _cleanExtension(path);
  return switch (ext) {
    '.mp4' || '.m4v' => 'video/mp4',
    '.webm' => 'video/webm',
    '.mov' => 'video/quicktime',
    '.mpeg' || '.mpg' => 'video/mpeg',
    '.avi' => 'video/x-msvideo',
    '.3gp' => 'video/3gpp',
    '.mkv' => 'video/x-matroska',
    '.flv' => 'video/x-flv',
    '.wmv' => 'video/x-ms-wmv',
    _ => null,
  };
}

/// 综合文件头魔数、路径扩展名与可选 MIME 提示探测音频 MIME。
///
/// 避免仅凭扩展名误判伪装文本文件，也避免把 MP4/WebM 视频误判为音频。
String? detectAudioMimeType(
  List<int> headerBytes, {
  String? path,
  String? mimeHint,
}) {
  final ext = path == null ? '' : _cleanExtension(path);
  final hintedAudio = canonicalAudioMime(mimeHint);

  if (headerBytes.length >= 12 &&
      _matchesAscii(headerBytes, 0, 'RIFF') &&
      _matchesAscii(headerBytes, 8, 'WAVE')) {
    return 'audio/wav';
  }
  if (headerBytes.length >= 4 && _matchesAscii(headerBytes, 0, 'fLaC')) {
    return 'audio/flac';
  }
  if (headerBytes.length >= 4 && _matchesAscii(headerBytes, 0, 'OggS')) {
    return 'audio/ogg';
  }
  if (headerBytes.length >= 3 && _matchesAscii(headerBytes, 0, 'ID3')) {
    return 'audio/mpeg';
  }
  // ISO BMFF 容器（ftyp）：M4A / M4B 品牌或调用方明确按 .m4a / audio/mp4 标注时归为音频。
  if (headerBytes.length >= 12 && _matchesAscii(headerBytes, 4, 'ftyp')) {
    final brand = String.fromCharCodes(headerBytes.sublist(8, 12));
    if (brand == 'M4A ' ||
        brand == 'M4B ' ||
        ext == '.m4a' ||
        hintedAudio == 'audio/mp4') {
      return 'audio/mp4';
    }
    return null;
  }
  // EBML 容器（WebM / Matroska）：仅在明确音频 MIME 提示时归为音频，默认视为视频。
  if (headerBytes.length >= 4 &&
      headerBytes[0] == 0x1A &&
      headerBytes[1] == 0x45 &&
      headerBytes[2] == 0xDF &&
      headerBytes[3] == 0xA3) {
    if (hintedAudio == 'audio/webm') return 'audio/webm';
    return null;
  }
  // 无 ID3 头的裸 MPEG 帧或 ADTS AAC 帧（避免误判纯文本，要求路径/提示吻合）。
  if (headerBytes.length >= 2 &&
      headerBytes[0] == 0xFF &&
      (headerBytes[1] & 0xE0) == 0xE0) {
    final isAdtsAac = (headerBytes[1] & 0xF6) == 0xF0;
    if (isAdtsAac && (ext == '.aac' || hintedAudio == 'audio/aac')) {
      return 'audio/aac';
    }
    final layer = (headerBytes[1] >> 1) & 0x03;
    if (layer != 0 && (ext == '.mp3' || hintedAudio == 'audio/mpeg')) {
      return 'audio/mpeg';
    }
  }
  return null;
}

/// 综合文件头魔数、路径扩展名与可选 MIME 提示探测视频 MIME。
String? detectVideoMimeType(
  List<int> headerBytes, {
  String? path,
  String? mimeHint,
}) {
  final ext = path == null ? '' : _cleanExtension(path);
  final hintedVideo = canonicalVideoMime(mimeHint);

  // ISO BMFF 容器（ftyp）：排除纯音频 M4A/M4B。
  if (headerBytes.length >= 12 && _matchesAscii(headerBytes, 4, 'ftyp')) {
    final brand = String.fromCharCodes(headerBytes.sublist(8, 12));
    if (brand == 'M4A ' || brand == 'M4B ' || ext == '.m4a') {
      return null;
    }
    if (brand == 'qt  ' || ext == '.mov') return 'video/quicktime';
    if (brand.startsWith('3gp') || ext == '.3gp') return 'video/3gpp';
    return 'video/mp4';
  }
  // EBML 容器（WebM / MKV）。
  if (headerBytes.length >= 4 &&
      headerBytes[0] == 0x1A &&
      headerBytes[1] == 0x45 &&
      headerBytes[2] == 0xDF &&
      headerBytes[3] == 0xA3) {
    if (canonicalAudioMime(mimeHint) == 'audio/webm') return null;
    if (ext == '.mkv' || hintedVideo == 'video/x-matroska') {
      return 'video/x-matroska';
    }
    if (_containsAscii(headerBytes, 'matroska') && ext != '.webm') {
      return 'video/x-matroska';
    }
    return 'video/webm';
  }
  if (headerBytes.length >= 12 &&
      _matchesAscii(headerBytes, 0, 'RIFF') &&
      _matchesAscii(headerBytes, 8, 'AVI ')) {
    return 'video/x-msvideo';
  }
  if (headerBytes.length >= 4 && _matchesAscii(headerBytes, 0, 'FLV')) {
    return 'video/x-flv';
  }
  // ASF / WMV 头部 GUID（30 26 B2 75 8E 66 CF 11）。
  if (headerBytes.length >= 8 &&
      headerBytes[0] == 0x30 &&
      headerBytes[1] == 0x26 &&
      headerBytes[2] == 0xB2 &&
      headerBytes[3] == 0x75 &&
      headerBytes[4] == 0x8E &&
      headerBytes[5] == 0x66 &&
      headerBytes[6] == 0xCF &&
      headerBytes[7] == 0x11) {
    return 'video/x-ms-wmv';
  }
  // MPEG Program Stream（00 00 01 BA / B3）。
  if (headerBytes.length >= 4 &&
      headerBytes[0] == 0x00 &&
      headerBytes[1] == 0x00 &&
      headerBytes[2] == 0x01 &&
      (headerBytes[3] == 0xBA || headerBytes[3] == 0xB3)) {
    return 'video/mpeg';
  }
  return null;
}

/// OpenAI Chat Completions `input_audio.format` 字段映射。
String? openAiChatAudioFormat(String? rawMime) =>
    switch (canonicalAudioMime(rawMime)) {
      'audio/wav' => 'wav',
      'audio/mpeg' => 'mp3',
      'audio/mp4' => 'm4a',
      'audio/ogg' => 'ogg',
      'audio/webm' => 'webm',
      'audio/flac' => 'flac',
      'audio/aac' => 'aac',
      _ => null,
    };

/// OpenAI Responses `EncodedAudioFormatParam` 原生支持的音频容器 MIME。
/// 其余容器（如 FLAC、AAC）在发往 Responses 前由本地媒体提取器自动转为 24 kHz 单声道 WAV。
bool isOpenAiResponsesNativeAudioMime(String? rawMime) =>
    switch (canonicalAudioMime(rawMime)) {
      'audio/wav' ||
      'audio/mpeg' ||
      'audio/mp4' ||
      'audio/webm' ||
      'audio/ogg' => true,
      _ => false,
    };

/// 将附件 ID 映射为符合 OpenAI Responses 规范（1..64 UTF-8 字节）的稳定 `video_id`。
String responsesVideoIdForAttachment(String attachmentId) {
  final trimmed = attachmentId.trim();
  if (trimmed.isNotEmpty && utf8.encode(trimmed).length <= 64) {
    return trimmed;
  }
  final digest = sha256.convert(utf8.encode(trimmed)).toString();
  return 'vid_${digest.substring(0, 32)}';
}

/// 规范音频 / 视频 MIME 对应的文件扩展名（含前导点）。
String extensionForMediaMime(String mimeType) => switch (mimeType) {
  'audio/wav' => '.wav',
  'audio/mpeg' => '.mp3',
  'audio/mp4' => '.m4a',
  'audio/webm' => '.webm',
  'audio/ogg' => '.ogg',
  'audio/flac' => '.flac',
  'audio/aac' => '.aac',
  'video/mp4' => '.mp4',
  'video/webm' => '.webm',
  'video/quicktime' => '.mov',
  'video/mpeg' => '.mpeg',
  'video/x-msvideo' => '.avi',
  'video/3gpp' => '.3gp',
  'video/x-matroska' => '.mkv',
  'video/x-flv' => '.flv',
  'video/x-ms-wmv' => '.wmv',
  _ => '.bin',
};

/// 解析标准 RIFF/WAVE（含流式未回填长度的 PCM WAV）的时长（秒）；非 WAV 或损坏返回 null。
double? probeWavDurationSeconds(List<int> bytes) {
  if (bytes.length < 44 ||
      !_matchesAscii(bytes, 0, 'RIFF') ||
      !_matchesAscii(bytes, 8, 'WAVE')) {
    return null;
  }
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final view = ByteData.sublistView(data);
  var offset = 12;
  int? sampleRate;
  int? blockAlign;
  int? byteRate;
  int? dataBytes;

  while (offset + 8 <= data.length) {
    final chunkId = String.fromCharCodes(data.sublist(offset, offset + 4));
    final chunkSize = view.getUint32(offset + 4, Endian.little);
    final payloadStart = offset + 8;
    if (chunkId == 'fmt ' &&
        chunkSize >= 16 &&
        payloadStart + 16 <= data.length) {
      sampleRate = view.getUint32(payloadStart + 4, Endian.little);
      byteRate = view.getUint32(payloadStart + 8, Endian.little);
      blockAlign = view.getUint16(payloadStart + 12, Endian.little);
    } else if (chunkId == 'data') {
      final remaining = data.length - payloadStart;
      // 对齐 Codex wav.rs：FFmpeg 管道输出常写入 0 或 0xFFFFFFFF 占位长度，此时按实际载荷完整帧估算。
      if (chunkSize == 0 || chunkSize == 0xFFFFFFFF || chunkSize > remaining) {
        dataBytes = remaining;
      } else {
        dataBytes = chunkSize;
      }
      break;
    }
    final step = chunkSize + (chunkSize.isOdd ? 1 : 0);
    if (step <= 0 || payloadStart + step > data.length) break;
    offset = payloadStart + step;
  }

  if (dataBytes == null || dataBytes <= 0) return null;
  if (sampleRate != null &&
      sampleRate > 0 &&
      blockAlign != null &&
      blockAlign > 0) {
    final frames = dataBytes ~/ blockAlign;
    if (frames > 0) return frames / sampleRate;
  }
  if (byteRate != null && byteRate > 0) {
    return dataBytes / byteRate;
  }
  return null;
}

/// 解析常见图片容器头（PNG/GIF/WebP/JPEG）的像素宽高；非支持格式或头部不完整时返回 null。
({int width, int height})? probeImageDimensions(List<int> bytes) {
  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final view = ByteData.sublistView(data);
    final w = view.getUint32(16, Endian.big);
    final h = view.getUint32(20, Endian.big);
    return w > 0 && h > 0 ? (width: w, height: h) : null;
  }
  if (bytes.length >= 10 &&
      (_matchesAscii(bytes, 0, 'GIF87a') ||
          _matchesAscii(bytes, 0, 'GIF89a'))) {
    final w = bytes[6] | (bytes[7] << 8);
    final h = bytes[8] | (bytes[9] << 8);
    return w > 0 && h > 0 ? (width: w, height: h) : null;
  }
  if (bytes.length >= 30 &&
      _matchesAscii(bytes, 0, 'RIFF') &&
      _matchesAscii(bytes, 8, 'WEBP')) {
    if (_matchesAscii(bytes, 12, 'VP8X')) {
      final w = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
      final h = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
      return w > 0 && h > 0 ? (width: w, height: h) : null;
    }
    if (_matchesAscii(bytes, 12, 'VP8L') && bytes[20] == 0x2F) {
      final b0 = bytes[21];
      final b1 = bytes[22];
      final b2 = bytes[23];
      final b3 = bytes[24];
      final w = (b0 | ((b1 & 0x3F) << 8)) + 1;
      final h = ((b1 >> 6) | (b2 << 2) | ((b3 & 0x0F) << 10)) + 1;
      return w > 0 && h > 0 ? (width: w, height: h) : null;
    }
    if (_matchesAscii(bytes, 12, 'VP8 ') &&
        bytes[23] == 0x9D &&
        bytes[24] == 0x01 &&
        bytes[25] == 0x2A) {
      final w = (bytes[26] | (bytes[27] << 8)) & 0x3FFF;
      final h = (bytes[28] | (bytes[29] << 8)) & 0x3FFF;
      return w > 0 && h > 0 ? (width: w, height: h) : null;
    }
  }
  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var offset = 2;
    while (offset + 4 <= bytes.length) {
      while (offset < bytes.length && bytes[offset] != 0xFF) {
        offset++;
      }
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) break;
      final marker = bytes[offset++];
      if (marker == 0xD9 || marker == 0xDA) break;
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) continue;
      if (offset + 2 > bytes.length) break;
      final segLen = (bytes[offset] << 8) | bytes[offset + 1];
      if (segLen < 2 || offset + segLen > bytes.length) break;
      final isSof =
          (marker >= 0xC0 && marker <= 0xC3) ||
          (marker >= 0xC5 && marker <= 0xC7) ||
          (marker >= 0xC9 && marker <= 0xCB) ||
          (marker >= 0xCD && marker <= 0xCF);
      if (isSof && segLen >= 7) {
        final h = (bytes[offset + 3] << 8) | bytes[offset + 4];
        final w = (bytes[offset + 5] << 8) | bytes[offset + 6];
        return w > 0 && h > 0 ? (width: w, height: h) : null;
      }
      offset += segLen;
    }
  }
  return null;
}

/// 按像素分块（512px 视觉瓦片，缺失宽高时按解码体积降级）估算单张图片的 Token 占用。
///
/// 避免将所有图片一刀切按 4096 估算导致小图虚高 10–20 倍，同时保留面向主流视觉模型的安全上包络。
int estimateImageTokens({int? width, int? height, int? byteLength}) {
  if (width != null && width > 0 && height != null && height > 0) {
    var w = width.toDouble();
    var h = height.toDouble();
    final longest = w > h ? w : h;
    if (longest > 2048) {
      final scale = 2048 / longest;
      w *= scale;
      h *= scale;
    }
    final shortest = w < h ? w : h;
    if (shortest > 768) {
      final scale = 768 / shortest;
      w *= scale;
      h *= scale;
    }
    final tiles = ((w.ceil() + 511) ~/ 512) * ((h.ceil() + 511) ~/ 512);
    return (85 + 170 * tiles).clamp(256, 2048);
  }
  if (byteLength != null && byteLength > 0) {
    if (byteLength <= 32 * 1024) return 384;
    if (byteLength <= 256 * 1024) return 768;
    if (byteLength <= 1024 * 1024) return 1280;
    return 1792;
  }
  return 1024;
}

/// 估算一段音频的 Token 占用（优先按解码时长 × 10 tokens/s，缺失时长时按字节数保守估算并封顶）。
int estimateAudioTokens({required int byteLength, double? durationSeconds}) {
  if (durationSeconds != null &&
      durationSeconds.isFinite &&
      durationSeconds > 0) {
    final capped = durationSeconds > maxPromptAudioSeconds
        ? maxPromptAudioSeconds.toDouble()
        : durationSeconds;
    return (capped * audioTokensPerSecond).ceil().clamp(
      1,
      maxSingleAudioTokens,
    );
  }
  // 压缩音频（MP3/AAC/OGG）常见码率约 16 KiB/s（128 kbps）；保守估算避免低估或误把 base64 当正文计费。
  final estimatedSeconds = (byteLength / 16000).ceil();
  return (estimatedSeconds * audioTokensPerSecond).clamp(
    256,
    maxSingleAudioTokens,
  );
}

/// 估算一段内联视频的 Token 占用（不把 base64 字符串当作文本 Token 1:1 计入）。
int estimateVideoTokens({required int byteLength}) {
  if (byteLength <= 0) return 1024;
  // 按视频体积折算（约 64 KiB ≈ 256 tokens，封顶 32K tokens）。
  return ((byteLength / 65536) * 256).ceil().clamp(1024, 32768);
}

/// 格式化媒体大小用于工具回执、占位说明与卡片展示。
String formatMediaBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 格式化秒级时长（如 `00:42` 或 `01:23:45`）。
String formatMediaDuration(double seconds) {
  final total = seconds.round().clamp(0, 24 * 3600);
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final secs = total % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}

/// 规范化可能带有 `data:<mime>;base64,` 前缀的 base64 媒体字符串（对齐 Codex `McpMedia`）。
({String? mimeType, String base64Data})? parseInlineMediaData(
  String rawData, {
  String? fallbackMimeType,
}) {
  final trimmed = rawData.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.length >= 5 && trimmed.substring(0, 5).toLowerCase() == 'data:') {
    final comma = trimmed.indexOf(',');
    if (comma < 0) return null;
    final header = trimmed.substring(5, comma);
    final parts = header.split(';');
    final hasBase64 = parts
        .skip(1)
        .any((part) => part.trim().toLowerCase() == 'base64');
    if (!hasBase64) return null;
    final mime = parts.first.trim();
    final payload = trimmed.substring(comma + 1).trim();
    if (payload.isEmpty) return null;
    return (
      mimeType: mime.isNotEmpty ? mime : fallbackMimeType,
      base64Data: payload,
    );
  }
  return (mimeType: fallbackMimeType, base64Data: trimmed);
}

/// 为用户消息中的图片附件生成精简元数据标签（不含宿主绝对路径），
/// 使模型在原生感知画面的同时可稳定按附件 ID 或文件名引用图片。
String formatAttachedImageTag({required String id, required String name}) =>
    '<attached_image id="${_escapeXmlAttr(id)}" '
    'name="${_escapeXmlAttr(name)}" />';

String _escapeXmlAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _cleanExtension(String path) {
  final stripped = path.split(RegExp(r'[?#]')).first;
  return p.extension(stripped).toLowerCase();
}

String _normalizeMime(String? rawMime) {
  final clean = rawMime?.trim().toLowerCase() ?? '';
  final semicolon = clean.indexOf(';');
  return semicolon >= 0 ? clean.substring(0, semicolon).trim() : clean;
}

bool _matchesAscii(List<int> bytes, int offset, String ascii) {
  if (offset + ascii.length > bytes.length) return false;
  for (var i = 0; i < ascii.length; i++) {
    if (bytes[offset + i] != ascii.codeUnitAt(i)) return false;
  }
  return true;
}

bool _containsAscii(List<int> bytes, String ascii) {
  if (ascii.isEmpty || bytes.length < ascii.length) return false;
  final limit = bytes.length - ascii.length;
  for (var i = 0; i <= limit; i++) {
    if (_matchesAscii(bytes, i, ascii)) return true;
  }
  return false;
}
