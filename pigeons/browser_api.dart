import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/features/browser/browser_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/app/xiangyue/phase/bridge/BrowserApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.xiangyue.phase.bridge.browser'),
    dartPackageName: 'phase',
  ),
)
enum BrowserNavigationDirection { url, back, forward, reload }

enum BrowserScrollDirection { down, up, top, bottom }

enum BrowserConsoleLevel { all, warn, error }

class BrowserTabInfo {
  BrowserTabInfo({
    required this.tabId,
    required this.url,
    required this.title,
    required this.active,
    required this.canGoBack,
    required this.canGoForward,
    required this.loading,
    this.progress = 0.0,
    this.errorMessage,
    this.desktopMode = false,
  });

  String tabId;
  String url;
  String title;
  bool active;
  bool canGoBack;
  bool canGoForward;
  bool loading;
  double progress;
  String? errorMessage;
  bool desktopMode;
}

class BrowserInteractiveElement {
  BrowserInteractiveElement({
    required this.ref,
    required this.tag,
    required this.role,
    required this.name,
    this.value,
    this.href,
    this.inputType,
    this.disabled = false,
  });

  String ref;
  String tag;
  String role;
  String name;
  String? value;
  String? href;
  String? inputType;
  bool disabled;
}

class BrowserSnapshot {
  BrowserSnapshot({
    required this.tabId,
    required this.url,
    required this.title,
    required this.text,
    required this.textTruncated,
    required this.elements,
    required this.elementsTruncated,
    required this.totalElements,
    required this.scrollY,
    required this.scrollHeight,
    required this.viewportWidth,
    required this.viewportHeight,
    required this.canGoBack,
    required this.canGoForward,
  });

  String tabId;
  String url;
  String title;
  String text;
  bool textTruncated;
  List<BrowserInteractiveElement> elements;
  bool elementsTruncated;
  int totalElements;
  int scrollY;
  int scrollHeight;
  int viewportWidth;
  int viewportHeight;
  bool canGoBack;
  bool canGoForward;
}

class BrowserConsoleEntry {
  BrowserConsoleEntry({
    required this.level,
    required this.message,
    this.source,
    this.lineNumber,
    required this.timestampMs,
  });

  String level;
  String message;
  String? source;
  int? lineNumber;
  int timestampMs;
}

/// 归一化操作坐标与目标元信息（0.0–1.0 视口比例），供右侧工作台可视化叠加层直接渲染。
class BrowserActionAnchor {
  BrowserActionAnchor({
    this.normX,
    this.normY,
    this.normRectX,
    this.normRectY,
    this.normRectW,
    this.normRectH,
    this.normEndX,
    this.normEndY,
    this.targetName,
    this.isPassword = false,
  });

  double? normX;
  double? normY;
  double? normRectX;
  double? normRectY;
  double? normRectW;
  double? normRectH;
  double? normEndX;
  double? normEndY;
  String? targetName;
  bool isPassword;
}

class BrowserNavigateRequest {
  BrowserNavigateRequest({
    required this.ownerId,
    this.tabId,
    this.url,
    this.direction = BrowserNavigationDirection.url,
    this.newTab = false,
    this.timeoutMs = 20000,
  });

  String ownerId;
  String? tabId;
  String? url;
  BrowserNavigationDirection direction;
  bool newTab;
  int timeoutMs;
}

class BrowserSnapshotRequest {
  BrowserSnapshotRequest({
    required this.ownerId,
    this.tabId,
    this.maxChars = 12000,
    this.maxElements = 60,
    this.timeoutMs = 15000,
  });

  String ownerId;
  String? tabId;
  int maxChars;
  int maxElements;
  int timeoutMs;
}

class BrowserScreenshotRequest {
  BrowserScreenshotRequest({
    required this.ownerId,
    this.tabId,
    this.timeoutMs = 15000,
  });

  String ownerId;
  String? tabId;
  int timeoutMs;
}

class BrowserClickRequest {
  BrowserClickRequest({
    required this.ownerId,
    this.tabId,
    this.ref,
    this.x,
    this.y,
    this.timeoutMs = 15000,
  });

  String ownerId;
  String? tabId;
  String? ref;
  double? x;
  double? y;
  int timeoutMs;
}

class BrowserTypeRequest {
  BrowserTypeRequest({
    required this.ownerId,
    this.tabId,
    required this.ref,
    required this.text,
    this.clear = true,
    this.submit = false,
    this.timeoutMs = 15000,
  });

  String ownerId;
  String? tabId;
  String ref;
  String text;
  bool clear;
  bool submit;
  int timeoutMs;
}

class BrowserSelectRequest {
  BrowserSelectRequest({
    required this.ownerId,
    this.tabId,
    required this.ref,
    this.value,
    this.label,
  });

  String ownerId;
  String? tabId;
  String ref;
  String? value;
  String? label;
}

class BrowserScrollRequest {
  BrowserScrollRequest({
    required this.ownerId,
    this.tabId,
    this.direction = BrowserScrollDirection.down,
    this.deltaY,
    this.ref,
  });

  String ownerId;
  String? tabId;
  BrowserScrollDirection direction;
  int? deltaY;
  String? ref;
}

class BrowserWaitRequest {
  BrowserWaitRequest({
    required this.ownerId,
    this.tabId,
    this.ms,
    this.text,
    this.selector,
    this.timeoutMs = 10000,
  });

  String ownerId;
  String? tabId;
  int? ms;
  String? text;
  String? selector;
  int timeoutMs;
}

class BrowserConsoleRequest {
  BrowserConsoleRequest({
    required this.ownerId,
    this.tabId,
    this.level = BrowserConsoleLevel.all,
    this.limit = 30,
  });

  String ownerId;
  String? tabId;
  BrowserConsoleLevel level;
  int limit;
}

class BrowserEvalRequest {
  BrowserEvalRequest({
    required this.ownerId,
    this.tabId,
    required this.script,
    this.maxChars = 4000,
    this.timeoutMs = 10000,
  });

  String ownerId;
  String? tabId;
  String script;
  int maxChars;
  int timeoutMs;
}

class BrowserDownloadRequest {
  BrowserDownloadRequest({
    required this.ownerId,
    this.tabId,
    required this.url,
    this.suggestedFileName,
    this.timeoutMs = 30000,
  });

  String ownerId;
  String? tabId;
  String url;
  String? suggestedFileName;
  int timeoutMs;
}

class BrowserUploadRequest {
  BrowserUploadRequest({
    required this.ownerId,
    this.tabId,
    required this.ref,
    required this.filePath,
    required this.fileName,
    required this.mimeType,
  });

  String ownerId;
  String? tabId;
  String ref;
  String filePath;
  String fileName;
  String mimeType;
}

class BrowserClearDataRequest {
  BrowserClearDataRequest({
    this.clearCookies = true,
    this.clearStorage = true,
    this.clearCache = true,
  });

  bool clearCookies;
  bool clearStorage;
  bool clearCache;
}

/// 前台 WebView 触发下载并落盘至临时目录后回传 Dart 的事件（供归档至当前会话工作区）。
class BrowserDownloadEvent {
  BrowserDownloadEvent({
    required this.ok,
    required this.url,
    this.tempFilePath,
    required this.fileName,
    this.mimeType,
    this.sizeBytes = 0,
    this.sha256,
    this.errorMessage,
  });

  bool ok;
  String url;
  String? tempFilePath;
  String fileName;
  String? mimeType;
  int sizeBytes;
  String? sha256;
  String? errorMessage;
}

class BrowserCloseRequest {
  BrowserCloseRequest({
    required this.ownerId,
    this.tabId,
    this.closeAll = false,
  });

  String ownerId;
  String? tabId;
  bool closeAll;
}

class BrowserResult {
  BrowserResult({
    required this.ok,
    this.tab,
    this.tabs = const [],
    this.snapshot,
    this.screenshotPath,
    this.screenshotWidth,
    this.screenshotHeight,
    this.closedCount,
    this.navigated,
    this.anchor,
    this.selectedValue,
    this.selectedLabel,
    this.scrollY,
    this.scrollHeight,
    this.viewportHeight,
    this.movedPx,
    this.atTop,
    this.atBottom,
    this.matchedCondition,
    this.waitedMs,
    this.consoleEntries = const [],
    this.totalConsoleEntries,
    this.evalValue,
    this.evalValueType,
    this.evalTruncated,
    this.downloadTempPath,
    this.downloadFileName,
    this.downloadMimeType,
    this.downloadBytes,
    this.downloadSha256,
    this.uploadedFileName,
    this.uploadedBytes,
    this.errorCode,
    this.errorMessage,
  });

  bool ok;
  BrowserTabInfo? tab;
  List<BrowserTabInfo> tabs;
  BrowserSnapshot? snapshot;
  String? screenshotPath;
  int? screenshotWidth;
  int? screenshotHeight;
  int? closedCount;
  bool? navigated;
  BrowserActionAnchor? anchor;
  String? selectedValue;
  String? selectedLabel;
  int? scrollY;
  int? scrollHeight;
  int? viewportHeight;
  int? movedPx;
  bool? atTop;
  bool? atBottom;
  String? matchedCondition;
  int? waitedMs;
  List<BrowserConsoleEntry> consoleEntries;
  int? totalConsoleEntries;
  String? evalValue;
  String? evalValueType;
  bool? evalTruncated;
  String? downloadTempPath;
  String? downloadFileName;
  String? downloadMimeType;
  int? downloadBytes;
  String? downloadSha256;
  String? uploadedFileName;
  int? uploadedBytes;
  String? errorCode;
  String? errorMessage;
}

class BrowserCreateTabRequest {
  BrowserCreateTabRequest({required this.ownerId, this.initialUrl});

  String ownerId;
  String? initialUrl;
}

class BrowserTabActionRequest {
  BrowserTabActionRequest({
    required this.ownerId,
    this.tabId,
    this.desktopMode,
  });

  String ownerId;
  String? tabId;
  bool? desktopMode;
}

@HostApi()
abstract class BrowserHostApi {
  @async
  BrowserResult navigate(BrowserNavigateRequest request);
  @async
  BrowserResult snapshot(BrowserSnapshotRequest request);
  @async
  BrowserResult screenshot(BrowserScreenshotRequest request);
  @async
  BrowserResult click(BrowserClickRequest request);
  @async
  BrowserResult type(BrowserTypeRequest request);
  @async
  BrowserResult select(BrowserSelectRequest request);
  @async
  BrowserResult scroll(BrowserScrollRequest request);
  @async
  BrowserResult wait(BrowserWaitRequest request);
  @async
  BrowserResult console(BrowserConsoleRequest request);
  @async
  BrowserResult eval(BrowserEvalRequest request);
  @async
  BrowserResult download(BrowserDownloadRequest request);
  @async
  BrowserResult upload(BrowserUploadRequest request);
  @async
  BrowserResult clearData(BrowserClearDataRequest request);
  @async
  BrowserResult listTabs(String ownerId);
  @async
  BrowserResult createTab(BrowserCreateTabRequest request);
  @async
  BrowserResult selectTab(BrowserTabActionRequest request);
  @async
  BrowserResult stopLoading(BrowserTabActionRequest request);
  @async
  BrowserResult setDesktopMode(BrowserTabActionRequest request);
  @async
  BrowserResult close(BrowserCloseRequest request);
  void cancel(String ownerId);
  void releaseOwner(String ownerId);
}

@FlutterApi()
abstract class BrowserFlutterApi {
  void onTabsChanged(
    String ownerId,
    List<BrowserTabInfo> tabs,
    String? activeTabId,
  );
  void onTabUpdated(String ownerId, BrowserTabInfo tab);
  void onDownloadFinished(String ownerId, BrowserDownloadEvent event);
}
