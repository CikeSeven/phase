import 'dart:convert';

import '../../../data/models/tool_call_record.dart';
import '../browser/browser_tool.dart';

/// `browser` 工具的中文化标签、摘要、结构化结果解析与失败诊断映射。
///
/// 职责边界：
/// - 输入：单条 `browser` [ToolCallRecord] 或流式动作字段；
/// - 输出：已脱敏 URL 与密码、无英文动作枚举泄漏的中文文案及强类型视图模型；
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
  'click' => '点击网页元素',
  'type' => '填写网页内容',
  'select' => '选择网页下拉项',
  'scroll' => switch (direction) {
    'up' => '向上滚动网页',
    'top' => '回到网页顶部',
    'bottom' => '滚动到网页底部',
    _ => '向下滚动网页',
  },
  'wait' => '等待网页就绪',
  'console' => '查看控制台日志',
  'eval' => '执行网页脚本',
  'download' => '下载网页文件',
  'upload' => '上传本地文件',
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
      'click' => '点击',
      'type' => '输入',
      'select' => '选择',
      'scroll' => switch (direction) {
        'up' => '上滑',
        'top' => '回顶',
        'bottom' => '到底',
        _ => '下滑',
      },
      'wait' => '等待',
      'console' => '控制台',
      'eval' => '脚本',
      'download' => '下载',
      'upload' => '上传',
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
    case 'click':
      if (data.targetName.isNotEmpty) return '「${data.targetName}」';
      if (data.ref.isNotEmpty) return '元素 ${data.ref}';
      if (data.clickPointLabel != null) return '坐标 ${data.clickPointLabel}';
      return data.title.isNotEmpty ? data.title : null;
    case 'type':
      if (data.targetName.isNotEmpty) return '「${data.targetName}」';
      if (data.ref.isNotEmpty) return '输入框 ${data.ref}';
      return null;
    case 'select':
      if (data.selectedLabel.isNotEmpty) return '「${data.selectedLabel}」';
      if (data.ref.isNotEmpty) return '下拉框 ${data.ref}';
      return null;
    case 'scroll':
      if (data.deltaY != null) {
        final d = data.deltaY!;
        return '${d >= 0 ? '向下' : '向上'} ${d.abs()}px';
      }
      if (data.title.isNotEmpty) return data.title;
      return null;
    case 'wait':
      if (data.waitText.isNotEmpty) {
        final clipped = data.waitText.length > 20
            ? '${data.waitText.substring(0, 20)}…'
            : data.waitText;
        return '等待「$clipped」';
      }
      if (data.waitSelector.isNotEmpty) return '等待页面元素';
      if (data.waitMs != null) return '${data.waitMs}ms';
      return null;
    case 'console':
      if (data.hasResult) return '${data.consoleEntries.length} 条日志';
      return switch (data.consoleLevel) {
        'error' => '仅错误日志',
        'warn' => '警告与错误',
        _ => null,
      };
    case 'eval':
      if (data.title.isNotEmpty) return data.title;
      if (data.compactUrl.isNotEmpty) return data.compactUrl;
      return '当前网页';
    case 'download':
      if (data.downloadFileName.isNotEmpty) return data.downloadFileName;
      if (data.downloadPath.isNotEmpty) return data.downloadPath;
      return data.compactUrl.isNotEmpty ? data.compactUrl : null;
    case 'upload':
      if (data.uploadFileName.isNotEmpty) return data.uploadFileName;
      if (data.uploadSource.isNotEmpty) return data.uploadSource;
      return data.ref.isNotEmpty ? '控件 ${data.ref}' : null;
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
    'click' => data.navigated ? '已跳转' : '已点击',
    'type' =>
      data.submitted
          ? (data.navigated ? '已提交跳转' : '已提交')
          : (data.typedLength > 0 ? '输入 ${data.typedLength} 字' : '已输入'),
    'select' => data.selectedLabel.isNotEmpty ? data.selectedLabel : '已选择',
    'scroll' =>
      data.atBottom
          ? '已到底部'
          : (data.atTop
                ? '已到顶部'
                : (data.movedPx != 0
                      ? '${data.movedPx > 0 ? '下滑' : '上滑'} ${data.movedPx.abs()}px'
                      : '已滚动')),
    'wait' => data.waitedMs > 0 ? '耗时 ${data.waitedMs}ms' : '已就绪',
    'console' =>
      data.consoleEntries.isEmpty ? '无日志' : '${data.consoleEntries.length} 条日志',
    'eval' => data.evalTruncated ? '已截断' : '已执行',
    'download' =>
      data.downloadSize > 0 ? formatBrowserByteSize(data.downloadSize) : '已下载',
    'upload' =>
      data.uploadSize > 0 ? formatBrowserByteSize(data.uploadSize) : '已上传',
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
    case 'click':
      return [
        if (data.targetName.isNotEmpty)
          '已点击目标：${data.targetName}'
        else if (data.ref.isNotEmpty)
          '已点击元素：${data.ref}'
        else if (data.clickPointLabel != null)
          '已点击坐标：${data.clickPointLabel}',
        if (data.navigated) '页面已发生跳转',
        if (data.title.isNotEmpty) '当前页面：${data.title}',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
      ].join('\n');
    case 'type':
      return [
        if (data.targetName.isNotEmpty)
          '目标输入框：${data.targetName}'
        else if (data.ref.isNotEmpty)
          '目标输入框：${data.ref}',
        data.isPassword
            ? '已输入密码内容（${data.typedLength} 字符，已隐藏）'
            : '已输入 ${data.typedLength} 字符',
        if (data.submitted) '已提交表单',
        if (data.navigated) '页面已发生跳转',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
      ].join('\n');
    case 'select':
      return [
        if (data.ref.isNotEmpty) '目标下拉框：${data.ref}',
        if (data.selectedLabel.isNotEmpty) '已选选项：${data.selectedLabel}',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
      ].join('\n');
    case 'scroll':
      return [
        '滚动方向：${browserActionLabel('scroll', direction: data.direction)}',
        '移动距离：${data.movedPx >= 0 ? '向下' : '向上'} ${data.movedPx.abs()}px',
        if (data.scrollHeight > 0)
          '当前位置：${data.scrollY} / ${data.scrollHeight}px',
        if (data.atTop) '已到达顶部',
        if (data.atBottom) '已到达底部',
      ].join('\n');
    case 'wait':
      return [
        '等待条件：${_matchedConditionLabel(data.matchedCondition)}',
        '等待耗时：${data.waitedMs}ms',
        if (data.title.isNotEmpty) '当前页面：${data.title}',
      ].join('\n');
    case 'console':
      if (data.consoleEntries.isEmpty) return '当前页面暂无控制台日志';
      return [
        for (final entry in data.consoleEntries)
          '[${entry.levelLabel}] ${entry.message}'
              '${entry.sourceLocation != null ? ' (${entry.sourceLocation})' : ''}',
      ].join('\n');
    case 'eval':
      return [
        '返回类型：${evalValueTypeLabel(data.evalValueType)}',
        data.evalValue,
        if (data.evalTruncated) '（返回值已按上限截断）',
      ].join('\n');
    case 'download':
      return [
        if (data.downloadPath.isNotEmpty)
          '保存路径：${data.downloadPath}'
        else if (data.downloadFileName.isNotEmpty)
          '文件名：${data.downloadFileName}',
        if (data.downloadSize > 0)
          '文件大小：${formatBrowserByteSize(data.downloadSize)}',
        if (data.downloadMimeType.isNotEmpty) '文件类型：${data.downloadMimeType}',
        if (data.sanitizedUrl.isNotEmpty) '来源地址：${data.sanitizedUrl}',
      ].join('\n');
    case 'upload':
      return [
        if (data.uploadFileName.isNotEmpty) '上传文件：${data.uploadFileName}',
        if (data.uploadSize > 0)
          '文件大小：${formatBrowserByteSize(data.uploadSize)}',
        if (data.ref.isNotEmpty) '目标控件：${data.ref}',
        if (data.sanitizedUrl.isNotEmpty) '页面地址：${data.sanitizedUrl}',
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

class BrowserConsoleViewItem {
  const BrowserConsoleViewItem({
    required this.level,
    required this.levelLabel,
    required this.message,
    this.source,
    this.lineNumber,
  });

  final String level;
  final String levelLabel;
  final String message;
  final String? source;
  final int? lineNumber;

  String? get sourceLocation {
    final s = source?.trim();
    if (s == null || s.isEmpty) return null;
    final compact = compactBrowserUrlForDisplay(s);
    final base = compact.isNotEmpty ? compact : s;
    return lineNumber != null ? '$base:$lineNumber' : base;
  }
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
    this.tabId,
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
    this.ref = '',
    this.targetName = '',
    this.clickX,
    this.clickY,
    this.navigated = false,
    this.typedLength = 0,
    this.confirmationTextPreview = '',
    this.isPassword = false,
    this.clearBeforeType = true,
    this.submitted = false,
    this.selectedValue = '',
    this.selectedLabel = '',
    this.deltaY,
    this.movedPx = 0,
    this.atTop = false,
    this.atBottom = false,
    this.waitMs,
    this.waitText = '',
    this.waitSelector = '',
    this.matchedCondition = '',
    this.waitedMs = 0,
    this.consoleLevel = 'all',
    this.consoleEntries = const [],
    this.totalConsoleEntries = 0,
    this.evalScript = '',
    this.evalValue = '',
    this.evalValueType = '',
    this.evalTruncated = false,
    this.downloadPath = '',
    this.downloadFileName = '',
    this.downloadMimeType = '',
    this.downloadSize = 0,
    this.downloadSavedTo = '',
    this.uploadSource = '',
    this.uploadFileName = '',
    this.uploadSize = 0,
    this.tabs = const [],
    this.closedCount = 0,
    this.remainingTabs = 0,
    this.timeoutSeconds,
    this.error,
  });

  final String action;
  final String actionLabel;
  final bool hasResult;
  final String? tabId;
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
  final String ref;
  final String targetName;
  final double? clickX;
  final double? clickY;
  final bool navigated;
  final int typedLength;
  final String confirmationTextPreview;
  final bool isPassword;
  final bool clearBeforeType;
  final bool submitted;
  final String selectedValue;
  final String selectedLabel;
  final int? deltaY;
  final int movedPx;
  final bool atTop;
  final bool atBottom;
  final int? waitMs;
  final String waitText;
  final String waitSelector;
  final String matchedCondition;
  final int waitedMs;
  final String consoleLevel;
  final List<BrowserConsoleViewItem> consoleEntries;
  final int totalConsoleEntries;
  final String evalScript;
  final String evalValue;
  final String evalValueType;
  final bool evalTruncated;
  final String downloadPath;
  final String downloadFileName;
  final String downloadMimeType;
  final int downloadSize;
  final String downloadSavedTo;
  final String uploadSource;
  final String uploadFileName;
  final int uploadSize;
  final List<BrowserTabViewItem> tabs;
  final int closedCount;
  final int remainingTabs;
  final int? timeoutSeconds;
  final BrowserErrorDiagnosis? error;

  String? get clickPointLabel {
    if (clickX == null || clickY == null) return null;
    return '(${clickX!.round()}, ${clickY!.round()})';
  }

  static final Expando<BrowserToolViewData> _recordCache =
      Expando<BrowserToolViewData>('BrowserToolViewData.recordCache');

  factory BrowserToolViewData.fromRecord(ToolCallRecord record) {
    final cached = _recordCache[record];
    if (cached != null) return cached;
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
    final built = BrowserToolViewData.fromDecoded(record, decoded);
    _recordCache[record] = built;
    return built;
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
    final ref = ((decoded?['ref'] as String?) ?? (args['ref'] as String?) ?? '')
        .trim();
    final targetName = (decoded?['targetName'] as String?)?.trim() ?? '';

    final rawElements = decoded?['elements'];
    final elements = <BrowserElementViewItem>[];
    if (rawElements is List) {
      for (final item in rawElements) {
        if (item is! Map<String, dynamic>) continue;
        final elRef = (item['ref'] as String?)?.trim() ?? '';
        if (elRef.isEmpty) continue;
        final role =
            (item['role'] as String?) ?? (item['tag'] as String?) ?? '';
        elements.add(
          BrowserElementViewItem(
            ref: elRef,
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

    final rawConsole = decoded?['entries'];
    final consoleEntries = <BrowserConsoleViewItem>[];
    if (rawConsole is List) {
      for (final item in rawConsole) {
        if (item is! Map<String, dynamic>) continue;
        final level = (item['level'] as String?)?.trim().toLowerCase() ?? 'log';
        final msg = (item['message'] as String?)?.trim() ?? '';
        if (msg.isEmpty) continue;
        consoleEntries.add(
          BrowserConsoleViewItem(
            level: level,
            levelLabel: _consoleLevelLabel(level),
            message: msg,
            source: (item['source'] as String?)?.trim(),
            lineNumber: (item['lineNumber'] as num?)?.toInt(),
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
        : (decoded?['viewportHeight'] as num?)?.toInt() ?? 0;

    final rawArgText = args['text'] is String ? args['text'] as String : '';
    final isPasswordResult = decoded?['isPassword'] == true;
    final descHint = (args['description'] as String?) ?? '';
    final looksSensitive =
        isPasswordResult || _looksLikeSensitiveInput(descHint, targetName);
    final typedLength =
        (decoded?['length'] as num?)?.toInt() ??
        (action == 'type' ? rawArgText.length : 0);
    final confirmationTextPreview = action != 'type'
        ? ''
        : looksSensitive
        ? '•' * typedLength.clamp(4, 12)
        : (rawArgText.length > 60
              ? '${rawArgText.substring(0, 60)}…'
              : rawArgText);

    final selectedValue =
        (decoded?['selectedValue'] as String?)?.trim() ??
        (args['value'] as String?)?.trim() ??
        '';
    final selectedLabel =
        (decoded?['selectedLabel'] as String?)?.trim() ??
        (args['label'] as String?)?.trim() ??
        selectedValue;

    final failed = record.status == ToolCallStatus.failed;
    final error = failed ? _diagnoseError(record, sanitizedUrl) : null;
    final rawTabId =
        (decoded?['tabId'] as String?)?.trim() ??
        (decoded?['activeTabId'] as String?)?.trim() ??
        (args['tabId'] as String?)?.trim();
    final tabId = rawTabId != null && rawTabId.isNotEmpty ? rawTabId : null;

    return BrowserToolViewData(
      action: action,
      actionLabel: browserActionLabel(
        action,
        direction: direction,
        closeAll: closeAll,
      ),
      hasResult: decoded != null && !failed,
      tabId: tabId,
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
      ref: ref,
      targetName: targetName,
      clickX: ((decoded?['x'] ?? args['x']) as num?)?.toDouble(),
      clickY: ((decoded?['y'] ?? args['y']) as num?)?.toDouble(),
      navigated: decoded?['navigated'] == true,
      typedLength: typedLength,
      confirmationTextPreview: confirmationTextPreview,
      isPassword: looksSensitive,
      clearBeforeType: args['clear'] as bool? ?? true,
      submitted: decoded?['submitted'] == true || args['submit'] == true,
      selectedValue: selectedValue,
      selectedLabel: selectedLabel,
      deltaY: (args['deltaY'] as num?)?.toInt(),
      movedPx: (decoded?['movedPx'] as num?)?.toInt() ?? 0,
      atTop: decoded?['atTop'] == true,
      atBottom: decoded?['atBottom'] == true,
      waitMs: (args['ms'] as num?)?.toInt(),
      waitText: action == 'wait' ? rawArgText.trim() : '',
      waitSelector: (args['selector'] as String?)?.trim() ?? '',
      matchedCondition: (decoded?['matchedCondition'] as String?)?.trim() ?? '',
      waitedMs: (decoded?['waitedMs'] as num?)?.toInt() ?? 0,
      consoleLevel:
          (decoded?['level'] as String?) ?? (args['level'] as String?) ?? 'all',
      consoleEntries: consoleEntries,
      totalConsoleEntries:
          (decoded?['total'] as num?)?.toInt() ?? consoleEntries.length,
      evalScript: (args['script'] as String?)?.trim() ?? '',
      evalValue: (decoded?['value'] as String?) ?? '',
      evalValueType: (decoded?['valueType'] as String?)?.trim() ?? '',
      evalTruncated: decoded?['truncated'] == true,
      downloadPath:
          (decoded?['path'] as String?)?.trim() ??
          (action == 'download'
              ? ((args['path'] as String?)?.trim() ?? '')
              : ''),
      downloadFileName: (decoded?['fileName'] as String?)?.trim() ?? '',
      downloadMimeType: (decoded?['mimeType'] as String?)?.trim() ?? '',
      downloadSize: action == 'download'
          ? (decoded?['size'] as num?)?.toInt() ?? 0
          : 0,
      downloadSavedTo: (decoded?['savedTo'] as String?)?.trim() ?? '',
      uploadSource: action == 'upload'
          ? (((args['path'] ?? args['attachment']) as String?)?.trim() ?? '')
          : '',
      uploadFileName: action == 'upload'
          ? ((decoded?['fileName'] as String?)?.trim() ?? '')
          : '',
      uploadSize: action == 'upload'
          ? (decoded?['size'] as num?)?.toInt() ?? 0
          : 0,
      tabs: tabs,
      closedCount: (decoded?['closedCount'] as num?)?.toInt() ?? 0,
      remainingTabs: (decoded?['remainingTabs'] as num?)?.toInt() ?? 0,
      timeoutSeconds: timeoutMs == null ? null : (timeoutMs / 1000).round(),
      error: error,
    );
  }
}

bool _looksLikeSensitiveInput(String description, String targetName) {
  final combined = '$description $targetName'.toLowerCase();
  const hints = [
    'password',
    'passwd',
    'pwd',
    'secret',
    'token',
    'api_key',
    'apikey',
    '密码',
    '口令',
    '密钥',
    '验证码',
  ];
  return hints.any(combined.contains);
}

String evalValueTypeLabel(String type) => switch (type) {
  'string' => '文本',
  'number' => '数值',
  'boolean' => '布尔',
  'object' => '对象',
  'array' => '数组',
  'null' => '空值',
  'undefined' => '无返回值',
  _ => '返回值',
};

String formatBrowserByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

String _consoleLevelLabel(String level) => switch (level) {
  'error' => '错误',
  'warn' || 'warning' => '警告',
  'info' => '信息',
  'debug' => '调试',
  _ => '日志',
};

String _matchedConditionLabel(String condition) => switch (condition) {
  'text' => '目标文本已出现',
  'selector' => '目标元素已可见',
  'ms' => '定时等待完成',
  _ => '页面已就绪',
};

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
    'waitTimeout' => BrowserErrorDiagnosis(
      title: '等待页面内容超时',
      message: message,
      hint: '目标文本或元素在等待上限内未出现，可先检查当前页面状态。',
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
      hint: '请先打开网页后再执行读取或交互操作。',
    ),
    'elementNotFound' => BrowserErrorDiagnosis(
      title: '未找到页面元素',
      message: message,
      hint: '页面可能已刷新或结构已变化，重新读取网页快照可获取最新元素引用。',
    ),
    'elementDisabled' => BrowserErrorDiagnosis(
      title: '元素当前不可用',
      message: message,
      hint: '目标按钮或输入框处于禁用或只读状态。',
    ),
    'elementNotVisible' => BrowserErrorDiagnosis(
      title: '元素当前不可见',
      message: message,
      hint: '目标元素已隐藏或尺寸为零，可先滚动页面或等待其展示。',
    ),
    'notEditable' => BrowserErrorDiagnosis(
      title: '目标不是可输入框',
      message: message,
      hint: '请改选文本框、搜索框或可编辑区域后再输入内容。',
    ),
    'notSelect' => BrowserErrorDiagnosis(
      title: '目标不是下拉选择框',
      message: message,
      hint: '非原生下拉菜单可先用点击展开，再点击目标选项。',
    ),
    'optionNotFound' => BrowserErrorDiagnosis(
      title: '未找到匹配的下拉项',
      message: message,
      hint: '请核对目标选项名称或值后重试。',
    ),
    'invalidSelector' => BrowserErrorDiagnosis(
      title: 'CSS 选择器语法无效',
      message: message,
      hint: '请提供合法的 CSS 选择器，或改用文本条件等待。',
    ),
    'evalFailed' => BrowserErrorDiagnosis(
      title: '网页脚本执行失败',
      message: message,
      hint: '脚本在页面上下文抛出异常，请核对语法、元素是否存在及同步返回值要求。',
    ),
    'downloadFailed' => BrowserErrorDiagnosis(
      title: '网页文件下载失败',
      message: message,
      hint: sanitizedUrl.isEmpty ? '请检查下载链接与登录态是否有效。' : '无法下载 $sanitizedUrl。',
    ),
    'downloadTooLarge' => BrowserErrorDiagnosis(
      title: '下载文件超出上限',
      message: message,
      hint: '内置浏览器单次下载上限为 50 MiB。',
    ),
    'uploadFailed' => BrowserErrorDiagnosis(
      title: '网页文件上传失败',
      message: message,
      hint: '可在右侧工作台接管页面，直接点击网页上传按钮选择文件。',
    ),
    'uploadTooLarge' => BrowserErrorDiagnosis(
      title: '上传文件超出上限',
      message: message,
      hint: '单次自动上传上限为 10 MiB，大文件建议在工作台手动选择上传。',
    ),
    'notFileInput' => BrowserErrorDiagnosis(
      title: '目标不是文件上传框',
      message: message,
      hint: '请使用 snapshot 中类型为 file 的输入框引用，或在工作台手动上传。',
    ),
    'noWorkspace' => BrowserErrorDiagnosis(
      title: '当前会话未绑定工作区',
      message: message,
      hint: '可先为会话绑定工作区，或改用会话附件执行上传。',
    ),
    'fileNotFound' => BrowserErrorDiagnosis(
      title: '未找到本地文件',
      message: message,
      hint: '请核对工作区相对路径或会话附件名称是否存在。',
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
