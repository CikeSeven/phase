import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/command_channel.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/web_search_settings.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/web_search_repository.dart';
import 'package:phase/features/chat/context/read_history_tool.dart';
import 'package:phase/features/commands/android_shell_tool.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/platform_tools.dart';
import 'package:phase/features/execution/shizuku_display_tool.dart';
import 'package:phase/features/execution/visual_tools.dart';
import 'package:phase/features/execution/wait_for_user_tool.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tasks/task_tools.dart';
import 'package:phase/features/tools/file_tools.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/search_tools.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_call_display.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_presentation.dart';
import 'package:phase/features/web_search/web_tools.dart';
import 'package:phase/features/workspace/install_tool.dart';
import 'package:phase/features/workspace/shell_tool.dart';

void main() {
  ToolCallRecord record({
    required String toolName,
    Map<String, dynamic> arguments = const {},
    ToolSource? source,
    String? result,
  }) => ToolCallRecord(
    id: 'call-1',
    runId: 'run-1',
    assistantMessageId: 'msg-1',
    toolName: toolName,
    arguments: arguments,
    source: source,
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.allow,
    status: ToolCallStatus.succeeded,
    result: result,
    createdAt: DateTime(2026, 12, 7),
  );

  group('工具可选 description 参数 Schema 契约', () {
    ChannelDriver dummyDriver() => _CapturingChannelDriver();
    CommandChannelDriver dummyCommandDriver() =>
        throw UnimplementedError('unused in schema test');

    final toolsSupportingDescription = <Tool>[
      const ShellTool(),
      AndroidShellTool(
        const CommandChannelSnapshot(
          channel: ExecutionChannel.app,
          uid: 10000,
          revision: 'app_v1',
        ),
        dummyCommandDriver,
        () => true,
      ),
      const ReadFileTool(),
      const WriteFileTool(),
      const EditFileTool(),
      const ListFilesTool(),
      ScopedFileTool(const ReadFileTool(), dummyDriver),
      ScopedFileTool(const WriteFileTool(), dummyDriver),
      ScopedFileTool(const EditFileTool(), dummyDriver),
      ScopedFileTool(const ListFilesTool(), dummyDriver),
      const WorkspaceSearchTool(findFiles: false),
      const WorkspaceSearchTool(findFiles: true),
      HttpRequestTool(
        fetch: (_) async => const HttpFetchResult(statusCode: 200, body: []),
      ),
      WebSearchTool(_DummyWebSearchRepository(), const WebSearchSettings()),
      WebFetchTool(_DummyWebSearchRepository(), const WebSearchSettings()),
      const TaskTool(TaskToolAction.output),
      const TaskTool(TaskToolAction.stop),
      MemoryTool(
        repository: _DummyMemoryRepository(),
        assistants: _DummyAssistantRepository(),
        assistantId: 'a1',
        scope: MemoryScope.assistant,
        sourceMessageId: 'm1',
        write: false,
      ),
      MemoryTool(
        repository: _DummyMemoryRepository(),
        assistants: _DummyAssistantRepository(),
        assistantId: 'a1',
        scope: MemoryScope.assistant,
        sourceMessageId: 'm1',
        write: true,
      ),
      ReadHistoryTool(_DummyConversationRepository(), _DummyToolCallRepo()),
      ApplicationTool(ExecutionAction.clickNode, dummyDriver),
      ApplicationTool(ExecutionAction.scroll, dummyDriver),
      ApplicationTool(ExecutionAction.inputText, dummyDriver),
      VisualTool(ExecutionAction.performGestures, dummyDriver),
      ShizukuDisplayTool(
        const CommandChannelSnapshot(
          channel: ExecutionChannel.shizuku,
          uid: 2000,
          revision: 'shizuku_v1',
        ),
        dummyDriver,
      ),
      ShizukuDisplayTool(CommandChannelSnapshot.rootDevice, dummyDriver),
    ];

    test('适用工具均声明了可选的 string 类型 description 参数', () {
      for (final tool in toolsSupportingDescription) {
        final schema = tool.inputSchema;
        final props = schema['properties'] as Map<String, dynamic>?;
        expect(props, isNotNull, reason: '${tool.name} 应声明 properties');
        expect(
          props!.containsKey('description'),
          isTrue,
          reason: '${tool.name} 应支持可选 description 参数',
        );
        final prop = props['description'] as Map<String, dynamic>;
        expect(prop['type'], 'string', reason: '${tool.name}.description 类型错误');
        final required = (schema['required'] as List?) ?? const [];
        expect(
          required.contains('description'),
          isFalse,
          reason: '${tool.name}.description 必须保持可选',
        );
      }
    });

    test('无参或已有语义说明的工具保持不新增 description', () {
      final toolsWithoutDescription = <Tool>[
        const SystemInfoTool(),
        const WaitForUserTool(),
        const InstallTool(),
        const TaskTool(TaskToolAction.list),
        ApplicationTool(ExecutionAction.listApps, dummyDriver),
        ApplicationTool(ExecutionAction.openApp, dummyDriver),
        ApplicationTool(ExecutionAction.inspectUi, dummyDriver),
        VisualTool(ExecutionAction.captureScreen, dummyDriver),
      ];
      for (final tool in toolsWithoutDescription) {
        final props = tool.inputSchema['properties'] as Map?;
        expect(
          props?.containsKey('description') ?? false,
          isFalse,
          reason: '${tool.name} 不应多余添加 description',
        );
      }
    });
  });

  group('description 参数校验与原生协议隔离', () {
    test('ShizukuDisplayTool 允许合法 description，拒绝非字符串或空字符', () {
      final tool = ShizukuDisplayTool(
        const CommandChannelSnapshot(
          channel: ExecutionChannel.shizuku,
          uid: 2000,
          revision: 'rev1',
        ),
        _CapturingChannelDriver.new,
      );
      expect(
        tool.validateArguments({
          'action': 'tap',
          'packageName': 'com.example.app',
          'screenshotId': 'shot-1',
          'x': 100,
          'y': 200,
          'description': '点击搜索按钮',
        }),
        isNull,
      );
      expect(
        tool.validateArguments({'action': 'close', 'description': '关闭测试虚拟屏'}),
        isNull,
      );
      expect(
        tool.validateArguments({'action': 'close', 'description': 123}),
        isNotNull,
      );
      expect(
        tool.validateArguments({
          'action': 'close',
          'description': 'bad\u0000text',
        }),
        isNotNull,
      );
    });

    test('设备与外部文件工具在派发原生 ExecutionRequest 前剥离 description', () async {
      final driver = _CapturingChannelDriver();
      final context = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc1',
        storage: _DummyStorage(),
        attachments: const [],
      );

      final clickTool = ApplicationTool(
        ExecutionAction.clickNode,
        () => driver,
      );
      await clickTool.execute(
        {
          'packageName': 'com.example.app',
          'snapshotId': 'snap-1',
          'nodeId': 'n1',
          'description': '点击确认按钮',
        },
        context,
        RunCancellation(),
      );
      expect(
        driver.requests.last.arguments.containsKey('description'),
        isFalse,
      );
      expect(driver.requests.last.arguments['nodeId'], 'n1');

      final gestureTool = VisualTool(
        ExecutionAction.performGestures,
        () => driver,
      );
      await gestureTool.execute(
        {
          'packageName': 'com.example.app',
          'actions': [
            {'type': 'tap', 'x': 10, 'y': 20},
          ],
          'description': '点击顶部菜单',
        },
        context,
        RunCancellation(),
      );
      expect(
        driver.requests.last.arguments.containsKey('description'),
        isFalse,
      );

      final displayTool = ShizukuDisplayTool(
        const CommandChannelSnapshot(
          channel: ExecutionChannel.shizuku,
          uid: 2000,
          revision: 'rev1',
        ),
        () => driver,
      );
      await displayTool.execute(
        {'action': 'close', 'description': '释放虚拟屏'},
        context,
        RunCancellation(),
      );
      expect(
        driver.requests.last.arguments.containsKey('description'),
        isFalse,
      );

      final scopedRead = ScopedFileTool(const ReadFileTool(), () => driver);
      await scopedRead.execute(
        {'path': 'content://com.example/doc/1', 'description': '读取授权文档'},
        context,
        RunCancellation(),
      );
      expect(
        driver.requests.last.arguments.containsKey('description'),
        isFalse,
      );
    });

    test('ToolExecutor 校验通过合法 description，并拒绝非字符串 description', () async {
      final calls = _InMemoryToolCallRepository();
      final registry = ToolRegistry([
        HttpRequestTool(
          fetch: (_) async =>
              HttpFetchResult(statusCode: 200, body: utf8.encode('ok')),
        ),
      ]);
      final executor = ToolExecutor(
        registry: registry,
        toolCalls: calls,
        permissionMode: PermissionMode.fullAccess,
      );
      ToolExecutionRequest makeRequest(Map<String, dynamic> arguments) =>
          ToolExecutionRequest(
            runId: 'run-1',
            assistantMessageId: 'msg-1',
            toolName: 'http_request',
            arguments: arguments,
            channel: ExecutionChannel.app,
            conversationId: 'c1',
            attachments: const [],
            storage: _DummyStorage(),
            enabledTools: const {'http_request'},
            toolPolicies: const {'http_request': ToolPolicy.allow},
          );

      final ok = await executor.execute(
        makeRequest({'url': 'https://example.com', 'description': '检查服务健康状态'}),
        RunCancellation(),
      );
      expect(ok.record.status, ToolCallStatus.succeeded);
      expect(ok.record.arguments['description'], '检查服务健康状态');

      final invalid = await executor.execute(
        makeRequest({'url': 'https://example.com', 'description': 42}),
        RunCancellation(),
      );
      expect(invalid.record.status, ToolCallStatus.failed);
      expect(invalid.record.errorCode, 'invalidArguments');
    });
  });

  group('ToolCallDisplay 与 ToolPresentation 对 description 的处理', () {
    test('规范化换行与空白，空串返回 null，且不截获 MCP 同名字段', () {
      expect(
        ToolCallDisplay.description(
          record(
            toolName: 'shell',
            arguments: {'command': 'ls', 'description': '  列出\n  当前目录  '},
          ),
        ),
        '列出 当前目录',
      );
      expect(
        ToolCallDisplay.description(
          record(
            toolName: 'shell',
            arguments: {'command': 'ls', 'description': '   \n\t  '},
          ),
        ),
        isNull,
      );
      expect(
        ToolCallDisplay.description(
          record(
            toolName: 'create_issue',
            arguments: {'title': 'bug', 'description': 'MCP 业务字段'},
            source: const ToolSource(
              kind: ToolSourceKind.mcp,
              id: 'github',
              originalName: 'create_issue',
              definitionRevision: '1',
            ),
          ),
        ),
        isNull,
      );
    });

    test('通用详情面板对内置工具过滤 description，对 MCP 保留原样', () {
      final builtIn = ToolCallDisplay.fromRecord(
        record(
          toolName: 'task_stop',
          arguments: {'taskId': 't-1', 'description': '停止本地开发服务器'},
          result: '{}',
        ),
      );
      expect(jsonDecode(builtIn.call!), {'taskId': 't-1'});

      final mcp = ToolCallDisplay.fromRecord(
        record(
          toolName: 'create_issue',
          arguments: {'title': 'bug', 'description': '详细复现步骤'},
          source: const ToolSource(
            kind: ToolSourceKind.mcp,
            id: 'github',
            originalName: 'create_issue',
            definitionRevision: '1',
          ),
          result: '{}',
        ),
      );
      expect(jsonDecode(mcp.call!), {'title': 'bug', 'description': '详细复现步骤'});
    });

    test('ToolPresentation.parameterDetails 将内置 description 映射为「操作目的」', () {
      final details = ToolPresentation.parameterDetails(
        record(
          toolName: 'read_history',
          arguments: {'sourceId': 'msg-9', 'description': '回看上一轮报错详情'},
        ),
      );
      final desc = details.firstWhere((item) => item.name == 'description');
      expect(desc.label, '操作目的');
      expect(desc.value, '回看上一轮报错详情');
    });
  });
}

class _CapturingChannelDriver implements ChannelDriver {
  final requests = <ExecutionRequest>[];

  @override
  Future<ExecutionResult> execute(
    ExecutionRequest request,
    RunCancellation cancellation, {
    void Function(ExecutionProgress event)? onProgress,
  }) async {
    requests.add(request);
    return ExecutionResult(
      toolCallId: request.toolCallId,
      status: ExecutionStatus.succeeded,
      result: const {},
      artifacts: const [],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyStorage implements ToolStorage {
  @override
  String artifactsDirectory(String conversationId) => '/tmp';

  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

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

class _DummyWebSearchRepository implements WebSearchRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyMemoryRepository implements MemoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyAssistantRepository implements AssistantRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyConversationRepository implements ConversationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummyToolCallRepo implements ToolCallRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InMemoryToolCallRepository implements ToolCallRepository {
  final _records = <String, ToolCallRecord>{};

  @override
  Future<ToolCallRecord> create(ToolCallRecord record) async {
    _records[record.id] = record;
    return record;
  }

  @override
  Future<ToolCallRecord> getById(String id) async => _records[id]!;

  @override
  Future<ToolCallRecord> markExecuting(String id) async {
    final next = _records[id]!.copyWith(status: ToolCallStatus.executing);
    _records[id] = next;
    return next;
  }

  @override
  Future<ToolCallRecord> markSucceeded(
    String id, {
    String? result,
    List<String> artifacts = const [],
    String? errorCode,
  }) async {
    final next = _records[id]!.copyWith(
      status: ToolCallStatus.succeeded,
      result: result,
      artifacts: artifacts,
      errorCode: errorCode,
    );
    _records[id] = next;
    return next;
  }

  @override
  Future<ToolCallRecord> markFailed(
    String id, {
    String? result,
    String? errorCode,
    List<String> artifacts = const [],
  }) async {
    final next = _records[id]!.copyWith(
      status: ToolCallStatus.failed,
      result: result,
      errorCode: errorCode,
      artifacts: artifacts,
    );
    _records[id] = next;
    return next;
  }

  @override
  Future<ToolCallRecord> recordPermission(
    String id,
    dynamic permission,
  ) async => _records[id]!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
