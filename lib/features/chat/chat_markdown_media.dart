import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;

import '../../core/media/media_file_types.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/external_web_link.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../content/attachment_image_frame.dart';
import 'tool_artifact_viewer.dart';

export '../../core/media/media_file_types.dart'
    show isImageMedia, isSvgMedia, isVideoMedia, resolveMediaMimeType;

/// Markdown 媒体上下文：向正文内的图片、视频与链接提供当前会话附件索引、宿主机工作目录、
/// 允许读取的本地根目录以及 Ubuntu guest 前缀到宿主机目录的映射。
///
/// 通过 [InheritedWidget] 在图片 / 视频 / 链接组件自身的 live `BuildContext` 上读取，
/// 避免把可变会话状态捕获进全局 Markdown span 缓存导致跨挂载陈旧引用。
class ChatMarkdownMediaScope extends InheritedWidget {
  const ChatMarkdownMediaScope({
    required this.attachments,
    this.workingDirectory,
    this.allowedLocalRoots = const [],
    this.guestPathMappings = const {},
    this.allowAndroidSharedStorage = true,
    required super.child,
    super.key,
  });

  final Map<String, Attachment> attachments;
  final String? workingDirectory;
  final List<String> allowedLocalRoots;

  /// Ubuntu guest 前缀（如 `/sessions/<id>`、`/projects/<id>`、自定义 guest cwd）到宿主机目录的映射。
  final Map<String, String> guestPathMappings;

  /// Android 下是否允许加载 `/storage/` 下的可读本地文件（与原生导出白名单口径一致）。
  final bool allowAndroidSharedStorage;

  static ChatMarkdownMediaScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatMarkdownMediaScope>();

  @override
  bool updateShouldNotify(ChatMarkdownMediaScope oldWidget) =>
      !mapEquals(attachments, oldWidget.attachments) ||
      workingDirectory != oldWidget.workingDirectory ||
      !listEquals(allowedLocalRoots, oldWidget.allowedLocalRoots) ||
      !mapEquals(guestPathMappings, oldWidget.guestPathMappings) ||
      allowAndroidSharedStorage != oldWidget.allowAndroidSharedStorage;
}

/// 解析后的 Markdown 媒体目标（图片 / SVG / 本地视频）。
sealed class ResolvedMarkdownMedia {
  const ResolvedMarkdownMedia();
}

final class NetworkMarkdownMedia extends ResolvedMarkdownMedia {
  const NetworkMarkdownMedia(this.url);
  final String url;
}

final class LocalMarkdownMedia extends ResolvedMarkdownMedia {
  const LocalMarkdownMedia({
    required this.file,
    required this.isSvg,
    this.isVideo = false,
    this.attachment,
  });

  final File file;
  final bool isSvg;
  final bool isVideo;
  final Attachment? attachment;
}

final class InvalidMarkdownMedia extends ResolvedMarkdownMedia {
  const InvalidMarkdownMedia();
}

/// 解析后的 Markdown 链接点击动作。
sealed class ResolvedMarkdownLink {
  const ResolvedMarkdownLink();
}

final class AttachmentMarkdownLink extends ResolvedMarkdownLink {
  const AttachmentMarkdownLink(this.attachment);
  final Attachment attachment;
}

final class MissingAttachmentMarkdownLink extends ResolvedMarkdownLink {
  const MissingAttachmentMarkdownLink();
}

final class MissingLocalFileMarkdownLink extends ResolvedMarkdownLink {
  const MissingLocalFileMarkdownLink(this.displayPath);
  final String displayPath;
}

final class ExternalWebMarkdownLink extends ResolvedMarkdownLink {
  const ExternalWebMarkdownLink(this.url);
  final String url;
}

/// 解析 Markdown 媒体地址：支持 `attachment:<ID/唯一文件名>`、`http(s)://`、
/// `file://` URI、工作区相对路径、Ubuntu guest 映射路径与允许根目录内的本地文件路径。
ResolvedMarkdownMedia resolveMarkdownMedia(
  String rawUrl, {
  Map<String, Attachment> attachments = const {},
  String? workingDirectory,
  List<String> allowedLocalRoots = const [],
  Map<String, String> guestPathMappings = const {},
  bool allowAndroidSharedStorage = true,
  bool? isAndroidOverride,
}) {
  final trimmed = _stripAngleBrackets(rawUrl.trim());
  if (trimmed.isEmpty) return const InvalidMarkdownMedia();

  if (_isAttachmentScheme(trimmed)) {
    final attachment = _resolveAttachmentReference(trimmed, attachments);
    if (attachment == null) return const InvalidMarkdownMedia();
    final file = File(attachment.localPath);
    if (!file.existsSync() || FileSystemEntity.isDirectorySync(file.path)) {
      return const InvalidMarkdownMedia();
    }
    final mime = resolveMediaMimeType(
      attachment.mimeType,
      attachment.localPath,
    );
    return LocalMarkdownMedia(
      file: file,
      isSvg: isSvgMedia(mime, attachment.localPath),
      isVideo: isVideoMedia(mime, attachment.localPath),
      attachment: attachment,
    );
  }

  final uri = Uri.tryParse(trimmed);
  if (uri != null &&
      const {'http', 'https'}.contains(uri.scheme) &&
      uri.host.isNotEmpty) {
    return NetworkMarkdownMedia(trimmed);
  }

  final resolved = _resolveLocalFile(
    trimmed,
    attachments: attachments,
    workingDirectory: workingDirectory,
    allowedLocalRoots: allowedLocalRoots,
    guestPathMappings: guestPathMappings,
    allowAndroidSharedStorage: allowAndroidSharedStorage,
    isAndroid: isAndroidOverride ?? Platform.isAndroid,
  );
  if (resolved == null) return const InvalidMarkdownMedia();

  final mime = resolveMediaMimeType(
    resolved.attachment?.mimeType,
    resolved.file.path,
  );
  return LocalMarkdownMedia(
    file: resolved.file,
    isSvg: isSvgMedia(mime, resolved.file.path),
    isVideo: isVideoMedia(mime, resolved.file.path),
    attachment: resolved.attachment,
  );
}

/// 解析 Markdown 链接目标：附件与允许范围内的本地文件交由内置查看器或外部应用打开；
/// 不存在的本地路径给出明确缺失提示；其余交外部网页链接校验。
ResolvedMarkdownLink resolveMarkdownLink(
  String rawUrl, {
  Map<String, Attachment> attachments = const {},
  String? workingDirectory,
  List<String> allowedLocalRoots = const [],
  Map<String, String> guestPathMappings = const {},
  bool allowAndroidSharedStorage = true,
  bool? isAndroidOverride,
}) {
  final trimmed = _stripAngleBrackets(rawUrl.trim());
  if (_isAttachmentScheme(trimmed)) {
    final attachment = _resolveAttachmentReference(trimmed, attachments);
    if (attachment == null) return const MissingAttachmentMarkdownLink();
    return AttachmentMarkdownLink(attachment);
  }

  final uri = Uri.tryParse(trimmed);
  if (uri != null &&
      const {'http', 'https'}.contains(uri.scheme) &&
      uri.host.isNotEmpty) {
    return ExternalWebMarkdownLink(trimmed);
  }

  final resolved = _resolveLocalFile(
    trimmed,
    attachments: attachments,
    workingDirectory: workingDirectory,
    allowedLocalRoots: allowedLocalRoots,
    guestPathMappings: guestPathMappings,
    allowAndroidSharedStorage: allowAndroidSharedStorage,
    isAndroid: isAndroidOverride ?? Platform.isAndroid,
  );
  if (resolved != null) {
    return AttachmentMarkdownLink(
      resolved.attachment ?? _syntheticAttachment(resolved.file),
    );
  }

  if (_looksLikeLocalFileTarget(trimmed)) {
    return MissingLocalFileMarkdownLink(_displayLocalPath(trimmed));
  }
  return ExternalWebMarkdownLink(trimmed);
}

/// Markdown 媒体组件：按解析结果分别使用 `Image.file` / `SvgPicture.file` / 视频卡片 / `Image.network`。
///
/// 解析结果按 `(url, scope)` 缓存在 State 中，避免高频滚动或流式刷新时反复执行路径与存在性校验；
/// 之前未解析成功（例如文件尚在写入或工作区目录异步就绪）时允许随更新重新检查。
class ChatMarkdownImage extends StatefulWidget {
  const ChatMarkdownImage({
    required this.url,
    this.alt,
    this.width,
    this.height,
    super.key,
  });

  final String url;
  final String? alt;
  final double? width;
  final double? height;

  @override
  State<ChatMarkdownImage> createState() => _ChatMarkdownImageState();
}

class _ChatMarkdownImageState extends State<ChatMarkdownImage> {
  ResolvedMarkdownMedia? _resolved;

  Map<String, Attachment> _lastAttachments = const {};
  String? _lastWorkingDirectory;
  List<String> _lastAllowedRoots = const [];
  Map<String, String> _lastGuestMappings = const {};
  bool _lastAllowShared = true;
  String? _lastUrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncResolution();
  }

  @override
  void didUpdateWidget(covariant ChatMarkdownImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || _resolved is InvalidMarkdownMedia) {
      _syncResolution(force: _resolved is InvalidMarkdownMedia);
    }
  }

  void _syncResolution({bool force = false}) {
    final scope = ChatMarkdownMediaScope.maybeOf(context);
    final attachments = scope?.attachments ?? const <String, Attachment>{};
    final workingDirectory = scope?.workingDirectory;
    final allowedLocalRoots = scope?.allowedLocalRoots ?? const <String>[];
    final guestPathMappings =
        scope?.guestPathMappings ?? const <String, String>{};
    final allowShared = scope?.allowAndroidSharedStorage ?? true;

    final unchanged =
        !force &&
        _lastUrl == widget.url &&
        mapEquals(_lastAttachments, attachments) &&
        _lastWorkingDirectory == workingDirectory &&
        listEquals(_lastAllowedRoots, allowedLocalRoots) &&
        mapEquals(_lastGuestMappings, guestPathMappings) &&
        _lastAllowShared == allowShared;
    if (unchanged && _resolved != null) return;

    _lastUrl = widget.url;
    _lastAttachments = attachments;
    _lastWorkingDirectory = workingDirectory;
    _lastAllowedRoots = allowedLocalRoots;
    _lastGuestMappings = guestPathMappings;
    _lastAllowShared = allowShared;

    _resolved = resolveMarkdownMedia(
      widget.url,
      attachments: attachments,
      workingDirectory: workingDirectory,
      allowedLocalRoots: allowedLocalRoots,
      guestPathMappings: guestPathMappings,
      allowAndroidSharedStorage: allowShared,
    );
  }

  Future<void> _openLocalMedia(File file, Attachment? attachment) async {
    final viewerAttachment = attachment ?? _syntheticAttachment(file);
    if (!mounted) return;
    await showToolArtifact(context, viewerAttachment);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final resolved = _resolved ?? const InvalidMarkdownMedia();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxCacheHeight = (360 * dpr).round().clamp(360, 1440);

    if (resolved
        case LocalMarkdownMedia(:final file, :final isVideo, :final attachment)
        when isVideo) {
      return ChatMarkdownVideoCard(
        url: widget.url,
        label: (widget.alt?.trim().isNotEmpty ?? false)
            ? widget.alt!.trim()
            : (attachment?.name ?? p.basename(file.path)),
        file: file,
        attachment: attachment,
      );
    }

    Widget content;
    VoidCallback? onTap;

    switch (resolved) {
      case NetworkMarkdownMedia(:final url):
        content = Image.network(
          url,
          width: widget.width,
          height: widget.height,
          cacheHeight: maxCacheHeight,
          fit: BoxFit.contain,
          loadingBuilder: (context, child, loadingProgress) {
            if (loadingProgress == null) return child;
            return Container(
              height: 160,
              color: qy.code,
              alignment: Alignment.center,
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: qy.accent,
                  value: loadingProgress.expectedTotalBytes != null
                      ? loadingProgress.cumulativeBytesLoaded /
                            loadingProgress.expectedTotalBytes!
                      : null,
                ),
              ),
            );
          },
          errorBuilder: (context, _, _) => _ImageErrorPlaceholder(qy: qy),
        );
      case LocalMarkdownMedia(:final file, :final isSvg, :final attachment):
        onTap = () => unawaited(_openLocalMedia(file, attachment));
        content = isSvg
            ? SvgPicture.file(
                file,
                width: widget.width,
                height: widget.height,
                fit: BoxFit.contain,
                errorBuilder: (context, _, _) => _ImageErrorPlaceholder(qy: qy),
              )
            : Image.file(
                file,
                width: widget.width,
                height: widget.height,
                cacheHeight: maxCacheHeight,
                fit: BoxFit.contain,
                frameBuilder: attachmentImageFrame,
                errorBuilder: (context, _, _) => _ImageErrorPlaceholder(qy: qy),
              );
      case InvalidMarkdownMedia():
        content = _ImageErrorPlaceholder(qy: qy);
    }

    final framed = ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 360),
      child: content,
    );

    final alt = widget.alt?.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Semantics(
        image: true,
        label: (alt != null && alt.isNotEmpty) ? alt : null,
        child: Material(
          color: qy.surface,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.controlAll,
            side: BorderSide(color: qy.line, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: onTap == null ? framed : InkWell(onTap: onTap, child: framed),
        ),
      ),
    );
  }
}

/// Markdown 内嵌视频卡片：展示视频文件名/规格并提供一键在应用内打开播放入口。
class ChatMarkdownVideoCard extends StatelessWidget {
  const ChatMarkdownVideoCard({
    required this.url,
    required this.label,
    this.file,
    this.attachment,
    super.key,
  });

  final String url;
  final String label;
  final File? file;
  final Attachment? attachment;

  ({File? file, Attachment? attachment}) _resolveLive(BuildContext context) {
    if (file != null) return (file: file, attachment: attachment);
    final scope = ChatMarkdownMediaScope.maybeOf(context);
    final resolved = resolveMarkdownMedia(
      url,
      attachments: scope?.attachments ?? const {},
      workingDirectory: scope?.workingDirectory,
      allowedLocalRoots: scope?.allowedLocalRoots ?? const [],
      guestPathMappings: scope?.guestPathMappings ?? const {},
      allowAndroidSharedStorage: scope?.allowAndroidSharedStorage ?? true,
    );
    if (resolved case LocalMarkdownMedia(:final file, :final attachment)) {
      return (file: file, attachment: attachment);
    }
    return (file: null, attachment: attachment);
  }

  Future<void> _handleTap(
    BuildContext context,
    File? liveFile,
    Attachment? liveAttachment,
  ) async {
    if (liveFile != null) {
      final target = liveAttachment ?? _syntheticAttachment(liveFile);
      await showToolArtifact(context, target);
      return;
    }
    await openMarkdownLinkTarget(context, url);
  }

  String _subtitle(File? liveFile, Attachment? liveAttachment) {
    final size = liveAttachment?.size ?? _safeFileSize(liveFile);
    final ext = p
        .extension(liveAttachment?.name ?? liveFile?.path ?? url)
        .replaceFirst('.', '')
        .toUpperCase();
    final parts = <String>[
      if (ext.isNotEmpty) ext,
      if (size != null && size > 0) _formatBytes(size),
      '点击播放',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final live = _resolveLive(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Material(
        color: qy.surface,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.controlAll,
          side: BorderSide(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () =>
              unawaited(_handleTap(context, live.file, live.attachment)),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.m,
              vertical: 10,
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: qy.tag,
                    borderRadius: AppRadius.innerAll,
                  ),
                  alignment: Alignment.center,
                  child: QiaoyueIcon(
                    QiaoyueIcons.fileVideo,
                    size: 18,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(width: AppSpacing.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          fontWeight: FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _subtitle(live.file, live.attachment),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 16 / 12,
                          color: qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: qy.inkBtn,
                    borderRadius: AppRadius.tagAll,
                  ),
                  alignment: Alignment.center,
                  child: QiaoyueIcon(
                    QiaoyueIcons.resume,
                    size: 15,
                    color: qy.onInkBtn,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 统一执行 Markdown 链接打开逻辑：图片、视频、HTML、Markdown、SVG、Mermaid、CSV/TSV
/// 与文本/源码直接在应用内预览，其他格式提供外部应用打开，网页链接交由外部浏览器校验。
Future<void> openMarkdownLinkTarget(BuildContext context, String url) async {
  final scope = ChatMarkdownMediaScope.maybeOf(context);
  final resolved = resolveMarkdownLink(
    url,
    attachments: scope?.attachments ?? const {},
    workingDirectory: scope?.workingDirectory,
    allowedLocalRoots: scope?.allowedLocalRoots ?? const [],
    guestPathMappings: scope?.guestPathMappings ?? const {},
    allowAndroidSharedStorage: scope?.allowAndroidSharedStorage ?? true,
  );
  switch (resolved) {
    case AttachmentMarkdownLink(:final attachment):
      await showToolArtifact(
        context,
        attachment,
        baseDirectory: scope?.workingDirectory,
      );
    case MissingAttachmentMarkdownLink():
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('找不到对应的附件或产物')));
    case MissingLocalFileMarkdownLink(:final displayPath):
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text('找不到本地文件：$displayPath')));
    case ExternalWebMarkdownLink(:final url):
      await openExternalWebLink(context, url);
  }
}

/// Markdown 链接组件：支持打开 `attachment:<ID>` 与本地文件，其余走外部网页链接校验。
class ChatMarkdownLink extends StatelessWidget {
  const ChatMarkdownLink({required this.span, required this.url, super.key});

  final InlineSpan span;
  final String url;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => unawaited(openMarkdownLinkTarget(context, url)),
        child: Text.rich(span),
      ),
    );
  }
}

class _ImageErrorPlaceholder extends StatelessWidget {
  const _ImageErrorPlaceholder({required this.qy});

  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 100,
      color: qy.code,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(AppSpacing.m),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          QiaoyueIcon(QiaoyueIcons.imageOff, size: 20, color: qy.ink2),
          const SizedBox(width: AppSpacing.s),
          Text(
            '图片加载失败',
            style: theme.textTheme.bodySmall?.copyWith(color: qy.ink2),
          ),
        ],
      ),
    );
  }
}

int? _safeFileSize(File? file) {
  if (file == null) return null;
  try {
    return file.lengthSync();
  } on FileSystemException {
    return null;
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _stripAngleBrackets(String value) {
  if (value.length >= 2 && value.startsWith('<') && value.endsWith('>')) {
    return value.substring(1, value.length - 1).trim();
  }
  return value;
}

String _stripQueryAndFragment(String value) {
  final idx = value.indexOf(RegExp(r'[?#]'));
  return idx < 0 ? value : value.substring(0, idx);
}

List<String> _pathCandidates(String raw) {
  final normalizedSlash = raw.replaceAll('\\', '/');
  final candidates = <String>[];
  void add(String? value) {
    if (value == null || value.isEmpty) return;
    if (!candidates.contains(value)) candidates.add(value);
  }

  add(normalizedSlash);
  add(_tryDecodeUri(normalizedSlash));
  final stripped = _stripQueryAndFragment(normalizedSlash);
  if (stripped != normalizedSlash) {
    add(stripped);
    add(_tryDecodeUri(stripped));
  }
  return candidates;
}

bool _isAttachmentScheme(String value) =>
    value.toLowerCase().startsWith('attachment:');

bool _looksLikeLocalFileTarget(String trimmed) {
  if (trimmed.isEmpty) return false;
  if (trimmed.toLowerCase().startsWith('file://')) return true;
  if (trimmed.startsWith('#')) return false;
  if (_hasUriScheme(trimmed)) return false;
  return true;
}

String _displayLocalPath(String trimmed) {
  if (trimmed.toLowerCase().startsWith('file://')) {
    return _tryFileUriToPath(trimmed) ?? trimmed;
  }
  return _tryDecodeUri(trimmed) ?? trimmed;
}

Attachment? _resolveAttachmentReference(
  String raw,
  Map<String, Attachment> attachments,
) {
  if (attachments.isEmpty) return null;
  var ref = raw.substring('attachment:'.length);
  if (ref.startsWith('//')) ref = ref.substring(2);
  ref = ref.trim();
  if (ref.isEmpty) return null;

  final direct = attachments[ref];
  if (direct != null) return direct;

  final decoded = _tryDecodeUri(ref);
  if (decoded != null && decoded != ref) {
    final decodedDirect = attachments[decoded];
    if (decodedDirect != null) return decodedDirect;
  }

  final targetName = decoded ?? ref;
  return _findUniqueAttachmentByName(targetName, attachments);
}

Attachment? _findUniqueAttachmentByName(
  String name,
  Map<String, Attachment> attachments,
) {
  final normalized = name.startsWith('./') ? name.substring(2) : name;
  if (normalized.isEmpty) return null;
  Attachment? match;
  for (final item in attachments.values) {
    if (item.name == normalized || p.basename(item.localPath) == normalized) {
      if (match != null) return null;
      match = item;
    }
  }
  return match;
}

({File file, Attachment? attachment})? _resolveLocalFile(
  String trimmed, {
  required Map<String, Attachment> attachments,
  required String? workingDirectory,
  required List<String> allowedLocalRoots,
  required Map<String, String> guestPathMappings,
  required bool allowAndroidSharedStorage,
  required bool isAndroid,
}) {
  if (trimmed.isEmpty) return null;

  // file:// URI
  if (trimmed.toLowerCase().startsWith('file://')) {
    final path = _tryFileUriToPath(trimmed);
    if (path == null) return null;
    final fromGuest = _resolveGuestMappedPath(
      path,
      attachments: attachments,
      workingDirectory: workingDirectory,
      allowedLocalRoots: allowedLocalRoots,
      guestPathMappings: guestPathMappings,
      allowAndroidSharedStorage: allowAndroidSharedStorage,
      isAndroid: isAndroid,
    );
    if (fromGuest != null) return fromGuest;
    return _validateAllowedLocalPath(
      _normalizeAndroidPath(path, isAndroid: isAndroid),
      attachments: attachments,
      workingDirectory: workingDirectory,
      allowedLocalRoots: allowedLocalRoots,
      allowAndroidSharedStorage: allowAndroidSharedStorage,
      isAndroid: isAndroid,
    );
  }

  // 拒绝其他自定义协议（如 javascript:、content:、intent:）。
  if (_hasUriScheme(trimmed)) return null;

  // `~` / `~/` 展开为 Ubuntu guest `/root`。
  final expandedInput = trimmed == '~'
      ? '/root'
      : trimmed.startsWith('~/')
      ? '/root/${trimmed.substring(2)}'
      : trimmed;

  // 绝对路径（支持 Ubuntu guest 路径映射、Android `/sdcard/...` 别名与 URL 编码）。
  if (expandedInput.startsWith('/')) {
    for (final rawCandidate in _pathCandidates(expandedInput)) {
      final fromGuest = _resolveGuestMappedPath(
        rawCandidate,
        attachments: attachments,
        workingDirectory: workingDirectory,
        allowedLocalRoots: allowedLocalRoots,
        guestPathMappings: guestPathMappings,
        allowAndroidSharedStorage: allowAndroidSharedStorage,
        isAndroid: isAndroid,
      );
      if (fromGuest != null) return fromGuest;

      final candidate = _normalizeAndroidPath(
        rawCandidate,
        isAndroid: isAndroid,
      );
      final matched = _validateAllowedLocalPath(
        candidate,
        attachments: attachments,
        workingDirectory: workingDirectory,
        allowedLocalRoots: allowedLocalRoots,
        allowAndroidSharedStorage: allowAndroidSharedStorage,
        isAndroid: isAndroid,
      );
      if (matched != null) return matched;
    }
    return null;
  }

  // 相对路径：依次在工作目录、允许根目录中解析（禁止 `..` 逃逸），最后回退到唯一同名会话附件。
  final relativeCandidates = _pathCandidates(expandedInput);
  final searchRoots = <String>[];
  void addSearchRoot(String? root) {
    final clean = root?.trim();
    if (clean == null || clean.isEmpty) return;
    if (!searchRoots.contains(clean)) searchRoots.add(clean);
  }

  addSearchRoot(workingDirectory);
  for (final root in allowedLocalRoots) {
    addSearchRoot(root);
  }

  for (final root in searchRoots) {
    final canonicalRoot = _canonicalPath(root);
    for (final rel in relativeCandidates) {
      if (rel.startsWith('/')) continue;
      final joined = p.normalize(p.join(canonicalRoot, rel));
      if (!p.isWithin(canonicalRoot, joined)) continue;
      final matched = _validateAllowedLocalPath(
        joined,
        attachments: attachments,
        workingDirectory: workingDirectory,
        allowedLocalRoots: allowedLocalRoots,
        allowAndroidSharedStorage: allowAndroidSharedStorage,
        isAndroid: isAndroid,
      );
      if (matched != null) return matched;
    }
  }

  for (final rel in relativeCandidates) {
    final byName = _findUniqueAttachmentByName(rel, attachments);
    if (byName != null) {
      final file = File(byName.localPath);
      if (file.existsSync() && !FileSystemEntity.isDirectorySync(file.path)) {
        return (file: file, attachment: byName);
      }
    }
  }
  return null;
}

({File file, Attachment? attachment})? _resolveGuestMappedPath(
  String guestAbsolutePath, {
  required Map<String, Attachment> attachments,
  required String? workingDirectory,
  required List<String> allowedLocalRoots,
  required Map<String, String> guestPathMappings,
  required bool allowAndroidSharedStorage,
  required bool isAndroid,
}) {
  if (guestPathMappings.isEmpty || !guestAbsolutePath.startsWith('/')) {
    return null;
  }
  final normalizedGuest = p.posix.normalize(guestAbsolutePath);
  final entries = guestPathMappings.entries.toList()
    ..sort((a, b) => b.key.length.compareTo(a.key.length));
  for (final entry in entries) {
    final guestPrefix = p.posix.normalize(entry.key.trim());
    if (guestPrefix.isEmpty || !guestPrefix.startsWith('/')) continue;
    final prefixWithSlash = guestPrefix == '/' ? '/' : '$guestPrefix/';
    if (!normalizedGuest.startsWith(prefixWithSlash)) continue;
    final rel = normalizedGuest.substring(prefixWithSlash.length);
    if (rel.isEmpty) continue;
    final canonicalHostRoot = _canonicalPath(entry.value);
    final joined = p.normalize(p.join(canonicalHostRoot, rel));
    if (!p.isWithin(canonicalHostRoot, joined)) continue;
    final matched = _validateAllowedLocalPath(
      joined,
      attachments: attachments,
      workingDirectory: workingDirectory,
      allowedLocalRoots: [...allowedLocalRoots, canonicalHostRoot],
      allowAndroidSharedStorage: allowAndroidSharedStorage,
      isAndroid: isAndroid,
    );
    if (matched != null) return matched;
  }
  return null;
}

({File file, Attachment? attachment})? _validateAllowedLocalPath(
  String rawPath, {
  required Map<String, Attachment> attachments,
  required String? workingDirectory,
  required List<String> allowedLocalRoots,
  required bool allowAndroidSharedStorage,
  required bool isAndroid,
}) {
  final file = File(rawPath);
  if (!file.existsSync() || FileSystemEntity.isDirectorySync(file.path)) {
    return null;
  }
  final canonical = _canonicalPath(file.path);

  // 1. 命中当前会话已登记附件路径。
  for (final item in attachments.values) {
    if (_canonicalPath(item.localPath) == canonical) {
      return (file: File(canonical), attachment: item);
    }
  }

  // 2. 位于工作目录或显式允许根目录内。
  final roots = <String>[
    if (workingDirectory != null && workingDirectory.trim().isNotEmpty)
      workingDirectory.trim(),
    ...allowedLocalRoots.where((root) => root.trim().isNotEmpty),
  ];
  for (final root in roots) {
    final canonicalRoot = _canonicalPath(root);
    if (p.isWithin(canonicalRoot, canonical)) {
      return (file: File(canonical), attachment: null);
    }
  }

  // 3. Android 共享存储路径（/storage/...），排除应用私有数据库与系统目录。
  if (isAndroid &&
      allowAndroidSharedStorage &&
      p.isWithin('/storage', canonical)) {
    return (file: File(canonical), attachment: null);
  }

  return null;
}

String _normalizeAndroidPath(String path, {required bool isAndroid}) {
  if (!isAndroid) return path;
  if (path.startsWith('/sdcard/')) {
    return '/storage/emulated/0${path.substring('/sdcard'.length)}';
  }
  if (path.startsWith('/mnt/sdcard/')) {
    return '/storage/emulated/0${path.substring('/mnt/sdcard'.length)}';
  }
  return path;
}

String _canonicalPath(String path) {
  final normalized = p.normalize(p.absolute(path));
  try {
    return File(normalized).resolveSymbolicLinksSync();
  } on FileSystemException {
    try {
      return Directory(normalized).resolveSymbolicLinksSync();
    } on FileSystemException {
      return normalized;
    }
  }
}

String? _tryFileUriToPath(String raw) {
  try {
    final uri = Uri.parse(raw);
    if (uri.scheme != 'file') return null;
    return uri.toFilePath();
  } on Object {
    return null;
  }
}

String? _tryDecodeUri(String raw) {
  try {
    return Uri.decodeFull(raw);
  } on Object {
    return null;
  }
}

final RegExp _uriSchemePattern = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:');

bool _hasUriScheme(String value) => _uriSchemePattern.hasMatch(value);

Attachment _syntheticAttachment(File file) {
  final canonical = _canonicalPath(file.path);
  final name = p.basename(canonical);
  final mime = resolveMediaMimeType(null, canonical);
  var size = 0;
  var modified = DateTime.now();
  try {
    final stat = file.statSync();
    size = stat.size;
    modified = stat.modified;
  } on FileSystemException {
    // 忽略 stat 异常，保留默认值。
  }
  return Attachment(
    id: 'local:${canonical.hashCode.toUnsigned(32)}',
    kind: AttachmentKind.artifact,
    name: name,
    mimeType: mime,
    size: size,
    localPath: canonical,
    createdAt: modified,
  );
}
