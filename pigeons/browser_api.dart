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
  String? errorCode;
  String? errorMessage;
}

class BrowserCreateTabRequest {
  BrowserCreateTabRequest({
    required this.ownerId,
    this.initialUrl,
  });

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
}
