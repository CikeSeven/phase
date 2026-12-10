import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';
import 'package:phase/providers/tool_result_images.dart';

void main() {
  late Directory tempDir;
  late String sampleImagePath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('visual_retention_test_');
    sampleImagePath = '${tempDir.path}/sample.jpg';
    final bytes = img.encodeJpg(img.Image(width: 4, height: 4), quality: 85);
    await File(sampleImagePath).writeAsBytes(bytes);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Attachment makeImage(String id, {String? name, int size = 100 * 1024}) =>
      Attachment(
        id: id,
        conversationId: 'conv-1',
        kind: AttachmentKind.image,
        name: name ?? 'screen-$id.jpg',
        mimeType: 'image/jpeg',
        localPath: sampleImagePath,
        size: size,
        createdAt: DateTime(2026),
      );

  List<ResolvedMessage> buildVisualHistory(
    int turnCount, {
    int sizePerImage = 100 * 1024,
  }) {
    final messages = <ResolvedMessage>[
      const ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: 'u0',
        parts: [ResolvedText('浏览多屏页面')],
      ),
    ];
    for (var i = 1; i <= turnCount; i++) {
      final callId = 'call_$i';
      final turnId = 'asst_$i';
      messages.add(
        ResolvedMessage(
          role: ChatRole.assistant,
          sourceMessageId: turnId,
          parts: [
            ResolvedToolCall(
              callId: callId,
              toolName: 'perform_gestures',
              arguments: const {'actions': []},
            ),
          ],
        ),
      );
      messages.add(
        ResolvedMessage(
          role: ChatRole.tool,
          sourceMessageId: 'tool_$i',
          parts: [
            ResolvedToolResult(
              callId: callId,
              content: '{"step":$i}',
              visualImageTurnId: turnId,
              images: [makeImage('img_$i', size: sizePerImage)],
            ),
          ],
        ),
      );
    }
    return messages;
  }

  List<String> retainedCalls(List<ResolvedMessage> messages) => [
    for (final result
        in messages.expand((m) => m.parts).whereType<ResolvedToolResult>())
      if (result.images.isNotEmpty) result.callId,
  ];

  List<String> omittedCalls(List<ResolvedMessage> messages) => [
    for (final result
        in messages.expand((m) => m.parts).whereType<ResolvedToolResult>())
      if (result.omittedImages.isNotEmpty) result.callId,
  ];

  test('默认阶梯高水位策略在 1..6 轮全留，第 7 轮批量淘汰 4 轮，且 7..10 轮前缀稳定', () {
    // 1..6 轮全部保留，不触发任何淘汰。
    for (var n = 1; n <= 6; n++) {
      final projected = projectVisualToolImages(buildVisualHistory(n));
      expect(retainedCalls(projected), [
        for (var i = 1; i <= n; i++) 'call_$i',
      ]);
      expect(omittedCalls(projected), isEmpty);
    }

    // 第 7 轮一次性淘汰 1..4，保留 5..7；第 8..10 轮淘汰集合保持 1..4 不变。
    for (var n = 7; n <= 10; n++) {
      final projected = projectVisualToolImages(buildVisualHistory(n));
      expect(omittedCalls(projected), ['call_1', 'call_2', 'call_3', 'call_4']);
      expect(retainedCalls(projected), [
        for (var i = 5; i <= n; i++) 'call_$i',
      ]);
    }

    // 第 11 轮批量推进到淘汰 1..8，保留 9..11。
    final projected11 = projectVisualToolImages(buildVisualHistory(11));
    expect(omittedCalls(projected11), [for (var i = 1; i <= 8; i++) 'call_$i']);
    expect(retainedCalls(projected11), ['call_9', 'call_10', 'call_11']);
  });

  test('投影函数幂等且支持对历史前缀精确还原当时的发送集合', () {
    final full = projectVisualToolImages(buildVisualHistory(8));
    expect(retainedCalls(full), ['call_5', 'call_6', 'call_7', 'call_8']);

    // 对已投影结果重复调用保持不变。
    expect(retainedCalls(projectVisualToolImages(full)), [
      'call_5',
      'call_6',
      'call_7',
      'call_8',
    ]);

    // 截取前 5 轮（1 条 user + 5 * 2 条消息 = 11 条）重新投影，应还原为 1..5 全留。
    final prefix = projectVisualToolImages(full.sublist(0, 11));
    expect(retainedCalls(prefix), [
      'call_1',
      'call_2',
      'call_3',
      'call_4',
      'call_5',
    ]);
    expect(omittedCalls(prefix), isEmpty);
  });

  test('字节高水位触发时淘汰最旧轮次至低水位，且始终至少保留最新 1 轮', () {
    // 每轮 1.5 MiB，4 轮共 6 MiB > 4 MiB 高水位，应回落至 <= 3 MiB（保留最后 2 轮共 3 MiB）。
    final heavy = projectVisualToolImages(
      buildVisualHistory(4, sizePerImage: 1536 * 1024),
    );
    expect(omittedCalls(heavy), ['call_1', 'call_2']);
    expect(retainedCalls(heavy), ['call_3', 'call_4']);

    // 即使单张超过 4 MiB，也必须至少保留最新 1 轮。
    final huge = projectVisualToolImages(
      buildVisualHistory(3, sizePerImage: 5 * 1024 * 1024),
    );
    expect(omittedCalls(huge), ['call_1', 'call_2']);
    expect(retainedCalls(huge), ['call_3']);
  });

  test('minimal 策略与 hasReducibleVisualToolImages 用于 413 降级判定', () {
    final stepped = projectVisualToolImages(buildVisualHistory(4));
    expect(hasReducibleVisualToolImages(stepped), isTrue);

    final minimal = projectVisualToolImages(
      stepped,
      policy: VisualImageRetentionPolicy.minimal,
    );
    expect(retainedCalls(minimal), ['call_4']);
    expect(omittedCalls(minimal), ['call_1', 'call_2', 'call_3']);
    expect(hasReducibleVisualToolImages(minimal), isFalse);
  });

  test('四个协议适配层对被省略的历史截图均附加显式占位文本，保留轮次不附加', () async {
    final projected = projectVisualToolImages(buildVisualHistory(7));
    final request = ChatRequest(modelId: 'gemini-3-flash', messages: projected);

    // 1. OpenAI Responses
    final responsesPayload = await buildResponsesPayload(request);
    final responsesOutputs = (responsesPayload['input'] as List)
        .whereType<Map>()
        .where((item) => item['type'] == 'function_call_output')
        .toList();
    final respOld = responsesOutputs.firstWhere(
      (e) => e['call_id'] == 'call_1',
    );
    final respKept = responsesOutputs.firstWhere(
      (e) => e['call_id'] == 'call_7',
    );
    expect(respOld['output'], isA<String>());
    expect(respOld['output'], contains('[历史截图已省略：screen-img_1.jpg'));
    expect(respKept['output'], isA<List>());
    expect(
      (respKept['output'] as List).first['text'],
      isNot(contains('历史截图已省略')),
    );

    // 2. OpenAI Chat Completions
    final completionsPayload = await buildCompletionsPayload(
      request,
      compat: const OpenAiCompat(),
    );
    final compTools = (completionsPayload['messages'] as List)
        .whereType<Map>()
        .where((m) => m['role'] == 'tool')
        .toList();
    final compOld = compTools.firstWhere((e) => e['tool_call_id'] == 'call_1');
    final compKept = compTools.firstWhere((e) => e['tool_call_id'] == 'call_7');
    expect(compOld['content'], contains('[历史截图已省略：screen-img_1.jpg'));
    expect(compKept['content'], isNot(contains('历史截图已省略')));

    // 3. Anthropic Messages
    final anthropicPayload = await buildAnthropicPayload(request);
    final anthToolResults = (anthropicPayload['messages'] as List)
        .whereType<Map>()
        .expand((m) => (m['content'] as List).whereType<Map>())
        .where((b) => b['type'] == 'tool_result')
        .toList();
    final anthOld = anthToolResults.firstWhere(
      (e) => e['tool_use_id'] == 'call_1',
    );
    final anthKept = anthToolResults.firstWhere(
      (e) => e['tool_use_id'] == 'call_7',
    );
    expect(anthOld['content'], contains('[历史截图已省略：screen-img_1.jpg'));
    expect(anthKept['content'], isA<List>());
    expect(
      (anthKept['content'] as List).first['text'],
      isNot(contains('历史截图已省略')),
    );

    // 4. Google Generative AI (Gemini 3+ 原生多模态 & Gemini 2.x 展开模式)
    for (final modelId in const ['gemini-3-pro', 'gemini-2.5-pro']) {
      final googlePayload = await buildGooglePayload(
        ChatRequest(modelId: modelId, messages: projected),
      );
      final fnResponses = (googlePayload['contents'] as List)
          .whereType<Map>()
          .expand((c) => (c['parts'] as List).whereType<Map>())
          .map((p) => p['functionResponse'])
          .whereType<Map>()
          .toList();
      expect(
        fnResponses.first['response']['result'],
        contains('[历史截图已省略：screen-img_1.jpg'),
      );
      expect(
        fnResponses.last['response']['result'],
        isNot(contains('历史截图已省略')),
      );
    }
  });
}
