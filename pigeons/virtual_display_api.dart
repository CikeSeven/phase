import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/features/execution/virtual_display_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/app/xiangyue/phase/bridge/VirtualDisplayApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.xiangyue.phase.bridge.display'),
    dartPackageName: 'phase',
  ),
)
/// 虚拟屏实时预览当前的呈现形态。
enum VirtualDisplayPreviewMode { hidden, workbench, floating, floatingMinimized }

/// 虚拟屏实时预览的跨端状态快照。
class VirtualDisplayPreviewState {
  VirtualDisplayPreviewState({
    this.active = false,
    this.available = false,
    this.agentControlled = false,
    this.floatingSupported = false,
    this.ownerId,
    this.backend,
    this.displayId,
    this.packageName,
    this.appName,
    this.width = 720,
    this.height = 1280,
    this.textureId,
    this.mode = VirtualDisplayPreviewMode.hidden,
    this.errorMessage,
  });

  bool active;
  bool available;
  bool agentControlled;
  bool floatingSupported;
  String? ownerId;
  String? backend;
  int? displayId;
  String? packageName;
  String? appName;
  int width;
  int height;
  int? textureId;
  VirtualDisplayPreviewMode mode;
  String? errorMessage;
}

/// 相月在虚拟屏派发动作时的归一化坐标与提示，供工作台叠加层实时高亮。
class VirtualDisplayActionCue {
  VirtualDisplayActionCue({
    required this.ownerId,
    required this.action,
    this.normX,
    this.normY,
    this.normEndX,
    this.normEndY,
    this.textPreview,
    this.stepNumber = 1,
  });

  String ownerId;
  String action;
  double? normX;
  double? normY;
  double? normEndX;
  double? normEndY;
  String? textPreview;
  int stepNumber;
}

class VirtualDisplayReply {
  VirtualDisplayReply({
    required this.ok,
    this.errorCode,
    this.message,
    this.state,
  });

  bool ok;
  String? errorCode;
  String? message;
  VirtualDisplayPreviewState? state;
}

@HostApi()
abstract class VirtualDisplayHostApi {
  VirtualDisplayPreviewState getState();

  /// 控制工作台纹理预览的可见性；可见时零拷贝直连 GPU Surface，隐藏时立即挂起停帧。
  @async
  VirtualDisplayReply setWorkbenchVisible(bool visible, bool darkTheme);

  /// 将当前虚拟屏无缝切换为系统悬浮虚拟屏窗口。
  @async
  VirtualDisplayReply enterFloating(bool darkTheme);

  /// 关闭系统悬浮虚拟屏窗口，可选切回侧栏工作台继续预览。
  @async
  VirtualDisplayReply exitFloating(bool returnToWorkbench);

  /// 在独立互动虚拟屏中启动或切换应用（若不存在则按当前特权通道新建虚拟屏）。
  @async
  VirtualDisplayReply launchApp(String ownerId, String packageName);

  /// 释放用户手动创建的独立互动虚拟屏。
  @async
  VirtualDisplayReply closeInteractive(String? ownerId);

  /// 注入虚拟屏触控事件：action 取 Android MotionEvent 常量（0=DOWN, 1=UP, 2=MOVE, 3=CANCEL）。
  void injectTouch(int action, double x, double y);

  /// 注入虚拟屏标准按键（back / home / recents / enter / delete）。
  void injectKey(String key);

  /// 同步巧月浅深主题，使悬浮虚拟屏窗口实时切换素绢/墨纸配色。
  void setTheme(bool darkTheme);
}

@FlutterApi()
abstract class VirtualDisplayFlutterApi {
  void onStateChanged(VirtualDisplayPreviewState state);
  void onActionCue(VirtualDisplayActionCue cue);
  void onReturnToWorkbenchRequested();
}
