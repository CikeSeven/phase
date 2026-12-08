import '../tools/tool.dart';
import 'browser_tool.dart';

const maxBrowserUrlLength = 4096;
const _maxRefLength = 64;
const _maxTypeTextLength = 8000;
const _maxWaitTextLength = 500;
const _maxSelectorLength = 500;
const _maxEvalScriptLength = 8000;
const _maxRelativePathLength = 240;

const browserToolActions = [
  'navigate',
  'snapshot',
  'screenshot',
  'click',
  'type',
  'select',
  'scroll',
  'wait',
  'console',
  'eval',
  'download',
  'upload',
  'tabs',
  'close',
];

const browserNavigationDirections = ['back', 'forward', 'reload'];
const browserScrollDirections = ['down', 'up', 'top', 'bottom'];
const browserConsoleLevels = ['all', 'warn', 'error'];

const browserToolInputSchema = <String, dynamic>{
  'type': 'object',
  'additionalProperties': false,
  'properties': {
    'action': {
      'type': 'string',
      'enum': browserToolActions,
      'description': '浏览器动作：navigate、snapshot、screenshot、click、type、select、scroll、wait、console、eval、download、upload、tabs 或 close',
    },
    'description': toolDescriptionSchemaProperty,
    'url': {
      'type': 'string',
      'description': 'action=navigate 或 action=download 时的 http 或 https 网址',
    },
    'direction': {
      'type': 'string',
      'enum': [...browserNavigationDirections, ...browserScrollDirections],
      'description':
          'action=navigate 时的历史导航方向（back/forward/reload，与 url 二选一）；'
          'action=scroll 时的滚动方向（down/up/top/bottom，默认 down）',
    },
    'tabId': {'type': 'string', 'description': '目标标签 ID；省略时操作当前活动标签'},
    'newTab': {
      'type': 'boolean',
      'description': 'action=navigate 且提供 url 时是否在新标签打开',
    },
    'maxChars': {
      'type': 'integer',
      'minimum': 200,
      'maximum': 32000,
      'description':
          'action=snapshot 时正文最大字符数（500–32000，默认 12000）；'
          'action=eval 时返回值最大字符数（200–16000，默认 4000）',
    },
    'maxElements': {
      'type': 'integer',
      'minimum': 10,
      'maximum': 150,
      'description': 'action=snapshot 时可见交互元素最大条数（默认 60）',
    },
    'ref': {
      'type': 'string',
      'description': '最近一次 snapshot 返回的元素引用（如 e1）；用于 click、type、select、upload 或指定滚动容器 scroll',
    },
    'x': {
      'type': 'number',
      'minimum': 0,
      'description': 'action=click 按坐标点击时的视口 X 像素（与 y 同时提供，与 ref 二选一）',
    },
    'y': {
      'type': 'number',
      'minimum': 0,
      'description': 'action=click 按坐标点击时的视口 Y 像素（与 x 同时提供，与 ref 二选一）',
    },
    'text': {
      'type': 'string',
      'description': 'action=type 时要输入的文本；action=wait 时等待页面出现的目标文本',
    },
    'clear': {
      'type': 'boolean',
      'description': 'action=type 时是否先清空原内容再输入（默认 true）',
    },
    'submit': {
      'type': 'boolean',
      'description': 'action=type 输入完成后是否按回车并提交所在表单（默认 false）',
    },
    'value': {
      'type': 'string',
      'description': 'action=select 时按 option value 匹配的选项值（与 label 二选一）',
    },
    'label': {
      'type': 'string',
      'description': 'action=select 时按可见选项文本匹配的选项标签（与 value 二选一）',
    },
    'deltaY': {
      'type': 'integer',
      'minimum': -5000,
      'maximum': 5000,
      'description': 'action=scroll 时的纵向滚动像素偏移（正数向下，负数向上）',
    },
    'ms': {
      'type': 'integer',
      'minimum': 50,
      'maximum': 30000,
      'description': 'action=wait 时的固定等待毫秒数（50–30000）',
    },
    'selector': {
      'type': 'string',
      'description': 'action=wait 时等待出现并可见的 CSS 选择器',
    },
    'level': {
      'type': 'string',
      'enum': browserConsoleLevels,
      'description': 'action=console 时的日志过滤级别：all、warn 或 error（默认 all）',
    },
    'limit': {
      'type': 'integer',
      'minimum': 1,
      'maximum': 100,
      'description': 'action=console 时返回的最新日志最大条数（1–100，默认 30）',
    },
    'script': {
      'type': 'string',
      'description': 'action=eval 时在当前网页执行的同步 JavaScript 表达式或函数体',
    },
    'path': {
      'type': 'string',
      'description':
          '工作区相对路径：action=download 时指定保存位置（省略默认保存至 downloads/）；'
          'action=upload 时指定待上传的工作区文件（与 attachment 二选一）',
    },
    'attachment': {
      'type': 'string',
      'description': 'action=upload 时待上传的会话附件 ID 或文件名（与 path 二选一）',
    },
    'all': {'type': 'boolean', 'description': 'action=close 时是否关闭当前会话全部标签'},
    'timeoutMs': {
      'type': 'integer',
      'minimum': 1000,
      'maximum': 60000,
      'description': '单次等待超时（毫秒）',
    },
  },
  'required': ['action'],
};

/// 校验内置浏览器工具入参，返回首个错误文案；通过返回 null。
String? validateBrowserToolArguments(Map<String, dynamic> arguments) {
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
    'click' => const {'action', 'tabId', 'ref', 'x', 'y', 'timeoutMs'},
    'type' => const {
      'action',
      'tabId',
      'ref',
      'text',
      'clear',
      'submit',
      'timeoutMs',
    },
    'select' => const {'action', 'tabId', 'ref', 'value', 'label'},
    'scroll' => const {'action', 'tabId', 'direction', 'deltaY', 'ref'},
    'wait' => const {'action', 'tabId', 'ms', 'text', 'selector', 'timeoutMs'},
    'console' => const {'action', 'tabId', 'level', 'limit'},
    'eval' => const {'action', 'tabId', 'script', 'maxChars', 'timeoutMs'},
    'download' => const {'action', 'tabId', 'url', 'path', 'timeoutMs'},
    'upload' => const {'action', 'tabId', 'ref', 'path', 'attachment'},
    'tabs' => const {'action'},
    'close' => const {'action', 'tabId', 'all'},
    _ => const <String>{},
  };
  if (allowedKeys.isEmpty) {
    return 'action 必须是 ${browserToolActions.join('/')} 之一';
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
  if (timeoutMs != null) {
    final minTimeout = action == 'wait' ? 1000 : 3000;
    final maxTimeout = (action == 'wait' || action == 'eval') ? 30000 : 60000;
    if (timeoutMs is! int || timeoutMs < minTimeout || timeoutMs > maxTimeout) {
      return 'timeoutMs 必须是 $minTimeout–$maxTimeout 的整数毫秒';
    }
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
        final urlError = validateBrowserNavigationUrl(rawUrl);
        if (urlError != null) return urlError;
      }
      if (hasDirection) {
        if (rawDirection is! String ||
            !browserNavigationDirections.contains(rawDirection)) {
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
    case 'click':
      final ref = arguments['ref'];
      final x = arguments['x'];
      final y = arguments['y'];
      final hasRef = ref != null;
      final hasX = x != null;
      final hasY = y != null;
      if (hasX != hasY) {
        return '按坐标点击时必须同时提供 x 和 y';
      }
      if (hasRef == hasX) {
        return 'click 必须提供 ref 或坐标 (x, y)（二选一）';
      }
      if (hasRef) {
        final refErr = _validateRef(ref);
        if (refErr != null) return refErr;
      } else {
        if (x is! num ||
            !x.isFinite ||
            x < 0 ||
            y is! num ||
            !y.isFinite ||
            y < 0) {
          return 'x 和 y 必须是非负有限数字';
        }
      }
    case 'type':
      final refErr = _validateRef(arguments['ref']);
      if (refErr != null) return refErr;
      final text = arguments['text'];
      if (text is! String || text.contains('\u0000')) {
        return 'text 必须是有效字符串';
      }
      if (text.length > _maxTypeTextLength) {
        return 'text 长度不能超过 $_maxTypeTextLength 字符';
      }
      final clear = arguments['clear'];
      if (clear != null && clear is! bool) {
        return 'clear 必须是布尔值';
      }
      final submit = arguments['submit'];
      if (submit != null && submit is! bool) {
        return 'submit 必须是布尔值';
      }
    case 'select':
      final refErr = _validateRef(arguments['ref']);
      if (refErr != null) return refErr;
      final value = arguments['value'];
      final label = arguments['label'];
      if ((value == null) == (label == null)) {
        return 'select 必须提供 value 或 label（二选一）';
      }
      if (value != null && (value is! String || value.contains('\u0000'))) {
        return 'value 必须是有效字符串';
      }
      if (label != null &&
          (label is! String ||
              label.trim().isEmpty ||
              label.contains('\u0000'))) {
        return 'label 必须是非空字符串';
      }
    case 'scroll':
      final dir = arguments['direction'];
      if (dir != null &&
          (dir is! String || !browserScrollDirections.contains(dir))) {
        return 'direction 必须是 down、up、top 或 bottom';
      }
      final deltaY = arguments['deltaY'];
      if (deltaY != null &&
          (deltaY is! int || deltaY < -5000 || deltaY > 5000)) {
        return 'deltaY 必须是 -5000–5000 的整数像素';
      }
      if (arguments['ref'] != null) {
        final refErr = _validateRef(arguments['ref']);
        if (refErr != null) return refErr;
      }
    case 'wait':
      final ms = arguments['ms'];
      final text = arguments['text'];
      final selector = arguments['selector'];
      final count =
          (ms != null ? 1 : 0) +
          (text != null ? 1 : 0) +
          (selector != null ? 1 : 0);
      if (count != 1) {
        return 'wait 必须且仅能指定 ms、text 或 selector 之一';
      }
      if (ms != null && (ms is! int || ms < 50 || ms > 30000)) {
        return 'ms 必须是 50–30000 的整数毫秒';
      }
      if (text != null &&
          (text is! String ||
              text.trim().isEmpty ||
              text.length > _maxWaitTextLength ||
              text.contains('\u0000'))) {
        return 'text 必须是有效非空字符串';
      }
      if (selector != null &&
          (selector is! String ||
              selector.trim().isEmpty ||
              selector.length > _maxSelectorLength ||
              selector.contains('\u0000'))) {
        return 'selector 必须是有效非空 CSS 选择器';
      }
    case 'console':
      final level = arguments['level'];
      if (level != null &&
          (level is! String || !browserConsoleLevels.contains(level))) {
        return 'level 必须是 all、warn 或 error';
      }
      final limit = arguments['limit'];
      if (limit != null && (limit is! int || limit < 1 || limit > 100)) {
        return 'limit 必须是 1–100 的整数';
      }
    case 'eval':
      final script = arguments['script'];
      if (script is! String ||
          script.trim().isEmpty ||
          script.contains('\u0000')) {
        return 'script 必须是非空字符串';
      }
      if (script.length > _maxEvalScriptLength) {
        return 'script 长度不能超过 $_maxEvalScriptLength 字符';
      }
      final maxChars = arguments['maxChars'];
      if (maxChars != null &&
          (maxChars is! int || maxChars < 200 || maxChars > 16000)) {
        return 'maxChars 必须是 200–16000 的整数';
      }
    case 'download':
      final urlError = validateBrowserNavigationUrl(arguments['url']);
      if (urlError != null) return urlError;
      if (arguments['path'] != null) {
        final pathError = _validateWorkspaceRelativePath(arguments['path']);
        if (pathError != null) return pathError;
      }
    case 'upload':
      final refErr = _validateRef(arguments['ref']);
      if (refErr != null) return refErr;
      final path = arguments['path'];
      final attachment = arguments['attachment'];
      if ((path == null) == (attachment == null)) {
        return 'upload 必须提供 path 或 attachment（二选一）';
      }
      if (path != null) {
        final pathError = _validateWorkspaceRelativePath(path);
        if (pathError != null) return pathError;
      }
      if (attachment != null &&
          (attachment is! String ||
              attachment.trim().isEmpty ||
              attachment.length > 160 ||
              attachment.contains('\u0000'))) {
        return 'attachment 必须是非空附件 ID 或文件名';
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

/// 生成供审批确认与日志使用的客观中文动作描述（不包含明文输入内容与敏感 URL 查询串）。
String describeBrowserToolAction(Map<String, dynamic> arguments) {
  final action = arguments['action'] as String?;
  switch (action) {
    case 'navigate':
      final direction = arguments['direction'] as String?;
      if (direction == 'back') return '在内置浏览器后退到上一页';
      if (direction == 'forward') return '在内置浏览器前进到下一页';
      if (direction == 'reload') return '刷新当前浏览器网页';
      final safeUrl = sanitizeBrowserUrlForDisplay(arguments['url'] as String?);
      final prefix = arguments['newTab'] == true ? '在新标签打开网页' : '在内置浏览器打开网页';
      return safeUrl.isEmpty ? prefix : '$prefix $safeUrl';
    case 'snapshot':
      return '读取当前网页正文与交互元素快照';
    case 'screenshot':
      return '截取当前网页画面';
    case 'click':
      final ref = (arguments['ref'] as String?)?.trim();
      if (ref != null && ref.isNotEmpty) {
        return '点击网页元素 $ref';
      }
      final x = arguments['x'];
      final y = arguments['y'];
      if (x is num && y is num) {
        return '点击网页坐标 (${x.round()}, ${y.round()})';
      }
      return '点击网页元素';
    case 'type':
      final ref = (arguments['ref'] as String?)?.trim();
      final submit = arguments['submit'] == true;
      final target = (ref != null && ref.isNotEmpty) ? '输入框 $ref' : '网页输入框';
      return submit ? '在$target输入内容并提交' : '在$target输入内容';
    case 'select':
      final ref = (arguments['ref'] as String?)?.trim();
      final chosen = ((arguments['label'] ?? arguments['value']) as String?)
          ?.trim();
      final target = (ref != null && ref.isNotEmpty) ? '下拉框 $ref' : '网页下拉框';
      return (chosen != null && chosen.isNotEmpty)
          ? '在$target选择「$chosen」'
          : '选择$target选项';
    case 'scroll':
      final deltaY = arguments['deltaY'];
      if (deltaY is int) {
        return deltaY >= 0 ? '向下滚动网页 ${deltaY}px' : '向上滚动网页 ${-deltaY}px';
      }
      return switch (arguments['direction']) {
        'up' => '向上滚动当前网页',
        'top' => '滚动到网页顶部',
        'bottom' => '滚动到网页底部',
        _ => '向下滚动当前网页',
      };
    case 'wait':
      final ms = arguments['ms'];
      final text = (arguments['text'] as String?)?.trim();
      final selector = (arguments['selector'] as String?)?.trim();
      if (text != null && text.isNotEmpty) {
        final clipped = text.length > 24 ? '${text.substring(0, 24)}…' : text;
        return '等待网页出现「$clipped」';
      }
      if (selector != null && selector.isNotEmpty) {
        return '等待网页元素 $selector 出现';
      }
      if (ms is int) return '等待页面稳定 ${ms}ms';
      return '等待网页内容就绪';
    case 'console':
      return switch (arguments['level']) {
        'error' => '读取网页控制台错误日志',
        'warn' => '读取网页控制台警告与错误日志',
        _ => '读取网页控制台日志',
      };
    case 'eval':
      return '在当前网页执行 JavaScript 脚本';
    case 'download':
      final safeUrl = sanitizeBrowserUrlForDisplay(arguments['url'] as String?);
      final targetPath = (arguments['path'] as String?)?.trim();
      final base = safeUrl.isEmpty ? '从网页下载文件' : '从 $safeUrl 下载文件';
      return (targetPath != null && targetPath.isNotEmpty)
          ? '$base 到 $targetPath'
          : base;
    case 'upload':
      final ref = (arguments['ref'] as String?)?.trim();
      final src = ((arguments['path'] ?? arguments['attachment']) as String?)
          ?.trim();
      final target = (ref != null && ref.isNotEmpty) ? '控件 $ref' : '网页文件框';
      return (src != null && src.isNotEmpty)
          ? '向$target上传 $src'
          : '向$target上传文件';
    case 'tabs':
      return '查看当前会话的浏览器标签列表';
    case 'close':
      return arguments['all'] == true ? '关闭当前会话的全部浏览器标签' : '关闭当前浏览器标签';
    default:
      return '操作内置浏览器';
  }
}

String? validateBrowserNavigationUrl(Object? raw) {
  if (raw is! String) return 'url 必须是字符串';
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 'url 不能为空';
  if (trimmed.length > maxBrowserUrlLength) return 'url 长度超出上限';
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

String? _validateRef(Object? raw) {
  if (raw is! String) return 'ref 必须是非空字符串';
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.length > _maxRefLength ||
      trimmed.contains('\u0000')) {
    return 'ref 必须是非空字符串';
  }
  return null;
}

String? _validateWorkspaceRelativePath(Object? raw) {
  if (raw is! String) return 'path 必须是工作区相对路径字符串';
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.length > _maxRelativePathLength ||
      trimmed.contains('\u0000') ||
      trimmed.contains('\r') ||
      trimmed.contains('\n')) {
    return 'path 必须是有效的工作区相对路径';
  }
  if (trimmed.startsWith('/') || trimmed.startsWith('\\')) {
    return 'path 必须使用工作区相对路径';
  }
  final normalized = trimmed.replaceAll('\\', '/');
  for (final part in normalized.split('/')) {
    if (part == '..') {
      return 'path 不能包含上级目录跳转（..）';
    }
  }
  return null;
}
