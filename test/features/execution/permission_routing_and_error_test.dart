import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/command_channel.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/context/context_configuration.dart';
import 'package:phase/features/chat/runtime/chat_tool_runtime.dart';
import 'package:phase/features/commands/command_api.g.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/commands/command_channels_controller.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_settings_page.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';
import 'package:phase/features/execution/platform_tools.dart';
import 'package:phase/features/execution/shizuku_display_tool.dart';
import 'package:phase/features/execution/visual_tools.dart';
import 'package:phase/features/settings/settings_home_list.dart';
import 'package:phase/features/tools/application_tool_display.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_call_display.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_result_projection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_channel_driver.dart';
import '../../support/test_database.dart';

class _StubExecutionHost extends ExecutionHostApi {
  HostReply nextStartReply = HostReply();
  final ended = <String>[];

  @override
  Future<HostReply> startRun(ExecutionSession session) async => nextStartReply;

  @override
  Future<void> endRun(String runId) async {
    ended.add(runId);
  }
}

class _StubCommandDriver implements CommandChannelDriver {
  _StubCommandDriver({this.statuses = const []});

  final _changes = StreamController<void>.broadcast(sync: true);
  List<CommandChannelStatus> statuses;
  final enabledCalls = <List<String>>[];

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<List<CommandChannelStatus>> status() async => statuses;

  @override
  Future<void> authorize(String channel) async {}

  @override
  Future<void> initialize(String channel) async {}

  @override
  Future<void> openSettings(String channel) async {}

  @override
  Future<void> setEnabled(List<String> channels) async {
    enabledCalls.add(List<String>.from(channels));
  }

  @override
  Future<void> authorizeRoot() async {}

  @override
  Future<ShellExecutionResult> executeShell(
    ShellExecutionRequest request,
  ) async => ShellExecutionResult(
    status: 'exited',
    exitCode: 0,
    stdout: '',
    stderr: '',
    truncated: false,
  );

  @override
  Future<void> cancelShell(String id) async {}

  @override
  void statusChanged() {
    _changes.add(null);
  }

  @override
  Future<void> dispose() => _changes.close();
}

class _StubSetupApi extends ExecutionSetupApi {
  @override
  Future<void> openPermissionSettings(PermissionScreen screen) async {}
}

class _NoopToolStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  String artifactsDirectory(String conversationId) => '';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

void main() {
  group('权限错误码与精准文案', () {
    test('PigeonChannelDriver 透传原生 HostReply.message，默认文案不误报通知权限', () async {
      final host = _StubExecutionHost()
        ..nextStartReply = HostReply(
          error: ChannelError.permissionRequired,
          message: '设备已锁定，请解锁后重试',
        );
      final driver = PigeonChannelDriver(host: host);
      addTearDown(driver.dispose);

      await expectLater(
        driver.startRun('run-1'),
        throwsA(
          isA<ExecutionFailure>()
              .having(
                (e) => e.code,
                'code',
                ExecutionFailureCode.permissionRequired,
              )
              .having((e) => e.userMessage, 'userMessage', '设备已锁定，请解锁后重试'),
        ),
      );

      host.nextStartReply = HostReply(error: ChannelError.permissionRequired);
      await expectLater(
        driver.startRun('run-2'),
        throwsA(
          isA<ExecutionFailure>()
              .having(
                (e) => e.userMessage,
                'userMessage',
                isNot(contains('任务通知')),
              )
              .having((e) => e.userMessage, 'userMessage', contains('Root')),
        ),
      );
    });

    test('主屏新增原因码与视觉原因码均正确翻译', () {
      final outcome = platformOutcome(
        ExecutionResult(
          toolCallId: 'call-1',
          status: ExecutionStatus.failed,
          result: {'reason': 'uiAutomationUnavailable'},
          artifacts: [],
          error: ChannelError.executionFailed,
        ),
      );
      expect(outcome.ok, isFalse);
      expect(outcome.content, contains('系统界面观察服务'));
      expect(visualReason('uiAutomationUnavailable'), contains('系统界面观察服务'));
      expect(visualReason('uiAutomationOccupied'), contains('已被其他自动化应用占用'));
      expect(visualReason('deviceUnavailable'), contains('特权执行服务暂不可用'));
      expect(visualReason('launchDenied'), contains('拒绝启动'));

      final occupied = platformOutcome(
        ExecutionResult(
          toolCallId: 'call-occupied',
          status: ExecutionStatus.failed,
          result: {'reason': 'uiAutomationOccupied'},
          artifacts: [],
          error: ChannelError.executionFailed,
        ),
      );
      expect(occupied.ok, isFalse);
      expect(occupied.content, contains('已被其他自动化应用占用'));
    });

    test('capture_screen 空结果失败时根据 ChannelError 回填明确原因，不展示应用名称不可用', () async {
      final storage = _NoopToolStorage();
      final context = ToolContext(
        conversationId: 'conv-1',
        runId: 'run-1',
        toolCallId: 'call-timeout',
        storage: storage,
        attachments: const [],
      );
      final cancellation = RunCancellation();
      addTearDown(cancellation.cancel);

      final outcome = await visualResultOutcome(
        ExecutionResult(
          toolCallId: 'call-timeout',
          status: ExecutionStatus.failed,
          result: const {},
          artifacts: const [],
          error: ChannelError.timeout,
        ),
        context,
        cancellation,
        captureRequired: true,
      );
      expect(outcome.ok, isFalse);
      final decoded = jsonDecode(outcome.content) as Map<String, dynamic>;
      expect(decoded['reason'], contains('超时'));

      final failedCaptureWithoutPkg = ToolCallRecord(
        id: 'call-timeout',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'capture_screen',
        arguments: const {},
        channel: ExecutionChannel.shizuku,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.failed,
        result: outcome.content,
        createdAt: DateTime(2026),
      );
      expect(ToolCallDisplay.detail(failedCaptureWithoutPkg), '当前应用');

      final failedCaptureWithPkg = ToolCallRecord(
        id: 'call-fg',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'capture_screen',
        arguments: const {},
        channel: ExecutionChannel.shizuku,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.failed,
        result: jsonEncode({
          'foregroundPackageName': 'tv.danmaku.bili',
          'reason': '未能取得窗口截图，请重新观察',
        }),
        createdAt: DateTime(2026),
      );
      expect(
        ApplicationToolDisplay(failedCaptureWithPkg).packageName,
        'tv.danmaku.bili',
      );
    });

    for (final dark in [false, true]) {
      testWidgets('open_app 失败卡片展开后显示具体错误横幅 (dark=$dark)', (tester) async {
        final failedOpen = ToolCallRecord(
          id: 'call-open-fail',
          runId: 'run-1',
          assistantMessageId: 'msg-1',
          toolName: 'open_app',
          arguments: const {'packageName': 'tv.danmaku.bili'},
          channel: ExecutionChannel.shizuku,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.failed,
          result: jsonEncode({
            'packageName': 'tv.danmaku.bili',
            'reason': '等待应用进入前台超时，请重试',
          }),
          createdAt: DateTime(2026),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: Scaffold(
              body: ToolCard(record: failedOpen, appName: '哔哩哔哩'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('tool-toggle-call-open-fail')),
        );
        await tester.pumpAndSettle();
        expect(find.text('哔哩哔哩'), findsWidgets);
        expect(find.text('等待应用进入前台超时，请重试'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('主屏与虚拟屏共存、路由与投影', () {
    test('channelFor 按 Root > Shizuku > 无障碍 映射主屏应用工具通道', () async {
      final fixture = createTestDatabase();
      addTearDown(() async {
        await fixture.database.close();
        if (fixture.directory.existsSync()) {
          fixture.directory.deleteSync(recursive: true);
        }
      });
      final channelDriver = FakeChannelDriver();
      addTearDown(channelDriver.dispose);
      final registry = ToolRegistry([
        ApplicationTool(ExecutionAction.listApps, () => channelDriver),
        ApplicationTool(ExecutionAction.openApp, () => channelDriver),
        VisualTool(ExecutionAction.captureScreen, () => channelDriver),
        ShizukuDisplayTool(
          CommandChannelSnapshot.rootDevice,
          () => channelDriver,
        ),
      ]);
      final executor = ToolExecutor(
        registry: registry,
        toolCalls: ToolCallRepository(fixture.database),
      );

      ChatToolRuntime runtimeWith(List<CommandChannelSnapshot> channels) {
        final config = RunConfiguration(
          mode: PermissionMode.basic,
          contextWindow: 32000,
          memoryScope: MemoryScope.disabled,
          systemPrompt: '',
          connection: const RunConnection(
            profileId: 'p',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.test',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(profileId: 'p', modelId: 'm'),
          commandChannels: channels,
          enabledTools: const {
            'list_apps',
            'open_app',
            'capture_screen',
            'root_display',
          },
        );
        final run = AgentRun(
          id: 'run-1',
          conversationId: 'conv-1',
          inputMessageId: 'msg-1',
          configuration: config,
          createdAt: DateTime(2026),
        );
        return ChatToolRuntime(
          run: run,
          registry: registry,
          executor: executor,
        );
      }

      final rootRuntime = runtimeWith(const [
        CommandChannelSnapshot.rootDevice,
      ]);
      expect(rootRuntime.channelFor('open_app', {}), ExecutionChannel.root);
      expect(
        rootRuntime.channelFor('capture_screen', {}),
        ExecutionChannel.root,
      );
      expect(rootRuntime.channelFor('list_apps', {}), ExecutionChannel.app);
      expect(rootRuntime.channelFor('root_display', {}), ExecutionChannel.root);

      final shizukuRuntime = runtimeWith(const [
        CommandChannelSnapshot(
          channel: ExecutionChannel.shizuku,
          uid: 2000,
          revision: 'virtual-display-1',
        ),
      ]);
      expect(
        shizukuRuntime.channelFor('open_app', {}),
        ExecutionChannel.shizuku,
      );

      final fallbackRuntime = runtimeWith(const [
        CommandChannelSnapshot.appShell,
      ]);
      expect(
        fallbackRuntime.channelFor('open_app', {}),
        ExecutionChannel.accessibility,
      );
    });

    test('Root/Shizuku 主屏控件树结果保留 64 KiB 投影上限不被截断', () {
      final largePayload = jsonEncode({
        'snapshot': {
          'nodes': [
            for (var i = 0; i < 120; i++)
              {'id': 'n$i', 'text': '主屏控件内容样例_$i' * 8},
          ],
        },
      });
      expect(utf8.encode(largePayload).length, greaterThan(16 * 1024));
      expect(utf8.encode(largePayload).length, lessThan(64 * 1024));

      final record = ToolCallRecord(
        id: 'call-root-ui',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'inspect_ui',
        arguments: const {'packageName': 'com.example.app'},
        channel: ExecutionChannel.root,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.succeeded,
        result: largePayload,
        createdAt: DateTime(2026),
      );
      expect(toolResultText(record), largePayload);
    });

    test('运行时环境提示词清晰体现主屏自动路由与虚拟屏共存', () {
      final config = RunConfiguration(
        mode: PermissionMode.basic,
        contextWindow: 32000,
        memoryScope: MemoryScope.disabled,
        systemPrompt: '',
        connection: const RunConnection(
          profileId: 'p',
          protocol: 'openaiCompletions',
          baseUrl: 'https://example.test',
          requiresKey: false,
        ),
        modelSelection: const ModelSelection(profileId: 'p', modelId: 'm'),
        commandChannels: const [CommandChannelSnapshot.rootDevice],
        enabledTools: const {
          'list_apps',
          'open_app',
          'inspect_ui',
          'root_display',
        },
      );
      final envPart = contextRuntimeParts(config)
          .firstWhere((part) => part.section == 'environment');
      expect(envPart.text, contains('Root > Shizuku > 无障碍'));
      expect(envPart.text, contains('root_display'));
      expect(envPart.text, contains('共存'));
    });
  });

  group('设置页与执行与权限页权限状态（浅色与深色）', () {
    for (final dark in [false, true]) {
      testWidgets('开启 Root 且未开无障碍/通知时，不显示待授权和无障碍警告横幅 (dark=$dark)', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = SettingsStorage(prefs);
        await settings.writeCommandChannels(
          const CommandChannelSettings(root: true, shizuku: false),
        );
        final channelDriver = FakeChannelDriver()
          ..accessibilityConnected = false
          ..notificationsAllowed = false
          ..rootAvailable = true;
        final commandDriver = _StubCommandDriver(
          statuses: [
            CommandChannelStatus(
              channel: 'shizuku',
              state: 'notRunning',
              message: 'Shizuku 未运行',
            ),
          ],
        );
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((_) => prefs),
            settingsStorageProvider.overrideWith((_) => settings),
            channelDriverProvider.overrideWith((_) => channelDriver),
            commandChannelDriverProvider.overrideWith((_) => commandDriver),
            executionSetupApiProvider.overrideWith((_) => _StubSetupApi()),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await channelDriver.dispose();
          await commandDriver.dispose();
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: const Scaffold(body: SettingsHomeList()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('待授权'), findsNothing);
        expect(find.text('未授权'), findsNothing);
        expect(find.text('Root'), findsOneWidget);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: const ExecutionSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('无障碍服务未授权'), findsNothing);
        expect(find.text('尚未开启应用操作权限'), findsNothing);
        expect(find.text('可选'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Shizuku 已启用且未开无障碍时，首页展示 Shizuku、设置页无警告横幅', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsStorage(prefs);
      await settings.writeCommandChannels(
        const CommandChannelSettings(root: false, shizuku: true),
      );
      final channelDriver = FakeChannelDriver()
        ..accessibilityConnected = false
        ..notificationsAllowed = false
        ..shizukuAvailable = true;
      final commandDriver = _StubCommandDriver(
        statuses: [
          CommandChannelStatus(
            channel: 'shizuku',
            state: 'ready',
            message: '已授权',
            uid: 2000,
            revision: 'virtual-display-1',
          ),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => prefs),
          settingsStorageProvider.overrideWith((_) => settings),
          channelDriverProvider.overrideWith((_) => channelDriver),
          commandChannelDriverProvider.overrideWith((_) => commandDriver),
          executionSetupApiProvider.overrideWith((_) => _StubSetupApi()),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await channelDriver.dispose();
        await commandDriver.dispose();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(body: SettingsHomeList()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('待授权'), findsNothing);
      expect(find.text('Shizuku'), findsOneWidget);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const ExecutionSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('尚未开启应用操作权限'), findsNothing);
      expect(find.text('已启用'), findsOneWidget);
      expect(find.text('可选'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Root/Shizuku/无障碍均未开启且 Shizuku 仅授权未启用时，给出明确开启提示与横幅', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsStorage(prefs);
      final channelDriver = FakeChannelDriver()
        ..accessibilityConnected = false
        ..notificationsAllowed = false
        ..rootAvailable = false
        ..shizukuAvailable = false;
      final commandDriver = _StubCommandDriver(
        statuses: [
          CommandChannelStatus(
            channel: 'shizuku',
            state: 'ready',
            message: '已授权',
            uid: 2000,
            revision: 'virtual-display-1',
          ),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => prefs),
          settingsStorageProvider.overrideWith((_) => settings),
          channelDriverProvider.overrideWith((_) => channelDriver),
          commandChannelDriverProvider.overrideWith((_) => commandDriver),
          executionSetupApiProvider.overrideWith((_) => _StubSetupApi()),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await channelDriver.dispose();
        await commandDriver.dispose();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const ExecutionSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        container.read(commandChannelsControllerProvider).hasError,
        isFalse,
        reason: '${container.read(commandChannelsControllerProvider)}',
      );
      expect(find.text('尚未开启应用操作权限'), findsOneWidget);
      expect(find.text('未启用'), findsOneWidget);
      expect(find.text('Shizuku 已授权，点击开启通道后生效'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
