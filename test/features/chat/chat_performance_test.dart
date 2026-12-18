import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_page.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/tasks/command_task_controller.dart';
import 'package:phase/features/tasks/task_output_buffer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/memory_assistants.dart';

/// 构造包含丰富 Markdown、代码块（含无语言标记块）、表格、引用、数学公式、
/// 思考块与工具调用的超长真实会话数据。
({List<ChatMessage> messages, Map<String, ToolCallRecord> toolCalls})
buildRichUltraLongHistory({
  required String conversationId,
  int count = 1000,
  bool includeToolCalls = true,
  bool giantMessages = false,
}) {
  final messages = <ChatMessage>[];
  final toolCalls = <String, ToolCallRecord>{};
  String? parentId;
  final baseTime = DateTime(2026, 1, 1);

  for (var i = 0; i < count; i++) {
    final id = 'msg-$i';
    final isUser = i.isEven;
    final runId = 'run-${i ~/ 2}';
    final createdAt = baseTime.add(Duration(seconds: i * 5));

    if (isUser) {
      messages.add(
        ChatMessage(
          id: id,
          conversationId: conversationId,
          parentId: parentId,
          runId: runId,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: [
            TextPart(text: '第 $i 轮提问：请帮我分析系统架构第 $i 处瓶颈，并给出完整的优化代码与对比表格。'),
          ],
          createdAt: createdAt,
        ),
      );
      parentId = id;
      continue;
    }

    final parts = <MessagePart>[];
    if (i % 3 == 1) {
      parts.add(
        ReasoningPart(
          publicText:
              '正在分析第 $i 个问题。\n'
                  '1. 检查列表虚拟化与缓存命中。\n'
                  '2. 检查 Markdown 渲染与语法高亮。\n' *
              (giantMessages ? 25 : 4),
          durationMs: 1200 + (i % 5) * 300,
        ),
      );
    }

    if (includeToolCalls && i % 5 == 1) {
      final tcId = 'tc-$i';
      parts.add(ToolCallPart(toolCallId: tcId));
      toolCalls[tcId] = ToolCallRecord(
        id: tcId,
        runId: runId,
        assistantMessageId: id,
        toolName: i % 10 == 1 ? 'edit_file' : 'shell',
        arguments: i % 10 == 1
            ? {
                'path': 'lib/features/chat/sample_$i.dart',
                'edits': [
                  {
                    'oldText': 'final a = $i;\nfinal b = ${i + 1};\n',
                    'newText': 'final a = ${i * 2};\nfinal b = ${i + 1};\n',
                  },
                ],
              }
            : {'command': 'dart analyze lib/features/chat/sample_$i.dart'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: 'No issues found! (item $i)\n',
        createdAt: createdAt,
        finishedAt: createdAt.add(const Duration(milliseconds: 240)),
      );
    }

    final body = giantMessages ? _giantMarkdownBody(i) : _richMarkdownBody(i);
    parts.add(TextPart(text: body));

    messages.add(
      ChatMessage(
        id: id,
        conversationId: conversationId,
        parentId: parentId,
        runId: runId,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: 'claude-sonnet-4-2026',
        parts: parts,
        thinkingDurationMs: i % 3 == 1 ? 1500 : null,
        createdAt: createdAt,
      ),
    );
    parentId = id;
  }

  return (messages: messages, toolCalls: toolCalls);
}

String _richMarkdownBody(int index) {
  switch (index % 4) {
    case 0:
      return '''
### 阶段 $index：状态收敛与渲染隔离

本轮聚焦 `ChatTranscript` 与 `MessageBubble` 的重建边界，确保 **仅变动项** 触发构建。

- 检查 `visibleMessages` 的对象引用稳定性
- 检查 `ChatCodeHighlighter` 缓存命中率
- 参考文档 [性能优化指南](https://example.com/perf/$index)

> [!TIP] 优化要点 #$index
> 使用 `ValueNotifier` 隔离高频尺寸变化，避免 `Scaffold` 全量重建。
''';
    case 1:
      return '''
以下是针对模块 #$index 的实现示例：

```dart
class CacheEntry$index {
  const CacheEntry$index(this.key, this.value);
  final String key;
  final int value;

  int compute(int delta) {
    var total = value + delta;
    for (var i = 0; i < 10; i++) {
      total += i * $index;
    }
    return total;
  }
}
```

关键指标满足公式 \$T(n) = O(1) + \\epsilon_{$index}\$，详情请见上表。
''';
    case 2:
      return '''
| 指标 | 优化前 | 优化后 | 提升 |
| --- | --- | --- | --- |
| 帧耗时 #$index | `42.5ms` | `3.1ms` | **13.7x** |
| 内存占用 | `128MB` | `24MB` | **5.3x** |

```
plain log output line 1 for item $index
plain log output line 2 status=OK latency=3ms
plain log output line 3 cache_hit=99.4%
```
''';
    default:
      return '''
第 $index 条回复：已完成检查，所有 `RepaintBoundary` 与 `BackdropGroup` 边界均已核对完毕。
1. 列表滚动时不再重复解析已完成消息。
2. 展开后台任务面板时不触发主消息列表重排。
''';
  }
}

String _giantMarkdownBody(int index) {
  final buffer = StringBuffer();
  buffer.writeln('# 超长技术方案报告 #$index\n');
  for (var section = 0; section < 8; section++) {
    buffer.writeln('## 第 ${section + 1} 节：核心模块深度剖析\n');
    buffer.writeln(
      '在超长消息场景下，单条消息可能包含数万字符、多个 `CodeBlock`、复杂表格与多级列表。'
      '第 $index 条消息第 $section 节用于验证分段虚拟化与解析缓存效果，避免单帧阻塞。\n',
    );
    buffer.writeln('''
- [x] 验证 `ChatMarkdown` 块级拆分 #$index-$section
- [ ] 验证滚动回收后再进入视口的命中速度
- 普通列表项：包含 **加粗**、*斜体* 与 `inlineCode_$section`

> [!NOTE] 架构约束 $section
> 当单条回复超过视口多倍高度时，拆分渲染块可以避免巨型 `RenderParagraph` 和超大纹理上传。

```dart
Future<List<String>> processBatch_${index}_$section(List<int> items) async {
  final results = <String>[];
  for (final item in items) {
    final normalized = item.clamp(0, 10000);
    if (normalized.isEven) {
      results.add('even-\$normalized');
    } else {
      results.add('odd-\$normalized');
    }
  }
  return results;
}
```

| 阶段 | 耗时 | 状态 |
| --- | --- | --- |
| Parse #$section | `1.2ms` | `OK` |
| Layout #$section | `0.9ms` | `OK` |
| Paint #$section | `0.8ms` | `OK` |
''');
  }
  return buffer.toString();
}

({double avgMs, double p95Ms, double maxMs}) _summarizeMs(List<double> values) {
  if (values.isEmpty) return (avgMs: 0, p95Ms: 0, maxMs: 0);
  final sorted = [...values]..sort();
  final sum = values.reduce((a, b) => a + b);
  final p95Index = ((sorted.length - 1) * 0.95).round();
  return (
    avgMs: sum / values.length,
    p95Ms: sorted[p95Index],
    maxMs: sorted.last,
  );
}

class _PerfConversationRepository implements ConversationRepository {
  _PerfConversationRepository(this.conversation, this.branch);

  final Conversation conversation;
  final List<ChatMessage> branch;
  final _controller = StreamController<ConversationThread?>.broadcast();

  void emitCurrent() {
    if (!_controller.isClosed) {
      _controller.add(_thread());
    }
  }

  ConversationThread _thread() => ConversationThread(
    conversation: conversation,
    messages: branch,
    branch: branch,
    currentMessageId: branch.isEmpty ? null : branch.last.id,
  );

  @override
  Stream<ConversationThread?> watchThread(String conversationId) async* {
    yield _thread();
    yield* _controller.stream;
  }

  @override
  Future<ConversationThread?> getThread(String conversationId) async =>
      _thread();

  @override
  Stream<List<Conversation>> watchConversations() =>
      Stream.value([conversation]);

  @override
  Future<List<Attachment>> attachmentsFor(String conversationId) async =>
      const [];

  @override
  Future<Map<String, ToolCallRecord>> toolCallsByIds(
    Iterable<String> ids,
  ) async => const {};

  Future<void> close() => _controller.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PerfToolCallRepository implements ToolCallRepository {
  _PerfToolCallRepository(this._records);

  final Map<String, ToolCallRecord> _records;
  int watchByIdCalls = 0;

  @override
  Stream<ToolCallRecord> watchById(String id) {
    watchByIdCalls++;
    final record = _records[id];
    if (record == null) return const Stream.empty();
    return Stream.value(record);
  }

  @override
  Stream<Map<String, ToolCallRecord>> watchByIds(List<String> ids) =>
      Stream.value({
        for (final id in ids)
          if (_records[id] != null) id: _records[id]!,
      });

  @override
  Future<ToolCallRecord> getById(String id) async => _records[id]!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PerfCommandTaskController extends CommandTaskController {
  _PerfCommandTaskController(this._initialTasks);

  final List<CommandTask> _initialTasks;

  @override
  CommandTaskState build() => CommandTaskState(
    tasks: List.unmodifiable(_initialTasks),
    initialized: true,
  );

  void simulateOutputFlush() {
    state = CommandTaskState(
      tasks: List.unmodifiable([
        for (final task in state.tasks)
          task.copyWith(stdoutBytes: task.stdoutBytes + 4096),
      ]),
      initialized: true,
      outputRevision: state.outputRevision + 1,
    );
  }

  @override
  Future<CommandTaskOutput> output(
    String id, {
    String? conversationId,
    int? stdoutOffset,
    int? stderrOffset,
    int maxBytes = 12 * 1024,
  }) async {
    final current = state.tasks.firstWhere((task) => task.id == id);
    const text = 'step 1/4 ok\nstep 2/4 compiling\nstep 3/4 linking';
    return CommandTaskOutput(
      current,
      const TaskOutputPage(
        text: text,
        nextOffset: 47,
        oldestOffset: 0,
        totalBytes: 47,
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

class _FakeRuns implements AgentRunRepository {
  @override
  Future<List<RecoveredRun>> recover({
    bool afterRestart = false,
    String? activeRunId,
  }) async => const [];

  @override
  Stream<AgentRun?> watchById(String id) => Stream.value(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequests implements ModelRequestRepository {
  @override
  Stream<List<ModelRequestRecord>> watch(String conversationId) =>
      Stream.value(const []);

  @override
  Future<List<ModelRequestRecord>> list(String conversationId) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSummaries implements AgentContextRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeKeys extends SecureKeyStorage {
  _FakeKeys() : super(FakeSecureStorage());
}

void main() {
  const convId = 'perf-conv-1';
  const workspace = WorkspaceSnapshot(
    id: 'ws-perf',
    name: 'perf',
    rootPath: '/tmp/perf',
    environmentRoot: '/tmp/ubuntu',
    environmentRevision: 'rev-1',
  );
  final profile = ProviderProfile(
    id: 'perf-profile',
    name: 'PerfProvider',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://example.com/v1',
    defaultModel: 'claude-sonnet-4-2026',
    createdAt: DateTime(2026),
  );

  test('Benchmark 1: 真实加密 SQLite 1000 条消息 watchThread 与 visibleMessages 耗时', () async {
    final dir = Directory.systemTemp.createTempSync('phase_perf_db');
    final db = openAppDatabase(
      path: p.join(dir.path, 'perf.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    addTearDown(() async {
      await db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final workspaces = WorkspaceRepository(db, dir);
    final repo = ConversationRepository(db, workspaces: workspaces);
    final requestsRepo = ModelRequestRepository(db);
    final conv = await repo.createConversation(title: '超长性能压测会话');
    final generated = buildRichUltraLongHistory(
      conversationId: conv.id,
      count: 1000,
      includeToolCalls: false,
    );

    // 批量写入 1000 条消息 + 500 条带大 contextSnapshot 的 model_requests
    await db.transaction(() async {
      for (final msg in generated.messages) {
        await repo.appendMessage(msg);
        if (msg.role == ChatRole.assistant) {
          await requestsRepo.prepare(
            ModelRequestRecord(
              id: 'req-${msg.id}',
              conversationId: conv.id,
              runId: msg.runId,
              logicalTurn: 1,
              attemptIndex: 1,
              profileId: 'p1',
              protocol: 'openaiCompletions',
              requestedModelId: 'claude-sonnet-4-2026',
              assistantMessageId: msg.id,
              contextSnapshot: {
                'algorithmVersion': 1,
                'messageIds': List.generate(80, (k) => 'msg-$k'),
                'padding': 'x' * 2048,
              },
              createdAt: msg.createdAt,
            ),
          );
        }
      }
    });

    final swInitial = Stopwatch()..start();
    final stream = repo.watchThread(conv.id).asBroadcastStream();
    final first = await stream.first;
    swInitial.stop();
    expect(first, isNotNull);
    expect(first!.branch.length, 1000);

    // 模拟流式期间单条消息更新 5 次，测量 watchThread 每次重发射耗时 + 对象复用率
    final updateLatencies = <double>[];
    var identicalReused = 0;
    ConversationThread previous = first;
    final lastMsg = first.branch.last;

    for (var step = 0; step < 5; step++) {
      final nextFuture = stream.first;
      final sw = Stopwatch()..start();
      await repo.updateMessage(
        messageId: lastMsg.id,
        parts: [TextPart(text: '流式更新第 $step 次内容')],
        status: MessageStatus.streaming,
      );
      final updated = await nextFuture;
      sw.stop();
      updateLatencies.add(sw.elapsedMicroseconds / 1000.0);
      if (step == 0 && updated != null) {
        for (var i = 0; i < 999; i++) {
          if (identical(previous.branch[i], updated.branch[i])) {
            identicalReused++;
          }
        }
      }
      if (updated != null) previous = updated;
    }

    // 测量 visibleMessages 与 ChatProjectionCache 连续调用 20 次耗时（1000 条消息）
    final projLatencies = <double>[];
    final cachedProjLatencies = <double>[];
    final projectionCache = ChatProjectionCache();
    const idleState = ChatState();
    List<ChatMessage>? firstCachedList;
    var cachedIdenticalHits = 0;
    for (var i = 0; i < 20; i++) {
      final sw = Stopwatch()..start();
      final list = visibleMessages(previous, idleState);
      sw.stop();
      expect(list.length, greaterThan(500));
      projLatencies.add(sw.elapsedMicroseconds / 1000.0);

      final swCached = Stopwatch()..start();
      final cachedList = projectionCache.resolve(previous, idleState);
      swCached.stop();
      expect(cachedList.length, list.length);
      if (firstCachedList == null) {
        firstCachedList = cachedList;
      } else if (identical(cachedList, firstCachedList)) {
        cachedIdenticalHits++;
      }
      cachedProjLatencies.add(swCached.elapsedMicroseconds / 1000.0);
    }

    final updateStats = _summarizeMs(updateLatencies);
    final projStats = _summarizeMs(projLatencies);
    final cachedProjStats = _summarizeMs(cachedProjLatencies);
    final warmCacheHitStats = _summarizeMs(
      cachedProjLatencies.skip(1).toList(),
    );
    debugPrint(
      '[BENCH-1 DB/Proj 1000 msgs] '
      'initial=${(swInitial.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
      'updateWatch avg=${updateStats.avgMs.toStringAsFixed(2)}ms max=${updateStats.maxMs.toStringAsFixed(2)}ms | '
      'reused=$identicalReused/999 | '
      'visibleMessages avg=${projStats.avgMs.toStringAsFixed(2)}ms | '
      'projectionCache avg=${cachedProjStats.avgMs.toStringAsFixed(4)}ms '
      'warmAvg=${warmCacheHitStats.avgMs.toStringAsFixed(4)}ms',
    );
    expect(identicalReused, 999);
    expect(cachedIdenticalHits, 19);
    // 命中缓存的复用为 O(1) 引用返回；只对温命中校验宽松上限，避免首次冷计算与 CI GC 抖动误报。
    expect(warmCacheHitStats.avgMs, lessThan(5.0));
  });

  testWidgets('Benchmark 2: 1000 条丰富 Markdown+代码+表格消息列表打开与高速上下滚动', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final history = buildRichUltraLongHistory(
      conversationId: convId,
      count: 1000,
      includeToolCalls: false,
    );

    final swOpen = Stopwatch()..start();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTranscript(
            conversationId: convId,
            messages: history.messages,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    swOpen.stop();

    final listFinder = find.byKey(const ValueKey('transcript-$convId'));
    final scrollView = tester.widget<ScrollView>(listFinder);
    final controller = scrollView.controller!;
    expect(controller.position.extentAfter, lessThan(2));
    final mountedAtTail = find.byType(MessageBubble).evaluate().length;

    // 连续高速向上回看 40 帧（冷入视口），再向下滚回 40 帧（二次回访）
    final upTimes = <double>[];
    final downTimes = <double>[];
    for (var i = 0; i < 40; i++) {
      final sw = Stopwatch()..start();
      controller.jumpTo(
        (controller.position.pixels - 360).clamp(
          controller.position.minScrollExtent,
          controller.position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      upTimes.add(sw.elapsedMicroseconds / 1000.0);
    }
    for (var i = 0; i < 40; i++) {
      final sw = Stopwatch()..start();
      controller.jumpTo(
        (controller.position.pixels + 360).clamp(
          controller.position.minScrollExtent,
          controller.position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      downTimes.add(sw.elapsedMicroseconds / 1000.0);
    }

    final upStats = _summarizeMs(upTimes);
    final downStats = _summarizeMs(downTimes);
    final stats = _summarizeMs([...upTimes, ...downTimes]);
    debugPrint(
      '[BENCH-2 Transcript 1000 rich msgs] '
      'open=${(swOpen.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
      'mountedBubbles=$mountedAtTail | '
      'up40 avg=${upStats.avgMs.toStringAsFixed(2)}ms max=${upStats.maxMs.toStringAsFixed(2)}ms | '
      'down40 avg=${downStats.avgMs.toStringAsFixed(2)}ms max=${downStats.maxMs.toStringAsFixed(2)}ms | '
      'all80 avg=${stats.avgMs.toStringAsFixed(2)}ms p95=${stats.p95Ms.toStringAsFixed(2)}ms max=${stats.maxMs.toStringAsFixed(2)}ms',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Benchmark 3: 超大单条 Markdown 消息（20 条 × ~1万字）滚动流畅度', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final history = buildRichUltraLongHistory(
      conversationId: convId,
      count: 40,
      includeToolCalls: false,
      giantMessages: true,
    );

    final swOpen = Stopwatch()..start();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTranscript(
            conversationId: convId,
            messages: history.messages,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    swOpen.stop();

    final listFinder = find.byKey(const ValueKey('transcript-$convId'));
    final controller = tester.widget<ScrollView>(listFinder).controller!;

    final upTimes = <double>[];
    final downTimes = <double>[];
    for (var i = 0; i < 50; i++) {
      final sw = Stopwatch()..start();
      controller.jumpTo(
        (controller.position.pixels - 450).clamp(
          controller.position.minScrollExtent,
          controller.position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      upTimes.add(sw.elapsedMicroseconds / 1000.0);
    }
    for (var i = 0; i < 50; i++) {
      final sw = Stopwatch()..start();
      controller.jumpTo(
        (controller.position.pixels + 450).clamp(
          controller.position.minScrollExtent,
          controller.position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      downTimes.add(sw.elapsedMicroseconds / 1000.0);
    }

    final upStats = _summarizeMs(upTimes);
    final downStats = _summarizeMs(downTimes);
    final stats = _summarizeMs([...upTimes, ...downTimes]);
    debugPrint(
      '[BENCH-3 Giant Messages 40x10k] '
      'open=${(swOpen.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
      'up50 avg=${upStats.avgMs.toStringAsFixed(2)}ms max=${upStats.maxMs.toStringAsFixed(2)}ms | '
      'down50 avg=${downStats.avgMs.toStringAsFixed(2)}ms max=${downStats.maxMs.toStringAsFixed(2)}ms | '
      'all100 avg=${stats.avgMs.toStringAsFixed(2)}ms p95=${stats.p95Ms.toStringAsFixed(2)}ms max=${stats.maxMs.toStringAsFixed(2)}ms',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Benchmark 4: 完整 ChatPage (500条消息 + 6个后台任务) 展开/收起任务面板动画与输出刷新性能', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final tempDir = Directory.systemTemp.createTempSync('phase_perf_page');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final history = buildRichUltraLongHistory(
      conversationId: convId,
      count: 500,
      includeToolCalls: true,
    );
    final conversation = Conversation(
      id: convId,
      title: '500条消息+后台任务压测',
      currentMessageId: history.messages.last.id,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final repo = _PerfConversationRepository(conversation, history.messages);
    final toolRepo = _PerfToolCallRepository(history.toolCalls);
    final tasks = List.generate(
      6,
      (i) => CommandTask(
        id: 'bg-task-$i',
        conversationId: convId,
        workspace: workspace,
        title: '后台构建任务 #$i',
        command:
            'python3 -u build_pipeline.py --worker=$i --mode=release --verbose',
        cwd: '/workspace',
        status: CommandTaskStatus.running,
        createdAt: DateTime.now().subtract(Duration(seconds: 30 + i * 7)),
        startedAt: DateTime.now().subtract(Duration(seconds: 29 + i * 7)),
      ),
    );
    final taskController = _PerfCommandTaskController(tasks);

    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => const ChatPage())],
    );

    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          modelCatalogProvider.overrideWith((_) async => ModelCatalog.empty),
          sharedPreferencesProvider.overrideWith((_) => preferences),
          attachmentStorageProvider.overrideWith(
            (_) => AttachmentStorage(Directory(p.join(tempDir.path, 'att'))),
          ),
          conversationRepositoryProvider.overrideWith((_) => repo),
          agentRunRepositoryProvider.overrideWith((_) => _FakeRuns()),
          modelRequestRepositoryProvider.overrideWith((_) => _FakeRequests()),
          agentContextRepositoryProvider.overrideWith((_) => _FakeSummaries()),
          contextPreviewProvider.overrideWith((_, _) async => null),
          toolCallRepositoryProvider.overrideWith((_) => toolRepo),
          assistantRepositoryProvider.overrideWith((_) => MemoryAssistants()),
          providerProfilesProvider.overrideWith((_) => Stream.value([profile])),
          secureKeyStorageProvider.overrideWith((_) => _FakeKeys()),
          commandTaskControllerProvider.overrideWith(() => taskController),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light(),
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: false),
            child: AppMotionTheme(child: child!),
          ),
        ),
      ),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatPage)),
    );
    container.read(activeConversationProvider.notifier).open(convId);
    await tester.pumpAndSettle();

    // 确认工具条后台任务入口可见
    final chip = find.byKey(const ValueKey('chat-background-tasks-chip'));
    expect(chip, findsOneWidget);

    // 统计动画期间 ChatPage / ChatTranscript / MessageBubble 的 rebuild 次数
    var chatPageRebuilds = 0;
    var transcriptRebuilds = 0;
    var bubbleRebuilds = 0;
    final previousOnBuild = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      if (builtOnce) {
        if (e.widget is ChatPage) chatPageRebuilds++;
        if (e.widget is ChatTranscript) transcriptRebuilds++;
        if (e.widget is MessageBubble) bubbleRebuilds++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previousOnBuild);

    // 1) 点击入口弹出底板并按 120Hz (8ms) 步进 48 帧测量（覆盖 380ms 标准弹簧）
    final expandFrames = <double>[];
    await tester.tap(chip);
    for (var frame = 0; frame < 48; frame++) {
      final sw = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      expandFrames.add(sw.elapsedMicroseconds / 1000.0);
    }
    expect(find.text('6 个运行中'), findsOneWidget);

    // 2) 展开与收起首行并测量 120Hz 帧耗时
    final warmExpandFrames = <double>[];
    await tester.tap(
      find.byKey(const ValueKey('background-task-row-bg-task-0')),
    );
    for (var frame = 0; frame < 36; frame++) {
      final sw = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      warmExpandFrames.add(sw.elapsedMicroseconds / 1000.0);
    }
    expect(
      find.byKey(const ValueKey('background-task-terminal-bg-task-0')),
      findsOneWidget,
    );

    final collapseFrames = <double>[];
    await tester.tap(find.byTooltip('关闭'));
    for (var frame = 0; frame < 36; frame++) {
      final sw = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      collapseFrames.add(sw.elapsedMicroseconds / 1000.0);
    }

    // 3) 模拟后台任务持续输出（20次 500ms flush），测量重建与帧耗时
    var outputPanelRebuilds = 0;
    var outputBubbleRebuilds = 0;
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      if (builtOnce) {
        if (e.widget is MessageBubble) outputBubbleRebuilds++;
        if (e.widget.runtimeType.toString().contains('BackgroundTasks')) {
          outputPanelRebuilds++;
        }
      }
    };
    final flushFrames = <double>[];
    for (var i = 0; i < 20; i++) {
      final sw = Stopwatch()..start();
      taskController.simulateOutputFlush();
      await tester.pump(const Duration(milliseconds: 16));
      sw.stop();
      flushFrames.add(sw.elapsedMicroseconds / 1000.0);
    }

    debugOnRebuildDirtyWidget = previousOnBuild;
    await tester.pumpWidget(const SizedBox.shrink());
    router.dispose();
    await repo.close();

    final expStats = _summarizeMs(expandFrames);
    final expAnimStats = _summarizeMs(expandFrames.skip(1).toList());
    final warmExpStats = _summarizeMs(warmExpandFrames);
    final colStats = _summarizeMs(collapseFrames);
    final flushStats = _summarizeMs(flushFrames);
    debugPrint(
      '[BENCH-4 ChatPage+Jobs 500 msgs] '
      'expand avg=${expStats.avgMs.toStringAsFixed(2)}ms '
      'frame0=${expandFrames.first.toStringAsFixed(2)}ms '
      'animAvg=${expAnimStats.avgMs.toStringAsFixed(2)}ms '
      'animMax=${expAnimStats.maxMs.toStringAsFixed(2)}ms | '
      'warmExpand avg=${warmExpStats.avgMs.toStringAsFixed(2)}ms '
      'max=${warmExpStats.maxMs.toStringAsFixed(2)}ms | '
      'collapse avg=${colStats.avgMs.toStringAsFixed(2)}ms max=${colStats.maxMs.toStringAsFixed(2)}ms | '
      'chatPageRebuilds=$chatPageRebuilds transcriptRebuilds=$transcriptRebuilds bubbleRebuilds=$bubbleRebuilds | '
      'outputFlush20 avg=${flushStats.avgMs.toStringAsFixed(2)}ms '
      'panelRebuilds=$outputPanelRebuilds bubbleRebuilds=$outputBubbleRebuilds',
    );
    expect(chatPageRebuilds, 0);
    expect(transcriptRebuilds, 0);
    expect(bubbleRebuilds, 0);
    expect(outputPanelRebuilds, 0);
    expect(outputBubbleRebuilds, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Benchmark 5: 500 条消息历史基础上进行 40 次高频流式增量更新', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final history = buildRichUltraLongHistory(
      conversationId: convId,
      count: 500,
      includeToolCalls: false,
    );
    final streamingMsg = ChatMessage(
      id: 'streaming-tail',
      conversationId: convId,
      parentId: history.messages.last.id,
      runId: 'run-live',
      role: ChatRole.assistant,
      status: MessageStatus.streaming,
      modelLabel: 'claude-sonnet-4-2026',
      parts: const [TextPart(text: '开始流式输出…')],
      createdAt: DateTime(2026, 2, 1),
    );
    final allMessages = [...history.messages, streamingMsg];

    final streamBuffer = StringBuffer('开始流式输出：\n\n');
    final notifier = ValueNotifier<List<ChatMessage>>(allMessages);
    addTearDown(notifier.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ValueListenableBuilder<List<ChatMessage>>(
            valueListenable: notifier,
            builder: (_, msgs, _) => ChatTranscript(
              conversationId: convId,
              messages: msgs,
              isGenerating: true,
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    var historicalBubbleRebuilds = 0;
    final previousOnBuild = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      if (builtOnce && e.widget is MessageBubble) {
        final msg = (e.widget as MessageBubble).message;
        if (msg.id != 'streaming-tail') historicalBubbleRebuilds++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previousOnBuild);

    final chunkTimes = <double>[];
    for (var i = 0; i < 40; i++) {
      streamBuffer.write(
        '第 $i 段流式增量内容，包含 `token_$i` 与 **重点说明**，并附上一段推理与公式 \$E = mc^2\$。\n\n',
      );
      final sw = Stopwatch()..start();
      notifier.value = [
        ...history.messages,
        streamingMsg.copyWith(parts: [TextPart(text: streamBuffer.toString())]),
      ];
      await tester.pump(const Duration(milliseconds: 50));
      sw.stop();
      chunkTimes.add(sw.elapsedMicroseconds / 1000.0);
    }

    debugOnRebuildDirtyWidget = previousOnBuild;
    final stats = _summarizeMs(chunkTimes);
    debugPrint(
      '[BENCH-5 Streaming on 500 msgs] '
      'chunks40 avg=${stats.avgMs.toStringAsFixed(2)}ms '
      'p95=${stats.p95Ms.toStringAsFixed(2)}ms '
      'max=${stats.maxMs.toStringAsFixed(2)}ms | '
      'historicalBubbleRebuilds=$historicalBubbleRebuilds',
    );
    expect(historicalBubbleRebuilds, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Benchmark 6: 5000 条超长消息极限压测（首屏 O(1) 打开 + 深度回看 + 一键回到底部）', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final history = buildRichUltraLongHistory(
      conversationId: convId,
      count: 5000,
      includeToolCalls: false,
    );

    final swOpen = Stopwatch()..start();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTranscript(
            conversationId: convId,
            messages: history.messages,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    swOpen.stop();

    final listFinder = find.byKey(const ValueKey('transcript-$convId'));
    final controller = tester.widget<ScrollView>(listFinder).controller!;
    expect(controller.position.extentAfter, lessThan(2));
    final mountedAtTail = find.byType(MessageBubble).evaluate().length;

    // 连续高速回看 60 帧
    final scrollFrames = <double>[];
    for (var i = 0; i < 60; i++) {
      final sw = Stopwatch()..start();
      controller.jumpTo(
        (controller.position.pixels - 420).clamp(
          controller.position.minScrollExtent,
          controller.position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      scrollFrames.add(sw.elapsedMicroseconds / 1000.0);
    }

    // 停稳等待“回到底部”按钮浮现，并测试一键返回底部耗时
    await tester.pump(ChatTranscript.returnButtonRevealDelay);
    await tester.pumpAndSettle();
    final returnBtn = find.byKey(const ValueKey('chat-scroll-to-bottom'));
    expect(returnBtn, findsOneWidget);

    final swReturn = Stopwatch()..start();
    await tester.tap(returnBtn);
    await tester.pumpAndSettle();
    swReturn.stop();

    expect(controller.position.extentAfter, lessThan(2));

    final stats = _summarizeMs(scrollFrames);
    debugPrint(
      '[BENCH-6 Ultra-Long 5000 msgs] '
      'open=${(swOpen.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
      'mountedBubbles=$mountedAtTail | '
      'scroll60 avg=${stats.avgMs.toStringAsFixed(2)}ms '
      'p95=${stats.p95Ms.toStringAsFixed(2)}ms '
      'max=${stats.maxMs.toStringAsFixed(2)}ms | '
      'returnToBottom=${(swReturn.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms',
    );
    expect(mountedAtTail, lessThan(20));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Benchmark 7: 真实 120Hz 手指连续滑动与高速惯性 Fling 帧率测试（1000 条丰富消息）', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final history = buildRichUltraLongHistory(
      conversationId: convId,
      count: 1000,
      includeToolCalls: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTranscript(
            conversationId: convId,
            messages: history.messages,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listFinder = find.byKey(const ValueKey('transcript-$convId'));
    final center = tester.getCenter(listFinder);

    // 真实手指高惯性上滑（向历史高速 Fling）并按 120Hz (8ms) 逐帧采样 60 帧
    await tester.flingFrom(center, const Offset(0, 500), 4200);
    final flingFrames = <double>[];
    for (var i = 0; i < 60; i++) {
      final sw = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 8));
      sw.stop();
      flingFrames.add(sw.elapsedMicroseconds / 1000.0);
    }
    await tester.pumpAndSettle();

    // 停止滚动后，可见助手消息应自动挂好 SelectionArea 随时响应首次长按选择
    expect(find.byType(SelectionArea), findsWidgets);

    final stats = _summarizeMs(flingFrames);
    debugPrint(
      '[BENCH-7 Real 120Hz Fling 1000 rich msgs] '
      'fling60 avg=${stats.avgMs.toStringAsFixed(2)}ms '
      'p95=${stats.p95Ms.toStringAsFixed(2)}ms '
      'max=${stats.maxMs.toStringAsFixed(2)}ms',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Benchmark 8: 超长上下文 + 80 步滚动窗口 + 巨型工具调用（5000 行终端 / 2000 行 Diff / 5 万字思考）极限流畅度压测',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final history = buildRichUltraLongHistory(
        conversationId: convId,
        count: 1000,
        includeToolCalls: false,
      );

      final baseTime = DateTime(2026, 12, 7, 19, 0);
      final giantThinking =
          '### 巨型推理链路\n${List.generate(1200, (i) => '推理分析第 $i 行：排查并发刷新、缓存命中率、列表虚拟化与单帧耗时边界条件。').join('\n')}';
      expect(giantThinking.length, greaterThan(45000));

      final giantShellStdout = List.generate(
        5000,
        (i) =>
            '00:${(i ~/ 60).toString().padLeft(2, '0')} +$i: test_case_$i passed',
      ).join('\n');
      final giantDiffOld = List.generate(
        1000,
        (i) => 'final oldValue$i = $i;',
      ).join('\n');
      final giantDiffNew = List.generate(
        2000,
        (i) => 'final newValue$i = ${i * 2};',
      ).join('\n');
      final giantReadOutput = List.generate(
        2000,
        (i) => 'void handler$i(int x) => print(x + $i);',
      ).join('\n');

      final toolRecords = <String, ToolCallRecord>{};
      final parts = <MessagePart>[];

      for (var i = 0; i < 76; i++) {
        if (i.isEven) {
          parts.add(
            ReasoningPart(
              publicText: '### 步骤 $i\n分析第 $i 轮状态切换。',
              durationMs: 1200,
              startedAt: baseTime.add(Duration(seconds: i)),
            ),
          );
        } else {
          final id = 'step-tc-$i';
          parts.add(ToolCallPart(toolCallId: id));
          toolRecords[id] = ToolCallRecord(
            id: id,
            runId: 'run-giant',
            assistantMessageId: 'a-giant',
            toolName: 'shell',
            arguments: {'command': 'echo step_$i', 'description': '步骤 $i'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: '{"stdout":"ok $i","stderr":"","exitCode":0}',
            createdAt: baseTime.add(Duration(seconds: i)),
            finishedAt: baseTime.add(Duration(seconds: i + 1)),
          );
        }
      }

      // 最后 4 条留在滚动窗口内：5 万字思考 + 5000 行 shell + 2000 行 diff + 2000 行 read_file。
      parts.add(
        ReasoningPart(
          publicText: giantThinking,
          durationMs: 8000,
          startedAt: baseTime.add(const Duration(seconds: 76)),
        ),
      );
      parts.add(const ToolCallPart(toolCallId: 'giant-shell'));
      toolRecords['giant-shell'] = ToolCallRecord(
        id: 'giant-shell',
        runId: 'run-giant',
        assistantMessageId: 'a-giant',
        toolName: 'shell',
        arguments: const {
          'command': 'flutter test --reporter expanded',
          'description': '运行全量 5000 行日志测试',
        },
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result:
            '{"stdout":"${giantShellStdout.replaceAll('\n', '\\n')}","stderr":"","exitCode":0}',
        createdAt: baseTime.add(const Duration(seconds: 77)),
        finishedAt: baseTime.add(const Duration(seconds: 78)),
      );
      parts.add(const ToolCallPart(toolCallId: 'giant-edit'));
      toolRecords['giant-edit'] = ToolCallRecord(
        id: 'giant-edit',
        runId: 'run-giant',
        assistantMessageId: 'a-giant',
        toolName: 'edit_file',
        arguments: {
          'path': 'lib/features/chat/giant_generated.dart',
          'edits': [
            {'oldText': giantDiffOld, 'newText': giantDiffNew},
          ],
        },
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: '已替换 1 处文本。',
        createdAt: baseTime.add(const Duration(seconds: 78)),
        finishedAt: baseTime.add(const Duration(seconds: 79)),
      );
      parts.add(const ToolCallPart(toolCallId: 'giant-read'));
      toolRecords['giant-read'] = ToolCallRecord(
        id: 'giant-read',
        runId: 'run-giant',
        assistantMessageId: 'a-giant',
        toolName: 'read_file',
        arguments: const {'path': 'lib/features/chat/giant_source.dart'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: giantReadOutput,
        createdAt: baseTime.add(const Duration(seconds: 79)),
        finishedAt: baseTime.add(const Duration(seconds: 80)),
      );

      final giantMsg = ChatMessage(
        id: 'a-giant',
        conversationId: convId,
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        parts: parts,
        createdAt: baseTime,
      );

      final notifier = ValueNotifier<List<ChatMessage>>([
        ...history.messages,
        giantMsg.copyWith(parts: parts.sublist(0, 20)),
      ]);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _PerfToolCallRepository(toolRecords),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: notifier,
                builder: (_, msgs, _) => ChatTranscript(
                  conversationId: convId,
                  messages: msgs,
                  isGenerating: true,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      var historicalBubbleRebuilds = 0;
      final previousOnBuild = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (!builtOnce) return;
        final widget = element.widget;
        if (widget is MessageBubble && widget.message.id != 'a-giant') {
          historicalBubbleRebuilds++;
        }
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousOnBuild);

      // 逐步推进至 80 步（包含巨型思考/终端/Diff/读取进入窗口），测量每步更新与帧耗时。
      final stepFrames = <double>[];
      for (var end = 24; end <= parts.length; end += 4) {
        final sw = Stopwatch()..start();
        notifier.value = [
          ...history.messages,
          giantMsg.copyWith(parts: parts.sublist(0, end)),
        ];
        await tester.pump(const Duration(milliseconds: 32));
        sw.stop();
        stepFrames.add(sw.elapsedMicroseconds / 1000.0);
      }

      // 等退场与珠子飞行全部落定。
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 32));
      }

      // 钉住巨型 5000 行终端与 2000 行 Diff，验证虚拟化展开单帧流畅不卡死。
      final swPinShell = Stopwatch()..start();
      await tester.tap(find.byKey(const ValueKey('tool-toggle-giant-shell')));
      await tester.pump(const Duration(milliseconds: 50));
      swPinShell.stop();

      final swPinEdit = Stopwatch()..start();
      await tester.tap(find.byKey(const ValueKey('tool-toggle-giant-edit')));
      await tester.pump(const Duration(milliseconds: 50));
      swPinEdit.stop();

      debugOnRebuildDirtyWidget = previousOnBuild;
      final stats = _summarizeMs(stepFrames);
      debugPrint(
        '[BENCH-8 1000 msgs + 80-step Rolling Window + Giant Tools] '
        'steps avg=${stats.avgMs.toStringAsFixed(2)}ms '
        'p95=${stats.p95Ms.toStringAsFixed(2)}ms '
        'max=${stats.maxMs.toStringAsFixed(2)}ms | '
        'pin5000Shell=${(swPinShell.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms '
        'pin2000Diff=${(swPinEdit.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
        'historicalBubbleRebuilds=$historicalBubbleRebuilds',
      );

      expect(historicalBubbleRebuilds, 0);
      // 活跃窗口严格裁剪为 O(W)，不会挂载全部 80 条。
      expect(find.byType(MessageBubble).evaluate().length, lessThan(20));
      expect(swPinShell.elapsedMilliseconds, lessThan(500));
      expect(swPinEdit.elapsedMilliseconds, lessThan(500));
      expect(tester.takeException(), isNull);
    },
  );
}
