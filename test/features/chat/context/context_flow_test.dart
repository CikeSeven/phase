import 'package:phase/data/models/token_usage.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/features/chat/context/history_resolver.dart';
import 'package:phase/features/tools/tool.dart';

import '../../tools/tool_loop_harness.dart';

Future<ToolLoopHarness> longConversation() async {
  final h = await ToolLoopHarness.create(
    registry: ToolRegistry([]),
    models: const [
      // 按校准后的真实 Token 估算，14200 窗口保证第 2 轮低于 0.8 触发线、
      // 第 3 轮落在触发线与预算上限之间且首轮完整纳入摘要。
      ProfileModel(id: 'model-a', contextWindow: 14200, maxOutputTokens: 1000),
    ],
  );
  h.provider.turns.addAll([
    textTurn('old ' * 4300),
    textTurn('recent ' * 2000),
  ]);
  await h.controller().send('约束：不要付费或重复外部动作');
  await h.controller().send('继续保留此要求');
  return h;
}

void main() {
  test('长会话自动摘要来源、覆盖范围、独立 API 用量与历史不变', () async {
    final h = await longConversation();
    final before = await h.branch();
    h.provider.turns.addAll([
      Stream.fromIterable([
        ...(await textTurn(
          '约束：不要付费或重复外部动作。先前背景的简洁结论',
        ).toList()).where((c) => c is! ResponseEnd),
        const UsageChunk(
          usage: TokenUsage(promptTokens: 2100, outputTokens: 20),
        ),
        const ResponseEnd(),
      ]),
      textTurn('按原约束执行后续任务'),
    ]);
    await h.controller().send('现在继续');
    expect(h.provider.requests, hasLength(4));
    final summaryRequest = h.provider.requests[2];
    expect(summaryRequest.tools, isEmpty);
    expect(summaryRequest.systemPrompt, contains('历史'));
    final stored = await AgentContextRepository(h.database)
        .list(h.conversationId()!);
    expect(stored, hasLength(1));
    expect(stored.single.status, SummaryStatus.completed);
    final dialogueBefore = before
        .where((m) => m.role != ChatRole.system)
        .toList();
    expect(
      stored.single.coveredMessageIds,
      dialogueBefore.take(2).map((m) => m.id),
    );
    expect(stored.single.usage?.promptTokens, 2100);
    final answerRequest = h.provider.requests.last;
    final texts = answerRequest.messages
        .expand((m) => m.parts)
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .join();
    expect(texts, contains('不要付费或重复外部动作'));
    expect(texts, contains('recent '));
    expect(texts, contains('简洁结论'));
    expect(texts, isNot(contains('old ' * 100)));
    expect((await h.latestRun()).modelAttemptCount, 1);
    expect(
      (await h.branch()).take(before.length).map((m) => m.text),
      before.map((m) => m.text),
    );
    expect(await MemoryRepository(h.database).watch().first, isEmpty);
  });

  test('摘要失败只请求一次，原历史仍在预算内则继续聊天', () async {
    final h = await longConversation();
    h.provider.turns.addAll([
      Stream<ChatChunk>.error(Exception('fixture summary failure')),
      textTurn('原上下文回答'),
    ]);
    await h.controller().send('继续');
    expect(h.provider.requests, hasLength(4));
    expect(
      (await AgentContextRepository(h.database).list(h.conversationId()!))
          .single
          .status,
      SummaryStatus.failed,
    );
    expect(
      h.provider.requests.last.messages
          .expand((m) => m.parts)
          .whereType<ResolvedText>()
          .map((p) => p.text)
          .join(),
      contains('old '),
    );
    expect((await h.latestRun()).status, RunStatus.completed);
  });

  test('超限的当前输入不裁剪或暗改参数，保存可见失败且没有模型请求', () async {
    final h = await ToolLoopHarness.create(
      registry: ToolRegistry([]),
      models: const [
        ProfileModel(id: 'model-a', contextWindow: 6000, maxOutputTokens: 1000),
      ],
    );
    await h.controller().send('不能丢弃的约束' * 1000);
    expect(h.provider.requests, isEmpty);
    final run = await h.latestRun();
    expect(run.status, RunStatus.failed);
    expect(run.finishReason, RunFinishReason.contextLimit);
    expect(run.modelAttemptCount, 0);
    expect((await h.branch()).last.text, contains('上下文超出本地预算'));
  });

  test('摘要过程中停止保留历史与取消记录，不进入聊天请求', () async {
    final h = await longConversation();
    final stream = StreamController<ChatChunk>();
    h.provider.turns.add(stream.stream);
    final sending = h.controller().send('继续');
    await h.waitUntil(
      () => h.state().summarizing && h.provider.requests.length == 3,
    );
    h.controller().stop();
    await sending.timeout(const Duration(seconds: 10));
    await stream.close();
    final summary = (await AgentContextRepository(
      h.database,
    ).list(h.conversationId()!)).single;
    expect(summary.status, SummaryStatus.cancelled);
    expect(
      (await (await h.runs()).getById(summary.runId!))!.status,
      RunStatus.stopped,
    );
    expect(h.provider.requests, hasLength(3));
    expect(h.state().isGenerating, isFalse);
    expect((await h.branch()).first.text, contains('约束'));
  });

  test('HistoryResolver 为用户发送的图片附件生成含 ID 与文件名的标签且不泄露本地路径', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry(const []));
    final tempDir = Directory.systemTemp.createTempSync('phase_img_ctx_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final imgFile = File('${tempDir.path}/88979.jpg')
      ..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xE0]);
    final attachment = Attachment(
      id: '1798300660123254_d33f4ef6',
      conversationId: 'c1',
      kind: AttachmentKind.image,
      name: '88979.jpg',
      mimeType: 'image/jpeg',
      size: 4,
      localPath: imgFile.path,
      createdAt: DateTime(2026, 12, 26),
    );
    final resolver = HistoryResolver(
      repository: await h.conversations(),
      runs: await h.runs(),
      profile: h.profile,
      registry: ToolRegistry(const []),
    );
    final resolved = await resolver.resolve(
      [
        ChatMessage(
          id: 'u-img-1',
          conversationId: 'c1',
          role: ChatRole.user,
          parts: [
            ImagePart(attachmentId: attachment.id),
            const TextPart(text: '按这张图画四格漫画'),
          ],
          createdAt: DateTime(2026, 12, 26),
        ),
      ],
      {attachment.id: attachment},
      currentModelId: 'model-a',
    );
    expect(resolved, hasLength(1));
    final parts = resolved.single.parts;
    expect(parts, hasLength(3));
    expect(parts[0], isA<ResolvedText>());
    final tag = (parts[0] as ResolvedText).text;
    expect(
      tag,
      '<attached_image id="1798300660123254_d33f4ef6" name="88979.jpg" />',
    );
    expect(tag, isNot(contains(tempDir.path)));
    expect(parts[1], isA<ResolvedImage>());
    expect((parts[1] as ResolvedImage).attachment.id, attachment.id);
    expect((parts[2] as ResolvedText).text, '按这张图画四格漫画');
  });
}
