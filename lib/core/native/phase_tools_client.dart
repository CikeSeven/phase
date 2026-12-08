import 'dart:async';
import 'dart:typed_data';

import 'api/tools_api.dart' as frb_tools;

/// Typed result of Rust `phase-tools` streaming `.tar.gz` extraction.
final class RustArchiveExtractResult {
  const RustArchiveExtractResult({
    required this.totalBytes,
    required this.modePaths,
    required this.modeValues,
  });

  final int totalBytes;
  final List<String> modePaths;
  final List<int> modeValues;
}

/// Typed result of Rust `phase-tools` document extraction (PDF/DOCX/XLSX/PPTX/EPUB).
final class RustDocumentResult {
  const RustDocumentResult({
    required this.text,
    required this.truncated,
    required this.pageCount,
  });

  final String text;
  final bool truncated;
  final int pageCount;
}

/// Typed failure thrown by [PhaseToolsClient] operations.
final class RustToolException implements Exception {
  const RustToolException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'RustToolException($code): $message';
}

/// Unified Dart facade over the Rust `phase-tools` local heavy-compute engine:
/// - Native `ignore` + `grep-searcher` + `globset` workspace search (no PRoot/shell)
/// - Single-pass streaming `.tar.gz` extraction (zero temp `.tar` on disk)
/// - Zip-bomb-safe DOCX/XLSX/PPTX/EPUB & `lopdf` PDF extraction
/// - `imara-diff` Histogram line diff (zero 500x500 degradation)
/// - LRU-cached `tiktoken-rs` BPE exact token counting (single & batch FFI)
abstract final class PhaseToolsClient {
  static int _nextOpId = 1;

  static int allocateOpId() => _nextOpId++;

  static bool cancelOp(int opId) =>
      frb_tools.toolsCancelOp(opId: BigInt.from(opId));

  /// Searches files (`findFiles: true`) or file contents (`findFiles: false`) directly
  /// on the local filesystem via Rust `ignore` + `grep-searcher`.
  static Future<String> workspaceSearch({
    required String rootDir,
    required bool findFiles,
    required String pattern,
    String? glob,
    bool ignoreCase = false,
    bool literal = false,
    int contextLines = 0,
    required int limit,
    int maxBytes = 50 * 1024,
    int maxLineChars = 500,
    Future<void>? cancelFuture,
  }) async {
    final opId = allocateOpId();
    var completed = false;
    if (cancelFuture != null) {
      unawaited(
        cancelFuture.then((_) {
          if (!completed) cancelOp(opId);
        }),
      );
    }
    try {
      final res = await frb_tools.toolsWorkspaceSearch(
        req: frb_tools.FfiSearchRequest(
          opId: BigInt.from(opId),
          rootDir: rootDir,
          findFiles: findFiles,
          pattern: pattern,
          glob: glob,
          ignoreCase: ignoreCase,
          literal: literal,
          contextLines: contextLines,
          limit: limit,
          maxBytes: maxBytes,
          maxLineChars: maxLineChars,
        ),
      );
      completed = true;
      if (res.errorCode != null) {
        throw RustToolException(res.errorCode!, res.errorMessage ?? '搜索失败');
      }
      return res.output;
    } finally {
      completed = true;
    }
  }

  /// Extracts a `.tar.gz` rootfs archive in a single streaming pass with full security checks.
  static Future<RustArchiveExtractResult> extractTarGz({
    required String archivePath,
    required String destDir,
    Set<String> reservedRootNames = const {},
    Future<void>? cancelFuture,
  }) async {
    final opId = allocateOpId();
    var completed = false;
    if (cancelFuture != null) {
      unawaited(
        cancelFuture.then((_) {
          if (!completed) cancelOp(opId);
        }),
      );
    }
    try {
      final res = await frb_tools.toolsExtractTarGz(
        opId: BigInt.from(opId),
        archivePath: archivePath,
        destDir: destDir,
        reservedRootNames: reservedRootNames.toList(growable: false),
      );
      completed = true;
      if (res.errorCode != null) {
        throw RustToolException(res.errorCode!, res.errorMessage ?? '归档解压失败');
      }
      return RustArchiveExtractResult(
        totalBytes: res.totalBytes.toInt(),
        modePaths: res.modePaths,
        modeValues: res.modeValues.toList(growable: false),
      );
    } finally {
      completed = true;
    }
  }

  /// Extracts plain text from PDF, DOCX, XLSX, PPTX, or EPUB bytes in Rust.
  static Future<RustDocumentResult> extractDocument({
    required String extension,
    required Uint8List bytes,
    int maxCharacters = 200000,
    int maxPdfPages = 0,
  }) async {
    final res = await frb_tools.toolsExtractDocument(
      extension_: extension,
      bytes: bytes,
      maxCharacters: maxCharacters,
      maxPdfPages: maxPdfPages,
    );
    if (res.errorCode != null) {
      throw RustToolException(res.errorCode!, res.errorMessage ?? '文档解析失败');
    }
    return RustDocumentResult(
      text: res.text,
      truncated: res.truncated,
      pageCount: res.pageCount,
    );
  }

  /// Computes a minimal Histogram line diff synchronously via Rust `imara-diff`.
  static List<frb_tools.FfiLineDiffEntry> lineDiffSync(
    String before,
    String after,
  ) => frb_tools.toolsLineDiffSync(before: before, after: after);

  /// Counts exact BPE tokens synchronously using Rust LRU-cached `tiktoken-rs`.
  static int countTokensSync(String text, {bool useCl100k = false}) =>
      frb_tools.toolsCountTokensSync(
        kind: useCl100k
            ? frb_tools.FfiTokenizerKind.cl100KBase
            : frb_tools.FfiTokenizerKind.o200KBase,
        text: text,
      );

  /// Batch-counts exact BPE tokens across many strings in a single FFI call.
  static Uint32List countTokensBatchSync(
    List<String> texts, {
    bool useCl100k = false,
  }) => frb_tools.toolsCountTokensBatchSync(
    kind: useCl100k
        ? frb_tools.FfiTokenizerKind.cl100KBase
        : frb_tools.FfiTokenizerKind.o200KBase,
    texts: texts,
  );
}
