import 'dart:convert';
import 'dart:io';

import '../../../data/models/tool_policy.dart';
import '../tools/tool.dart';
import 'browser_api.g.dart';
import 'browser_driver.dart';
import 'workbench/workbench_models.dart';

const _maxBrowserUrlLength = 4096;
const _maxBrowserScreenshotBytes = 4 * 1024 * 1024;
const _pngSignature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

/// 脱敏浏览器 URL，用于卡片、摘要与确认页展示（剥离 userinfo、查询参数与片段）。
String sanitizeBrowserUrlForDisplay(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return '';
  }
  final port = uri.hasPort ? ':${uri.port}' : '';
  final path = uri.path;
  return '${uri.scheme}://${uri.host}$port$path';
}

/// 面向界面单行展示的简短地址（`host/path`，剥离协议、认证与查询串）。
String compactBrowserUrlForDisplay(String? raw) {
  final sanitized = sanitizeBrowserUrlForDisplay(raw);
  if (sanitized.isEmpty) return '';
  final uri = Uri.tryParse(sanitized);
  if (uri == null || uri.host.isEmpty) return '';
  final port = uri.hasPort ? ':${uri.port}' : '';
  final path = uri.path == '/' ? '' : uri.path;
  return '${uri.host}$port$path';
}

/// 聚合式内置浏览器工具：以 `action` 分派导航、快照、截图、标签查询与关闭。
///
/// 职责边界：
/// - 输入：模型传入的 JSON 参数与当前会话上下文（按 `conversationId` 隔离标签池）；
/// - 输出：结构化 JSON 回执（截图同步登记为会话图片产物并清理临时文件）；
/// - 副作用：驱动原生 WebView 会话；全局共享 Cookie 持久保留登录态。
class BrowserTool extends Tool {
  const BrowserTool(this.driver, {this.supportsImages = true, this.observer});

  static const toolName = 'browser';
  static const actions = [
    'navigate',
    'snapshot',
    'screenshot',
    'tabs',
    'close',
  ];
  static const navigationDirections = ['back', 'forward', 'reload'];

  /// 审批模式下默认直接放行的低风险/只读动作。
  static bool isReadOnlyAction(Map<String, dynamic> arguments) => const {
    'snapshot',
    'screenshot',
    'tabs',
    'close',
  }.contains(arguments['action']);

  final BrowserDriver Function() driver;
  final bool supportsImages;
  final BrowserWorkbenchObserver Function()? observer;

  @override
  String get name => toolName;

  @override
  String get description =>
      '操作内置浏览器会话：打开或切换网页（navigate）、读取页面正文与可见交互元素（snapshot）、'
      '截取页面画面（screenshot）、列出标签（tabs）或关闭标签（close）。';

  @override
  String? get promptSnippet => '操作内置浏览器打开网页、读取页面快照或截图';

  @override
  List<String> get promptGuidelines => const [
    '浏览网页时先用 navigate 打开页面，再用 snapshot 读取正文和可交互元素；需要确认视觉布局时再调用 screenshot。',
    'navigate 支持传入 url，或使用 direction（back/forward/reload）在当前标签页内导航。',
  ];

  @override
  Set<String> get requiredCapabilities => const {'network'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      'action': {
        'type': 'string',
        'enum': actions,
        'description': '浏览器动作：navigate、snapshot、screenshot、tabs 或 close',
      },
      'description': toolDescriptionSchemaProperty,
      'url': {
        'type': 'string',
        'description': 'action=navigate 时要打开的 http 或 https 网址',
      },
      'direction': {
        'type': 'string',
        'enum': navigationDirections,
        'description': 'action=navigate 时的历史导航方向（与 url 二选一）',
      },
      'tabId': {'type': 'string', 'description': '目标标签 ID；省略时操作当前活动标签'},
      'newTab': {
        'type': 'boolean',
        'description': 'action=navigate 且提供 url 时是否在新标签打开',
      },
      'maxChars': {
        'type': 'integer',
        'minimum': 500,
        'maximum': 32000,
        'description': 'action=snapshot 时正文最大字符数（默认 12000）',
      },
      'maxElements': {
        'type': 'integer',
        'minimum': 10,
        'maximum': 150,
        'description': 'action=snapshot 时可见交互元素最大条数（默认 60）',
      },
      'all': {'type': 'boolean', 'description': 'action=close 时是否关闭当前会话全部标签'},
      'timeoutMs': {
        'type': 'integer',
        'minimum': 3000,
        'maximum': 60000,
        'description': '单次等待超时（毫秒）',
      },
    },
    'required': ['action'],
  };

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final action = arguments['action'];
    final allowedKeys = switch (action) {
      'navigate' => const {
        'action',
        'url',
        'direction',
        'tabId',
        'newTab',
        'timeoutMs',
      },
      'snapshot' => const {
        'action',
        'tabId',
        'maxChars',
        'maxElements',
        'timeoutMs',
      },
      'screenshot' => const {'action', 'tabId', 'timeoutMs'},
      'tabs' => const {'action'},
      'close' => const {'action', 'tabId', 'all'},
      _ => const <String>{},
    };
    if (allowedKeys.isEmpty) {
      return 'action 必须是 ${actions.join('/')} 之一';
    }
    if (arguments.keys.any(
      (key) => key != 'description' && !allowedKeys.contains(key),
    )) {
      return '请仅填写当前浏览器动作需要的参数';
    }

    final description = arguments['description'];
    if (description != null &&
        (description is! String || description.contains('\u0000'))) {
      return 'description 必须是有效字符串';
    }

    final tabId = arguments['tabId'];
    if (tabId != null) {
      if (tabId is! String ||
          tabId.trim().isEmpty ||
          tabId.length > 64 ||
          tabId.contains('\u0000')) {
        return 'tabId 必须是非空字符串';
      }
    }

    final timeoutMs = arguments['timeoutMs'];
    if (timeoutMs != null &&
        (timeoutMs is! int || timeoutMs < 3000 || timeoutMs > 60000)) {
      return 'timeoutMs 必须是 3000–60000 的整数毫秒';
    }

    switch (action) {
      case 'navigate':
        final rawUrl = arguments['url'];
        final rawDirection = arguments['direction'];
        final hasUrl = rawUrl != null;
        final hasDirection = rawDirection != null;
        if (hasUrl == hasDirection) {
          return 'navigate 必须提供 url 或 direction（二选一）';
        }
        if (hasUrl) {
          final urlError = _validateNavigationUrl(rawUrl);
          if (urlError != null) return urlError;
        }
        if (hasDirection) {
          if (rawDirection is! String ||
              !navigationDirections.contains(rawDirection)) {
            return 'direction 必须是 back、forward 或 reload';
          }
          if (arguments['newTab'] == true) {
            return '使用 direction 历史导航时不能同时指定 newTab';
          }
        }
        final newTab = arguments['newTab'];
        if (newTab != null && newTab is! bool) {
          return 'newTab 必须是布尔值';
        }
      case 'snapshot':
        final maxChars = arguments['maxChars'];
        if (maxChars != null &&
            (maxChars is! int || maxChars < 500 || maxChars > 32000)) {
          return 'maxChars 必须是 500–32000 的整数';
        }
        final maxElements = arguments['maxElements'];
        if (maxElements != null &&
            (maxElements is! int || maxElements < 10 || maxElements > 150)) {
          return 'maxElements 必须是 10–150 的整数';
        }
      case 'close':
        final closeAll = arguments['all'];
        if (closeAll != null && closeAll is! bool) {
          return 'all 必须是布尔值';
        }
        if (closeAll == true && tabId != null) {
          return '关闭全部标签时不能同时指定 tabId';
        }
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String?;
    switch (action) {
      case 'navigate':
        final direction = arguments['direction'] as String?;
        if (direction == 'back') return '在内置浏览器后退到上一页';
        if (direction == 'forward') return '在内置浏览器前进到下一页';
        if (direction == 'reload') return '刷新当前浏览器网页';
        final safeUrl = sanitizeBrowserUrlForDisplay(
          arguments['url'] as String?,
        );
        final prefix = arguments['newTab'] == true ? '在新标签打开网页' : '在内置浏览器打开网页';
        return safeUrl.isEmpty ? prefix : '$prefix $safeUrl';
      case 'snapshot':
        return '读取当前网页正文与交互元素快照';
      case 'screenshot':
        return '截取当前网页画面';
      case 'tabs':
        return '查看当前会话的浏览器标签列表';
      case 'close':
        return arguments['all'] == true ? '关闭当前会话的全部浏览器标签' : '关闭当前浏览器标签';
      default:
        return '操作内置浏览器';
    }
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final validation = validateArguments(arguments);
    if (validation != null) {
      return ToolOutcome.failure(validation, errorCode: 'invalidArguments');
    }
    cancellation.throwIfCancelled();

    final action = arguments['action'] as String;
    final ownerId = context.conversationId;
    final tabId = (arguments['tabId'] as String?)?.trim();
    final wb = observer?.call();
    if (wb != null) {
      await wb.beforeBrowserAction(
        ownerId: ownerId,
        action: action,
        arguments: arguments,
        cancellation: cancellation,
      );
    }

    late final ToolOutcome outcome;
    try {
      outcome = switch (action) {
        'navigate' => await _executeNavigate(
          arguments,
          ownerId,
          tabId,
          cancellation,
        ),
        'snapshot' => await _executeSnapshot(
          arguments,
          ownerId,
          tabId,
          cancellation,
        ),
        'screenshot' => await _executeScreenshot(
          arguments,
          context,
          ownerId,
          tabId,
          cancellation,
        ),
        'tabs' => await _executeTabs(ownerId, cancellation),
        'close' => await _executeClose(arguments, ownerId, tabId, cancellation),
        _ => const ToolOutcome.failure(
          '不支持的浏览器动作',
          errorCode: 'invalidArguments',
        ),
      };
    } catch (error) {
      wb?.afterBrowserAction(
        ownerId: ownerId,
        action: action,
        tabId: tabId,
        ok: false,
        errorMessage: error is ToolCancelled ? null : error.toString(),
      );
      rethrow;
    }

    if (wb != null) {
      Map<String, dynamic>? payload;
      if (outcome.ok) {
        try {
          final decoded = jsonDecode(outcome.content);
          if (decoded is Map<String, dynamic>) payload = decoded;
        } on FormatException {
          payload = null;
        }
      }
      wb.afterBrowserAction(
        ownerId: ownerId,
        action: action,
        tabId: (payload?['tabId'] as String?) ?? tabId,
        url: payload?['url'] as String?,
        title: payload?['title'] as String?,
        canGoBack: payload?['canGoBack'] as bool?,
        canGoForward: payload?['canGoForward'] as bool?,
        ok: outcome.ok,
        errorMessage: outcome.ok ? null : outcome.content,
      );
    }
    return outcome;
  }

  Future<ToolOutcome> _executeNavigate(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final rawDirection = arguments['direction'] as String?;
    final direction = switch (rawDirection) {
      'back' => BrowserNavigationDirection.back,
      'forward' => BrowserNavigationDirection.forward,
      'reload' => BrowserNavigationDirection.reload,
      _ => BrowserNavigationDirection.url,
    };
    final result = await driver().navigate(
      BrowserNavigateRequest(
        ownerId: ownerId,
        tabId: tabId,
        url: (arguments['url'] as String?)?.trim(),
        direction: direction,
        newTab: arguments['newTab'] as bool? ?? false,
        timeoutMs: arguments['timeoutMs'] as int? ?? 20000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _failureFromResult(result, '网页加载失败');
    }
    final tab = result.tab;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'navigate',
        'direction': ?rawDirection,
        'tabId': tab?.tabId ?? tabId ?? '',
        'url': tab?.url ?? (arguments['url'] as String? ?? ''),
        'title': tab?.title ?? '',
        'canGoBack': tab?.canGoBack ?? false,
        'canGoForward': tab?.canGoForward ?? false,
      }),
    );
  }

  Future<ToolOutcome> _executeSnapshot(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final result = await driver().snapshot(
      BrowserSnapshotRequest(
        ownerId: ownerId,
        tabId: tabId,
        maxChars: arguments['maxChars'] as int? ?? 12000,
        maxElements: arguments['maxElements'] as int? ?? 60,
        timeoutMs: arguments['timeoutMs'] as int? ?? 15000,
      ),
      cancellation,
    );
    if (!result.ok || result.snapshot == null) {
      return _failureFromResult(result, '读取网页快照失败');
    }
    final snap = result.snapshot!;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'snapshot',
        'tabId': snap.tabId,
        'url': snap.url,
        'title': snap.title,
        'text': snap.text,
        'textTruncated': snap.textTruncated,
        'elements': [
          for (final element in snap.elements)
            {
              'ref': element.ref,
              'role': element.role,
              'tag': element.tag,
              if (element.name.isNotEmpty) 'name': element.name,
              if (element.value != null && element.value!.isNotEmpty)
                'value': element.value,
              if (element.href != null && element.href!.isNotEmpty)
                'href': element.href,
              if (element.inputType != null && element.inputType!.isNotEmpty)
                'inputType': element.inputType,
              if (element.disabled) 'disabled': true,
            },
        ],
        'elementsTruncated': snap.elementsTruncated,
        'totalElements': snap.totalElements,
        'scrollY': snap.scrollY,
        'scrollHeight': snap.scrollHeight,
        'viewport': {
          'width': snap.viewportWidth,
          'height': snap.viewportHeight,
        },
        'canGoBack': snap.canGoBack,
        'canGoForward': snap.canGoForward,
      }),
    );
  }

  Future<ToolOutcome> _executeScreenshot(
    Map<String, dynamic> arguments,
    ToolContext context,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    if (!supportsImages) {
      return const ToolOutcome.failure(
        '当前模型不支持图片输入，无法查看网页截图；请改用 snapshot 读取页面正文与交互元素。',
        errorCode: 'unsupportedModelCapability',
      );
    }
    final result = await driver().screenshot(
      BrowserScreenshotRequest(
        ownerId: ownerId,
        tabId: tabId,
        timeoutMs: arguments['timeoutMs'] as int? ?? 15000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _failureFromResult(result, '截取网页画面失败');
    }
    final path = result.screenshotPath;
    if (path == null || path.isEmpty) {
      return const ToolOutcome.failure(
        '网页截图未返回有效图片文件',
        errorCode: 'screenshotFailed',
      );
    }
    final file = File(path);
    late final List<int> bytes;
    try {
      if (!await file.exists()) {
        return const ToolOutcome.failure(
          '网页截图临时文件不存在',
          errorCode: 'screenshotFailed',
        );
      }
      final length = await file.length();
      if (length <= 0 || length > _maxBrowserScreenshotBytes) {
        return const ToolOutcome.failure(
          '网页截图文件大小超出限制',
          errorCode: 'screenshotFailed',
        );
      }
      bytes = await file.readAsBytes();
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // 忽略临时文件清理错误。
      }
    }
    if (!_hasPngSignature(bytes)) {
      return const ToolOutcome.failure(
        '网页截图格式无效（非 PNG 图片）',
        errorCode: 'screenshotFailed',
      );
    }
    cancellation.throwIfCancelled();
    final saved = await context.storage.registerBytes(
      conversationId: context.conversationId,
      name: 'browser-${context.toolCallId}.png',
      mimeType: 'image/png',
      bytes: bytes,
    );
    final tab = result.tab;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'screenshot',
        'tabId': tab?.tabId ?? tabId ?? '',
        'url': tab?.url ?? '',
        'title': tab?.title ?? '',
        if (result.screenshotWidth != null) 'width': result.screenshotWidth,
        if (result.screenshotHeight != null) 'height': result.screenshotHeight,
        'artifactId': saved.id,
      }),
      artifacts: [saved.id],
    );
  }

  Future<ToolOutcome> _executeTabs(
    String ownerId,
    RunCancellation cancellation,
  ) async {
    final result = await driver().listTabs(ownerId);
    cancellation.throwIfCancelled();
    if (!result.ok) {
      return _failureFromResult(result, '获取浏览器标签列表失败');
    }
    return ToolOutcome.success(
      jsonEncode({
        'action': 'tabs',
        'activeTabId': result.tab?.tabId,
        'tabs': [
          for (final tab in result.tabs)
            {
              'tabId': tab.tabId,
              'url': tab.url,
              'title': tab.title,
              'active': tab.active,
              'canGoBack': tab.canGoBack,
              'canGoForward': tab.canGoForward,
              'loading': tab.loading,
            },
        ],
      }),
    );
  }

  Future<ToolOutcome> _executeClose(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final result = await driver().close(
      BrowserCloseRequest(
        ownerId: ownerId,
        tabId: tabId,
        closeAll: arguments['all'] as bool? ?? false,
      ),
    );
    cancellation.throwIfCancelled();
    if (!result.ok) {
      return _failureFromResult(result, '关闭浏览器标签失败');
    }
    return ToolOutcome.success(
      jsonEncode({
        'action': 'close',
        'closedCount': result.closedCount ?? 0,
        'remainingTabs': result.tabs.length,
        'activeTabId': result.tab?.tabId,
      }),
    );
  }

  ToolOutcome _failureFromResult(BrowserResult result, String fallback) {
    final code = result.errorCode ?? 'browserError';
    final message = (result.errorMessage ?? '').trim().isNotEmpty
        ? result.errorMessage!.trim()
        : fallback;
    return ToolOutcome.failure(message, errorCode: code);
  }
}

String? _validateNavigationUrl(Object? raw) {
  if (raw is! String) return 'url 必须是字符串';
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 'url 不能为空';
  if (trimmed.length > _maxBrowserUrlLength) return 'url 长度超出上限';
  if (trimmed.contains('\u0000') ||
      trimmed.contains('\r') ||
      trimmed.contains('\n')) {
    return 'url 不能包含控制字符';
  }
  final schemeMatch = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):')
      .firstMatch(trimmed);
  if (schemeMatch != null) {
    final scheme = schemeMatch.group(1)!.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return '仅允许打开 http 或 https 网址';
    }
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return '请提供完整的 http 或 https 网址';
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return '仅允许打开 http 或 https 网址';
  }
  if (uri.userInfo.isNotEmpty) {
    return '不允许在网址中携带认证信息';
  }
  return null;
}

bool _hasPngSignature(List<int> bytes) {
  if (bytes.length < _pngSignature.length) return false;
  for (var i = 0; i < _pngSignature.length; i++) {
    if (bytes[i] != _pngSignature[i]) return false;
  }
  return true;
}
