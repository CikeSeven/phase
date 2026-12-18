import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/features/execution/execution_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/xiangyue/phase/bridge/ExecutionApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.xiangyue.phase.bridge'),
    dartPackageName: 'phase',
  ),
)
enum ExecutionAction {
  listApps,
  openApp,
  inspectUi,
  clickNode,
  scroll,
  inputText,
  captureScreen,
  performGestures,
  controlDisplay,
}

enum ExecutionStatus { succeeded, failed, cancelled }

enum ChannelError {
  permissionRequired,
  unavailable,
  targetChanged,
  invalidArguments,
  timeout,
  executionFailed,
  cancelled,
}

enum ProgressKind { stage, progress }

enum ConfirmationDecision { approve, approveForRun, reject, stop }

/// 机器校验的目标，不使用动作摘要代替目标身份。节点只在对应快照内有效。
class ExecutionTarget {
  ExecutionTarget({
    this.packageName,
    this.windowId,
    this.snapshotId,
    this.nodeId,
    this.uri,
  });
  String? packageName;
  int? windowId;
  String? snapshotId;
  String? nodeId;
  String? uri;
}

class ExecutionRequest {
  ExecutionRequest({
    required this.runId,
    required this.toolCallId,
    required this.action,
    required this.arguments,
    required this.target,
    required this.timeoutMs,
  });
  String runId;
  String toolCallId;
  ExecutionAction action;
  Map<String, Object?> arguments;
  ExecutionTarget target;
  int timeoutMs;
}

class ExecutionArtifact {
  ExecutionArtifact({
    required this.uri,
    required this.name,
    required this.size,
    this.sha256,
    this.localPath,
  });
  String uri;
  String name;
  int size;
  String? sha256;
  String? localPath;
}

class ExecutionResult {
  ExecutionResult({
    required this.toolCallId,
    required this.status,
    required this.result,
    required this.artifacts,
    this.error,
  });
  String toolCallId;
  ExecutionStatus status;
  Map<String, Object?> result;
  List<ExecutionArtifact> artifacts;
  ChannelError? error;
}

class ExecutionProgress {
  ExecutionProgress({
    required this.toolCallId,
    required this.sequence,
    required this.kind,
    required this.payload,
  });
  String toolCallId;
  int sequence;
  ProgressKind kind;
  String payload;
}

class ExecutionCapabilities {
  ExecutionCapabilities({
    required this.actions,
    required this.notificationsAllowed,
    required this.activityResumed,
    this.accessibilityConnected = false,
    this.storageAccessGranted = false,
    this.sharedStorageRoot,
    this.sharedExchangeDirectory,
    this.rootAvailable = false,
    this.shizukuAvailable = false,
    this.ignoringBatteryOptimizations = true,
    this.overlayAllowed = false,
    this.liveUpdatesSupported = false,
    this.liveUpdatesAllowed = false,
  });
  List<ExecutionAction> actions;
  bool notificationsAllowed;
  bool activityResumed;
  bool accessibilityConnected;
  bool storageAccessGranted;
  String? sharedStorageRoot;
  String? sharedExchangeDirectory;
  bool rootAvailable;
  bool shizukuAvailable;
  bool ignoringBatteryOptimizations;
  bool overlayAllowed;
  bool liveUpdatesSupported;
  bool liveUpdatesAllowed;
}

class ExecutionSession {
  ExecutionSession({
    required this.runId,
    required this.deviceTask,
    required this.fileUris,
    this.conversationId,
    this.isAgentMode = false,
    this.conversationTitle,
  });
  String runId;
  bool deviceTask;
  List<String> fileUris;
  String? conversationId;
  bool isAgentMode;
  String? conversationTitle;
}

enum LiveIslandPhase {
  thinking,
  executingTool,
  awaitingConfirmation,
  operatingDevice,
  completed,
  failed,
}

enum LiveIslandSegmentKind { think, read, act, edit, fail }

class LiveIslandConfirmation {
  LiveIslandConfirmation({
    required this.runId,
    required this.toolCallId,
    required this.toolLabel,
    required this.summary,
    required this.expiresAtMs,
  });
  String runId;
  String toolCallId;
  String toolLabel;
  String summary;
  int expiresAtMs;
}

/// 单个 Agent 会话的实时动态状态快照；仅在步骤、阶段、确认或终态变化时同步。
class LiveIslandRunSnapshot {
  LiveIslandRunSnapshot({
    required this.runId,
    required this.conversationId,
    required this.title,
    required this.phase,
    required this.stepCount,
    required this.primaryText,
    required this.segments,
    required this.startedAtMs,
    this.secondaryText,
    this.durationMs,
    this.confirmation,
  });
  String runId;
  String conversationId;
  String title;
  LiveIslandPhase phase;
  int stepCount;
  String primaryText;
  String? secondaryText;
  List<LiveIslandSegmentKind> segments;
  int startedAtMs;
  int? durationMs;
  LiveIslandConfirmation? confirmation;
}

enum MessageNotificationKind { completed, retrying, failed }

class MessageNotificationPayload {
  MessageNotificationPayload({
    required this.runId,
    required this.conversationId,
    required this.title,
    required this.body,
    required this.kind,
  });
  String runId;
  String conversationId;
  String title;
  String body;
  MessageNotificationKind kind;
}

class InstalledApplication {
  InstalledApplication({
    required this.packageName,
    required this.label,
    required this.isSystem,
    required this.installedAtMs,
    required this.launchable,
    this.versionName,
    this.sizeBytes,
  });
  String packageName;
  String label;
  bool isSystem;
  int installedAtMs;
  bool launchable;
  String? versionName;
  int? sizeBytes;
}

enum PermissionScreen {
  notifications,
  liveUpdates,
  accessibility,
  applications,
  allFilesAccess,
  batteryOptimization,
  autoStart,
  overlay,
  appSettings,
}

enum GallerySaveStatus {
  saved,
  permissionDenied,
  permissionPermanentlyDenied,
  invalidImage,
  failed,
}

class GallerySaveResult {
  GallerySaveResult({
    required this.status,
    this.uri,
    this.displayName,
    this.message,
  });
  GallerySaveStatus status;
  String? uri;
  String? displayName;
  String? message;
}

enum DownloadSaveStatus {
  saved,
  permissionDenied,
  permissionPermanentlyDenied,
  invalidFile,
  failed,
}

class DownloadSaveResult {
  DownloadSaveResult({
    required this.status,
    this.uri,
    this.displayName,
    this.relativePath,
    this.filePath,
    this.message,
  });
  DownloadSaveStatus status;
  String? uri;
  String? displayName;
  String? relativePath;
  String? filePath;
  String? message;
}

enum ExternalOpenStatus {
  opened,
  noAppFound,
  fileNotFound,
  invalidPath,
  failed,
}

class ExternalOpenResult {
  ExternalOpenResult({required this.status, this.message});
  ExternalOpenStatus status;
  String? message;
}

class ExecutionConfirmation {
  ExecutionConfirmation({
    required this.runId,
    required this.toolCallId,
    required this.toolName,
    required this.summary,
    required this.arguments,
    required this.targetLabel,
    required this.expiresAtMs,
    this.applicationOperationsForRun = false,
    this.targetPackageName,
    this.targetNodeLabel,
    this.targetBounds,
    this.targetPoint,
  });
  String runId;
  String toolCallId;
  String toolName;
  String summary;
  Map<String, Object?> arguments;
  String? targetLabel;
  int expiresAtMs;
  bool applicationOperationsForRun;
  String? targetPackageName;
  String? targetNodeLabel;
  List<int>? targetBounds;
  List<int>? targetPoint;
}

enum TaskPanelPhase {
  waitingModel,
  thinking,
  responding,
  preparingTool,
  executingTool,
  waitingUser,
}

enum TaskPanelMessageKind { reasoning, text, tool }

/// `text` 为助手正文片段（过程旁白或最终回答），按实际顺序与思考、工具交错，供悬浮窗分段编排。
enum TaskPanelStepKind { thinking, tool, waitingUser, text }

enum TaskPanelStepStatus {
  running,
  awaitingConfirmation,
  succeeded,
  failed,
  rejected,
  cancelled,
}

enum TaskPanelTerminalState { running, completed, stopped, failed }

class TaskPanelMessage {
  TaskPanelMessage({
    required this.id,
    required this.kind,
    required this.label,
    required this.text,
  });
  String id;
  TaskPanelMessageKind kind;
  String label;
  String text;
}

class TaskPanelStep {
  TaskPanelStep({
    required this.id,
    required this.kind,
    required this.label,
    this.toolName,
    this.detail,
    this.status = TaskPanelStepStatus.running,
    this.startedAtMs = 0,
    this.durationMs,
    this.hasScreenshot = false,
    this.screenshotPath,
  });
  String id;
  TaskPanelStepKind kind;
  String label;
  String? toolName;
  String? detail;
  TaskPanelStepStatus status;
  int startedAtMs;
  int? durationMs;
  bool hasScreenshot;
  String? screenshotPath;
}

/// 有界、按实际顺序排列的最近消息与步骤，不取代消息与工具记录。
class TaskPanelSnapshot {
  TaskPanelSnapshot({
    required this.runId,
    required this.phase,
    required this.status,
    required this.messages,
    this.waitingToolCallId,
    this.userPrompt,
    this.darkTheme,
    this.taskTitle,
    this.targetPackageName,
    this.targetAppName,
    this.stepCount = 0,
    this.startedAtMs = 0,
    this.pausedAtMs,
    this.steps,
    this.terminalState = TaskPanelTerminalState.running,
    this.failureTitle,
    this.failureDetail,
    this.observingCapture = false,
  });
  String runId;
  TaskPanelPhase phase;
  String status;
  List<TaskPanelMessage> messages;
  String? waitingToolCallId;
  String? userPrompt;
  bool? darkTheme;
  String? taskTitle;
  String? targetPackageName;
  String? targetAppName;
  int stepCount;
  int startedAtMs;
  int? pausedAtMs;
  List<TaskPanelStep>? steps;
  TaskPanelTerminalState terminalState;
  String? failureTitle;
  String? failureDetail;
  bool observingCapture;
}

class HostReply {
  HostReply({this.error, this.message});
  ChannelError? error;
  String? message;
}

@HostApi()
abstract class ExecutionHostApi {
  @async
  ExecutionResult execute(ExecutionRequest request);
  void cancel(String toolCallId);
  ExecutionCapabilities queryCapabilities();
  @async
  HostReply startRun(ExecutionSession session);
  void endRun(String runId);
  void updateRunNotification(String runId, String? previewText);
  void setLiveIslandEnabled(bool enabled);
  void updateLiveIslandRun(LiveIslandRunSnapshot snapshot);
  void clearLiveIslandRun(String runId);
  void notifyMessageEvent(MessageNotificationPayload payload);
  void clearConversationNotification(String conversationId);
  String? takePendingOpenConversation();
  String? takePendingRetryConversation();
  void setConfirmation(ExecutionConfirmation? confirmation);
  void setTaskPanel(TaskPanelSnapshot snapshot);
}

class SkillDirectoryImport {
  SkillDirectoryImport({
    required this.id,
    required this.maxEntries,
    required this.maxBytes,
    required this.maxFileBytes,
    required this.maxDepth,
    required this.maxPathLength,
  });
  String id;
  int maxEntries;
  int maxBytes;
  int maxFileBytes;
  int maxDepth;
  int maxPathLength;
}

class SkillDirectoryCopy {
  SkillDirectoryCopy({required this.path, required this.name});
  String path;
  String name;
}

class PickedSharedFile {
  PickedSharedFile({
    required this.name,
    required this.path,
    required this.mimeType,
    required this.size,
  });
  String name;
  String path;
  String mimeType;
  int size;
}

@HostApi()
abstract class ExecutionSetupApi {
  @async
  bool exportWorkspaceFile(String path, String name, String mimeType);
  @async
  bool exportAttachment(String path, String name, String mimeType);
  @async
  GallerySaveResult saveImageToGallery(
    String path,
    String name,
    String mimeType,
  );
  @async
  DownloadSaveResult saveFileToDownloads(
    String path,
    String name,
    String mimeType,
  );
  @async
  ExternalOpenResult openFileExternally(
    String path,
    String name,
    String mimeType,
  );
  @async
  SkillDirectoryCopy? importSkillDirectory(SkillDirectoryImport request);
  void cancelSkillImport(String id);
  @async
  List<InstalledApplication> installedApplications();
  void openPermissionSettings(PermissionScreen screen);
  @async
  String? resolveSharedFilePath(String uri);
  @async
  List<PickedSharedFile> pickSharedFiles();
}

@FlutterApi()
abstract class ExecutionFlutterApi {
  void progress(ExecutionProgress progress);
  void capabilityChanged(ExecutionCapabilities capabilities);
  void confirmationDecision(
    String runId,
    String toolCallId,
    ConfirmationDecision decision,
  );
  void stopRequested(String runId, String? reason);
  void continueRequested(String runId, String toolCallId);
  @async
  String? messageRequested(String runId, String text);
  void openConversationRequested(String conversationId);
  void retryConversationRequested(String conversationId);
  void takeoverRequested(String runId);
}
