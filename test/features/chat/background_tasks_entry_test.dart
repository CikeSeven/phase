import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/core/widgets/qiaoyue_primitives.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/generating_send_mode.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/features/chat/active_conversation.dart';
import 'package:phase/features/chat/background_tasks_chip.dart';
import 'package:phase/features/chat/background_tasks_sheet.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_input_bar.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/settings/generating_send_mode_controller.dart';
import 'package:phase/features/settings/generation_speed_display_controller.dart';
import 'package:phase/features/settings/input_text_animation_controller.dart';
import 'package:phase/features/tasks/command_task_controller.dart';
import 'package:phase/features/tasks/task_output_buffer.dart';

class _FixedInputTextAnimation extends InputTextAnimationController {
  @override
  bool build() => true;
}

class _FixedGeneratingSendMode extends GeneratingSendModeController {
  @override
  GeneratingSendMode build() => GeneratingSendMode.tapQueueLongPressSteer;
}

class _FixedGenerationSpeedDisplay extends GenerationSpeedDisplayController {
  @override
  bool build() => true;
}

class _FixedModelSelection extends ModelSelection {
  _FixedModelSelection(this._value);

  final ChatModelSelection _value;

  @override
  Future<ChatModelSelection?> build() async => _value;
}

class _FakeTaskRecorder {
  _FakeTaskRecorder({
    Map<String, CommandTaskOutput>? outputs,
    this.outputError,
    this.stopError,
  }) : outputs = outputs ?? {};

  final Map<String, CommandTaskOutput> outputs;
  Failure? outputError;
  Failure? stopError;
  final List<String> stoppedTaskIds = [];
  final Map<String, int> outputCalls = {};
}

class _FakeCommandTaskController extends CommandTaskController {
  _FakeCommandTaskController(this._initialTasks, {_FakeTaskRecorder? recorder})
    : _recorder = recorder ?? _FakeTaskRecorder();

  final List<CommandTask> _initialTasks;
  final _FakeTaskRecorder _recorder;

  @override
  CommandTaskState build() => CommandTaskState(
    tasks: List.unmodifiable(_initialTasks),
    initialized: true,
  );

  void setTasks(List<CommandTask> next) {
    state = CommandTaskState(
      tasks: List.unmodifiable(next),
      initialized: true,
      outputRevision: state.outputRevision + 1,
    );
  }

  @override
  Future<CommandTask> stop(
    String id, {
    String? conversationId,
    bool modelInitiated = false,
    TaskStopSource? stopSource,
  }) async {
    if (_recorder.stopError != null) throw _recorder.stopError!;
    _recorder.stoppedTaskIds.add(id);
    CommandTask? updated;
    state = CommandTaskState(
      tasks: List.unmodifiable([
        for (final t in state.tasks)
          if (t.id == id)
            updated = t.copyWith(
              status: CommandTaskStatus.cancelled,
              stoppedBy:
                  stopSource ??
                  (modelInitiated ? TaskStopSource.model : TaskStopSource.user),
              finishedAt: DateTime.now(),
            )
          else
            t,
      ]),
      initialized: true,
    );
    return updated ?? state.tasks.first;
  }

  @override
  Future<CommandTaskOutput> output(
    String id, {
    String? conversationId,
    int? stdoutOffset,
    int? stderrOffset,
    int maxBytes = 12 * 1024,
  }) async {
    _recorder.outputCalls[id] = (_recorder.outputCalls[id] ?? 0) + 1;
    if (_recorder.outputError != null) throw _recorder.outputError!;
    final cached = _recorder.outputs[id];
    if (cached != null) return cached;
    final current = state.tasks.firstWhere((t) => t.id == id);
    return CommandTaskOutput(
      current,
      const TaskOutputPage(
        text: '',
        nextOffset: 0,
        oldestOffset: 0,
        totalBytes: 0,
        truncated: false,
      ),
      const TaskOutputPage(
        text: '',
        nextOffset: 0,
        oldestOffset: 0,
        totalBytes: 0,
        truncated: false,
      ),
    );
  }
}

void main() {
  const workspace = WorkspaceSnapshot(
    id: 'ws-1',
    name: 'default',
    rootPath: '/data/ws-1',
    environmentRoot: '/data/ubuntu',
    environmentRevision: 'rev-1',
  );

  CommandTask makeTask({
    required String id,
    String conversationId = 'conv-1',
    String title = '启动开发服务器',
    String command = 'pnpm dev --host 0.0.0.0',
    String cwd = '~/workspace/phase',
    CommandTaskStatus status = CommandTaskStatus.running,
    int? exitCode,
    int? timeoutMs = 1800000,
    String? error,
  }) => CommandTask(
    id: id,
    conversationId: conversationId,
    workspace: workspace,
    title: title,
    command: command,
    cwd: cwd,
    status: status,
    exitCode: exitCode,
    timeoutMs: timeoutMs,
    error: error,
    createdAt: DateTime(2026, 6, 1, 14, 2, 11),
    startedAt: DateTime(2026, 6, 1, 14, 2, 11),
  );

  CommandTaskOutput makeOutput(
    CommandTask task, {
    String stdout = '',
    String stderr = '',
    int? stdoutBytes,
    int? stderrBytes,
  }) {
    final outTotal = stdoutBytes ?? stdout.length;
    final errTotal = stderrBytes ?? stderr.length;
    return CommandTaskOutput(
      task,
      TaskOutputPage(
        text: stdout,
        nextOffset: outTotal,
        oldestOffset: 0,
        totalBytes: outTotal,
        truncated: false,
      ),
      TaskOutputPage(
        text: stderr,
        nextOffset: errTotal,
        oldestOffset: 0,
        totalBytes: errTotal,
        truncated: false,
      ),
    );
  }

  /// 推进确定帧时长，等待底板/行折展动画完成，避免被运行中节点的无限呼吸动画阻塞。
  Future<void> pumpMotion(
    WidgetTester tester, [
    Duration duration = const Duration(milliseconds: 450),
  ]) async {
    await tester.pump();
    await tester.pump(duration);
  }

  Widget buildChipHost(
    _FakeCommandTaskController controller, {
    String? conversationId = 'conv-1',
    bool dark = false,
    bool reduced = false,
    VoidCallback? onBeforeOpen,
  }) => ProviderScope(
    overrides: [commandTaskControllerProvider.overrideWith(() => controller)],
    child: MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child: BackgroundTasksChip(
            conversationId: conversationId,
            onBeforeOpen: onBeforeOpen,
          ),
        ),
      ),
    ),
  );

  testWidgets('无活跃任务、仅终态任务或仅有其他会话任务时入口完全隐藏', (tester) async {
    final controller = _FakeCommandTaskController([
      makeTask(id: 'done-1', status: CommandTaskStatus.succeeded, exitCode: 0),
      makeTask(id: 'fail-1', status: CommandTaskStatus.failed, exitCode: 1),
      makeTask(
        id: 'other-conv',
        conversationId: 'conv-2',
        status: CommandTaskStatus.running,
      ),
    ], recorder: _FakeTaskRecorder());

    await tester.pumpWidget(buildChipHost(controller));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsNothing,
    );
  });

  testWidgets('单任务与多任务统一显示 >_ N 入口并随计数变化更新', (tester) async {
    final task1 = makeTask(id: 't-1', title: '构建原生执行器');
    final task2 = makeTask(id: 't-2', title: '监听测试变更');
    final controller = _FakeCommandTaskController([
      task1,
    ], recorder: _FakeTaskRecorder());

    await tester.pumpWidget(buildChipHost(controller));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsOneWidget,
    );
    expect(find.text('1'), findsOneWidget);

    controller.setTasks([task1, task2]);
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);

    // 全部结束后平滑收起隐藏
    controller.setTasks([
      task1.copyWith(status: CommandTaskStatus.succeeded, exitCode: 0),
      task2.copyWith(status: CommandTaskStatus.succeeded, exitCode: 0),
    ]);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsNothing,
    );
  });

  for (final dark in [false, true]) {
    final mode = dark ? '深色' : '浅色';

    testWidgets('$mode 底板展示列表、原地展开完整长命令与实时输出、支持多行展开并遵循设计令牌', (tester) async {
      const longCmd =
          'cd apps/web && pnpm install --frozen-lockfile && PORT=5173 pnpm dev --host 0.0.0.0 --strictPort 2>&1 | tee -a "\$HOME/.cache/phase/web-dev.log"';
      final t1 = makeTask(
        id: 't-1',
        title: '启动开发服务器',
        command: longCmd,
        cwd: '~/workspace/phase-web',
        timeoutMs: null,
      );
      final t2 = makeTask(
        id: 't-2',
        title: '监听测试变更',
        command: 'flutter test --reporter expanded test/features/chat',
        cwd: '~/Code/projects/phase',
        timeoutMs: 1800000,
      );
      final controller = _FakeCommandTaskController(
        [t1, t2],
        recorder: _FakeTaskRecorder(
          outputs: {
            't-1': makeOutput(
              t1,
              stdout:
                  'VITE v6.2.0 ready in 812 ms\nLocal: http://localhost:5173/',
              stdoutBytes: 2048,
            ),
            't-2': makeOutput(
              t2,
              stdout: '00:41 +128: All tests passed!',
              stderr: 'warn: slow test',
              stdoutBytes: 512,
              stderrBytes: 64,
            ),
          },
        ),
      );

      var beforeOpenCalled = 0;
      await tester.pumpWidget(
        buildChipHost(
          controller,
          dark: dark,
          onBeforeOpen: () => beforeOpenCalled++,
        ),
      );
      await tester.pumpAndSettle();

      // 点按入口弹出底板，先触发 onBeforeOpen，底板打开期间入口底色切为 user
      await tester.tap(
        find.byKey(const ValueKey('chat-background-tasks-chip')),
      );
      await pumpMotion(tester);

      expect(beforeOpenCalled, 1);
      expect(find.byType(AppSheet), findsOneWidget);
      expect(find.text('后台任务'), findsOneWidget);
      expect(find.text('2 个运行中'), findsOneWidget);
      expect(find.text('全部停止'), findsNothing);
      expect(find.byType(QiaoyueDashedDivider), findsOneWidget);

      final qy = tester.element(find.byType(BackgroundTasksSheet)).qy;
      final chipContainer = tester.widget<AnimatedContainer>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('chat-background-tasks-chip')),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      expect((chipContainer.decoration! as BoxDecoration).color, qy.user);

      // 收起态可见单行命令摘要
      expect(
        tester
            .getSize(find.byKey(const ValueKey('background-task-summary-t-1')))
            .height,
        greaterThan(0),
      );

      // 点击第一行原地展开，完整命令不截断，输出与底栏信息完整展示
      await tester.tap(find.byKey(const ValueKey('background-task-row-t-1')));
      await pumpMotion(tester);

      // 展开后行内命令摘要隐藏（裁剪高度归零），避免与下方完整命令重复
      expect(
        tester
            .getSize(
              find
                  .ancestor(
                    of: find.byKey(
                      const ValueKey('background-task-summary-t-1'),
                    ),
                    matching: find.byType(SizeTransition),
                  )
                  .first,
            )
            .height,
        0,
      );
      expect(
        find.byKey(const ValueKey('background-task-terminal-t-1')),
        findsOneWidget,
      );
      final fullCmdText = tester.widget<Text>(
        find.byKey(const ValueKey('background-task-full-cmd-t-1')),
      );
      expect(fullCmdText.textSpan!.toPlainText(), '\$ $longCmd');
      expect(find.textContaining('VITE v6.2.0 ready'), findsOneWidget);
      expect(
        find.text('已输出 2 行 · stdout 2.0 KiB · stderr 0 B'),
        findsOneWidget,
      );
      expect(find.text('启动于 14:02:11 · 不限时'), findsOneWidget);

      // 展开第二行（支持同时展开多行）
      await tester.tap(find.byKey(const ValueKey('background-task-row-t-2')));
      await pumpMotion(tester);

      expect(
        find.byKey(const ValueKey('background-task-terminal-t-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('background-task-terminal-t-2')),
        findsOneWidget,
      );
      expect(find.textContaining('All tests passed!'), findsOneWidget);
      expect(find.textContaining('warn: slow test'), findsOneWidget);
      expect(find.text('启动于 14:02:11 · 超时 30 分'), findsOneWidget);

      // 再次点击第一行收起，第二行仍保持展开
      await tester.tap(find.byKey(const ValueKey('background-task-row-t-1')));
      await pumpMotion(tester);
      expect(
        find.byKey(const ValueKey('background-task-terminal-t-1')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('background-task-terminal-t-2')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('单任务与多任务顶部均不显示全部停止，单行停止按钮逐个停止并延迟收起入口', (tester) async {
    final t1 = makeTask(id: 't-1', title: '单独任务');
    final recorder = _FakeTaskRecorder();
    final controller = _FakeCommandTaskController([t1], recorder: recorder);

    await tester.pumpWidget(buildChipHost(controller));
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);

    expect(find.text('1 个运行中'), findsOneWidget);
    expect(find.text('全部停止'), findsNothing);

    // 停止单个任务：行原位保留变为已停止，且入口在底板关闭前暂缓收起
    await tester.tap(find.byKey(const ValueKey('background-task-stop-t-1')));
    await pumpMotion(tester);

    expect(recorder.stoppedTaskIds, ['t-1']);
    expect(find.text('0 个运行中 · 1 个已结束'), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('background-task-stop-t-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsOneWidget,
    );

    // 关闭底板后，由于已无活跃任务，入口平滑收起消失
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    expect(find.byType(BackgroundTasksSheet), findsNothing);
    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsNothing,
    );

    // 多任务下顶部同样不显示「全部停止」，保留各自单行停止按钮
    final t2 = makeTask(id: 't-2', title: '任务二');
    final t3 = makeTask(id: 't-3', title: '任务三');
    controller.setTasks([t2, t3]);
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);

    expect(find.text('2 个运行中'), findsOneWidget);
    expect(find.text('全部停止'), findsNothing);
    expect(
      find.byKey(const ValueKey('background-task-stop-t-2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('background-task-stop-t-3')),
      findsOneWidget,
    );
  });

  testWidgets('底板打开期间任务完成或失败原位保留并更新计数，关闭重开后移除已结束项', (tester) async {
    final t1 = makeTask(id: 't-1', title: '任务一');
    final t2 = makeTask(id: 't-2', title: '任务二');
    final t3 = makeTask(id: 't-3', title: '任务三');
    final controller = _FakeCommandTaskController([
      t1,
      t2,
      t3,
    ], recorder: _FakeTaskRecorder());

    await tester.pumpWidget(buildChipHost(controller));
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);

    expect(find.text('3 个运行中'), findsOneWidget);

    // t-2 成功完成，t-3 失败结束
    controller.setTasks([
      t1,
      t2.copyWith(status: CommandTaskStatus.succeeded, exitCode: 0),
      t3.copyWith(
        status: CommandTaskStatus.failed,
        exitCode: 2,
        error: '命令退出码 2',
      ),
    ]);
    await pumpMotion(tester);

    expect(find.text('1 个运行中 · 2 个已结束'), findsOneWidget);
    expect(find.text('已完成 · 退出码 0'), findsOneWidget);
    expect(find.text('已失败 · 退出码 2'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('background-task-stop-t-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('background-task-stop-t-2')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('background-task-stop-t-3')),
      findsNothing,
    );

    // 关闭底板再重新打开，仅剩运行中的 t-1
    await tester.tap(find.byTooltip('关闭'));
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);

    expect(find.text('1 个运行中'), findsOneWidget);
    expect(find.text('任务一'), findsOneWidget);
    expect(find.text('任务二'), findsNothing);
    expect(find.text('任务三'), findsNothing);
  });

  testWidgets('异常路径：读取输出失败与停止任务失败清晰展示错误信息', (tester) async {
    final t1 = makeTask(id: 't-1', title: '异常任务');
    final controller = _FakeCommandTaskController(
      [t1],
      recorder: _FakeTaskRecorder(
        outputError: const OperationFailure('日志缓冲暂不可用'),
        stopError: const OperationFailure('进程未能响应停止'),
      ),
    );

    await tester.pumpWidget(buildChipHost(controller));
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('background-task-row-t-1')));
    await pumpMotion(tester);

    expect(find.text('日志缓冲暂不可用'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('background-task-stop-t-1')));
    await pumpMotion(tester);

    expect(find.text('进程未能响应停止'), findsOneWidget);
    // 停止失败后任务仍在运行，停止按钮恢复可用
    expect(
      find.byKey(const ValueKey('background-task-stop-t-1')),
      findsOneWidget,
    );
  });

  testWidgets('切换会话时底板自动关闭', (tester) async {
    final t1 = makeTask(id: 't-1', conversationId: 'conv-1');
    final controller = _FakeCommandTaskController([
      t1,
    ], recorder: _FakeTaskRecorder());
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          commandTaskControllerProvider.overrideWith(() => controller),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              final activeId = ref.watch(
                activeConversationProvider.select((s) => s.conversationId),
              );
              return Scaffold(
                body: Center(
                  child: BackgroundTasksChip(conversationId: activeId),
                ),
              );
            },
          ),
        ),
      ),
    );
    container.read(activeConversationProvider.notifier).open('conv-1');
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);
    expect(find.byType(BackgroundTasksSheet), findsOneWidget);

    // 切换会话后底板自动关闭
    container.read(activeConversationProvider.notifier).open('conv-2');
    await pumpMotion(tester);

    expect(find.byType(BackgroundTasksSheet), findsNothing);
    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsNothing,
    );
  });

  testWidgets('ChatInputBar 中入口位于权限模式左侧，点按先收起 + 面板再弹出底板', (tester) async {
    final t1 = makeTask(id: 't-1', conversationId: 'conv-1');
    final controller = _FakeCommandTaskController([
      t1,
    ], recorder: _FakeTaskRecorder());
    final copiedTexts = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            copiedTexts.add(args['text'] as String);
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final selection = ChatModelSelection(
      profile: ProviderProfile(
        id: 'p-1',
        name: 'DeepSeek',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://api.example.com/v1',
        defaultModel: 'deepseek-chat',
        models: const [ProfileModel(id: 'deepseek-chat')],
        createdAt: DateTime(2026),
      ),
      model: 'deepseek-chat',
      supportsReasoning: true,
      supportsImages: true,
      supportsTools: true,
      effort: ReasoningEffort.medium,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          commandTaskControllerProvider.overrideWith(() => controller),
          conversationWorkingDirectoryProvider.overrideWithValue(
            const AsyncData<String?>(null),
          ),
          conversationPermissionsProvider.overrideWithValue(
            const AsyncData<PermissionSelection>(
              PermissionSelection(mode: PermissionMode.basic),
            ),
          ),
          contextPreviewProvider.overrideWith((_, _) async => null),
          conversationRequestsProvider.overrideWith(
            (_, _) => Stream.value(const []),
          ),
          inputTextAnimationControllerProvider.overrideWith(
            _FixedInputTextAnimation.new,
          ),
          generatingSendModeControllerProvider.overrideWith(
            _FixedGeneratingSendMode.new,
          ),
          generationSpeedDisplayControllerProvider.overrideWith(
            _FixedGenerationSpeedDisplay.new,
          ),
          modelSelectionProvider.overrideWith(
            () => _FixedModelSelection(selection),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => const Align(
                alignment: Alignment.bottomCenter,
                child: ChatInputBar(),
              ),
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatInputBar)),
    );
    container.read(activeConversationProvider.notifier).open('conv-1');
    await pumpMotion(tester);

    final chipFinder = find.byKey(const ValueKey('chat-background-tasks-chip'));
    final modeFinder = find.byKey(const ValueKey('chat-agent-mode'));
    expect(chipFinder, findsOneWidget);
    expect(modeFinder, findsOneWidget);

    // 入口紧邻权限模式按钮左侧
    expect(
      tester.getRect(chipFinder).right,
      lessThanOrEqualTo(tester.getRect(modeFinder).left + 1),
    );

    // 打开 + 面板后再点后台任务入口，应自动关闭 + 面板并弹出底板
    await tester.tap(find.byKey(const ValueKey('chat-attach')));
    await pumpMotion(tester);
    expect(find.byKey(const ValueKey('attach-camera')), findsOneWidget);

    await tester.tap(chipFinder);
    await pumpMotion(tester);

    expect(find.byType(BackgroundTasksSheet), findsOneWidget);
    expect(find.byKey(const ValueKey('attach-camera')), findsNothing);

    // 展开并复制命令验证剪贴板交互
    await tester.tap(find.byKey(const ValueKey('background-task-row-t-1')));
    await pumpMotion(tester);
    await tester.tap(
      find.byKey(const ValueKey('background-task-copy-cmd-t-1')),
    );
    await tester.pump();
    expect(copiedTexts, [t1.command]);
  });

  testWidgets('行展开按 1 秒周期轮询输出，收起或任务结束后停止轮询', (tester) async {
    final t1 = makeTask(id: 't-poll', title: '持续构建');
    final recorder = _FakeTaskRecorder(
      outputs: {'t-poll': makeOutput(t1, stdout: 'line 1\n', stdoutBytes: 7)},
    );
    final controller = _FakeCommandTaskController([t1], recorder: recorder);

    await tester.pumpWidget(buildChipHost(controller));
    await pumpMotion(tester);

    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await pumpMotion(tester);
    expect(recorder.outputCalls['t-poll'], isNull);

    // 展开后立即拉取一次
    await tester.tap(find.byKey(const ValueKey('background-task-row-t-poll')));
    await pumpMotion(tester);
    final callsAfterOpen = recorder.outputCalls['t-poll'] ?? 0;
    expect(callsAfterOpen, greaterThanOrEqualTo(1));

    // 1 秒后触发一次轮询并刷新输出
    recorder.outputs['t-poll'] = makeOutput(
      t1,
      stdout: 'line 1\nline 2\n',
      stdoutBytes: 14,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(recorder.outputCalls['t-poll'], greaterThan(callsAfterOpen));
    expect(find.textContaining('line 2'), findsOneWidget);

    // 任务结束后补拉一次最终输出，随后停止轮询
    recorder.outputs['t-poll'] = makeOutput(
      t1.copyWith(status: CommandTaskStatus.succeeded, exitCode: 0),
      stdout: 'line 1\nline 2\ndone\n',
      stdoutBytes: 19,
    );
    controller.setTasks([
      t1.copyWith(status: CommandTaskStatus.succeeded, exitCode: 0),
    ]);
    await pumpMotion(tester);
    final callsAfterDone = recorder.outputCalls['t-poll']!;
    expect(find.textContaining('done'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(recorder.outputCalls['t-poll'], callsAfterDone);
  });

  testWidgets('大字窄屏下 ChatInputBar 含后台任务入口不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final t1 = makeTask(id: 't-narrow', conversationId: 'conv-1');
    final controller = _FakeCommandTaskController([
      t1,
    ], recorder: _FakeTaskRecorder());
    final selection = ChatModelSelection(
      profile: ProviderProfile(
        id: 'p-1',
        name: 'DeepSeek',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://api.example.com/v1',
        defaultModel: 'deepseek-chat',
        models: const [ProfileModel(id: 'deepseek-chat')],
        createdAt: DateTime(2026),
      ),
      model: 'deepseek-chat',
      supportsReasoning: true,
      supportsImages: true,
      supportsTools: true,
      effort: ReasoningEffort.medium,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          commandTaskControllerProvider.overrideWith(() => controller),
          conversationWorkingDirectoryProvider.overrideWithValue(
            const AsyncData<String?>(null),
          ),
          conversationPermissionsProvider.overrideWithValue(
            const AsyncData<PermissionSelection>(
              PermissionSelection(mode: PermissionMode.basic),
            ),
          ),
          contextPreviewProvider.overrideWith((_, _) async => null),
          conversationRequestsProvider.overrideWith(
            (_, _) => Stream.value(const []),
          ),
          inputTextAnimationControllerProvider.overrideWith(
            _FixedInputTextAnimation.new,
          ),
          generatingSendModeControllerProvider.overrideWith(
            _FixedGeneratingSendMode.new,
          ),
          generationSpeedDisplayControllerProvider.overrideWith(
            _FixedGenerationSpeedDisplay.new,
          ),
          modelSelectionProvider.overrideWith(
            () => _FixedModelSelection(selection),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatInputBar(),
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatInputBar)),
    );
    container.read(activeConversationProvider.notifier).open('conv-1');
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('chat-agent-mode')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果时入口与底板展开立即完成无异常', (tester) async {
    final t1 = makeTask(id: 't-1', title: '静态任务');
    final controller = _FakeCommandTaskController([
      t1,
    ], recorder: _FakeTaskRecorder());

    await tester.pumpWidget(buildChipHost(controller, reduced: true));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('chat-background-tasks-chip')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('chat-background-tasks-chip')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(BackgroundTasksSheet), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('background-task-row-t-1')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('background-task-terminal-t-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
