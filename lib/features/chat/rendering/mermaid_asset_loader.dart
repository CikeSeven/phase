import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Lazily decompresses and caches the offline `assets/renderers/mermaid.min.js.gz` bundle
/// in memory on first Mermaid render — 100% offline with zero CDN requests.
abstract final class MermaidAssetLoader {
  static const String assetPath = 'assets/renderers/mermaid.min.js.gz';

  static String? _cachedScript;
  static Future<String>? _loading;

  static Future<String> loadScript() {
    final hit = _cachedScript;
    if (hit != null) return Future<String>.value(hit);
    return _loading ??= _loadInternal();
  }

  static Future<String> _loadInternal() async {
    try {
      final data = await rootBundle.load(assetPath);
      final compressed = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final rawBytes = gzip.decode(compressed);
      final script = utf8.decode(rawBytes);
      _cachedScript = script;
      return script;
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }
}
