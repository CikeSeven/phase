import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../data/models/tool_policy.dart';
import '../tools/file_text.dart';
import '../tools/tool.dart';
import '../workspace/workspace_file_access.dart';
import 'browser_api.g.dart';
import 'browser_driver.dart';
import 'browser_tool_schema.dart';
import 'workbench/workbench_models.dart';

const _maxBrowserScreenshotBytes = 4 * 1024 * 1024;
const _maxBrowserUploadBytes = 10 * 1024 * 1024;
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

/// 聚合式内置浏览器工具：以 `action` 分派导航、快照、截图、交互操作、等待、控制台与标签管理。
///
/// 职责边界：
/// - 输入：模型传入的 JSON 参数与当前会话上下文（按 `conversationId` 隔离标签池）；
/// - 输出：结构化 JSON 回执（截图同步登记为会话图片产物并清理临时文件）；
/// - 副作用：驱动原生 WebView 会话并向右侧工作台同步归一化操作坐标；全局共享 Cookie 持久保留登录态。
class BrowserTool extends Tool {
  const BrowserTool(this.driver, {this.supportsImages = true, this.observer});

  static const toolName = 'browser';
  static const actions = browserToolActions;
  static const navigationDirections = browserNavigationDirections;
  static const scrollDirections = browserScrollDirections;
  static const consoleLevels = browserConsoleLevels;

  /// 审批模式下默认直接放行的只读与清理动作。
  static bool isReadOnlyAction(Map<String, dynamic> arguments) => const {
    'snapshot',
    'screenshot',
    'wait',
    'console',
    'tabs',
    'close',
  }.contains(arguments['action']);

  /// 高权限动作（页面脚本执行与文件收发）：始终要求单次确认，不纳入「允许本轮浏览器操作」范围。
  static bool isSingleApprovalAction(Map<String, dynamic> arguments) =>
      const {'eval', 'download', 'upload'}.contains(arguments['action']);

  final BrowserDriver Function() driver;
  final bool supportsImages;
  final BrowserWorkbenchObserver Function()? observer;

  @override
  String get name => toolName;

  @override
  String get description =>
      '操作内置浏览器会话：打开或切换网页（navigate）、读取页面正文与可见交互元素（snapshot）、'
      '截取页面画面（screenshot）、点击元素或坐标（click）、输入文本（type）、选择下拉项（select）、'
      '滚动页面（scroll）、等待内容出现（wait）、读取控制台日志（console）、执行受限页面脚本（eval）、'
      '下载网页文件到工作区（download）、向文件框上传文件（upload）、列出标签（tabs）或关闭标签（close）。';

  @override
  String? get promptSnippet => '操作内置浏览器打开网页、读取快照与截图、点击输入滚动、执行受限脚本以及收发网页文件';

  @override
  List<String> get promptGuidelines => const [
    '浏览或操作网页时先用 navigate 打开页面，再用 snapshot 读取正文和带 ref 的可见交互元素；需要确认视觉布局时再调用 screenshot（历史截图仅保留近期若干轮）。',
    '执行 click / type / select / upload 时优先使用最近一次 snapshot 返回的 ref；页面发生跳转或局部更新后重新调用 snapshot 获取最新 ref。',
    'navigate 支持传入 url，或使用 direction（back/forward/reload）在当前标签页内导航；scroll 支持 direction（down/up/top/bottom）或像素偏移 deltaY。',
    'download 会附带当前会话 Cookie 将文件保存到当前工作区相对路径（默认 downloads/）；upload 可上传工作区相对路径或当前会话附件；仅在常规交互无法提取或操作数据时使用 eval。',
    '遇到需要用户登录、扫码、验证码或支付确认的页面时，调用 wait_for_user 请用户在右侧工作台操作完成后再继续。',
  ];

  @override
  Set<String> get requiredCapabilities => const {'network'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  Map<String, dynamic> get inputSchema => browserToolInputSchema;

  @override
  String? validateArguments(Map<String, dynamic> arguments) =>
      validateBrowserToolArguments(arguments);

  @override
  String describeAction(Map<String, dynamic> arguments) =>
      describeBrowserToolAction(arguments);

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

    late final _BrowserActionReport report;
    try {
      report = switch (action) {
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
        'click' => await _executeClick(arguments, ownerId, tabId, cancellation),
        'type' => await _executeType(arguments, ownerId, tabId, cancellation),
        'select' => await _executeSelect(
          arguments,
          ownerId,
          tabId,
          cancellation,
        ),
        'scroll' => await _executeScroll(
          arguments,
          ownerId,
          tabId,
          cancellation,
        ),
        'wait' => await _executeWait(arguments, ownerId, tabId, cancellation),
        'console' => await _executeConsole(
          arguments,
          ownerId,
          tabId,
          cancellation,
        ),
        'eval' => await _executeEval(arguments, ownerId, tabId, cancellation),
        'download' => await _executeDownload(
          arguments,
          context,
          ownerId,
          tabId,
          cancellation,
        ),
        'upload' => await _executeUpload(
          arguments,
          context,
          ownerId,
          tabId,
          cancellation,
        ),
        'tabs' => await _executeTabs(ownerId, cancellation),
        'close' => await _executeClose(arguments, ownerId, tabId, cancellation),
        _ => const _BrowserActionReport(
          outcome: ToolOutcome.failure(
            '不支持的浏览器动作',
            errorCode: 'invalidArguments',
          ),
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

    final outcome = report.outcome;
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
        anchor: report.anchor,
        typedPreview: report.typedPreview,
        isPassword: report.isPassword,
        selectedLabel: report.selectedLabel,
        movedPx: report.movedPx,
        navigated: report.navigated,
        ok: outcome.ok,
        errorMessage: outcome.ok ? null : outcome.content,
      );
    }
    return outcome;
  }

  Future<_BrowserActionReport> _executeNavigate(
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
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '网页加载失败'),
      );
    }
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'navigate',
          'direction': ?rawDirection,
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? (arguments['url'] as String? ?? ''),
          'title': tab?.title ?? '',
          'canGoBack': tab?.canGoBack ?? false,
          'canGoForward': tab?.canGoForward ?? false,
        }),
      ),
      navigated: true,
    );
  }

  Future<_BrowserActionReport> _executeSnapshot(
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
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '读取网页快照失败'),
      );
    }
    final snap = result.snapshot!;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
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
      ),
    );
  }

  Future<_BrowserActionReport> _executeScreenshot(
    Map<String, dynamic> arguments,
    ToolContext context,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    if (!supportsImages) {
      return const _BrowserActionReport(
        outcome: ToolOutcome.failure(
          '当前模型不支持图片输入，无法查看网页截图；请改用 snapshot 读取页面正文与交互元素。',
          errorCode: 'unsupportedModelCapability',
        ),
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
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '截取网页画面失败'),
      );
    }
    final path = result.screenshotPath;
    if (path == null || path.isEmpty) {
      return const _BrowserActionReport(
        outcome: ToolOutcome.failure(
          '网页截图未返回有效图片文件',
          errorCode: 'screenshotFailed',
        ),
      );
    }
    final file = File(path);
    late final List<int> bytes;
    try {
      if (!await file.exists()) {
        return const _BrowserActionReport(
          outcome: ToolOutcome.failure(
            '网页截图临时文件不存在',
            errorCode: 'screenshotFailed',
          ),
        );
      }
      final length = await file.length();
      if (length <= 0 || length > _maxBrowserScreenshotBytes) {
        return const _BrowserActionReport(
          outcome: ToolOutcome.failure(
            '网页截图文件大小超出限制',
            errorCode: 'screenshotFailed',
          ),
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
    final format = _detectScreenshotFormat(bytes);
    if (format == null) {
      return const _BrowserActionReport(
        outcome: ToolOutcome.failure(
          '网页截图格式无效（仅支持 JPEG 或 PNG 图片）',
          errorCode: 'screenshotFailed',
        ),
      );
    }
    cancellation.throwIfCancelled();
    final saved = await context.storage.registerBytes(
      conversationId: context.conversationId,
      name: 'browser-${context.toolCallId}.${format.extension}',
      mimeType: format.mimeType,
      bytes: bytes,
    );
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'screenshot',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          if (result.screenshotWidth != null) 'width': result.screenshotWidth,
          if (result.screenshotHeight != null)
            'height': result.screenshotHeight,
          'artifactId': saved.id,
          'attachment': 'attachment:${saved.id}',
        }),
        artifacts: [saved.id],
      ),
    );
  }

  Future<_BrowserActionReport> _executeClick(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final ref = (arguments['ref'] as String?)?.trim();
    final x = (arguments['x'] as num?)?.toDouble();
    final y = (arguments['y'] as num?)?.toDouble();
    final result = await driver().click(
      BrowserClickRequest(
        ownerId: ownerId,
        tabId: tabId,
        ref: ref,
        x: x,
        y: y,
        timeoutMs: arguments['timeoutMs'] as int? ?? 15000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '点击网页元素失败'),
      );
    }
    final tab = result.tab;
    final targetName = result.anchor?.targetName;
    final navigated = result.navigated ?? false;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'click',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          if (ref != null && ref.isNotEmpty) 'ref': ref,
          'x': ?x,
          'y': ?y,
          if (targetName != null && targetName.isNotEmpty)
            'targetName': targetName,
          'navigated': navigated,
          'canGoBack': tab?.canGoBack ?? false,
          'canGoForward': tab?.canGoForward ?? false,
        }),
      ),
      anchor: result.anchor,
      navigated: navigated,
    );
  }

  Future<_BrowserActionReport> _executeType(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final ref = (arguments['ref'] as String).trim();
    final text = arguments['text'] as String;
    final clear = arguments['clear'] as bool? ?? true;
    final submit = arguments['submit'] as bool? ?? false;
    final result = await driver().type(
      BrowserTypeRequest(
        ownerId: ownerId,
        tabId: tabId,
        ref: ref,
        text: text,
        clear: clear,
        submit: submit,
        timeoutMs: arguments['timeoutMs'] as int? ?? 15000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '在网页输入框输入文本失败'),
      );
    }
    final tab = result.tab;
    final isPassword = result.anchor?.isPassword ?? false;
    final targetName = result.anchor?.targetName;
    final navigated = result.navigated ?? false;
    // 密码框在工作台预览与回执中均脱敏，绝不回显明文。
    final preview = isPassword
        ? '•' * text.length.clamp(1, 12)
        : (text.length > 28 ? '${text.substring(0, 28)}…' : text);
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'type',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          'ref': ref,
          if (targetName != null && targetName.isNotEmpty)
            'targetName': targetName,
          'length': text.length,
          if (isPassword) 'isPassword': true,
          if (submit) 'submitted': true,
          'navigated': navigated,
          'canGoBack': tab?.canGoBack ?? false,
          'canGoForward': tab?.canGoForward ?? false,
        }),
      ),
      anchor: result.anchor,
      typedPreview: preview,
      isPassword: isPassword,
      navigated: navigated,
    );
  }

  Future<_BrowserActionReport> _executeSelect(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final ref = (arguments['ref'] as String).trim();
    final result = await driver().select(
      BrowserSelectRequest(
        ownerId: ownerId,
        tabId: tabId,
        ref: ref,
        value: arguments['value'] as String?,
        label: arguments['label'] as String?,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '选择网页下拉项失败'),
      );
    }
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'select',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          'ref': ref,
          if (result.selectedValue != null)
            'selectedValue': result.selectedValue,
          if (result.selectedLabel != null)
            'selectedLabel': result.selectedLabel,
        }),
      ),
      anchor: result.anchor,
      selectedLabel: result.selectedLabel ?? result.selectedValue,
    );
  }

  Future<_BrowserActionReport> _executeScroll(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final rawDirection = (arguments['direction'] as String?) ?? 'down';
    final direction = switch (rawDirection) {
      'up' => BrowserScrollDirection.up,
      'top' => BrowserScrollDirection.top,
      'bottom' => BrowserScrollDirection.bottom,
      _ => BrowserScrollDirection.down,
    };
    final ref = (arguments['ref'] as String?)?.trim();
    final result = await driver().scroll(
      BrowserScrollRequest(
        ownerId: ownerId,
        tabId: tabId,
        direction: direction,
        deltaY: arguments['deltaY'] as int?,
        ref: ref,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '滚动网页失败'),
      );
    }
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'scroll',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          'direction': rawDirection,
          if (ref != null && ref.isNotEmpty) 'ref': ref,
          if (result.scrollY != null) 'scrollY': result.scrollY,
          if (result.scrollHeight != null) 'scrollHeight': result.scrollHeight,
          if (result.viewportHeight != null)
            'viewportHeight': result.viewportHeight,
          if (result.movedPx != null) 'movedPx': result.movedPx,
          if (result.atTop != null) 'atTop': result.atTop,
          if (result.atBottom != null) 'atBottom': result.atBottom,
        }),
      ),
      anchor: result.anchor,
      movedPx: result.movedPx,
    );
  }

  Future<_BrowserActionReport> _executeWait(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final result = await driver().wait(
      BrowserWaitRequest(
        ownerId: ownerId,
        tabId: tabId,
        ms: arguments['ms'] as int?,
        text: (arguments['text'] as String?)?.trim(),
        selector: (arguments['selector'] as String?)?.trim(),
        timeoutMs: arguments['timeoutMs'] as int? ?? 10000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '等待网页内容超时'),
      );
    }
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'wait',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          if (result.matchedCondition != null)
            'matchedCondition': result.matchedCondition,
          if (result.waitedMs != null) 'waitedMs': result.waitedMs,
        }),
      ),
    );
  }

  Future<_BrowserActionReport> _executeConsole(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final rawLevel = (arguments['level'] as String?) ?? 'all';
    final level = switch (rawLevel) {
      'warn' => BrowserConsoleLevel.warn,
      'error' => BrowserConsoleLevel.error,
      _ => BrowserConsoleLevel.all,
    };
    final result = await driver().console(
      BrowserConsoleRequest(
        ownerId: ownerId,
        tabId: tabId,
        level: level,
        limit: arguments['limit'] as int? ?? 30,
      ),
    );
    cancellation.throwIfCancelled();
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '读取网页控制台日志失败'),
      );
    }
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'console',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          'level': rawLevel,
          'total': result.totalConsoleEntries ?? result.consoleEntries.length,
          'entries': [
            for (final entry in result.consoleEntries)
              {
                'level': entry.level,
                'message': entry.message,
                if (entry.source != null && entry.source!.isNotEmpty)
                  'source': entry.source,
                if (entry.lineNumber != null) 'lineNumber': entry.lineNumber,
                'timestampMs': entry.timestampMs,
              },
          ],
        }),
      ),
    );
  }

  Future<_BrowserActionReport> _executeEval(
    Map<String, dynamic> arguments,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final result = await driver().eval(
      BrowserEvalRequest(
        ownerId: ownerId,
        tabId: tabId,
        script: (arguments['script'] as String).trim(),
        maxChars: arguments['maxChars'] as int? ?? 4000,
        timeoutMs: arguments['timeoutMs'] as int? ?? 10000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '执行网页脚本失败'),
      );
    }
    final tab = result.tab;
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'eval',
          'tabId': tab?.tabId ?? tabId ?? '',
          'url': tab?.url ?? '',
          'title': tab?.title ?? '',
          'valueType': result.evalValueType ?? 'undefined',
          'value': result.evalValue ?? 'undefined',
          if (result.evalTruncated == true) 'truncated': true,
        }),
      ),
    );
  }

  Future<_BrowserActionReport> _executeDownload(
    Map<String, dynamic> arguments,
    ToolContext context,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final url = (arguments['url'] as String).trim();
    final requestedPath = (arguments['path'] as String?)?.trim();
    final suggestedName = requestedPath != null && requestedPath.isNotEmpty
        ? p.posix.basename(requestedPath.replaceAll('\\', '/'))
        : null;
    final result = await driver().download(
      BrowserDownloadRequest(
        ownerId: ownerId,
        tabId: tabId,
        url: url,
        suggestedFileName: suggestedName,
        timeoutMs: arguments['timeoutMs'] as int? ?? 30000,
      ),
      cancellation,
    );
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '下载网页文件失败'),
      );
    }
    final tempPath = result.downloadTempPath;
    if (tempPath == null || tempPath.isEmpty) {
      return const _BrowserActionReport(
        outcome: ToolOutcome.failure(
          '下载未返回有效临时文件',
          errorCode: 'downloadFailed',
        ),
      );
    }

    final fileName = (result.downloadFileName?.trim().isNotEmpty == true)
        ? result.downloadFileName!.trim()
        : 'download.bin';
    final mimeType = result.downloadMimeType ?? 'application/octet-stream';
    final sizeBytes = result.downloadBytes ?? 0;
    final sha256 = result.downloadSha256;
    final tab = result.tab;
    final tempFile = File(tempPath);

    try {
      final fileAccess = context.fileAccess;
      if (fileAccess != null) {
        final targetPath = requestedPath != null && requestedPath.isNotEmpty
            ? requestedPath.replaceAll('\\', '/')
            : await _nextUniqueDownloadPath(fileAccess, fileName, cancellation);
        await fileAccess.importPath(targetPath, tempPath, cancellation);
        return _BrowserActionReport(
          outcome: ToolOutcome.success(
            jsonEncode({
              'action': 'download',
              'tabId': tab?.tabId ?? tabId ?? '',
              'url': sanitizeBrowserUrlForDisplay(url),
              'savedTo': 'workspace',
              'path': targetPath,
              'fileName': p.posix.basename(targetPath),
              'mimeType': mimeType,
              'size': sizeBytes,
              if (sha256 != null && sha256.isNotEmpty) 'sha256': sha256,
            }),
          ),
        );
      }
      final saved = await context.storage.registerArtifact(
        conversationId: context.conversationId,
        path: tempPath,
        name: fileName,
        sha256: sha256,
      );
      return _BrowserActionReport(
        outcome: ToolOutcome.success(
          jsonEncode({
            'action': 'download',
            'tabId': tab?.tabId ?? tabId ?? '',
            'url': sanitizeBrowserUrlForDisplay(url),
            'savedTo': 'artifact',
            'artifactId': saved.id,
            'attachment': 'attachment:${saved.id}',
            'fileName': saved.name,
            'mimeType': saved.mimeType,
            'size': saved.size,
            if (sha256 != null && sha256.isNotEmpty) 'sha256': sha256,
          }),
          artifacts: [saved.id],
        ),
      );
    } on FileToolException catch (error) {
      return _BrowserActionReport(
        outcome: ToolOutcome.failure(error.message, errorCode: error.code),
      );
    } finally {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } on FileSystemException {
        // 忽略临时文件清理异常。
      }
    }
  }

  Future<_BrowserActionReport> _executeUpload(
    Map<String, dynamic> arguments,
    ToolContext context,
    String ownerId,
    String? tabId,
    RunCancellation cancellation,
  ) async {
    final ref = (arguments['ref'] as String).trim();
    final relPath = (arguments['path'] as String?)?.trim();
    final attachmentRef = (arguments['attachment'] as String?)?.trim();

    Directory? tempDir;
    late String localPath;
    late String fileName;
    late String mimeType;

    try {
      if (relPath != null && relPath.isNotEmpty) {
        final fileAccess = context.fileAccess;
        if (fileAccess == null) {
          return const _BrowserActionReport(
            outcome: ToolOutcome.failure(
              '当前会话未绑定工作区，无法从工作区路径读取待上传文件',
              errorCode: 'noWorkspace',
            ),
          );
        }
        final entry = await fileAccess.stat(relPath, cancellation);
        if (entry.type != 'file') {
          return const _BrowserActionReport(
            outcome: ToolOutcome.failure(
              '待上传的工作区文件不存在或不是普通文件',
              errorCode: 'fileNotFound',
            ),
          );
        }
        if (entry.size > _maxBrowserUploadBytes) {
          return const _BrowserActionReport(
            outcome: ToolOutcome.failure(
              '单次网页上传文件不能超过 10 MiB',
              errorCode: 'uploadTooLarge',
            ),
          );
        }
        tempDir = await fileAccess.temporary();
        fileName = p.posix.basename(relPath.replaceAll('\\', '/'));
        localPath = p.join(tempDir.path, fileName);
        await fileAccess.exportPath(relPath, localPath, cancellation);
        mimeType = _guessMimeType(fileName);
      } else {
        final found = context.attachmentBy(attachmentRef ?? '');
        if (found == null) {
          return const _BrowserActionReport(
            outcome: ToolOutcome.failure(
              '未找到指定的会话附件，请核对附件 ID 或文件名',
              errorCode: 'fileNotFound',
            ),
          );
        }
        final file = File(found.localPath);
        if (!await file.exists()) {
          return const _BrowserActionReport(
            outcome: ToolOutcome.failure(
              '会话附件本地文件不存在',
              errorCode: 'fileNotFound',
            ),
          );
        }
        final length = await file.length();
        if (length > _maxBrowserUploadBytes) {
          return const _BrowserActionReport(
            outcome: ToolOutcome.failure(
              '单次网页上传文件不能超过 10 MiB',
              errorCode: 'uploadTooLarge',
            ),
          );
        }
        localPath = found.localPath;
        fileName = found.name;
        mimeType = found.mimeType.isNotEmpty
            ? found.mimeType
            : _guessMimeType(found.name);
      }

      final result = await driver().upload(
        BrowserUploadRequest(
          ownerId: ownerId,
          tabId: tabId,
          ref: ref,
          filePath: localPath,
          fileName: fileName,
          mimeType: mimeType,
        ),
        cancellation,
      );
      if (!result.ok) {
        return _BrowserActionReport(
          outcome: _failureFromResult(result, '向网页上传文件失败'),
        );
      }
      final tab = result.tab;
      final targetName = result.anchor?.targetName;
      return _BrowserActionReport(
        outcome: ToolOutcome.success(
          jsonEncode({
            'action': 'upload',
            'tabId': tab?.tabId ?? tabId ?? '',
            'url': tab?.url ?? '',
            'title': tab?.title ?? '',
            'ref': ref,
            if (targetName != null && targetName.isNotEmpty)
              'targetName': targetName,
            'fileName': result.uploadedFileName ?? fileName,
            'mimeType': mimeType,
            'size': result.uploadedBytes ?? 0,
          }),
        ),
        anchor: result.anchor,
      );
    } on FileToolException catch (error) {
      return _BrowserActionReport(
        outcome: ToolOutcome.failure(error.message, errorCode: error.code),
      );
    } finally {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        } on FileSystemException {
          // 忽略临时目录清理异常。
        }
      }
    }
  }

  Future<String> _nextUniqueDownloadPath(
    WorkspaceFileAccess fileAccess,
    String fileName,
    RunCancellation cancellation,
  ) async {
    final baseName = p.posix.basenameWithoutExtension(fileName);
    final ext = p.posix.extension(fileName);
    for (var i = 1; i <= 99; i++) {
      final candidateName = i == 1 ? fileName : '$baseName ($i)$ext';
      final candidate = 'downloads/$candidateName';
      try {
        final entry = await fileAccess.stat(candidate, cancellation);
        if (entry.type == 'missing') return candidate;
      } on FileToolException {
        return candidate;
      } on Failure {
        return candidate;
      }
    }
    return 'downloads/${DateTime.now().millisecondsSinceEpoch}_$fileName';
  }

  Future<_BrowserActionReport> _executeTabs(
    String ownerId,
    RunCancellation cancellation,
  ) async {
    final result = await driver().listTabs(ownerId);
    cancellation.throwIfCancelled();
    if (!result.ok) {
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '获取浏览器标签列表失败'),
      );
    }
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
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
      ),
    );
  }

  Future<_BrowserActionReport> _executeClose(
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
      return _BrowserActionReport(
        outcome: _failureFromResult(result, '关闭浏览器标签失败'),
      );
    }
    return _BrowserActionReport(
      outcome: ToolOutcome.success(
        jsonEncode({
          'action': 'close',
          'closedCount': result.closedCount ?? 0,
          'remainingTabs': result.tabs.length,
          'activeTabId': result.tab?.tabId,
        }),
      ),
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

class _BrowserActionReport {
  const _BrowserActionReport({
    required this.outcome,
    this.anchor,
    this.typedPreview,
    this.isPassword = false,
    this.selectedLabel,
    this.movedPx,
    this.navigated,
  });

  final ToolOutcome outcome;
  final BrowserActionAnchor? anchor;
  final String? typedPreview;
  final bool isPassword;
  final String? selectedLabel;
  final int? movedPx;
  final bool? navigated;
}

({String mimeType, String extension})? _detectScreenshotFormat(
  List<int> bytes,
) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return (mimeType: 'image/jpeg', extension: 'jpg');
  }
  if (bytes.length >= _pngSignature.length) {
    var isPng = true;
    for (var i = 0; i < _pngSignature.length; i++) {
      if (bytes[i] != _pngSignature[i]) {
        isPng = false;
        break;
      }
    }
    if (isPng) return (mimeType: 'image/png', extension: 'png');
  }
  return null;
}

String _guessMimeType(String fileName) {
  final ext = p.posix.extension(fileName).toLowerCase();
  return switch (ext) {
    '.pdf' => 'application/pdf',
    '.png' => 'image/png',
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.webp' => 'image/webp',
    '.gif' => 'image/gif',
    '.svg' => 'image/svg+xml',
    '.txt' || '.log' => 'text/plain',
    '.md' => 'text/markdown',
    '.csv' => 'text/csv',
    '.json' => 'application/json',
    '.html' || '.htm' => 'text/html',
    '.zip' => 'application/zip',
    '.gz' => 'application/gzip',
    '.mp4' => 'video/mp4',
    '.mp3' => 'audio/mpeg',
    '.docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    '.xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    _ => 'application/octet-stream',
  };
}
