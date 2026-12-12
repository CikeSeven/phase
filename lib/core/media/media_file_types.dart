import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

/// 跨模块复用的本地媒体文件类型判断与 MIME 补齐工具。
///
/// 统一处理图片、SVG 与视频扩展名（补齐 `mime` 包在 `.mkv` / `.m4v` / `.avif` 等格式上的空缺），
/// 供 Markdown 媒体渲染、工具产物查看器、视频播放与外部应用打开共用。

const Map<String, String> _extensionMimeOverrides = {
  '.mp4': 'video/mp4',
  '.m4v': 'video/mp4',
  '.mov': 'video/quicktime',
  '.webm': 'video/webm',
  '.mkv': 'video/x-matroska',
  '.avi': 'video/x-msvideo',
  '.3gp': 'video/3gpp',
  '.ts': 'video/mp2t',
  '.m2ts': 'video/mp2t',
  '.flv': 'video/x-flv',
  '.wmv': 'video/x-ms-wmv',
  '.mpeg': 'video/mpeg',
  '.mpg': 'video/mpeg',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.bmp': 'image/bmp',
  '.svg': 'image/svg+xml',
  '.heic': 'image/heic',
  '.heif': 'image/heif',
  '.avif': 'image/avif',
  '.ico': 'image/x-icon',
  '.zip': 'application/zip',
  '.7z': 'application/x-7z-compressed',
  '.rar': 'application/vnd.rar',
  '.tar': 'application/x-tar',
  '.gz': 'application/gzip',
  '.pdf': 'application/pdf',
};

const Set<String> _imageExtensions = {
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.gif',
  '.bmp',
  '.svg',
  '.heic',
  '.heif',
  '.avif',
  '.ico',
};

const Set<String> _videoExtensions = {
  '.mp4',
  '.m4v',
  '.mov',
  '.webm',
  '.mkv',
  '.avi',
  '.3gp',
  '.ts',
  '.m2ts',
  '.flv',
  '.wmv',
  '.mpeg',
  '.mpg',
};

String _cleanExtension(String path) {
  final stripped = path.split(RegExp(r'[?#]')).first;
  return p.extension(stripped).toLowerCase();
}

/// 推断文件 MIME：优先保留明确的非兜底 MIME，其次按扩展名映射与 `mime` 库推断。
String resolveMediaMimeType(String? rawMime, String path) {
  final clean = rawMime?.trim().toLowerCase() ?? '';
  if (clean.isNotEmpty &&
      clean != 'application/octet-stream' &&
      clean != '*/*') {
    return clean;
  }
  final ext = _cleanExtension(path);
  final mapped = _extensionMimeOverrides[ext];
  if (mapped != null) return mapped;
  final stripped = path.split(RegExp(r'[?#]')).first;
  return lookupMimeType(stripped) ??
      (clean.isNotEmpty ? clean : 'application/octet-stream');
}

bool isSvgMedia(String? mimeType, String path) {
  final clean = mimeType?.trim().toLowerCase() ?? '';
  return clean == 'image/svg+xml' || _cleanExtension(path) == '.svg';
}

bool isImageMedia(String? mimeType, String path) {
  final clean = mimeType?.trim().toLowerCase() ?? '';
  if (clean.startsWith('image/')) return true;
  return _imageExtensions.contains(_cleanExtension(path));
}

bool isVideoMedia(String? mimeType, String path) {
  final clean = mimeType?.trim().toLowerCase() ?? '';
  if (clean.startsWith('video/')) return true;
  return _videoExtensions.contains(_cleanExtension(path));
}
