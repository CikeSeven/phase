import 'dart:io';

import '../../../core/error/failure.dart';
import '../../../core/native/phase_tools_client.dart';
import '../tools/tool.dart';

/// Rootfs archives legitimately contain links. Extracted in a single streaming pass
/// via Rust `phase-tools` (`flate2` + raw verified tar parser) with zero intermediate
/// `.tar` file on disk, creating links last and rewriting guest absolute targets to
/// contained relative targets; never traverses a link to write.
class RootfsArchive {
  static const maxTarBytes = 256 * 1024 * 1024;
  static const maxFileBytes = 64 * 1024 * 1024;
  static const maxEntries = 20000;

  Future<int> extract(
    File compressed,
    Directory destination,
    RunCancellation cancellation, {
    required Future<void> Function(List<String>, List<int>) setModes,
    required void Function(int bytes) progress,
    Set<String> reservedRootNames = const {},
  }) async {
    cancellation.throwIfCancelled();
    progress(0);
    try {
      final result = await PhaseToolsClient.extractTarGz(
        archivePath: compressed.path,
        destDir: destination.path,
        reservedRootNames: reservedRootNames,
        cancelFuture: cancellation.whenCancelled,
      );
      cancellation.throwIfCancelled();

      final paths = result.modePaths;
      final values = result.modeValues;
      const batchSize = 256;
      for (var i = 0; i < paths.length; i += batchSize) {
        cancellation.throwIfCancelled();
        final end = (i + batchSize) < paths.length
            ? (i + batchSize)
            : paths.length;
        await setModes(paths.sublist(i, end), values.sublist(i, end));
      }
      progress(result.totalBytes);
      return result.totalBytes;
    } on RustToolException catch (err) {
      if (err.code == 'cancelled') {
        cancellation.throwIfCancelled();
        throw ToolCancelled();
      }
      throw WorkspaceFailure(err.code, err.message);
    }
  }
}
