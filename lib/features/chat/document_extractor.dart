import 'dart:io';
import 'dart:typed_data';

import '../../core/native/phase_tools_client.dart';

/// 文档文本抽取的结果。
class DocumentText {
  const DocumentText({required this.text, this.truncated = false});

  final String text;

  /// 是否因为体积上限被截断。
  final bool truncated;

  bool get isEmpty => text.trim().isEmpty;
}

/// 文档抽取的失败原因（界面据此给出明确提示）。
class DocumentExtractionException implements Exception {
  const DocumentExtractionException(this.reason);

  /// 面向用户的说明，例如「扫描件需要 OCR」。
  final String reason;

  @override
  String toString() => 'DocumentExtractionException($reason)';
}

/// 本地文档文本抽取：由 Rust `phase-tools` 驱动，支持 PDF (`lopdf`) 以及带防压缩炸弹保护的
/// 流式 DOCX / XLSX / PPTX / EPUB (`zip` + `quick-xml`)。
///
/// 抽取不改变原始文件：结果单独存成文本文件，由附件记录引用。
class DocumentExtractor {
  const DocumentExtractor();

  /// 抽取文本的最大字符数；超出按上限截断并标记。
  static const maxCharacters = 200000;

  static const _supportedExtensions = {'pdf', 'docx', 'xlsx', 'pptx', 'epub'};

  /// 该扩展名是否由本抽取器处理。
  static bool supports(String extension) =>
      _supportedExtensions.contains(extension.toLowerCase());

  Future<DocumentText> extract({
    required String path,
    required String extension,
  }) async {
    final bytes = await _readBytes(path);
    if (bytes == null) {
      throw const DocumentExtractionException('文件不可读或已丢失');
    }
    try {
      final result = await PhaseToolsClient.extractDocument(
        extension: extension.toLowerCase(),
        bytes: bytes,
        maxCharacters: maxCharacters,
        maxPdfPages: 0,
      );
      return DocumentText(text: result.text, truncated: result.truncated);
    } on RustToolException catch (err) {
      throw DocumentExtractionException(err.message);
    }
  }

  Future<Uint8List?> _readBytes(String path) async {
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null;
    }
  }
}
