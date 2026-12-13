import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';

import '../../tools/tool_loop_harness.dart';

void main() {
  test('Responses 工具闭环写库后，下一轮逐项保留前缀、原输出和参数排版', () async {
    final echo = RecordingTool(
      name: 'echo',
      schema: const {
        'type': 'object',
        'properties': {
          'value': {'type': 'string'},
        },
        'additionalProperties': false,
      },
    );
    final harness = await ToolLoopHarness.create(
      protocol: ApiProtocol.openaiResponses,
      registry: ToolRegistry([echo]),
    );
    const output = [
      {
        'type': 'reasoning',
        'id': 'rs_a',
        'encrypted_content': 'opaque',
        'summary': [],
      },
      {
        'type': 'message',
        'id': 'msg_a',
        'role': 'assistant',
        'phase': 'commentary',
        'status': 'completed',
        'content': [
          {'type': 'output_text', 'text': '执行工具', 'annotations': []},
        ],
      },
      {
        'type': 'function_call',
        'id': 'fc_a',
        'call_id': 'call_a',
        'name': 'echo',
        'arguments': '{"value": "A"}',
        'status': 'completed',
      },
    ];
    final data = jsonEncode({
      'type': 'response.completed',
      'response': {'output': output},
    });
    harness.provider.turns.addAll([
      ResponsesSseDecoder.decode(Stream.value(utf8.encode('data: $data\n\n'))),
      textTurn('结束'),
    ]);

    await harness.controller().send('开始');
    expect(echo.executions.single, {'value': 'A'});
    final requests = harness.provider.requests;
    expect(requests, hasLength(2));
    expect(requests.first.cacheScope, isNotEmpty);
    expect(requests.last.cacheScope, requests.first.cacheScope);
    final first = requests.first.preparedPayload!;
    final second = requests.last.preparedPayload!;
    expect(second['tools'], first['tools']);
    expect(second['input'], [
      ...first['input'] as List,
      ...output,
      {'type': 'function_call_output', 'call_id': 'call_a', 'output': '已执行'},
    ]);
  });
}
