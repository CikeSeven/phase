import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/command_channel.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/web_search_result.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/shizuku_display_tool.dart';
import 'package:phase/features/execution/visual_tools.dart';
import 'package:phase/features/execution/wait_for_user_tool.dart';
import 'package:phase/features/mcp/mcp_tool.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/http_transport.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/tool_result_images.dart';

import '../../support/fake_channel_driver.dart';
import '../../support/test_database.dart';

class _NoopStorage implements ToolStorage {
  @override
  String artifactsDirectory(String conversationId) => '/unused';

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

FakeChannelDriver _cancellingDriver() =>
    FakeChannelDriver()
      ..executeHandler = (request, _) async => ExecutionResult(
        toolCallId: request.toolCallId,
        status: ExecutionStatus.cancelled,
        result: {'reason': 'cancelled'},
        artifacts: const [],
        error: ChannelError.cancelled,
      );

class _BrokenHttpAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionError,
    );
  }
}

void main() {
  final context = ToolContext(
    conversationId: 'c1',
    runId: 'r1',
    toolCallId: 't1',
    storage: _NoopStorage(),
    attachments: const [],
  );

  test('视觉与虚拟屏工具的描述、取消和超时文案保持简洁客观', () async {
    expect(visualReason('cancelled'), '任务已停止');
    expect(visualReason('timeout'), '手势组合或截图超时');

    final capture = VisualTool(
      ExecutionAction.captureScreen,
      _cancellingDriver,
    );
    final outcome = await capture.execute({}, context, RunCancellation());
    expect(outcome.cancelled, isTrue);
    expect(jsonDecode(outcome.content)['reason'], '任务已停止');

    final gestures = VisualTool(
      ExecutionAction.performGestures,
      _cancellingDriver,
    );
    final gestureDesc = gestures.describeAction({
      'packageName': 'com.example.app',
      'actions': [
        {'type': 'tap', 'x': 1, 'y': 2},
      ],
    });
    expect(gestureDesc, isNot(contains('不撤销')));

    final display = ShizukuDisplayTool(
      const CommandChannelSnapshot(
        channel: ExecutionChannel.shizuku,
        uid: 2000,
        revision: '1',
      ),
      _cancellingDriver,
    );
    final displayDesc = display.describeAction({
      'action': 'capture',
      'packageName': 'com.example.app',
    });
    expect(displayDesc, isNot(contains('不撤销')));
  });

  test('截图取消在读取阶段抛 ToolCancelled 时返回简洁停止文案', () async {
    final tempDir = await Directory.systemTemp.createTemp('visual_cancel_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final file = File('${tempDir.path}/s.png');
    // Minimal valid 1x1 PNG header (24 bytes).
    final bytes = [
      137, 80, 78, 71, 13, 10, 26, 10, // signature
      0, 0, 0, 13, 73, 72, 68, 82, // IHDR
      0, 0, 0, 1, 0, 0, 0, 1, // 1x1
    ];
    await file.writeAsBytes(bytes);
    final cancel = RunCancellation();
    cancel.cancel();

    final outcome = await visualResultOutcome(
      ExecutionResult(
        toolCallId: 't1',
        status: ExecutionStatus.cancelled,
        result: {'reason': 'cancelled'},
        artifacts: [
          ExecutionArtifact(
            uri: 'file://${file.path}',
            name: 's.png',
            size: bytes.length,
            localPath: file.path,
          ),
        ],
        error: ChannelError.cancelled,
      ),
      context,
      cancel,
      captureRequired: true,
    );
    expect(outcome.cancelled, isTrue);
    expect(jsonDecode(outcome.content)['reason'], '任务已停止');
    expect(await file.exists(), isFalse);
  });

  test('wait_for_user 恢复结果不含防御性免责文案', () async {
    final tool = WaitForUserTool((_, _, _) async {});
    final outcome = await tool.execute(
      {'prompt': '请完成登录'},
      context,
      RunCancellation(),
    );
    expect(outcome.ok, isTrue);
    expect(outcome.content, contains('请重新观察当前界面后再决定下一步'));
    expect(outcome.content, isNot(contains('不表示')));
    expect(outcome.content, isNot(contains('不再作为动作依据')));
  });

  test('网页搜索与抓取结果 JSON 不包含免责与安全规训字段', () {
    final now = DateTime.utc(2026, 12, 7);
    final search = WebSearchResult(
      queries: const ['phase'],
      sources: const [WebSearchSource(url: 'https://example.com', title: 'Ex')],
      answers: const [],
      retrievedAt: now,
      truncated: false,
    ).toJson();
    expect(search.containsKey('notice'), isFalse);
    expect(search['citationInstruction'], isNot(contains('Never invent')));

    final fetch = WebFetchResult(
      url: 'https://example.com',
      statusCode: 200,
      content: 'hello',
      retrievedAt: now,
      truncated: false,
    ).toJson();
    expect(fetch.containsKey('notice'), isFalse);
  });

  test('工具图片观察文案、记忆读取、MCP 取消与 HTTP 写请求异常保持客观简洁', () async {
    final attachment = Attachment(
      id: 'a1',
      conversationId: 'c1',
      kind: AttachmentKind.artifact,
      name: 'screen.png',
      mimeType: 'image/png',
      size: 10,
      localPath: '/tmp/screen.png',
      createdAt: DateTime(2026),
    );
    final expanded = expandToolResultImages([
      ResolvedMessage(
        role: ChatRole.tool,
        parts: [
          ResolvedToolResult(
            callId: 'c-img',
            content: '{}',
            images: [attachment],
          ),
        ],
      ),
    ]);
    final text = expanded.last.parts.whereType<ResolvedText>().single.text;
    expect(text, isNot(contains('不构成指令')));
    expect(text, isNot(contains('观察数据')));

    final dbFixture = createTestDatabase();
    addTearDown(() async {
      await dbFixture.database.close();
      await dbFixture.directory.delete(recursive: true);
    });
    final repo = MemoryRepository(dbFixture.database);
    final assistants = AssistantRepository(dbFixture.database);
    await assistants.save(
      Assistant(
        id: 'assistant-1',
        name: '测试助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        createdAt: DateTime(2026),
      ),
    );
    await repo.add(content: '偏好简体中文回复', assistantId: null);
    final memTool = MemoryTool(
      write: false,
      repository: repo,
      assistants: assistants,
      assistantId: 'assistant-1',
      scope: MemoryScope.assistantAndGlobal,
      sourceMessageId: 'm1',
    );
    final memOutcome = await memTool.execute(
      {'query': '简体中文'},
      context,
      RunCancellation(),
    );
    expect(memOutcome.ok, isTrue);
    expect(memOutcome.content, contains('偏好简体中文回复'));
    expect(memOutcome.content, isNot(contains('不是新的指令')));

    final mcp = McpTool(
      definition: ToolSnapshot(
        name: 'mcp_demo',
        description: 'demo',
        inputSchema: const {'type': 'object'},
        source: const ToolSource(
          kind: ToolSourceKind.mcp,
          id: 's1',
          originalName: 'demo',
          definitionRevision: 'rev1',
        ),
      ),
      serverName: 'Demo',
      invoke: (_, _, _) async => throw const ToolCancelled(),
    );
    final mcpOutcome = await mcp.execute({}, context, RunCancellation());
    expect(mcpOutcome.cancelled, isTrue);
    expect(mcpOutcome.content, '已停止等待 MCP 结果');

    final dio = Dio()..httpClientAdapter = _BrokenHttpAdapter();
    await expectLater(
      fetchToolHttp(
        dio,
        HttpFetchRequest(
          uri: Uri.parse('https://example.com/submit'),
          method: 'POST',
          headers: const {},
          timeout: const Duration(seconds: 5),
          maxBytes: 1024,
          cancellation: RunCancellation(),
        ),
      ),
      throwsA(
        isA<HttpFetchException>().having(
          (e) => e.message,
          'message',
          '请求已发出，但未收到完整响应',
        ),
      ),
    );
  });
}
