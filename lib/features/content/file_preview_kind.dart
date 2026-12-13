import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/media/media_file_types.dart';
import '../../data/models/attachment.dart';

/// 应用内文件预览分类。
enum FilePreviewKind {
  /// 位图图片（PNG / JPEG / WebP / GIF 等）
  image,

  /// SVG 矢量图（支持原生缩放、复杂特性 WebView 渲染与源码切换）
  svg,

  /// 本地视频（硬件纹理播放器）
  video,

  /// HTML / XHTML 网页（应用内 WebView 渲染 + 源码切换）
  html,

  /// Markdown 文档（巧月原生渲染 + 源码切换）
  markdown,

  /// Mermaid 图表（离线渲染 + 源码切换）
  mermaid,

  /// CSV / TSV 表格（结构化表格预览 + 源码切换）
  csv,

  /// 代码与纯文本（分页 / 墨韵语法高亮阅读）
  text,

  /// 暂不支持应用内直接预览的二进制或复合格式（展示文件信息 + 外部打开）
  unsupported,
}

/// 根据附件元数据、文件名与可选本地文件句柄，决定应用内预览视图类型。
///
/// 职责边界：
/// - 优先按扩展名与非兜底 MIME 识别可直接渲染的富格式（SVG / HTML / Markdown / Mermaid / CSV / 图片 / 视频），
///   不受 `AttachmentKind.file`（自定义目录浏览或用户附件）阻断；
/// - 对 `.ts` 扩展名做头部字节探测，避免把 TypeScript 源码误判为 MPEG-2 TS 视频；
/// - 二进制与复合办公文档（PDF / DOCX / ZIP / BIN 等）返回 [FilePreviewKind.unsupported]。
FilePreviewKind resolveFilePreviewKind(Attachment attachment, {File? file}) {
  final pathHint = attachment.name.trim().isNotEmpty
      ? attachment.name
      : attachment.localPath;
  final ext = p.extension(pathHint).toLowerCase();
  final mime = resolveMediaMimeType(attachment.mimeType, pathHint);

  if (isSvgMedia(mime, pathHint)) {
    return FilePreviewKind.svg;
  }
  if (attachment.isImage || isImageMedia(mime, pathHint)) {
    return FilePreviewKind.image;
  }
  if (isHtmlMedia(mime, pathHint)) {
    return FilePreviewKind.html;
  }
  if (isMarkdownMedia(mime, pathHint)) {
    return FilePreviewKind.markdown;
  }
  if (isMermaidMedia(mime, pathHint)) {
    return FilePreviewKind.mermaid;
  }
  if (isTabularTextMedia(mime, pathHint)) {
    return FilePreviewKind.csv;
  }

  // `.ts` 同时可能是 MPEG-2 Transport Stream 视频或 TypeScript 源码：
  // 仅当附件显式标记为视频或文件头符合二进制 TS 包特征时才按视频播放。
  if (ext == '.ts' && attachment.kind != AttachmentKind.video) {
    final target = file ?? File(attachment.localPath);
    if (_isLikelyTextFile(target)) {
      return FilePreviewKind.text;
    }
  }

  if (attachment.isVideo || isVideoMedia(mime, pathHint)) {
    return FilePreviewKind.video;
  }

  if (attachment.isDocument) {
    return FilePreviewKind.unsupported;
  }

  if (isTextOrCodeMedia(mime, pathHint)) {
    return FilePreviewKind.text;
  }

  return FilePreviewKind.unsupported;
}

/// 探测小段文件头是否更像 UTF-8 文本而非二进制流（主要用于区分 `.ts` 源码与 MPEG-TS 视频）。
bool _isLikelyTextFile(File file) {
  RandomAccessFile? raf;
  try {
    if (!file.existsSync()) return false;
    final length = file.lengthSync();
    if (length == 0) return true;
    raf = file.openSync();
    final sampleLen = length < 1024 ? length : 1024;
    final bytes = raf.readSync(sampleLen);
    if (bytes.isEmpty) return true;
    // MPEG-2 TS 包每 188 字节以 0x47 同步字节开头。
    if (bytes.length >= 189 && bytes[0] == 0x47 && bytes[188] == 0x47) {
      return false;
    }
    var end = bytes.length;
    if (length > sampleLen) {
      // 避开在采样截断处把末尾多字节 UTF-8 字符腰斩。
      while (end > 0 && (bytes[end - 1] & 0xc0) == 0x80) {
        end--;
      }
      if (end > 0 && (bytes[end - 1] & 0x80) != 0) {
        end--;
      }
    }
    for (var i = 0; i < end; i++) {
      if (bytes[i] == 0) return false;
    }
    utf8.decode(bytes.sublist(0, end), allowMalformed: false);
    return true;
  } on Object {
    return false;
  } finally {
    try {
      raf?.closeSync();
    } catch (_) {}
  }
}
