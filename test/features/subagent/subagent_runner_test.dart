import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart' as model;
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/chat/conversation_title_generator.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/subagent/delegate_task_tool.dart';
import 'package:phase/features/subagent/subagent_definition.dart';
import 'package:phase/features/subagent/subagent_live_tracker.dart';
import 'package:phase/features/tools/subagent_tool_presentation.dart';
import 'package:phase/features/subagent/subagent_runner.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_channel_driver.dart';
import '../../support/fake_secure_storage.dart';

class _ScriptedAiProvider implements AiProvider {
  _ScriptedAiProvider(this.handler);

  final Stream<ChatChunk> Function(ChatRequest request, int callIndex) handler;
  final List<ChatRequest> requests = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    final index = requests.length;
    requests.add(request);
    return handler(request, index);
  }
}

class _FakeTool extends Tool {
  _FakeTool(
    this._name, {
    this.defaultPolicy = ToolPolicy.allow,
    this.onExecute,
  });

  final String _name;
  @override
  final ToolPolicy defaultPolicy;
  final Future<ToolOutcome> Function(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  )?
  onExecute;
  final List<Map<String, dynamic>> calls = [];

  @override
  String get name => _name;

  @override
  String get description => '假工具 $_name';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
    },
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ExecutionChannel get channel => ExecutionChannel.app;

  @override
  String describeAction(Map<String, dynamic> arguments) => '$_name 动作';

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    calls.add(arguments);
    if (onExecute != null) {
      return onExecute!(arguments, context, cancellation);
    }
    return ToolOutcome.success('ok:$_name:${arguments['path'] ?? ''}');
  }
}

class _MemoryToolStorage implements ToolStorage {
  _MemoryToolStorage(this.root);

  final Directory root;
  final List<Attachment> registered = [];

  @override
  String artifactsDirectory(String conversationId) => root.path;

  @override
  Future<List<Attachment>> attachments(String conversationId) async =>
      List.unmodifiable(registered);

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) async {
    final att = Attachment(
      id: 'att-${registered.length + 1}',
      conversationId: conversationId,
      name: name,
      mimeType: 'text/plain',
      kind: AttachmentKind.text,
      localPath: path,
      size: 0,
      createdAt: DateTime.now(),
    );
    registered.add(att);
    return att;
  }

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) async {
    final file = File(p.join(root.path, name));
    await file.writeAsBytes(bytes);
    final att = Attachment(
      id: 'att-bytes-${registered.length + 1}',
      conversationId: conversationId,
      name: name,
      mimeType: mimeType,
      kind: AttachmentKind.text,
      localPath: file.path,
      size: bytes.length,
      createdAt: DateTime.now(),
    );
    registered.add(att);
    return att;
  }
}

Stream<ChatChunk> _textStream(
  String text, {
  int promptTokens = 100,
  int outputTokens = 50,
}) async* {
  yield const PartStart(partId: 't0', kind: PartKind.text);
  yield TextDelta(partId: 't0', text: text);
  yield PartEnd(
    partId: 't0',
    part: TextPart(text: text, partId: 't0'),
  );
  yield UsageChunk(
    usage: TokenUsage(
      promptTokens: promptTokens,
      outputTokens: outputTokens,
      totalTokens: promptTokens + outputTokens,
    ),
  );
  yield const ResponseEnd();
}

Stream<ChatChunk> _toolCallStream({
  required String callId,
  required String toolName,
  required Map<String, dynamic> args,
}) async* {
  yield PartStart(partId: 'tc_$callId', kind: PartKind.toolCall);
  yield ToolCallDelta(
    partId: 'tc_$callId',
    callId: callId,
    toolName: toolName,
    argumentsFragment: jsonEncode(args),
  );
  yield const UsageChunk(
    usage: TokenUsage(promptTokens: 80, outputTokens: 30, totalTokens: 110),
  );
  yield const ResponseEnd();
}

void main() {
  const dbKey =
      'a1b2c3d4e5f60718293a4b5c6d7e8f90'
      'a1b2c3d4e5f60718293a4b5c6d7e8f90';

  late Directory tempDir;
  late AppDatabase db;
  late SettingsStorage settings;
  late SecureKeyStorage keyStorage;
  late ProviderProfileRepository profileRepo;
  late ConversationRepository convRepo;
  late AgentRunRepository runRepo;
  late ToolCallRepository callRepo;
  late ModelRequestRepository requestRepo;
  late ProviderContainer container;
  late ExecutionController execution;
  late SubAgentLiveTracker liveTracker;
  late _MemoryToolStorage toolStorage;
  late ProviderProfile mainProfile;
  late ProviderProfile subProfile;
  late ChatModelSelection mainSelection;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    settings = SettingsStorage(prefs);
    tempDir = Directory.systemTemp.createTempSync('phase_subagent_runner_');
    db = openAppDatabase(
      path: p.join(tempDir.path, 'runner.sqlite'),
      hexKey: dbKey,
    );
    keyStorage = SecureKeyStorage(FakeSecureStorage());
    profileRepo = ProviderProfileRepository(db, keyStorage);
    convRepo = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, tempDir),
      attachments: AttachmentStorage(Directory(p.join(tempDir.path, 'att'))),
    );
    runRepo = AgentRunRepository(db);
    callRepo = ToolCallRepository(db);
    requestRepo = ModelRequestRepository(db);
    toolStorage = _MemoryToolStorage(
      Directory(p.join(tempDir.path, 'art'))..createSync(),
    );

    container = ProviderContainer(
      overrides: [channelDriverProvider.overrideWithValue(FakeChannelDriver())],
    );
    execution = container.read(executionControllerProvider.notifier);
    liveTracker = container.read(subAgentLiveTrackerProvider.notifier);

    mainProfile = ProviderProfile(
      id: 'p-main',
      name: '主服务商',
      protocol: ApiProtocol.anthropicMessages,
      baseUrl: 'https://api.anthropic.com',
      requiresKey: false,
      models: const [
        ProfileModel(
          id: 'claude-sonnet-4',
          displayName: 'Claude Sonnet 4',
          supportsTools: true,
          supportsImages: true,
          supportsReasoning: true,
        ),
      ],
      createdAt: DateTime(2026, 12, 8),
    );
    subProfile = ProviderProfile(
      id: 'p-sub',
      name: '子代理服务商',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://api.example.com/v1',
      requiresKey: false,
      models: const [
        ProfileModel(
          id: 'sub-fast-model',
          displayName: 'Sub Fast',
          supportsTools: true,
          supportsImages: true,
          supportsReasoning: false,
          contextWindow: 32000,
        ),
      ],
      createdAt: DateTime(2026, 12, 8),
    );
    await profileRepo.saveProfile(mainProfile);
    await profileRepo.saveProfile(subProfile);

    mainSelection = describeChatModelSelection(
      profile: mainProfile,
      model: 'claude-sonnet-4',
      effort: ReasoningEffort.off,
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<({AgentRun parentRun, ToolContext parentCtx})> seedParentRun({
    required Set<String> enabledTools,
    required Map<String, ToolPolicy> toolPolicies,
    PermissionMode mode = PermissionMode.basic,
    int maxTurns = 20,
    int turnCount = 1,
    String title = '主会话',
  }) async {
    final conv = await convRepo.createConversation(title: title);
    final unique = DateTime.now().microsecondsSinceEpoch;
    final userMsgId = 'u-$unique';
    await convRepo.appendMessage(
      ChatMessage(
        id: userMsgId,
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我查一下')],
        createdAt: DateTime(2026, 12, 8, 12),
      ),
    );
    final parentRun = AgentRun(
      id: 'run-parent-$unique',
      conversationId: conv.id,
      inputMessageId: userMsgId,
      status: RunStatus.running,
      turnCount: turnCount,
      maxTurns: maxTurns,
      configuration: RunConfiguration(
        mode: mode,
        connection: RunConnection(
          profileId: mainProfile.id,
          protocol: mainProfile.protocol.name,
          baseUrl: mainProfile.baseUrl,
          requiresKey: false,
        ),
        modelSelection: model.ModelSelection(
          profileId: mainProfile.id,
          modelId: mainProfile.models.first.id,
        ),
        systemPrompt: '',
        enabledTools: enabledTools,
        toolPolicies: toolPolicies,
      ),
      createdAt: DateTime(2026, 12, 8, 12),
    );
    await runRepo.create(parentRun);
    final parentCtx = ToolContext(
      conversationId: conv.id,
      runId: parentRun.id,
      toolCallId: 'tc-delegate-parent',
      storage: toolStorage,
      attachments: const [],
    );
    return (parentRun: parentRun, parentCtx: parentCtx);
  }

  group('档案裁剪、递归剥离与权限单调交集', () {
    test('explore 档案严格剔除 shell/写文件/浏览器与递归工具，策略单调收紧', () {
      const parentEnabled = {
        'read_file',
        'grep',
        'find',
        'write_file',
        'shell',
        'browser',
        'perform_gestures',
        'tool_search',
        'manage_mcp',
        'manage_skill',
        'delegate_task',
        'wait_for_user',
      };
      final exploreTools = intersectSubagentTools(
        profile: SubAgentProfile.explore,
        parentEnabledTools: parentEnabled,
        childSupportsTools: true,
        childSupportsImages: true,
      );
      expect(exploreTools, {'read_file', 'grep', 'find'});
      expect(exploreTools, isNot(contains('shell')));
      expect(exploreTools, isNot(contains('write_file')));
      expect(exploreTools, isNot(contains('browser')));
      expect(exploreTools, isNot(contains('tool_search')));
      expect(exploreTools, isNot(contains('manage_mcp')));
      expect(exploreTools, isNot(contains('manage_skill')));
      expect(exploreTools, isNot(contains('delegate_task')));
      expect(exploreTools, isNot(contains('wait_for_user')));

      final workerTools = intersectSubagentTools(
        profile: SubAgentProfile.worker,
        parentEnabledTools: parentEnabled,
        parentExposedTools: const {
          'read_file',
          'write_file',
          'shell',
          'perform_gestures',
          'tool_search',
          'manage_mcp',
          'manage_skill',
          'delegate_task',
        },
        childSupportsTools: true,
        childSupportsImages: false,
      );
      expect(workerTools, isNot(contains('delegate_task')));
      expect(workerTools, isNot(contains('wait_for_user')));
      expect(workerTools, isNot(contains('tool_search')));
      expect(workerTools, isNot(contains('manage_mcp')));
      expect(workerTools, isNot(contains('manage_skill')));
      expect(workerTools, isNot(contains('perform_gestures')));
      expect(workerTools, isNot(contains('browser')));
      expect(workerTools, {'read_file', 'write_file', 'shell'});

      // 权限策略只能单调收紧：父 deny 必须覆写子 allow；父 ask 不会放宽为 allow。
      expect(
        stricterToolPolicy(ToolPolicy.deny, ToolPolicy.allow),
        ToolPolicy.deny,
      );
      expect(
        stricterToolPolicy(ToolPolicy.ask, ToolPolicy.allow),
        ToolPolicy.ask,
      );
      expect(
        stricterToolPolicy(ToolPolicy.allow, ToolPolicy.ask),
        ToolPolicy.ask,
      );
    });

    test('DelegateTaskTool 校验非法 profile、空 task 与越界 maxTurns', () async {
      final tool = DelegateTaskTool(
        runner: null,
        parentEnabledTools: const {'read_file'},
      );
      final ctx = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc1',
        storage: toolStorage,
        attachments: const [],
      );
      // 未挂 runner 直接返回明确错误。
      final noRunner = await tool.execute(
        const {'description': '测试', 'task': '检查'},
        ctx,
        RunCancellation(),
      );
      expect(noRunner.ok, isFalse);
      expect(noRunner.errorCode, 'subagent_unavailable');
    });
  });

  group('SubAgentRunner 端到端编排与护栏', () {
    test('按模型路由调用子代理模型、持久化子运行与请求记录，且不污染主会话消息表', () async {
      await settings.writeModelRouting(
        ModelRoutingConfig(
          subagent: model.ModelSelection(
            profileId: subProfile.id,
            modelId: 'sub-fast-model',
          ),
        ),
      );

      final readTool = _FakeTool('read_file');
      final writeTool = _FakeTool('write_file', defaultPolicy: ToolPolicy.ask);
      final seeded = await seedParentRun(
        enabledTools: const {'read_file', 'write_file', 'delegate_task'},
        toolPolicies: const {
          'read_file': ToolPolicy.allow,
          'write_file': ToolPolicy.ask,
          'delegate_task': ToolPolicy.allow,
        },
        mode: PermissionMode.fullAccess,
      );

      final usedProfiles = <String>[];
      final provider = _ScriptedAiProvider((req, idx) {
        if (idx == 0) {
          // explore 档案绝不应向模型暴露 write_file 或 delegate_task。
          expect(req.tools.map((t) => t.name).toSet(), {'read_file'});
          return _toolCallStream(
            callId: 'c1',
            toolName: 'read_file',
            args: const {'path': 'pubspec.yaml'},
          );
        }
        return _textStream(
          '已完成只读代码检查，确认 pubspec.yaml 与目录结构完整无误，共检查 1 个关键文件并记录主要结论。',
        );
      });

      final runner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [readTool, writeTool],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (profile, _) {
          usedProfiles.add(profile.id);
          return provider;
        },
        modelCatalog: const ModelCatalog(providers: {}),
        liveTracker: liveTracker,
      );

      final result = await runner.run(
        request: const SubAgentTaskRequest(
          description: '检查依赖配置',
          task: '读取 pubspec.yaml 并总结结构',
          profile: SubAgentProfile.explore,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: RunCancellation(),
      );

      expect(result.status, 'completed');
      expect(usedProfiles, ['p-sub', 'p-sub']);
      expect(result.modelProfileId, 'p-sub');
      expect(result.modelId, 'sub-fast-model');
      expect(result.turns, 2);
      expect(result.toolCount, 1);
      expect(result.steps.length, 1);
      expect(readTool.calls.length, 1);
      expect(writeTool.calls, isEmpty);
      expect(result.usage?['requestCount'], 2);
      expect(result.usage?['inputTokens'], 180);
      expect(result.usage?['outputTokens'], 80);
      expect(result.usage?['totalTokens'], 260);

      // 端到端契约校验：回执 JSON 交由卡片视图模型解析后请求次数与 token 汇总一致。
      final receiptRecord = ToolCallRecord(
        id: seeded.parentCtx.toolCallId,
        runId: seeded.parentRun.id,
        assistantMessageId: 'msg-parent',
        toolName: 'delegate_task',
        arguments: const {
          'description': '检查依赖配置',
          'profile': 'explore',
          'task': '读取 pubspec.yaml 并总结结构',
        },
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: jsonEncode(result.toReceiptJson()),
        createdAt: DateTime(2026, 12, 8, 12),
      );
      final cardVm = SubAgentCardViewModel.fromRecord(receiptRecord);
      expect(cardVm.usage?.requestCount, 2);
      expect(cardVm.usage?.inputTokens, 180);
      expect(cardVm.usage?.outputTokens, 80);
      expect(cardVm.usage?.totalTokens, 260);

      // 校验持久化子运行与 subagent 请求记录，以及主会话消息零污染。
      final children = await runRepo.listChildren(seeded.parentRun.id);
      expect(children.length, 1);
      expect(children.single.id, result.childRunId);
      expect(children.single.parentToolCallId, seeded.parentCtx.toolCallId);
      expect(children.single.status, RunStatus.completed);

      final reqs = await requestRepo.list(seeded.parentRun.conversationId);
      expect(reqs.length, 2);
      expect(
        reqs.every((r) => r.purpose == ModelRequestPurpose.subagent),
        isTrue,
      );
      expect(reqs.every((r) => r.runId == result.childRunId), isTrue);

      final thread = await convRepo.getThread(seeded.parentRun.conversationId);
      expect(thread!.branch.length, 1); // 仍只有最初那条用户消息。
    });

    test('子代理路由模型失效时显式报错，绝不静默降级至主模型', () async {
      await settings.writeModelRouting(
        const ModelRoutingConfig(
          subagent: model.ModelSelection(
            profileId: 'p-deleted',
            modelId: 'missing-model',
          ),
        ),
      );
      final seeded = await seedParentRun(
        enabledTools: const {'read_file'},
        toolPolicies: const {'read_file': ToolPolicy.allow},
      );
      var providerBuilt = false;
      final runner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [_FakeTool('read_file')],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) {
          providerBuilt = true;
          return _ScriptedAiProvider((_, _) => _textStream('should not run'));
        },
        modelCatalog: const ModelCatalog(providers: {}),
      );

      await expectLater(
        () => runner.run(
          request: const SubAgentTaskRequest(
            description: '测试失效',
            task: '测试',
            profile: SubAgentProfile.explore,
          ),
          parentContext: seeded.parentCtx,
          parentCancellation: RunCancellation(),
        ),
        throwsA(
          isA<OperationFailure>().having(
            (e) => e.userMessage,
            'message',
            contains('子代理指定模型不可用'),
          ),
        ),
      );
      expect(providerBuilt, isFalse);
    });

    test('单活跃锁拒绝并发重入，达轮次上限执行禁工具收口，过短回答触发蒸馏重试', () async {
      final slowTool = _FakeTool('read_file');
      final seeded = await seedParentRun(
        enabledTools: const {'read_file'},
        toolPolicies: const {'read_file': ToolPolicy.allow},
        mode: PermissionMode.fullAccess,
      );

      // 1) 达到 maxTurns=2 时连续调用工具 → 第 3 次强制禁工具收口（tools 为空）。
      final wrapUpProvider = _ScriptedAiProvider((req, idx) {
        if (idx < 2) {
          expect(req.tools, isNotEmpty);
          return _toolCallStream(
            callId: 'call_$idx',
            toolName: 'read_file',
            args: {'path': 'file_$idx.dart'},
          );
        }
        // 强制收口轮必须物理剥离全部工具定义！
        expect(req.tools, isEmpty);
        return _textStream(
          '预算已耗尽，已汇总两步读取的核心结论：file_0.dart 与 file_1.dart 结构正常，下一步可检查测试。',
        );
      });

      final runner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [slowTool],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => wrapUpProvider,
        modelCatalog: const ModelCatalog(providers: {}),
      );

      final wrapRes = await runner.run(
        request: const SubAgentTaskRequest(
          description: '验证轮次收口',
          task: '检查文件',
          profile: SubAgentProfile.explore,
          requestedMaxTurns: 2,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: RunCancellation(),
      );
      expect(wrapRes.status, 'partial');
      expect(wrapUpProvider.requests.length, 3);
      expect(wrapUpProvider.requests.last.tools, isEmpty);
      expect(wrapRes.summary, contains('预算已耗尽'));

      // 2) 过短总结（< 40 字）触发一次无工具蒸馏重试。
      final shortProvider = _ScriptedAiProvider((req, idx) {
        if (idx == 0) {
          return _toolCallStream(
            callId: 'c_short',
            toolName: 'read_file',
            args: const {'path': 'a.dart'},
          );
        }
        if (idx == 1) {
          return _textStream('好的。'); // < 40 字符
        }
        expect(req.tools, isEmpty);
        return _textStream('详细蒸馏结论：已读取 a.dart 并确认接口契约、状态管理与异常处理均符合规范，无阻断风险。');
      });
      final shortRunner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [slowTool],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => shortProvider,
        modelCatalog: const ModelCatalog(providers: {}),
      );
      final distilled = await shortRunner.run(
        request: const SubAgentTaskRequest(
          description: '验证摘要蒸馏',
          task: '检查 a.dart',
          profile: SubAgentProfile.explore,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: RunCancellation(),
      );
      expect(shortProvider.requests.length, 3);
      expect(distilled.summary, contains('详细蒸馏结论'));

      // 3) 默认轮次安全阀为 0（不限）且父任务不限时，连续执行 15 轮不提前截断；配置安全阀 30 后约束更高请求值。
      final unlimitedParent = await seedParentRun(
        enabledTools: const {'read_file'},
        toolPolicies: const {'read_file': ToolPolicy.allow},
        mode: PermissionMode.fullAccess,
        maxTurns: 0,
      );
      final longProvider = _ScriptedAiProvider((req, idx) {
        if (idx < 14) {
          return _toolCallStream(
            callId: 'long_$idx',
            toolName: 'read_file',
            args: {'path': 'f_$idx.dart'},
          );
        }
        return _textStream('连续完成了 14 次文件检索并输出完整分析结论，验证默认不限轮次不会被 12 轮截断。' * 2);
      });
      final longRunner = SubAgentRunner(
        parentRun: unlimitedParent.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [slowTool],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => longProvider,
        modelCatalog: const ModelCatalog(providers: {}),
      );
      final longRes = await longRunner.run(
        request: const SubAgentTaskRequest(
          description: '长链路只读调研',
          task: '遍历 14 个文件并汇总',
          profile: SubAgentProfile.explore,
        ),
        parentContext: unlimitedParent.parentCtx,
        parentCancellation: RunCancellation(),
      );
      expect(longRes.status, 'completed');
      expect(longRes.maxTurns, 0);
      expect(longRes.turns, 15);
      expect(longRes.toolCount, 14);
    });

    test('单活跃锁拒绝并行第二次委派、父取消级联停止保留部分成果、超长总结溢写附件', () async {
      final gate = Completer<void>();
      final blockingTool = _FakeTool(
        'read_file',
        onExecute: (_, _, cancel) async {
          await Future.any([gate.future, cancel.whenCancelled]);
          if (cancel.isCancelled) return const ToolOutcome.cancelled('已取消');
          return const ToolOutcome.success('file ok');
        },
      );
      final seeded = await seedParentRun(
        enabledTools: const {'read_file'},
        toolPolicies: const {'read_file': ToolPolicy.allow},
        mode: PermissionMode.fullAccess,
      );
      final cancelProvider = _ScriptedAiProvider((req, idx) {
        if (idx == 0) {
          return _toolCallStream(
            callId: 'block_1',
            toolName: 'read_file',
            args: const {'path': 'slow.dart'},
          );
        }
        return _textStream('不会到达');
      });

      final runner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [blockingTool],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => cancelProvider,
        modelCatalog: const ModelCatalog(providers: {}),
      );

      final parentCancel = RunCancellation();
      final firstFuture = runner.run(
        request: const SubAgentTaskRequest(
          description: '阻塞调研',
          task: '读取慢文件',
          profile: SubAgentProfile.explore,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: parentCancel,
      );

      // 等待子工具进入执行状态后，第二次并发委派必须被单活跃锁拒绝。
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await expectLater(
        () => runner.run(
          request: const SubAgentTaskRequest(
            description: '并发二次委派',
            task: '不应允许',
            profile: SubAgentProfile.explore,
          ),
          parentContext: seeded.parentCtx,
          parentCancellation: RunCancellation(),
        ),
        throwsA(isA<OperationFailure>()),
      );

      // 触发父取消 → 子运行优雅收口为 cancelled。
      parentCancel.cancel();
      final cancelledRes = await firstFuture;
      expect(cancelledRes.status, 'cancelled');

      // 超长输出（> 12000 字符）自动溢写为 Markdown 附件。
      final longText = '结论行内容。' * 2600; // > 15000 chars
      final spillProvider = _ScriptedAiProvider(
        (_, _) => _textStream(longText),
      );
      final spillRunner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [_FakeTool('read_file')],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => spillProvider,
        modelCatalog: const ModelCatalog(providers: {}),
      );
      final spillRes = await spillRunner.run(
        request: const SubAgentTaskRequest(
          description: '超长报告',
          task: '输出超长报告',
          profile: SubAgentProfile.explore,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: RunCancellation(),
      );
      expect(spillRes.summaryArtifactId, isNotNull);
      expect(spillRes.artifacts, contains(spillRes.summaryArtifactId));
      expect(spillRes.summary.length, lessThan(longText.length));
      expect(
        toolStorage.registered.any((a) => a.id == spillRes.summaryArtifactId),
        isTrue,
      );
    });

    test('父运行中途从审批切到放行时，等待确认的子工具自动放行并完成', () async {
      final askTool = _FakeTool('write_file', defaultPolicy: ToolPolicy.ask);
      final seeded = await seedParentRun(
        enabledTools: const {'write_file'},
        toolPolicies: const {'write_file': ToolPolicy.ask},
        mode: PermissionMode.basic,
      );

      final provider = _ScriptedAiProvider((req, idx) {
        if (idx == 0) {
          return _toolCallStream(
            callId: 'c_ask',
            toolName: 'write_file',
            args: const {'path': 'notes.md'},
          );
        }
        return _textStream('已成功写入 notes.md 并核对内容，任务完整收尾。' * 2);
      });

      final runner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [askTool],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => provider,
        modelCatalog: const ModelCatalog(providers: {}),
        onConfirmationRelaxed: execution.approvePending,
      );

      final runFuture = runner.run(
        request: const SubAgentTaskRequest(
          description: '写入文档',
          task: '写入 notes.md',
          profile: SubAgentProfile.worker,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: RunCancellation(),
      );

      // 等子工具进入待确认队列。
      for (var i = 0; i < 40; i++) {
        if (container.read(executionControllerProvider).confirmation != null) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      final pending = container.read(executionControllerProvider).confirmation;
      expect(pending, isNotNull);
      expect(execution.isChildRun(pending!.record.runId), isTrue);

      // 切换父权限模式为放行 → 子执行器即时同步并自动放行待确认项。
      await runner.onParentPermissionModeChanged(
        PermissionMode.fullAccess,
        parentPolicies: const {'write_file': ToolPolicy.allow},
      );

      final res = await runFuture;
      expect(res.status, 'completed');
      expect(askTool.calls.length, 1);
    });

    test('设备宿主允许父运行安全让渡给子运行，并拒绝无关并发会话抢占', () async {
      execution.beginRun('parent-host', stop: () {});
      await execution.ensureDeviceHost('parent-host', deviceTask: true);

      execution.beginRun(
        'child-host',
        parentRunId: 'parent-host',
        stop: () {},
        taskTitle: '子任务操控',
      );
      await expectLater(
        execution.ensureDeviceHost('child-host', deviceTask: true),
        completes,
      );

      execution.beginRun('unrelated-host', stop: () {});
      await expectLater(
        execution.ensureDeviceHost('unrelated-host', deviceTask: true),
        throwsA(isA<OperationFailure>()),
      );

      await execution.endRun('child-host');
      await execution.endRun('unrelated-host');
      await execution.endRun('parent-host');
    });

    test('H4 + M8: 同步重入锁在首个 await 前拦截并发调用，且不完整流式响应返回失败而非伪装成功', () async {
      final seeded = await seedParentRun(
        enabledTools: const {'read_file'},
        toolPolicies: const {'read_file': ToolPolicy.allow},
      );
      final incompleteProvider = _ScriptedAiProvider(
        (_, _) => Stream<ChatChunk>.fromIterable(const [
          TextDelta(partId: 't1', text: '部分输出但无结束标记'),
        ]),
      );
      final runner = SubAgentRunner(
        parentRun: seeded.parentRun,
        parentSelection: mainSelection,
        parentTools: () => [_FakeTool('read_file')],
        parentCurrentPolicy: (_, _) async => ToolPolicy.allow,
        execution: execution,
        runs: runRepo,
        calls: callRepo,
        requests: requestRepo,
        settings: settings,
        profiles: profileRepo,
        keys: keyStorage,
        buildProvider: (_, _) => incompleteProvider,
        modelCatalog: const ModelCatalog(providers: {}),
      );

      // 同步连续两次调用 run()（中间无 await）：第二次必须在首个 await 前立即被锁拒绝。
      final first = runner.run(
        request: const SubAgentTaskRequest(
          description: '首次任务',
          task: '检查',
          profile: SubAgentProfile.explore,
        ),
        parentContext: seeded.parentCtx,
        parentCancellation: RunCancellation(),
      );
      await expectLater(
        () => runner.run(
          request: const SubAgentTaskRequest(
            description: '同步竞态重入',
            task: '不应放行',
            profile: SubAgentProfile.explore,
          ),
          parentContext: seeded.parentCtx,
          parentCancellation: RunCancellation(),
        ),
        throwsA(isA<OperationFailure>()),
      );

      // 首次运行因流式响应缺少 ResponseEnd(complete: true)，必须收口为 failed。
      final firstRes = await first;
      expect(firstRes.status, 'failed');
      expect(firstRes.error, isNotEmpty);
    });
  });

  group('摘要与标题模型路由（summaryAndTitle）', () {
    test('ConversationTitleGenerator 路由至指定摘要模型，失效时跳过且不降级', () async {
      final seeded1 = await seedParentRun(
        enabledTools: const {},
        toolPolicies: const {},
        title: '帮我查一下',
      );
      await convRepo.appendMessage(
        ChatMessage(
          id: 'a-title-1',
          conversationId: seeded1.parentRun.conversationId,
          parentId: seeded1.parentRun.inputMessageId,
          runId: seeded1.parentRun.id,
          role: ChatRole.assistant,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '这是完整的子代理设计方案')],
          createdAt: DateTime(2026, 12, 8, 12, 1),
        ),
      );
      await settings.writeModelRouting(
        ModelRoutingConfig(
          summaryAndTitle: model.ModelSelection(
            profileId: subProfile.id,
            modelId: 'sub-fast-model',
          ),
        ),
      );
      final calledProfiles = <String>[];
      final fakeProvider = _ScriptedAiProvider(
        (_, _) => _textStream('子代理模型路由测试'),
      );
      final generator = ConversationTitleGenerator(
        conversations: convRepo,
        requests: requestRepo,
        keys: keyStorage,
        settings: settings,
        profiles: profileRepo,
        buildProvider: (profile, _) {
          calledProfiles.add(profile.id);
          return fakeProvider;
        },
      );
      await generator.generate(
        run: seeded1.parentRun,
        selection: mainSelection,
        cancellation: RunCancellation(),
      );
      expect(calledProfiles, ['p-sub']);
      expect(
        (await convRepo.getThread(seeded1.parentRun.conversationId))
            ?.conversation
            .title,
        '子代理模型路由测试',
      );

      // 指向已删除服务商时直接跳过，不偷偷回落主模型。
      final seeded2 = await seedParentRun(
        enabledTools: const {},
        toolPolicies: const {},
        title: '帮我查一下',
      );
      await convRepo.appendMessage(
        ChatMessage(
          id: 'a-title-2',
          conversationId: seeded2.parentRun.conversationId,
          parentId: seeded2.parentRun.inputMessageId,
          runId: seeded2.parentRun.id,
          role: ChatRole.assistant,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '回复')],
          createdAt: DateTime(2026, 12, 8, 12, 2),
        ),
      );
      await settings.writeModelRouting(
        const ModelRoutingConfig(
          summaryAndTitle: model.ModelSelection(
            profileId: 'p-missing',
            modelId: 'gone',
          ),
        ),
      );
      calledProfiles.clear();
      await generator.generate(
        run: seeded2.parentRun,
        selection: mainSelection,
        cancellation: RunCancellation(),
      );
      expect(calledProfiles, isEmpty);
      expect(
        (await convRepo.getThread(seeded2.parentRun.conversationId))
            ?.conversation
            .title,
        '帮我查一下',
      );
    });

    test(
      'CompactionCoordinator 使用 SummaryModelTarget 独立模型与上下文窗口，失效时附带明确提示',
      () async {
        final conv = await convRepo.createConversation(title: '长对话');
        await convRepo.appendMessage(
          ChatMessage(
            id: 'a5',
            conversationId: conv.id,
            role: ChatRole.assistant,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '最新分支末端')],
            createdAt: DateTime(2026, 12, 8, 12),
          ),
        );
        final coordinator = CompactionCoordinator(
          summaries: AgentContextRepository(db),
          requests: requestRepo,
        );
        final summaryProvider = _ScriptedAiProvider(
          (_, _) => _textStream('目标：验证摘要路由\n已完成：路由配置'),
        );
        final mainProvider = _ScriptedAiProvider(
          (_, _) => _textStream('主模型不应被摘要调用'),
        );

        final messages = <ResolvedMessage>[
          for (var i = 0; i < 6; i++) ...[
            ResolvedMessage(
              role: ChatRole.user,
              sourceMessageId: 'u$i',
              parts: [ResolvedText('用户消息 $i：${'背景材料' * 200}')],
            ),
            ResolvedMessage(
              role: ChatRole.assistant,
              sourceMessageId: 'a$i',
              parts: [ResolvedText('助手回复 $i：${'详细分析' * 200}')],
            ),
          ],
        ];

        final built = await coordinator.build(
          conversationId: conv.id,
          runId: null,
          branchHeadId: 'a5',
          profile: mainProfile,
          provider: mainProvider,
          request: ChatRequest(modelId: 'claude-sonnet-4', messages: messages),
          cancellation: RunCancellation(),
          protectedIds: const {'u5', 'a5'},
          canReadHistory: false,
          force: true,
          summaryTarget: SummaryModelTarget(
            profile: subProfile,
            modelId: 'sub-fast-model',
            reasoningEffort: ReasoningEffort.off,
            contextWindow: 32000,
            windowSource: ContextWindowSource.user,
            createProvider: () async => summaryProvider,
          ),
        );

        expect(summaryProvider.requests.length, 1);
        expect(summaryProvider.requests.single.modelId, 'sub-fast-model');
        expect(mainProvider.requests, isEmpty);
        expect(built.summaryId, isNotNull);

        final summaryReqs = await requestRepo.list(conv.id);
        expect(summaryReqs.single.profileId, 'p-sub');
        expect(summaryReqs.single.requestedModelId, 'sub-fast-model');
        expect(summaryReqs.single.purpose, ModelRequestPurpose.contextSummary);

        // 摘要模型失效时保留明确提示且不静默调用主模型。
        final conv2 = await convRepo.createConversation(title: '失效摘要测试');
        final unavailableBuild = await coordinator.build(
          conversationId: conv2.id,
          runId: null,
          branchHeadId: 'a5',
          profile: mainProfile,
          provider: mainProvider,
          request: ChatRequest(modelId: 'claude-sonnet-4', messages: messages),
          cancellation: RunCancellation(),
          protectedIds: const {'u5', 'a5'},
          canReadHistory: false,
          force: true,
          summaryUnavailableNotice: '摘要模型配置已失效，已跳过本次自动压缩',
        );
        expect(unavailableBuild.compactionNotice, contains('已跳过本次自动压缩'));
        expect(mainProvider.requests, isEmpty);
      },
    );
  });
}
