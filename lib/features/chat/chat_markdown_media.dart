import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/external_web_link.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../data/models/attachment.dart';
import '../content/attachment_image_frame.dart';
import 'tool_artifact_viewer.dart';

/// Markdown 媒体上下文：向正文内的图片与链接提供当前会话附件索引、工作目录及允许读取的本地根目录。
///
/// 通过 [InheritedWidget] 在图片 / 链接组件自身的 live `BuildContext` 上读取，
/// 避免把可变会话状态捕获进全局 Markdown span 缓存导致跨挂载陈旧引用。
class ChatMarkdownMediaScope extends InheritedWidget {
  const ChatMarkdownMediaScope({
    required this.attachments,
    this.workingDirectory,
    this.allowedLocalRoots = const [],
    this.allowAndroidSharedStorage = true,
    required super.child,
    super.key,
  });

  final Map<String, Attachment> attachments;
  final String? workingDirectory;
  final List<String> allowedLocalRoots;

  /// Android 下是否允许加载 `/storage/` 下的可读本地文件（与原生导出白名单口径一致）。
  final bool allowAndroidSharedStorage;

  static ChatMarkdownMediaScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatMarkdownMediaScope>();

  @override
  bool updateShouldNotify(ChatMarkdownMediaScope oldWidget) =>
      !mapEquals(attachments, oldWidget.attachments) ||
      workingDirectory != oldWidget.workingDirectory ||
      !listEquals(allowedLocalRoots, oldWidget.allowedLocalRoots) ||
      allowAndroidSharedStorage != oldWidget.allowAndroidSharedStorage;
}

/// 解析后的 Markdown 图片目标。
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
    this.attachment,
  });

  final File file;
  final bool isSvg;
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

final class ExternalWebMarkdownLink extends ResolvedMarkdownLink {
  const ExternalWebMarkdownLink(this.url);
  final String url;
}

/// 解析 Markdown 图片地址：支持 `attachment:<ID/唯一文件名>`、`http(s)://`、
/// `file://` URI、工作区相对路径与允许根目录内的本地文件路径。
ResolvedMarkdownMedia resolveMarkdownMedia(
  String rawUrl, {
  Map<String, Attachment> attachments = const {},
  String? workingDirectory,
  List<String> allowedLocalRoots = const [],
  bool allowAndroidSharedStorage = true,
  bool? isAndroidOverride,
}) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return const InvalidMarkdownMedia();

  if (_isAttachmentScheme(trimmed)) {
    final attachment = _resolveAttachmentReference(trimmed, attachments);
    if (attachment == null) return const InvalidMarkdownMedia();
    final file = File(attachment.localPath);
    if (!file.existsSync() || FileSystemEntity.isDirectorySync(file.path)) {
      return const InvalidMarkdownMedia();
    }
    return LocalMarkdownMedia(
      file: file,
      isSvg: isSvgMedia(attachment.mimeType, attachment.localPath),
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
    allowAndroidSharedStorage: allowAndroidSharedStorage,
    isAndroid: isAndroidOverride ?? Platform.isAndroid,
  );
  if (resolved == null) return const InvalidMarkdownMedia();

  final mime =
      resolved.attachment?.mimeType ?? lookupMimeType(resolved.file.path) ?? '';
  return LocalMarkdownMedia(
    file: resolved.file,
    isSvg: isSvgMedia(mime, resolved.file.path),
    attachment: resolved.attachment,
  );
}

/// 解析 Markdown 链接目标：附件与允许范围内的本地文件交由内置查看器打开，其余交外部链接校验。
ResolvedMarkdownLink resolveMarkdownLink(
  String rawUrl, {
  Map<String, Attachment> attachments = const {},
  String? workingDirectory,
  List<String> allowedLocalRoots = const [],
  bool allowAndroidSharedStorage = true,
  bool? isAndroidOverride,
}) {
  final trimmed = rawUrl.trim();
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
    allowAndroidSharedStorage: allowAndroidSharedStorage,
    isAndroid: isAndroidOverride ?? Platform.isAndroid,
  );
  if (resolved != null) {
    return AttachmentMarkdownLink(
      resolved.attachment ?? _syntheticAttachment(resolved.file),
    );
  }
  return ExternalWebMarkdownLink(trimmed);
}

bool isSvgMedia(String? mimeType, String path) =>
    mimeType == 'image/svg+xml' || p.extension(path).toLowerCase() == '.svg';

/// Markdown 图片组件：按解析结果分别使用 `Image.file` / `SvgPicture.file` / `Image.network`。
///
/// 解析结果按 `(url, scope)` 缓存在 State 中，避免高频滚动或流式刷新时反复执行路径与存在性校验；
/// 合成附件的 `stat()` 延迟到用户点击预览时异步执行。
class ChatMarkdownImage extends StatefulWidget {
  const ChatMarkdownImage({
    required this.url,
    this.width,
    this.height,
    super.key,
  });

  final String url;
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
    if (oldWidget.url != widget.url) {
      _syncResolution();
    }
  }

  void _syncResolution() {
    final scope = ChatMarkdownMediaScope.maybeOf(context);
    final attachments = scope?.attachments ?? const <String, Attachment>{};
    final workingDirectory = scope?.workingDirectory;
    final allowedLocalRoots = scope?.allowedLocalRoots ?? const <String>[];
    final allowShared = scope?.allowAndroidSharedStorage ?? true;

    final unchanged =
        _lastUrl == widget.url &&
        mapEquals(_lastAttachments, attachments) &&
        _lastWorkingDirectory == workingDirectory &&
        listEquals(_lastAllowedRoots, allowedLocalRoots) &&
        _lastAllowShared == allowShared;
    if (unchanged && _resolved != null) return;

    _lastUrl = widget.url;
    _lastAttachments = attachments;
    _lastWorkingDirectory = workingDirectory;
    _lastAllowedRoots = allowedLocalRoots;
    _lastAllowShared = allowShared;

    _resolved = resolveMarkdownMedia(
      widget.url,
      attachments: attachments,
      workingDirectory: workingDirectory,
      allowedLocalRoots: allowedLocalRoots,
      allowAndroidSharedStorage: allowShared,
    );
  }

  Future<void> _openLocalImage(File file, Attachment? attachment) async {
    final viewerAttachment =
        attachment ?? await _syntheticAttachmentAsync(file);
    if (!mounted) return;
    await showToolArtifact(context, viewerAttachment);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final resolved = _resolved ?? const InvalidMarkdownMedia();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxCacheHeight = (360 * dpr).round().clamp(360, 1440);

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
        onTap = () => unawaited(_openLocalImage(file, attachment));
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

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Material(
        color: qy.surface,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.controlAll,
          side: BorderSide(color: qy.line, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: onTap == null ? framed : InkWell(onTap: onTap, child: framed),
      ),
    );
  }
}

/// Markdown 链接组件：支持打开 `attachment:<ID>` 与本地文件，其余走外部网页链接校验。
class ChatMarkdownLink extends StatelessWidget {
  const ChatMarkdownLink({required this.span, required this.url, super.key});

  final InlineSpan span;
  final String url;

  Future<void> _handleTap(BuildContext context) async {
    final scope = ChatMarkdownMediaScope.maybeOf(context);
    final resolved = resolveMarkdownLink(
      url,
      attachments: scope?.attachments ?? const {},
      workingDirectory: scope?.workingDirectory,
      allowedLocalRoots: scope?.allowedLocalRoots ?? const [],
      allowAndroidSharedStorage: scope?.allowAndroidSharedStorage ?? true,
    );
    switch (resolved) {
      case AttachmentMarkdownLink(:final attachment):
        await showToolArtifact(context, attachment);
      case MissingAttachmentMarkdownLink():
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: const Text('找不到对应的附件或产物')));
      case ExternalWebMarkdownLink(:final url):
        await openExternalWebLink(context, url);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => _handleTap(context),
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
          Icon(LucideIcons.imageOff, size: 20, color: qy.ink2),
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

bool _isAttachmentScheme(String value) =>
    value.toLowerCase().startsWith('attachment:');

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
  required bool allowAndroidSharedStorage,
  required bool isAndroid,
}) {
  if (trimmed.isEmpty) return null;

  // file:// URI
  if (trimmed.toLowerCase().startsWith('file://')) {
    final path = _tryFileUriToPath(trimmed);
    if (path == null) return null;
    return _validateAllowedLocalPath(
      path,
      attachments: attachments,
      workingDirectory: workingDirectory,
      allowedLocalRoots: allowedLocalRoots,
      allowAndroidSharedStorage: allowAndroidSharedStorage,
      isAndroid: isAndroid,
    );
  }

  // 拒绝其他自定义协议（如 javascript:、content:、intent:）。
  if (_hasUriScheme(trimmed)) return null;

  // 绝对路径（支持 Android `/sdcard/...` 别名与 URL 编码空格）。
  if (trimmed.startsWith('/')) {
    final candidates = <String>[
      _normalizeAndroidPath(trimmed, isAndroid: isAndroid),
    ];
    final decoded = _tryDecodeUri(trimmed);
    if (decoded != null && decoded != trimmed) {
      candidates.add(_normalizeAndroidPath(decoded, isAndroid: isAndroid));
    }
    for (final candidate in candidates) {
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
  final relativeCandidates = <String>[trimmed];
  final decoded = _tryDecodeUri(trimmed);
  if (decoded != null && decoded != trimmed) {
    relativeCandidates.add(decoded);
  }

  final searchRoots = <String>[
    if (workingDirectory != null && workingDirectory.trim().isNotEmpty)
      workingDirectory.trim(),
    ...allowedLocalRoots.where((root) => root.trim().isNotEmpty),
  ];
  for (final root in searchRoots) {
    final canonicalRoot = _canonicalPath(root);
    for (final rel in relativeCandidates) {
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

Future<String> _canonicalPathAsync(String path) async {
  final normalized = p.normalize(p.absolute(path));
  try {
    return await File(normalized).resolveSymbolicLinks();
  } on FileSystemException {
    try {
      return await Directory(normalized).resolveSymbolicLinks();
    } on FileSystemException {
      return normalized;
    }
  }
}

Future<Attachment> _syntheticAttachmentAsync(File file) async {
  final canonical = await _canonicalPathAsync(file.path);
  final name = p.basename(canonical);
  final mime = lookupMimeType(canonical) ?? 'application/octet-stream';
  var size = 0;
  var modified = DateTime.now();
  try {
    final stat = await file.stat();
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

Attachment _syntheticAttachment(File file) {
  final canonical = _canonicalPath(file.path);
  final name = p.basename(canonical);
  final mime = lookupMimeType(canonical) ?? 'application/octet-stream';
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
