import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../core/media/media_input_spec.dart';
import '../data/models/attachment.dart';
import '../data/models/chat_request.dart';
import '../data/models/model_catalog.dart';
import '../data/models/provider_profile.dart';
import '../data/models/reasoning_effort.dart';

/// 编码后的附件负载：图片 / 音频 / 视频为无前缀 base64，文档与降级占位为内联文本。
class AttachmentPayload {
  const AttachmentPayload({
    required this.kind,
    required this.name,
    required this.mimeType,
    this.base64Data,
    this.text,
    this.metadataTag,
    this.byteLength,
    this.durationSeconds,
  });

  final AttachmentKind kind;
  final String name;
  final String mimeType;

  /// 图片 / 音频 / 视频的无前缀 base64；文本或降级占位时为 null。
  final String? base64Data;

  /// 文档的内联文本或媒体降级占位文本；成功编码为二进制媒体时为 null。
  final String? text;

  /// 本地媒体附件随附的路径与元数据标签（与 Codex 本地音频包装标签语义对齐），
  /// 让模型在原生感知媒体的同时保留本地文件路径以便后续工具处理。
  final String? metadataTag;

  /// 原始二进制字节长度（供 Token 估算与诊断使用）。
  final int? byteLength;

  /// 若已探测到音频时长（秒），供 Token 估算与展示使用。
  final double? durationSeconds;

  bool get isImage => kind == AttachmentKind.image && base64Data != null;
  bool get isAudio => kind == AttachmentKind.audio && base64Data != null;
  bool get isVideo => kind == AttachmentKind.video && base64Data != null;

  /// OpenAI Chat Completions `input_audio.format` 字段值。
  String? get audioFormat => openAiChatAudioFormat(mimeType);

  /// data URI 形式，供 OpenAI Responses `image_url`/`audio_url` 与 Chat Completions `video_url` 使用。
  String get dataUri => 'data:$mimeType;base64,$base64Data';
}

/// 进程级有界 LRU 附件编码缓存，避免同一图片/媒体/文档在上下文计量、前缀校验与正式发包间反复读盘与 base64 编码。
final LinkedHashMap<Object, AttachmentPayload> _globalAttachmentCache =
    LinkedHashMap<Object, AttachmentPayload>();
const int _maxGlobalAttachmentCacheEntries = 64;

/// 进程级缓存单条二进制媒体阈值（8 MiB）：超大音频/视频仅做单次请求内缓存，避免跨会话常驻过多堆内存。
const int _maxGlobalCachedMediaBytes = 8 * 1024 * 1024;

Object _attachmentCacheKey(
  Attachment attachment, {
  required bool supportsImages,
  required bool supportsAudio,
  required bool supportsVideo,
}) => (
  attachment.id,
  attachment.localPath,
  attachment.extractedTextPath,
  attachment.sha256,
  attachment.size,
  attachment.mimeType,
  attachment.kind,
  supportsImages,
  supportsAudio,
  supportsVideo,
);

/// 一次请求构建内的附件编码：同一个附件只读一次本地文件，跨请求命中进程级 LRU 缓存。
class RequestAttachmentEncoder {
  RequestAttachmentEncoder({
    required this.supportsImages,
    this.supportsAudio = false,
    this.supportsVideo = false,
  });

  final bool supportsImages;
  final bool supportsAudio;
  final bool supportsVideo;
  final _encoded = <String, AttachmentPayload>{};

  Future<AttachmentPayload> encode(Attachment attachment) async {
    return _encoded[attachment.id] ??= await encodeAttachment(
      attachment,
      supportsImages: supportsImages,
      supportsAudio: supportsAudio,
      supportsVideo: supportsVideo,
    );
  }
}

/// 把一个附件编码为协议负载：读本地文件 → base64 / 内联文本。
///
/// 图片、音频与视频在模型声明对应模态支持且文件合法、未超限时走原生 base64；
/// 否则降级为路径引用或显式占位文本，不阻断发送。
Future<AttachmentPayload> encodeAttachment(
  Attachment attachment, {
  required bool supportsImages,
  bool supportsAudio = false,
  bool supportsVideo = false,
}) async {
  // 只有文件实际存在且携带内容指纹时走进程级缓存，确保文件被外部修改或删除时仍如实感知。
  final cacheKey =
      (attachment.sha256 != null && attachment.sha256!.isNotEmpty) ||
          attachment.isPathReference
      ? _attachmentCacheKey(
          attachment,
          supportsImages: supportsImages,
          supportsAudio: supportsAudio,
          supportsVideo: supportsVideo,
        )
      : null;
  if (cacheKey != null) {
    final cached = _globalAttachmentCache.remove(cacheKey);
    if (cached != null) {
      _globalAttachmentCache[cacheKey] = cached;
      return cached;
    }
  }

  final payload = await _encodeAttachmentUncached(
    attachment,
    supportsImages: supportsImages,
    supportsAudio: supportsAudio,
    supportsVideo: supportsVideo,
  );
  final withinGlobalCap =
      (payload.byteLength ?? 0) <= _maxGlobalCachedMediaBytes;
  if (cacheKey != null &&
      withinGlobalCap &&
      (payload.isImage ||
          payload.isAudio ||
          payload.isVideo ||
          attachment.isPathReference)) {
    if (_globalAttachmentCache.length >= _maxGlobalAttachmentCacheEntries) {
      _globalAttachmentCache.remove(_globalAttachmentCache.keys.first);
    }
    _globalAttachmentCache[cacheKey] = payload;
  }
  return payload;
}

Future<AttachmentPayload> _encodeAttachmentUncached(
  Attachment attachment, {
  required bool supportsImages,
  required bool supportsAudio,
  required bool supportsVideo,
}) async {
  if (attachment.isImage) {
    if (!supportsImages) {
      return _placeholder(attachment, '[图片已省略：当前模型不支持图片输入]');
    }
    final bytes = await _readBytes(attachment.localPath);
    if (bytes == null) {
      return _placeholder(attachment, '[图片文件已丢失]');
    }
    return AttachmentPayload(
      kind: AttachmentKind.image,
      name: attachment.name,
      mimeType: attachment.mimeType,
      base64Data: base64Encode(bytes),
      byteLength: bytes.length,
    );
  }

  if (attachment.isAudio) {
    return _encodeAudioAttachment(attachment, supportsAudio: supportsAudio);
  }

  if (attachment.isVideo) {
    return _encodeVideoAttachment(attachment, supportsVideo: supportsVideo);
  }

  if (attachment.isPathReference) {
    return AttachmentPayload(
      kind: attachment.kind,
      name: attachment.name,
      mimeType: attachment.mimeType,
      text: _pathReferenceTag(attachment, 'attached_file'),
    );
  }

  final text = await _readText(
    attachment.extractedTextPath ?? attachment.localPath,
  );
  if (text == null) {
    return _placeholder(attachment, '[附件已丢失]');
  }
  return AttachmentPayload(
    kind: attachment.kind,
    name: attachment.name,
    mimeType: attachment.mimeType,
    text: '<附件 name="${attachment.name}">\n$text\n</附件>',
  );
}

Future<AttachmentPayload> _encodeAudioAttachment(
  Attachment attachment, {
  required bool supportsAudio,
}) async {
  final pathRef = attachment.isPathReference
      ? _pathReferenceTag(attachment, 'attached_audio')
      : null;
  if (!supportsAudio) {
    return _placeholder(attachment, pathRef ?? '[音频已省略：当前模型未开启音频输入]');
  }
  final mime =
      canonicalAudioMime(attachment.mimeType) ??
      audioMimeForPath(attachment.name) ??
      audioMimeForPath(attachment.localPath);
  if (mime == null) {
    const notice = '[音频已省略：不支持的音频格式；支持 wav、mp3、m4a、webm、ogg、flac、aac]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  final read = await _readBoundedMediaBytes(
    attachment.localPath,
    maxBytes: maxPromptAudioInputBytes,
  );
  if (read.missing) {
    const notice = '[音频文件已丢失]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  if (read.tooLarge) {
    final notice =
        '[音频已省略：文件超过 ${formatMediaBytes(maxPromptAudioInputBytes)} 内联上限]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  final bytes = read.bytes!;
  if (bytes.isEmpty) {
    const notice = '[音频已省略：音频内容为空]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  final duration = mime == 'audio/wav' ? probeWavDurationSeconds(bytes) : null;
  return AttachmentPayload(
    kind: AttachmentKind.audio,
    name: attachment.name,
    mimeType: mime,
    base64Data: base64Encode(bytes),
    metadataTag: pathRef,
    byteLength: bytes.length,
    durationSeconds: duration,
  );
}

Future<AttachmentPayload> _encodeVideoAttachment(
  Attachment attachment, {
  required bool supportsVideo,
}) async {
  final pathRef = attachment.isPathReference
      ? _pathReferenceTag(attachment, 'attached_video')
      : null;
  if (!supportsVideo) {
    return _placeholder(attachment, pathRef ?? '[视频已省略：当前模型未开启视频输入]');
  }
  final mime =
      canonicalVideoMime(attachment.mimeType) ??
      videoMimeForPath(attachment.name) ??
      videoMimeForPath(attachment.localPath);
  if (mime == null) {
    const notice = '[视频已省略：不支持的视频格式]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  final read = await _readBoundedMediaBytes(
    attachment.localPath,
    maxBytes: maxPromptVideoInputBytes,
  );
  if (read.missing) {
    const notice = '[视频文件已丢失]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  if (read.tooLarge) {
    final notice =
        '[视频已省略：文件超过 ${formatMediaBytes(maxPromptVideoInputBytes)} 内联上限，可通过工具按需处理]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  final bytes = read.bytes!;
  if (bytes.isEmpty) {
    const notice = '[视频已省略：视频内容为空]';
    return _placeholder(
      attachment,
      pathRef == null ? notice : '$pathRef\n$notice',
    );
  }
  return AttachmentPayload(
    kind: AttachmentKind.video,
    name: attachment.name,
    mimeType: mime,
    base64Data: base64Encode(bytes),
    metadataTag: pathRef,
    byteLength: bytes.length,
  );
}

/// 生成不支持原生音视频输入协议的显式降级文案，优先保留本地路径引用。
String unsupportedProtocolMediaNotice(
  Attachment attachment, {
  required String protocolLabel,
  required bool isAudio,
  required bool modelEnabled,
}) {
  final mediaLabel = isAudio ? '音频' : '视频';
  final pathRef = attachment.isPathReference
      ? _pathReferenceTag(
          attachment,
          isAudio ? 'attached_audio' : 'attached_video',
        )
      : null;
  if (!modelEnabled && pathRef != null) return pathRef;
  final reason = modelEnabled
      ? '[$mediaLabel已省略：当前 $protocolLabel 协议不支持原生$mediaLabel输入]'
      : '[$mediaLabel已省略：当前模型未开启$mediaLabel输入]';
  return pathRef == null ? reason : '$pathRef\n$reason';
}

String _pathReferenceTag(Attachment attachment, String tag) =>
    '<$tag name="${_xmlEscape(attachment.name)}" '
    'path="${_xmlEscape(attachment.localPath)}" '
    'mime="${_xmlEscape(attachment.mimeType)}" '
    'size="${formatMediaBytes(attachment.size)}" />';

String _xmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

AttachmentPayload _placeholder(Attachment attachment, String notice) {
  return AttachmentPayload(
    kind: AttachmentKind.text,
    name: attachment.name,
    mimeType: 'text/plain',
    text: notice,
  );
}

Future<({List<int>? bytes, bool missing, bool tooLarge})>
_readBoundedMediaBytes(String path, {required int maxBytes}) async {
  try {
    final file = File(path);
    final length = await file.length();
    if (length > maxBytes) {
      return (bytes: null, missing: false, tooLarge: true);
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxBytes) {
      return (bytes: null, missing: false, tooLarge: true);
    }
    return (bytes: bytes, missing: false, tooLarge: false);
  } on FileSystemException {
    return (bytes: null, missing: true, tooLarge: false);
  }
}

Future<List<int>?> _readBytes(String path) async {
  try {
    return await File(path).readAsBytes();
  } on FileSystemException {
    return null;
  }
}

Future<String?> _readText(String path) async {
  try {
    return await File(path).readAsString();
  } on FileSystemException {
    // 文件不存在或不可读。
    return null;
  } on FormatException {
    // 非文本内容按读取失败处理，不用损坏的字节拼上下文。
    return null;
  }
}

/// 模型是否标记支持图片输入；未登记的模型按目录匹配，未收录时默认支持（与配置页默认值一致）。
bool modelSupportsImages(
  ProviderProfile profile,
  String modelId, {
  ModelCatalog? catalog,
}) {
  for (final model in profile.models) {
    if (model.id == modelId) {
      return model.supportsImages;
    }
  }
  return catalog?.lookupInputModalities(profile.presetId, modelId)?.image ??
      true;
}

/// 模型是否标记支持原生音频输入；未登记的模型按目录匹配，未收录时默认关闭。
bool modelSupportsAudio(
  ProviderProfile profile,
  String modelId, {
  ModelCatalog? catalog,
}) {
  for (final model in profile.models) {
    if (model.id == modelId) {
      return model.supportsAudio;
    }
  }
  return catalog?.lookupInputModalities(profile.presetId, modelId)?.audio ??
      false;
}

/// 模型是否标记支持原生视频输入；未登记的模型按目录匹配，未收录时默认关闭。
bool modelSupportsVideo(
  ProviderProfile profile,
  String modelId, {
  ModelCatalog? catalog,
}) {
  for (final model in profile.models) {
    if (model.id == modelId) {
      return model.supportsVideo;
    }
  }
  return catalog?.lookupInputModalities(profile.presetId, modelId)?.video ??
      false;
}

/// 模型是否标记支持推理；未登记的模型默认支持，
/// 是否真正下发由用户选择的推理等级表达。
bool modelSupportsReasoning(ProviderProfile profile, String modelId) {
  for (final model in profile.models) {
    if (model.id == modelId) {
      return model.supportsReasoning;
    }
  }
  return true;
}

/// 解析模型生效的可选推理等级列表；不支持推理时返回空列表。
///
/// 优先级：模型自定义范围 > models.dev 目录 > 本地统一默认（全部档位）。
List<ReasoningEffort> modelSupportedReasoningEfforts(
  ProviderProfile profile,
  String modelId, {
  ModelCatalog? catalog,
}) {
  for (final model in profile.models) {
    if (model.id == modelId) {
      return resolveCatalogReasoningEfforts(
        presetId: profile.presetId,
        modelId: modelId,
        supportsReasoning: model.supportsReasoning,
        userReasoningEfforts: model.reasoningEfforts,
        catalog: catalog,
      );
    }
  }
  return resolveCatalogReasoningEfforts(
    presetId: profile.presetId,
    modelId: modelId,
    supportsReasoning: true,
    userReasoningEfforts: null,
    catalog: catalog,
  );
}

/// 在协议请求出口按目标模型支持范围收敛推理等级；避免向不支持 `off` 等档位的模型发非法参数。
ChatRequest normalizeRequestReasoningEffort(
  ProviderProfile profile,
  ChatRequest request, {
  ModelCatalog? catalog,
}) {
  final supported = modelSupportedReasoningEfforts(
    profile,
    request.modelId,
    catalog: catalog,
  );
  if (supported.isEmpty) return request;
  final effective = clampReasoningEffort(request.reasoningEffort, supported);
  if (effective == request.reasoningEffort) return request;
  return request.copyWith(reasoningEffort: effective);
}
