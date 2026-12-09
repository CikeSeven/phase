import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/logger.dart';
import 'mermaid_asset_loader.dart';
import 'sandbox_webview_pool.dart';

/// Cached output of a single Mermaid diagram render.
@immutable
final class MermaidRenderResult {
  const MermaidRenderResult({
    required this.width,
    required this.height,
    this.pngBytes,
    this.rawSvg,
  });

  /// Natural logical diagram width in CSS pixels.
  final double width;

  /// Natural logical diagram height in CSS pixels.
  final double height;

  /// High-DPI (up to 3x) rasterized PNG bytes for zero-PlatformView Flutter rendering.
  final Uint8List? pngBytes;

  /// Fallback raw SVG markup if the diagram required `<foreignObject>` and could not
  /// be rasterized cleanly onto `<canvas>`.
  final String? rawSvg;

  bool get hasImage => pngBytes != null && pngBytes!.isNotEmpty;
}

/// Minimal bridge interface representing the single persistent headless Mermaid worker.
/// Production uses an isolated Android [WebViewController]; tests may inject a fake
/// bridge to exercise the full serial queue, LRU cache, timeout reset, and widget tree.
abstract interface class MermaidWorkerBridge {
  Future<void> dispatchJob(String payloadJson);
  void dispose();
}

typedef MermaidWorkerBridgeFactory = Future<MermaidWorkerBridge> Function(
  void Function(String message) onMessage,
);

final class _AndroidWebViewWorkerBridge implements MermaidWorkerBridge {
  _AndroidWebViewWorkerBridge(this._controller);

  final WebViewController _controller;

  @override
  Future<void> dispatchJob(String payloadJson) =>
      _controller.runJavaScript('window.__phaseRenderMermaid($payloadJson);');

  @override
  void dispose() => SandboxWebViewPool.disposeModalController(_controller);
}

/// Process-wide single headless WebView Mermaid render worker with serial queueing
/// and a bounded 48-entry LRU bitmap cache.
///
/// Why headless bitmap rendering instead of inline `WebViewWidget`s inside `ChatTranscript`:
/// - Eliminates `PlatformView` pool eviction thrashing (zero "离屏回收" flickering loops
///   even when 10+ Mermaid diagrams appear in the same conversation).
/// - Parses the 2.5 MB `mermaid.min.js` bundle only once per process instead of once per card.
/// - Renders diagrams as pure Flutter `Image.memory` with `BoxFit.contain` (zero clipping,
///   120Hz scrolling, and native Flutter `InteractiveViewer` fullscreen pinch-zoom).
final class MermaidRenderEngine {
  MermaidRenderEngine._();

  static const int _maxCacheEntries = 48;
  static const Duration _defaultRenderTimeout = Duration(seconds: 12);

  static final LinkedHashMap<(String, bool), MermaidRenderResult> _cache =
      LinkedHashMap<(String, bool), MermaidRenderResult>();
  static final Map<(String, bool), Future<MermaidRenderResult>> _inflight = {};

  static MermaidWorkerBridge? _worker;
  static Completer<void>? _workerReady;
  static int _nextJobId = 1;
  static final Map<int, Completer<MermaidRenderResult>> _pendingJobs = {};
  static Future<void> _serialChain = Future<void>.value();

  static MermaidWorkerBridgeFactory? _testBridgeFactory;
  static Duration? _testTimeoutOverride;

  /// True when either Android WebView runtime is available or a test bridge is installed.
  static bool get isAvailable =>
      _testBridgeFactory != null || SandboxWebViewPool.isSupportedPlatform;

  static Duration get _effectiveTimeout =>
      _testTimeoutOverride ?? _defaultRenderTimeout;

  /// Synchronous cache lookup so previously rendered diagrams display on Frame 0
  /// without any loading placeholder or height jump when scrolling back.
  static MermaidRenderResult? getCached(String source, Brightness brightness) {
    final key = (source, brightness == Brightness.dark);
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
    }
    return hit;
  }

  /// Renders [source] in [qy] theme via the single shared headless worker, coalescing
  /// duplicate concurrent requests and caching the resulting PNG in memory.
  static Future<MermaidRenderResult> render({
    required String source,
    required QiaoyueColors qy,
    required Brightness brightness,
  }) {
    final dark = brightness == Brightness.dark;
    final key = (source, dark);
    final cached = getCached(source, brightness);
    if (cached != null) return Future<MermaidRenderResult>.value(cached);

    final existing = _inflight[key];
    if (existing != null) return existing;

    final future = _enqueueRender(source: source, qy: qy, dark: dark);
    _inflight[key] = future;
    // Use then(onError:) instead of unawaited whenComplete() so render errors
    // never leak as unhandled async zone exceptions when callers catch `future`.
    unawaited(
      future.then<void>(
        (_) {
          if (identical(_inflight[key], future)) _inflight.remove(key);
        },
        onError: (Object _, StackTrace _) {
          if (identical(_inflight[key], future)) _inflight.remove(key);
        },
      ),
    );
    return future;
  }

  @visibleForTesting
  static void clearCache() {
    _cache.clear();
    _inflight.clear();
  }

  @visibleForTesting
  static void setWorkerBridgeFactoryForTest(
    MermaidWorkerBridgeFactory? factory, {
    Duration? timeoutOverride,
  }) {
    _resetWorker();
    _cache.clear();
    _inflight.clear();
    _serialChain = Future<void>.value();
    _testBridgeFactory = factory;
    _testTimeoutOverride = timeoutOverride;
  }

  @visibleForTesting
  static int get cacheLengthForTest => _cache.length;

  @visibleForTesting
  static void putCachedForTest(
    String source,
    Brightness brightness,
    MermaidRenderResult result,
  ) {
    _storeCache((source, brightness == Brightness.dark), result);
  }

  static void _storeCache((String, bool) key, MermaidRenderResult result) {
    _cache.remove(key);
    _cache[key] = result;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  static Future<MermaidRenderResult> _enqueueRender({
    required String source,
    required QiaoyueColors qy,
    required bool dark,
  }) {
    final resultCompleter = Completer<MermaidRenderResult>();
    _serialChain = _serialChain.catchError((_) {}).then((_) async {
      try {
        final res = await _runSingleJob(source: source, qy: qy, dark: dark);
        _storeCache((source, dark), res);
        if (!resultCompleter.isCompleted) resultCompleter.complete(res);
      } catch (e, st) {
        if (!resultCompleter.isCompleted) {
          resultCompleter.completeError(e, st);
        }
      }
    });
    return resultCompleter.future;
  }

  static Future<void> _ensureWorker() async {
    if (_worker != null && _workerReady != null) {
      return _workerReady!.future;
    }
    final ready = Completer<void>();
    _workerReady = ready;
    try {
      final testFactory = _testBridgeFactory;
      if (testFactory != null) {
        final bridge = await testFactory(_handleWorkerMessage);
        _worker = bridge;
      } else {
        final script = await MermaidAssetLoader.loadScript();
        final ctrl = SandboxWebViewPool.createModalController();
        await ctrl.addJavaScriptChannel(
          'PhaseMermaidWorker',
          onMessageReceived: (msg) => _handleWorkerMessage(msg.message),
        );
        _worker = _AndroidWebViewWorkerBridge(ctrl);
        await ctrl.loadHtmlString(
          buildMermaidWorkerHostHtml(script),
          baseUrl: 'https://phase.local/',
        );
      }
      await ready.future.timeout(_effectiveTimeout);
    } catch (e) {
      AppLogger.warning(
        'MermaidRenderEngine worker init failed: ${e.runtimeType}',
      );
      _resetWorker();
      rethrow;
    }
  }

  static void _resetWorker() {
    final old = _worker;
    _worker = null;
    _workerReady = null;
    old?.dispose();
    for (final c in _pendingJobs.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('Mermaid 渲染引擎已重置'));
      }
    }
    _pendingJobs.clear();
  }

  static Future<MermaidRenderResult> _runSingleJob({
    required String source,
    required QiaoyueColors qy,
    required bool dark,
  }) async {
    await _ensureWorker();
    final ctrl = _worker;
    if (ctrl == null) {
      throw StateError('Mermaid 渲染引擎不可用');
    }
    final jobId = _nextJobId++;
    final completer = Completer<MermaidRenderResult>();
    _pendingJobs[jobId] = completer;

    final payload = jsonEncode({
      'id': jobId,
      'source': source,
      'dark': dark,
      'bg': null,
      'themeVariables': {
        'darkMode': dark,
        'background': 'transparent',
        'primaryColor': _hexColor(qy.code),
        'mainBkg': _hexColor(qy.code),
        'primaryTextColor': _hexColor(qy.ink),
        'textColor': _hexColor(qy.ink),
        'titleColor': _hexColor(qy.ink),
        'primaryBorderColor': _hexColor(qy.outline),
        'nodeBorder': _hexColor(qy.outline),
        'lineColor': _hexColor(qy.thread),
        'secondaryColor': _hexColor(qy.bg),
        'clusterBkg': _hexColor(qy.bg),
        'clusterBorder': _hexColor(qy.outline),
        'tertiaryColor': _hexColor(qy.surface),
        'edgeLabelBackground': _hexColor(qy.surface),
        'sectionBkgColor': _hexColor(qy.bg),
        'altSectionBkgColor': _hexColor(qy.surface),
        'sectionBkgColor2': _hexColor(qy.bg),
        'gridColor': _hexColor(qy.dashed),
        'taskBkgColor': _hexColor(qy.code),
        'taskBorderColor': _hexColor(qy.outline),
        'taskTextColor': _hexColor(qy.ink),
        'taskTextDarkColor': _hexColor(qy.ink),
        'taskTextOutsideColor': _hexColor(qy.ink),
        'taskTextClickableColor': _hexColor(qy.accent),
        'activeTaskBkgColor': _hexColor(qy.halo),
        'activeTaskBorderColor': _hexColor(qy.accent),
        'doneTaskBkgColor': _hexColor(qy.readyBg),
        'doneTaskBorderColor': _hexColor(qy.ready),
        'critBkgColor': _hexColor(qy.errBg),
        'critBorderColor': _hexColor(qy.err),
        'todayLineColor': _hexColor(qy.accent),
        'fontFamily': 'sans-serif',
        'fontSize': '14px',
      },
    });

    final jobFuture = completer.future.timeout(_effectiveTimeout);
    // Attach an error-absorbing observer before awaiting dispatchJob so synchronous
    // error replies from the JS channel never surface as unhandled zone errors.
    unawaited(
      jobFuture.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );

    try {
      await ctrl.dispatchJob(payload);
      return await jobFuture;
    } on TimeoutException {
      _pendingJobs.remove(jobId);
      _resetWorker();
      throw TimeoutException('Mermaid 图表渲染超时');
    } catch (_) {
      _pendingJobs.remove(jobId);
      rethrow;
    }
  }

  static void _handleWorkerMessage(String raw) {
    if (raw == 'worker:ready') {
      final ready = _workerReady;
      if (ready != null && !ready.isCompleted) {
        ready.complete();
      }
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final id = decoded['id'];
      if (id is! int) return;
      final completer = _pendingJobs.remove(id);
      if (completer == null || completer.isCompleted) return;

      final err = decoded['error'];
      if (err is String && err.isNotEmpty) {
        completer.completeError(FormatException(err));
        return;
      }

      final w = (decoded['width'] as num?)?.toDouble() ?? 300.0;
      final h = (decoded['height'] as num?)?.toDouble() ?? 200.0;
      final pngBase64 = decoded['pngBase64'] as String?;
      final svg = decoded['svg'] as String?;
      Uint8List? pngBytes;
      if (pngBase64 != null && pngBase64.isNotEmpty) {
        pngBytes = base64Decode(pngBase64);
      }
      completer.complete(
        MermaidRenderResult(
          width: w.clamp(40.0, 8000.0),
          height: h.clamp(40.0, 8000.0),
          pngBytes: pngBytes,
          rawSvg: svg,
        ),
      );
    } catch (e) {
      // Ignore malformed bridge frames; job timeout cleans up safely.
    }
  }

  static String _hexColor(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// Builds the persistent single-load headless HTML host that evaluates `mermaid.min.js`
  /// once and rasterizes each queued diagram to a crisp 3x PNG using UTF-8 `TextEncoder`
  /// (safe for CJK/Emoji) and `getBBox()` viewBox expansion (zero edge clipping).
  ///
  /// Uses `setTimeout` instead of `requestAnimationFrame` because unattached headless
  /// Android `WebView` instances do not tick display VSync frames.
  static String buildMermaidWorkerHostHtml(String mermaidScript) {
    return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none';"/>
<style>
  html, body { margin: 0; padding: 0; width: 960px; min-width: 960px; height: 800px; background: transparent; }
  #work { position: fixed; left: 0; top: 0; width: 960px; visibility: hidden; }
</style>
</head>
<body>
<div id="work"></div>
<script>$mermaidScript</script>
<script>
(function() {
  const work = document.getElementById('work');
  const encoder = new TextEncoder();

  function utf8ToBase64(str) {
    const bytes = encoder.encode(str);
    let bin = '';
    const chunk = 0x8000;
    for (let i = 0; i < bytes.length; i += chunk) {
      bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
    }
    return btoa(bin);
  }

  function expandViewBoxAndSize(svgEl) {
    let vbX = 0, vbY = 0, vbW = 0, vbH = 0;
    const vb = svgEl.getAttribute('viewBox');
    if (vb) {
      const parts = vb.trim().split(/[\\s,]+/).map(Number);
      if (parts.length === 4 && parts[2] > 0 && parts[3] > 0) {
        vbX = parts[0]; vbY = parts[1]; vbW = parts[2]; vbH = parts[3];
      }
    }
    // Strip off-chart Gantt `<g class="today">` lines (e.g. a 2024 schedule rendered in
    // 2026 places the today line at x = +25,000px, which would otherwise explode getBBox()).
    if (vbW > 0) {
      try {
        const todayGroups = svgEl.querySelectorAll('g.today');
        for (let i = 0; i < todayGroups.length; i++) {
          const line = todayGroups[i].querySelector('line');
          if (!line) continue;
          const x1 = parseFloat(line.getAttribute('x1'));
          if (isFinite(x1) && (x1 < vbX - 20 || x1 > vbX + vbW + 20)) {
            todayGroups[i].remove();
          }
        }
      } catch (_) {}
    }
    let minX = vbX, minY = vbY, w = vbW, h = vbH;
    const pad = 16;
    try {
      const bb = svgEl.getBBox();
      if (bb && isFinite(bb.x) && isFinite(bb.y) && bb.width > 1 && bb.height > 1) {
        // Guard against any other off-canvas outlier element exploding getBBox() far beyond
        // Mermaid's declared viewBox.
        const isOutlier = vbW > 0 && vbH > 0 && (bb.width > vbW * 1.6 || bb.height > vbH * 1.6);
        if (!isOutlier) {
          minX = bb.x - pad;
          minY = bb.y - pad;
          w = bb.width + pad * 2;
          h = bb.height + pad * 2;
        }
      }
    } catch (_) {}
    if (w <= 0 || h <= 0) {
      const rect = svgEl.getBoundingClientRect();
      w = Math.max(120, rect.width || 360);
      h = Math.max(80, rect.height || 220);
    }
    svgEl.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
    svgEl.setAttribute('viewBox', minX + ' ' + minY + ' ' + w + ' ' + h);
    svgEl.setAttribute('width', String(Math.ceil(w)));
    svgEl.setAttribute('height', String(Math.ceil(h)));
    svgEl.style.maxWidth = 'none';
    return { w: Math.ceil(w), h: Math.ceil(h) };
  }

  function rasterizeSvgToPng(svgMarkup, w, h, bgColor) {
    return new Promise(function(resolve) {
      let settled = false;
      function done(val) {
        if (settled) return;
        settled = true;
        clearTimeout(guard);
        resolve(val);
      }
      const guard = setTimeout(function() { done(null); }, 5000);
      const maxDim = 3600;
      const maxPixels = 3000000;
      const byDim = maxDim / Math.max(w, h, 1);
      const byArea = Math.sqrt(maxPixels / Math.max(w * h, 1));
      const dpr = Math.max(0.5, Math.min(3.0, byDim, byArea));
      const cw = Math.max(1, Math.round(w * dpr));
      const ch = Math.max(1, Math.round(h * dpr));
      const img = new Image();
      img.onload = function() {
        try {
          const canvas = document.createElement('canvas');
          canvas.width = cw;
          canvas.height = ch;
          const ctx = canvas.getContext('2d');
          if (!ctx) { done(null); return; }
          if (bgColor) {
            ctx.fillStyle = bgColor;
            ctx.fillRect(0, 0, cw, ch);
          }
          ctx.drawImage(img, 0, 0, cw, ch);
          const dataUrl = canvas.toDataURL('image/png');
          const prefix = 'data:image/png;base64,';
          done(dataUrl.startsWith(prefix) ? dataUrl.slice(prefix.length) : null);
        } catch (_) {
          done(null);
        }
      };
      img.onerror = function() { done(null); };
      img.src = 'data:image/svg+xml;base64,' + utf8ToBase64(svgMarkup);
    });
  }

  window.__phaseRenderMermaid = async function(req) {
    const id = req.id;
    try {
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: 'strict',
        theme: 'base',
        htmlLabels: false,
        themeCSS: '.cluster rect { rx: 8px; ry: 8px; stroke-width: 1.25px !important; } .edgeLabel rect { rx: 4px; ry: 4px; } .titleText { font-weight: 600; }',
        flowchart: {
          htmlLabels: false,
          useMaxWidth: false,
          padding: 18,
          subGraphTitleMargin: { top: 8, bottom: 12 }
        },
        class: { htmlLabels: false, useMaxWidth: false },
        state: { htmlLabels: false, useMaxWidth: false },
        sequence: { useMaxWidth: false },
        gantt: {
          useMaxWidth: false,
          useWidth: 760,
          barHeight: 24,
          barGap: 6,
          topPadding: 48,
          leftPadding: 110,
          rightPadding: 48,
          fontSize: 12,
          sectionFontSize: 12
        },
        c4: { useMaxWidth: false, useWidth: 760 },
        xyChart: { useMaxWidth: false, useWidth: 760 },
        requirement: { useMaxWidth: false, useWidth: 760 },
        pie: { useMaxWidth: false, useWidth: 760 },
        er: { useMaxWidth: false },
        themeVariables: req.themeVariables
      });
      const renderId = 'phase_mmd_' + id;
      const out = await mermaid.render(renderId, req.source, work);
      work.innerHTML = out.svg;
      await new Promise(function(r) { setTimeout(r, 0); });
      const svgEl = work.querySelector('svg');
      let size = { w: 360, h: 220 };
      let finalSvg = out.svg;
      if (svgEl) {
        size = expandViewBoxAndSize(svgEl);
        finalSvg = new XMLSerializer().serializeToString(svgEl);
      }
      work.innerHTML = '';
      const hasForeign = /<foreignObject\\b/i.test(finalSvg);
      const pngBase64 = hasForeign
        ? null
        : await rasterizeSvgToPng(finalSvg, size.w, size.h, req.bg);
      PhaseMermaidWorker.postMessage(JSON.stringify({
        id: id,
        width: size.w,
        height: size.h,
        pngBase64: pngBase64,
        svg: finalSvg
      }));
    } catch (err) {
      work.innerHTML = '';
      PhaseMermaidWorker.postMessage(JSON.stringify({
        id: id,
        error: err && err.message ? err.message : String(err)
      }));
    }
  };

  if (window.PhaseMermaidWorker) {
    PhaseMermaidWorker.postMessage('worker:ready');
  }
})();
</script>
</body>
</html>''';
  }
}
