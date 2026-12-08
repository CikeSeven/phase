import 'dart:convert';

import '../../../data/models/tool_call_record.dart';
import '../browser/browser_tool.dart';

/// `browser` 工具的中文化标签、摘要、结构化结果解析与失败诊断映射。
///
/// 职责边界：
/// - 输入：单条 `browser` [ToolCallRecord] 或流式动作字段；
/// - 输出：已脱敏 URL、无英文动作枚举泄漏的中文文案及强类型视图模型；
/// - 副作用：无。
String browserActionLabel(
  String? action, {
  String? direction,
  bool closeAll = false,
}) => switch (action) {
  'navigate' => switch (direction) {
    'back' => '后退网页',
    'forward' => '前进网页',
    'reload' => '刷新网页',
    _ => '打开网页',
  },
  'snapshot' => '读取网页快照',
  'screenshot' => '截取网页画面',
  'tabs' => '查看浏览器标签',
  'close' => closeAll ? '关闭全部标签' : '关闭浏览器标签',
  _ => '内置浏览器',
};

/// 供流式参数摘要与规则短标使用；未知动作返回 null，避免回退泄漏英文原值。
String? browserActionShortLabel(String? action, {String? direction}) =>
    switch (action) {
      'navigate' => switch (direction) {
        'back' => '后退',
        'forward' => '前进',
        'reload' => '刷新',
        _ => '打开',
      },
      'snapshot' => '快照',
      'screenshot' => '截图',
      'tabs' => '标签',
      'close' => '关闭',
      _ => null,
    };

String browserToolRecordLabel(ToolCallRecord record) {
  final args = record.arguments;
  return browserActionLabel(
    args['action'] as String?,
    direction: args['direction'] as String?,
    closeAll: args['all'] == true,
  );
}

String? browserToolDetail(ToolCallRecord record) {
  final data = BrowserToolViewData.fromRecord(record);
  switch (data.action) {
    case 'navigate':
      if (data.title.isNotEmpty) return data.title;
      if (data.compactUrl.isNotEmpty) return data.compactUrl;
      return switch (data.direction) {
        'back' => '返回上一页',
        'forward' => '前往下一页',
        'reload' => '重新加载当前页',
        _ => null,
      };
    case 'snapshot' || 'screenshot':
      if (data.title.isNotEmpty) return data.title;
      if (data.compactUrl.isNotEmpty) return data.compactUrl;
      return null;
    case 'tabs':
      if (data.hasResult) return '${data.tabs.length} 个标签';
      return null;
    case 'close':
      if (data.closeAll) return '全部标签';
      if (data.hasResult) return '关闭 ${data.closedCount} 个标签';
      return null;
    default:
      return null;
  }
}

/// 已完成折叠行右侧极简状态摘要（等宽表格数字）。
String? browserToolRightSummary(ToolCallRecord record) {
  if (record.toolName != BrowserTool.toolName) return null;
  if (record.status != ToolCallStatus.succeeded) return null;
  final data = BrowserToolViewData.fromRecord(record);
  if (!data.hasResult) return null;
  return switch (data.action) {
    'navigate' => '已加载',
    'snapshot' =>
      data.totalElements > 0
          ? '${data.totalElements} 个元素'
          : (data.text.isNotEmpty ? '${data.text.length} 字' : '已读取'),
    'screenshot' =>
      data.screenshotWidth > 0 && data.screenshotHeight > 0
          ? '${data.screenshotWidth}×${data.screenshotHeight}'
          : '已截图',
    'tabs' => '${data.tabs.length} 个标签',
    'close' => '关闭 ${data.closedCount} 个',
    _ => null,
  };
}

/// 将 `browser` 结构化 JSON 回执转成易读中文文本（供复制与纯文本回退使用）。
String? presentBrowserToolOutput(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  final data = BrowserToolViewData.fromDecoded(record, decoded);
  switch (data.action) {
    case 'navigate':
      return [
        if (data.title.isNotEmpty) '页面标题：${data.title}',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
      ].join('\n');
    case 'snapshot':
      return [
        if (data.title.isNotEmpty) '页面标题：${data.title}',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
        if (data.text.isNotEmpty) data.text,
        if (data.textTruncated) '（正文已按上限截断）',
        if (data.elements.isNotEmpty)
          '可交互元素：${data.elements.length}/${data.totalElements}',
      ].join('\n\n');
    case 'screenshot':
      return [
        if (data.title.isNotEmpty) '页面标题：${data.title}',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
        if (data.screenshotWidth > 0 && data.screenshotHeight > 0)
          '截图尺寸：${data.screenshotWidth}×${data.screenshotHeight}',
      ].join('\n');
    case 'tabs':
      if (data.tabs.isEmpty) return '当前会话暂无已打开的浏览器标签';
      return [
        for (final tab in data.tabs)
          '${tab.active ? '[当前] ' : ''}${tab.title.isNotEmpty ? tab.title : (tab.compactUrl.isNotEmpty ? tab.compactUrl : '未命名标签')}'
              '${tab.sanitizedUrl.isNotEmpty ? ' · ${tab.sanitizedUrl}' : ''}',
      ].join('\n');
    case 'close':
      return '已关闭 ${data.closedCount} 个标签，剩余 ${data.remainingTabs} 个标签';
    default:
      return null;
  }
}

class BrowserElementViewItem {
  const BrowserElementViewItem({
    required this.ref,
    required this.roleLabel,
    required this.name,
    this.value,
    this.disabled = false,
  });

  final String ref;
  final String roleLabel;
  final String name;
  final String? value;
  final bool disabled;
}

class BrowserTabViewItem {
  const BrowserTabViewItem({
    required this.title,
    required this.sanitizedUrl,
    required this.compactUrl,
    required this.active,
    required this.canGoBack,
    required this.canGoForward,
    required this.loading,
  });

  final String title;
  final String sanitizedUrl;
  final String compactUrl;
  final bool active;
  final bool canGoBack;
  final bool canGoForward;
  final bool loading;
}

class BrowserErrorDiagnosis {
  const BrowserErrorDiagnosis({
    required this.title,
    required this.message,
    this.hint,
  });

  final String title;
  final String message;
  final String? hint;
}

class BrowserToolViewData {
  const BrowserToolViewData({
    required this.action,
    required this.actionLabel,
    required this.hasResult,
    this.direction,
    this.newTab = false,
    this.closeAll = false,
    this.sanitizedUrl = '',
    this.compactUrl = '',
    this.title = '',
    this.text = '',
    this.textTruncated = false,
    this.elements = const [],
    this.elementsTruncated = false,
    this.totalElements = 0,
    this.scrollY = 0,
    this.scrollHeight = 0,
    this.viewportWidth = 0,
    this.viewportHeight = 0,
    this.canGoBack = false,
    this.canGoForward = false,
    this.screenshotWidth = 0,
    this.screenshotHeight = 0,
    this.tabs = const [],
    this.closedCount = 0,
    this.remainingTabs = 0,
    this.timeoutSeconds,
    this.error,
  });

  final String action;
  final String actionLabel;
  final bool hasResult;
  final String? direction;
  final bool newTab;
  final bool closeAll;
  final String sanitizedUrl;
  final String compactUrl;
  final String title;
  final String text;
  final bool textTruncated;
  final List<BrowserElementViewItem> elements;
  final bool elementsTruncated;
  final int totalElements;
  final int scrollY;
  final int scrollHeight;
  final int viewportWidth;
  final int viewportHeight;
  final bool canGoBack;
  final bool canGoForward;
  final int screenshotWidth;
  final int screenshotHeight;
  final List<BrowserTabViewItem> tabs;
  final int closedCount;
  final int remainingTabs;
  final int? timeoutSeconds;
  final BrowserErrorDiagnosis? error;

  factory BrowserToolViewData.fromRecord(ToolCallRecord record) {
    Map<String, dynamic>? decoded;
    final raw = record.result;
    if (raw != null && raw.isNotEmpty) {
      try {
        final obj = jsonDecode(raw);
        if (obj is Map<String, dynamic>) decoded = obj;
      } on FormatException {
        decoded = null;
      }
    }
    return BrowserToolViewData.fromDecoded(record, decoded);
  }

  factory BrowserToolViewData.fromDecoded(
    ToolCallRecord record,
    Map<String, dynamic>? decoded,
  ) {
    final args = record.arguments;
    final action =
        (decoded?['action'] as String?) ?? (args['action'] as String?) ?? '';
    final direction =
        (decoded?['direction'] as String?) ?? (args['direction'] as String?);
    final closeAll = args['all'] == true;
    final newTab = args['newTab'] == true;
    final rawUrl = (decoded?['url'] as String?) ?? (args['url'] as String?);
    final sanitizedUrl = sanitizeBrowserUrlForDisplay(rawUrl);
    final compactUrl = compactBrowserUrlForDisplay(rawUrl);
    final title = (decoded?['title'] as String?)?.trim() ?? '';
    final timeoutMs = args['timeoutMs'] as int?;

    final rawElements = decoded?['elements'];
    final elements = <BrowserElementViewItem>[];
    if (rawElements is List) {
      for (final item in rawElements) {
        if (item is! Map<String, dynamic>) continue;
        final ref = (item['ref'] as String?)?.trim() ?? '';
        if (ref.isEmpty) continue;
        final role =
            (item['role'] as String?) ?? (item['tag'] as String?) ?? '';
        elements.add(
          BrowserElementViewItem(
            ref: ref,
            roleLabel: _roleLabel(role),
            name: (item['name'] as String?)?.trim() ?? '',
            value: (item['value'] as String?)?.trim(),
            disabled: item['disabled'] == true,
          ),
        );
      }
    }

    final rawTabs = decoded?['tabs'];
    final tabs = <BrowserTabViewItem>[];
    if (rawTabs is List) {
      for (final item in rawTabs) {
        if (item is! Map<String, dynamic>) continue;
        final tabUrl = item['url'] as String?;
        tabs.add(
          BrowserTabViewItem(
            title: (item['title'] as String?)?.trim() ?? '',
            sanitizedUrl: sanitizeBrowserUrlForDisplay(tabUrl),
            compactUrl: compactBrowserUrlForDisplay(tabUrl),
            active: item['active'] == true,
            canGoBack: item['canGoBack'] == true,
            canGoForward: item['canGoForward'] == true,
            loading: item['loading'] == true,
          ),
        );
      }
    }

    final viewport = decoded?['viewport'];
    final viewportWidth = viewport is Map
        ? (viewport['width'] as num?)?.toInt() ?? 0
        : 0;
    final viewportHeight = viewport is Map
        ? (viewport['height'] as num?)?.toInt() ?? 0
        : 0;

    final failed = record.status == ToolCallStatus.failed;
    final error = failed ? _diagnoseError(record, sanitizedUrl) : null;

    return BrowserToolViewData(
      action: action,
      actionLabel: browserActionLabel(
        action,
        direction: direction,
        closeAll: closeAll,
      ),
      hasResult: decoded != null && !failed,
      direction: direction,
      newTab: newTab,
      closeAll: closeAll,
      sanitizedUrl: sanitizedUrl,
      compactUrl: compactUrl,
      title: title,
      text: (decoded?['text'] as String?) ?? '',
      textTruncated: decoded?['textTruncated'] == true,
      elements: elements,
      elementsTruncated: decoded?['elementsTruncated'] == true,
      totalElements:
          (decoded?['totalElements'] as num?)?.toInt() ?? elements.length,
      scrollY: (decoded?['scrollY'] as num?)?.toInt() ?? 0,
      scrollHeight: (decoded?['scrollHeight'] as num?)?.toInt() ?? 0,
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
      canGoBack: decoded?['canGoBack'] == true,
      canGoForward: decoded?['canGoForward'] == true,
      screenshotWidth: (decoded?['width'] as num?)?.toInt() ?? 0,
      screenshotHeight: (decoded?['height'] as num?)?.toInt() ?? 0,
      tabs: tabs,
      closedCount: (decoded?['closedCount'] as num?)?.toInt() ?? 0,
      remainingTabs: (decoded?['remainingTabs'] as num?)?.toInt() ?? 0,
      timeoutSeconds: timeoutMs == null ? null : (timeoutMs / 1000).round(),
      error: error,
    );
  }
}

String _roleLabel(String role) => switch (role.toLowerCase()) {
  'link' || 'a' => '链接',
  'button' || 'summary' => '按钮',
  'textbox' || 'textarea' => '输入框',
  'searchbox' => '搜索框',
  'checkbox' => '复选框',
  'radio' => '单选',
  'switch' => '开关',
  'combobox' || 'select' => '下拉项',
  'tab' => '标签页',
  'menuitem' => '菜单项',
  _ => '控件',
};

BrowserErrorDiagnosis _diagnoseError(
  ToolCallRecord record,
  String sanitizedUrl,
) {
  final rawMessage = (record.result ?? '').trim();
  final message = rawMessage.isEmpty ? '浏览器操作执行失败' : rawMessage;
  return switch (record.errorCode) {
    'sslError' => BrowserErrorDiagnosis(
      title: '证书校验失败',
      message: message,
      hint: '目标站点安全证书无效，内置浏览器已阻止继续加载。',
    ),
    'timeout' => BrowserErrorDiagnosis(
      title: '页面响应超时',
      message: message,
      hint: '请确认网络连接或稍后重试。',
    ),
    'networkError' => BrowserErrorDiagnosis(
      title: '网页加载失败',
      message: message,
      hint: sanitizedUrl.isEmpty ? '请检查目标地址与网络连通性。' : '无法连接到 $sanitizedUrl。',
    ),
    'unsupportedUrlScheme' ||
    'unsafeUrl' ||
    'invalidUrl' => BrowserErrorDiagnosis(
      title: '网址不被允许',
      message: message,
      hint: '内置浏览器仅允许访问不带认证信息的 http 或 https 网页。',
    ),
    'unsupportedModelCapability' => BrowserErrorDiagnosis(
      title: '当前模型不支持看图',
      message: message,
      hint: '可改用网页快照读取页面正文与交互元素，或切换支持视觉输入的模型。',
    ),
    'noActiveTab' || 'tabNotFound' => BrowserErrorDiagnosis(
      title: '未找到活动标签',
      message: message,
      hint: '请先打开网页后再执行读取或截图。',
    ),
    'renderProcessGone' => BrowserErrorDiagnosis(
      title: '网页渲染异常退出',
      message: message,
      hint: '异常标签已自动清理，可重新打开页面。',
    ),
    'tooManyTabs' => BrowserErrorDiagnosis(
      title: '标签数量达到上限',
      message: message,
      hint: '请先关闭不再使用的浏览器标签后重试。',
    ),
    _ => BrowserErrorDiagnosis(title: '浏览器操作失败', message: message),
  };
}
