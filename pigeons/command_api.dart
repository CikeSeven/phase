import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/features/commands/command_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/app/xiangyue/phase/bridge/CommandApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.xiangyue.phase.bridge.commands'),
    dartPackageName: 'phase',
  ),
)
class CommandChannelStatus {
  CommandChannelStatus({
    required this.channel,
    required this.state,
    required this.message,
    this.uid,
    this.revision,
  });
  String channel;
  String state;
  String message;
  int? uid;
  String? revision;
}

class ShellExecutionRequest {
  ShellExecutionRequest({
    required this.id,
    required this.channel,
    required this.command,
    this.cwd,
    this.timeoutMs = 60000,
    this.environment = const {},
  });
  String id;

  /// 'root' | 'shizuku' | 'app'
  String channel;
  String command;
  String? cwd;
  int timeoutMs;
  Map<String, String> environment;
}

class ShellExecutionResult {
  ShellExecutionResult({
    required this.status,
    this.exitCode,
    this.stdout = '',
    this.stderr = '',
    this.truncated = false,
    this.errorCode,
    this.errorMessage,
  });

  /// 'exited' | 'cancelled' | 'timedOut' | 'error'
  String status;
  int? exitCode;
  String stdout;
  String stderr;
  bool truncated;
  String? errorCode;
  String? errorMessage;
}

@HostApi()
abstract class CommandChannelHostApi {
  @async
  List<CommandChannelStatus> status();
  @async
  void authorize(String channel);
  @async
  void initialize(String channel);
  void openSettings(String channel);
  @async
  void setEnabled(List<String> channels);
  @async
  bool authorizeRoot();
  @async
  ShellExecutionResult executeShell(ShellExecutionRequest request);
  void cancelShell(String id);
}

@FlutterApi()
abstract class CommandChannelFlutterApi {
  void statusChanged();
}
