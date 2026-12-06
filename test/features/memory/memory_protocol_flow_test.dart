import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/provider_factory.dart';

import '../mcp/mcp_model_fixtures.dart';
import '../tools/tool_loop_harness.dart';

void main() {
  for (final protocol in ApiProtocol.values) {
    test('${protocol.name} 真实适配器记忆写入 → 检索回填', () async {
      final gateway = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => gateway.close(force: true));
      final payloads = <Map<String, dynamic>>[];
      gateway.listen((request) async {
        payloads.add(
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>,
        );
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        request.response.write(switch (payloads.length) {
          1 => mcpCallSse(
            protocol,
            'write_memory',
            arguments: {'content': '喜欢月相记录', 'scope': 'assistant'},
            callId: 'write',
          ),
          2 => mcpCallSse(
            protocol,
            'read_memory',
            arguments: {'query': '月相'},
            callId: 'read',
          ),
          _ => mcpAnswerSse(protocol),
        });
        await request.response.close();
      });
      final h = await ToolLoopHarness.create(
        protocol: protocol,
        registry: ToolRegistry([]),
        factory: (profile, _) => buildAiProvider(
          profile.copyWith(
            baseUrl: 'http://127.0.0.1:${gateway.port}/v1',
            requiresKey: false,
          ),
          '',
        ),
      );
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      final assistants = await h.container.read(
        assistantRepositoryProvider.future,
      );
      await assistants.save(
        (await assistants.ensureDefault()).copyWith(
          memoryScope: MemoryScope.assistant,
        ),
      );
      await h.controller().setPermissionMode(PermissionMode.basic);
      var confirmations = 0;
      h.onConfirmation = (_) async {
        confirmations++;
        return ToolDecision.approved;
      };
      await h.controller().send('记录并检查我的偏好');
      expect(payloads, hasLength(3));
      expect(confirmations, 1);
      expect(jsonEncode(payloads[2]), contains('喜欢月相记录'));
      expect(
        (await MemoryRepository(h.database).watch().first).single.sourceRunId,
        (await h.latestRun()).id,
      );
      expect(
        (await h.recordsByCall()).values.every(
          (r) => r.status == ToolCallStatus.succeeded,
        ),
        isTrue,
      );
    });
  }
}
