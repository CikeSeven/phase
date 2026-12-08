import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/features/workspace/process_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/app/xiangyue/phase/bridge/ProcessApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.xiangyue.phase.bridge.process'),
    dartPackageName: 'phase',
  ),
)
class LinuxPlatformInfo {
  LinuxPlatformInfo({
    required this.rootDirectory,
    required this.abi,
    required this.available,
    required this.freeBytes,
    this.ptyAvailable = false,
  });
  String rootDirectory;
  String abi;
  bool available;
  int freeBytes;
  bool ptyAvailable;
}

class LinuxProcessSpec {
  LinuxProcessSpec({
    required this.ownerId,
    required this.processId,
    required this.rootfs,
    required this.executable,
    required this.argv,
    required this.cwd,
    required this.environment,
    required this.timeoutMs,
    required this.outputLimitBytes,
    this.bindMounts = const [],
    this.useRootChroot = false,
    this.enableAndroidBridge = false,
    this.fixOwnerDirectory,
    this.usePty = false,
    this.ptyRows = 24,
    this.ptyColumns = 80,
  });
  String ownerId;
  String processId;
  String rootfs;
  String executable;
  List<String> argv;
  String cwd;
  Map<String, String> environment;

  /// 超时毫秒数；null 表示不设超时（产品决策：命令不设超时，靠用户
  /// 停止与任务收尾终止进程）。宿主只校验为正数，不设上限。
  int? timeoutMs;
  int? outputLimitBytes;

  /// 挂载进 Ubuntu 的手机共享存储及交换目录（与宿主机同路径）。
  List<String> bindMounts;

  /// true 时在已启用 Root 模式的设备上使用原生 `su` + 私有 mount namespace `chroot`。
  bool useRootChroot;

  /// true 时向进程注入本机 `android-sh` 桥接地址与一次性 Token。
  bool enableAndroidBridge;

  /// Root chroot 退出后将属主归还应用 UID 的托管工作区宿主目录（可选）。
  String? fixOwnerDirectory;

  /// true 时为进程分配 POSIX PTY，用于交互式终端会话。
  bool usePty;

  /// PTY 初始行数（1–500）。
  int ptyRows;

  /// PTY 初始列数（1–500）。
  int ptyColumns;
}

enum LinuxEventKind { started, stdout, stderr, exited }

class LinuxProcessEvent {
  LinuxProcessEvent({
    required this.ownerId,
    required this.processId,
    required this.sequence,
    required this.kind,
    this.bytes,
    this.exitCode,
    this.signal,
    this.error,
    this.cancelled = false,
    this.timedOut = false,
    this.outputLimitExceeded = false,
  });
  String ownerId;
  String processId;
  int sequence;
  LinuxEventKind kind;
  Uint8List? bytes;
  int? exitCode;
  int? signal;
  String? error;
  bool cancelled;
  bool timedOut;
  bool outputLimitExceeded;
}

@HostApi()
abstract class LinuxProcessHostApi {
  LinuxPlatformInfo platformInfo();
  @async
  void setModes(List<String> paths, List<int> modes);
  @async
  void beginTask(String ownerId, String label);
  @async
  void endTask(String ownerId);
  @async
  void start(LinuxProcessSpec spec);
  @async
  void writeStdin(String ownerId, String processId, Uint8List bytes);
  @async
  void closeStdin(String ownerId, String processId);
  @async
  void cancel(String ownerId, String processId);
  @async
  void resize(String ownerId, String processId, int rows, int columns);
  @async
  void fixRootfsOwnership();
}

@FlutterApi()
abstract class LinuxProcessFlutterApi {
  @async
  void event(LinuxProcessEvent event);
  void taskStopped(String ownerId);
}
