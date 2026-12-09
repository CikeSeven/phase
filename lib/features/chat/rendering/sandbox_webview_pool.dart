import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// Global pool enforcing a strict maximum of [maxActive] live sandbox WebView instances
/// simultaneously across Mermaid diagrams and inline HTML previews.
///
/// Evicts the least-recently-used instance when budget is exceeded and enforces strict
/// security lockdown: disables `file://`, `content://`, geolocation, and blocks all
/// external network navigations.
final class SandboxWebViewPool {
  SandboxWebViewPool._();

  static const int maxActive = 2;

  static final LinkedHashMap<Object, _PoolEntry> _active =
      LinkedHashMap<Object, _PoolEntry>();

  static int get activeCount => _active.length;

  /// True only on Android runtime where Android WebView platform implementation exists.
  static bool get isSupportedPlatform =>
      !kIsWeb && Platform.isAndroid && WebViewPlatform.instance != null;

  /// Acquires a locked-down [WebViewController] for [ownerToken].
  /// If active instances reach [maxActive], the oldest entry is cleanly evicted first.
  static WebViewController acquire({
    required Object ownerToken,
    required VoidCallback onEvicted,
  }) {
    final existing = _active.remove(ownerToken);
    if (existing != null) {
      _active[ownerToken] = existing;
      return existing.controller;
    }

    while (_active.length >= maxActive) {
      final oldestKey = _active.keys.first;
      final oldest = _active.remove(oldestKey);
      if (oldest != null) {
        _disposeController(oldest.controller);
        oldest.onEvicted();
      }
    }

    final controller = _createLockedController();
    _active[ownerToken] = _PoolEntry(
      controller: controller,
      onEvicted: onEvicted,
    );
    return controller;
  }

  /// Releases [ownerToken]'s WebView immediately (e.g. when scrolled offscreen or disposed).
  static void release(Object ownerToken) {
    final entry = _active.remove(ownerToken);
    if (entry != null) {
      _disposeController(entry.controller);
    }
  }

  /// Creates an isolated locked-down [WebViewController] for short-lived fullscreen
  /// modal previews without evicting active inline diagram WebViews in the chat list.
  /// Callers must pair this with [disposeModalController] in `dispose()`.
  static WebViewController createModalController() => _createLockedController();

  /// Releases a modal [WebViewController] created via [createModalController].
  static void disposeModalController(WebViewController controller) =>
      _disposeController(controller);

  @visibleForTesting
  static void releaseAll() {
    final entries = _active.values.toList(growable: false);
    _active.clear();
    for (final entry in entries) {
      _disposeController(entry.controller);
      entry.onEvicted();
    }
  }

  static WebViewController _createLockedController() {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri != null &&
                (request.url == 'about:blank' || uri.scheme == 'data')) {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
        ),
      );
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      platform
        ..setAllowFileAccess(false)
        ..setAllowContentAccess(false)
        ..setMediaPlaybackRequiresUserGesture(true)
        ..setGeolocationPermissionsPromptCallbacks(
          onShowPrompt: (_) async =>
              const GeolocationPermissionsResponse(allow: false, retain: false),
        );
    }
    return controller;
  }

  static void _disposeController(WebViewController controller) {
    try {
      controller
        ..setJavaScriptMode(JavaScriptMode.disabled)
        ..loadHtmlString('');
    } catch (_) {
      // Ignore cleanup errors on already-detached native views.
    }
  }
}

final class _PoolEntry {
  const _PoolEntry({required this.controller, required this.onEvicted});

  final WebViewController controller;
  final VoidCallback onEvicted;
}
