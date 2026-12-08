import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:path/path.dart' as p;

import '../../features/chat/rendering/block_ir.dart';
import 'api.dart' as frb_root;
import 'api/doc_api.dart' as frb_doc;
import 'frb_generated.dart';

/// Abstract document engine interface allowing lightweight test doubles when needed,
/// while production and standard tests run directly on [RustPhaseDocEngine].
abstract interface class PhaseDocEngine {
  int createSession();
  DocPatch? pushDelta(int sessionId, String chunk);
  DocPatch? setText(int sessionId, String text, {required bool finished});
  DocPatch? finishSession(int sessionId);
  void closeSession(int sessionId);
  List<RenderBlock> parseFullSync(String text);
  Future<List<RenderBlock>> parseFullAsync(String text);
  Uint32List highlightCodeSync(String? language, String code);
  String? languageForPath(String path);
}

final class RustPhaseDocEngine implements PhaseDocEngine {
  const RustPhaseDocEngine();

  static const int _fullParseCacheMaxEntries = 256;
  static const int _fullParseCacheMaxChars = 64 * 1024;
  static final LinkedHashMap<String, List<RenderBlock>> _fullParseCache =
      LinkedHashMap<String, List<RenderBlock>>();

  @visibleForTesting
  static void clearCaches() => _fullParseCache.clear();

  @override
  int createSession() => frb_doc.docSessionCreate().toInt();

  @override
  DocPatch? pushDelta(int sessionId, String chunk) {
    final patch = frb_doc.docSessionPushDelta(
      sessionId: BigInt.from(sessionId),
      chunk: chunk,
    );
    return patch == null ? null : DocPatch.fromFfi(patch);
  }

  @override
  DocPatch? setText(int sessionId, String text, {required bool finished}) {
    final patch = frb_doc.docSessionSetText(
      sessionId: BigInt.from(sessionId),
      text: text,
      finished: finished,
    );
    return patch == null ? null : DocPatch.fromFfi(patch);
  }

  @override
  DocPatch? finishSession(int sessionId) {
    final patch = frb_doc.docSessionFinish(sessionId: BigInt.from(sessionId));
    return patch == null ? null : DocPatch.fromFfi(patch);
  }

  @override
  void closeSession(int sessionId) {
    frb_doc.docSessionClose(sessionId: BigInt.from(sessionId));
  }

  @override
  List<RenderBlock> parseFullSync(String text) {
    if (text.isEmpty) return const [];
    final cacheable = text.length <= _fullParseCacheMaxChars;
    if (cacheable) {
      final hit = _fullParseCache.remove(text);
      if (hit != null) {
        _fullParseCache[text] = hit;
        return hit;
      }
    }
    final raw = frb_doc.docParseFullSync(text: text);
    final blocks = List<RenderBlock>.unmodifiable([
      for (final item in raw) RenderBlock.fromFfi(item),
    ]);
    if (cacheable) {
      _fullParseCache[text] = blocks;
      if (_fullParseCache.length > _fullParseCacheMaxEntries) {
        _fullParseCache.remove(_fullParseCache.keys.first);
      }
    }
    return blocks;
  }

  @override
  Future<List<RenderBlock>> parseFullAsync(String text) async {
    final raw = await frb_doc.docParseFullAsync(text: text);
    return [for (final item in raw) RenderBlock.fromFfi(item)];
  }

  @override
  Uint32List highlightCodeSync(String? language, String code) =>
      frb_doc.docHighlightCodeSync(language: language, code: code);

  @override
  String? languageForPath(String path) =>
      frb_doc.docLanguageForPath(path: path);
}

/// Process-wide lifecycle manager for the single `libphase_core.so` Rust core.
///
/// - On Android (`arm64-v8a`), loads `libphase_core.so` from APK `jniLibs`.
/// - On Linux (`x86_64`), resolves `build/rust-core/host/libphase_core.so` for
///   local `flutter test` and CI full-pipeline execution.
final class PhaseCore {
  PhaseCore._();

  static bool _initialized = false;
  static Future<void>? _initializing;
  static PhaseDocEngine _docEngine = const RustPhaseDocEngine();

  static bool get isInitialized => _initialized;

  static PhaseDocEngine get doc => _docEngine;

  @visibleForTesting
  static set docEngineOverride(PhaseDocEngine? engine) {
    _docEngine = engine ?? const RustPhaseDocEngine();
  }

  static String get version =>
      _initialized ? frb_root.coreVersion() : 'uninitialized';

  static Future<void> ensureInitialized({String? explicitLibraryPath}) {
    if (_initialized) return Future<void>.value();
    return _initializing ??= _initInternal(explicitLibraryPath);
  }

  static Future<void> _initInternal(String? explicitLibraryPath) async {
    try {
      final lib = _openExternalLibrary(explicitLibraryPath);
      await PhaseCoreApi.init(externalLibrary: lib);
      _initialized = true;
    } catch (e) {
      _initializing = null;
      rethrow;
    }
  }

  static ExternalLibrary _openExternalLibrary(String? explicitPath) {
    if (explicitPath != null && explicitPath.isNotEmpty) {
      return ExternalLibrary.open(explicitPath);
    }
    final envPath = Platform.environment['PHASE_CORE_LIB_PATH'];
    if (envPath != null && envPath.isNotEmpty && File(envPath).existsSync()) {
      return ExternalLibrary.open(envPath);
    }
    if (Platform.isAndroid) {
      return ExternalLibrary.open('libphase_core.so');
    }
    if (Platform.isLinux) {
      final resolved = _locateLinuxHostLibrary();
      if (resolved != null) {
        return ExternalLibrary.open(resolved);
      }
    }
    return ExternalLibrary.open('libphase_core.so');
  }

  static String? _locateLinuxHostLibrary() {
    var dir = Directory.current.absolute;
    for (var depth = 0; depth < 8; depth++) {
      final candidates = <String>[
        p.join(dir.path, 'build', 'rust-core', 'host', 'libphase_core.so'),
        p.join(
          dir.path,
          'build',
          'rust-core',
          'target',
          'release',
          'libphase_core.so',
        ),
        p.join(
          dir.path,
          'build',
          'rust-core',
          'target',
          'debug',
          'libphase_core.so',
        ),
        p.join(
          dir.path,
          'native',
          'phase_core',
          'target',
          'release',
          'libphase_core.so',
        ),
      ];
      for (final path in candidates) {
        if (File(path).existsSync()) return path;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return null;
  }
}
