import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/builtin_behavior_templates.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/prompt_assembly.dart';
import 'package:phase/features/chat/context/run_dynamic_context_session.dart';
import 'package:phase/features/chat/runtime/chat_run_factory.dart';
import 'package:phase/features/chat/runtime/chat_tool_runtime.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/request_plan.dart';
import 'package:phase/providers/tool_result_images.dart';

import '../../../support/fake_secure_storage.dart';

final class _ProtocolTarget {
  const _ProtocolTarget({
    required this.label,
    required this.profile,
    required this.modelId,
    this.expectDeveloperRole = true,
    this.expectGemini3NativeToolImages = false,
  });

  final String label;
  final ProviderProfile profile;
  final String modelId;
  final bool expectDeveloperRole;
  final bool expectGemini3NativeToolImages;

  ApiProtocol get protocol => profile.protocol;
}

class _StubTool implements ToolDefinition {
  const _StubTool(this.name, this.description);

  @override
  final String name;

  @override
  final String description;

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'id': {'type': 'string'},
    },
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) => name;
}

class _NoopAiProvider implements AiProvider {
  const _NoopAiProvider(this.protocol);

  @override
  final ApiProtocol protocol;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    yield const ResponseEnd(complete: true);
  }
}

final _createdAt = DateTime(2026, 12, 18, 10, 0);

List<_ProtocolTarget> _allTargets() => [
  _ProtocolTarget(
    label: 'openaiCompletions(developer)',
    modelId: 'gpt-4.1',
    expectDeveloperRole: true,
    profile: ProviderProfile(
      id: 'p-openai-comp',
      name: 'OpenAI Completions',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://api.openai.com/v1',
      defaultModel: 'gpt-4.1',
      models: const [
        ProfileModel(id: 'gpt-4.1', enabled: true, supportsImages: true),
      ],
      createdAt: _createdAt,
    ),
  ),
  _ProtocolTarget(
    label: 'openaiCompletions(legacy-system)',
    modelId: 'deepseek-chat',
    expectDeveloperRole: false,
    profile: ProviderProfile(
      id: 'p-deepseek',
      name: 'DeepSeek Completions',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://api.deepseek.com',
      defaultModel: 'deepseek-chat',
      compatOverrides: const OpenAiCompat(
        maxTokensField: 'max_tokens',
        supportsDeveloperRole: false,
        thinkingFormat: ThinkingFormat.deepseek,
      ),
      models: const [
        ProfileModel(id: 'deepseek-chat', enabled: true, supportsImages: true),
      ],
      createdAt: _createdAt,
    ),
  ),
  _ProtocolTarget(
    label: 'openaiResponses',
    modelId: 'gpt-5',
    profile: ProviderProfile(
      id: 'p-openai-resp',
      name: 'OpenAI Responses',
      protocol: ApiProtocol.openaiResponses,
      baseUrl: 'https://api.openai.com/v1',
      defaultModel: 'gpt-5',
      models: const [
        ProfileModel(id: 'gpt-5', enabled: true, supportsImages: true),
      ],
      createdAt: _createdAt,
    ),
  ),
  _ProtocolTarget(
    label: 'anthropicMessages',
    modelId: 'claude-sonnet-4-5',
    profile: ProviderProfile(
      id: 'p-anthropic',
      name: 'Anthropic Messages',
      protocol: ApiProtocol.anthropicMessages,
      baseUrl: 'https://api.anthropic.com',
      defaultModel: 'claude-sonnet-4-5',
      models: const [
        ProfileModel(
          id: 'claude-sonnet-4-5',
          enabled: true,
          supportsImages: true,
        ),
      ],
      createdAt: _createdAt,
    ),
  ),
  _ProtocolTarget(
    label: 'googleGenerativeAi(gemini-3)',
    modelId: 'gemini-3-pro-preview',
    expectGemini3NativeToolImages: true,
    profile: ProviderProfile(
      id: 'p-google-3',
      name: 'Google Gemini 3',
      protocol: ApiProtocol.googleGenerativeAi,
      baseUrl: 'https://generativelanguage.googleapis.com',
      defaultModel: 'gemini-3-pro-preview',
      models: const [
        ProfileModel(
          id: 'gemini-3-pro-preview',
          enabled: true,
          supportsImages: true,
        ),
      ],
      createdAt: _createdAt,
    ),
  ),
  _ProtocolTarget(
    label: 'googleGenerativeAi(gemini-2.5)',
    modelId: 'gemini-2.5-pro',
    expectGemini3NativeToolImages: false,
    profile: ProviderProfile(
      id: 'p-google-25',
      name: 'Google Gemini 2.5',
      protocol: ApiProtocol.googleGenerativeAi,
      baseUrl: 'https://generativelanguage.googleapis.com',
      defaultModel: 'gemini-2.5-pro',
      models: const [
        ProfileModel(id: 'gemini-2.5-pro', enabled: true, supportsImages: true),
      ],
      createdAt: _createdAt,
    ),
  ),
];

/// 按四协议主代表（4 协议 × Chat/Agent = 8 组合）筛选，避免重复数据库用例超时。
List<_ProtocolTarget> _canonicalFourTargets() => [
  for (final target in _allTargets())
    if (target.label == 'openaiCompletions(developer)' ||
        target.label == 'openaiResponses' ||
        target.label == 'anthropicMessages' ||
        target.label == 'googleGenerativeAi(gemini-3)')
      target,
];

Future<Map<String, dynamic>> _serialize(
  _ProtocolTarget target,
  ChatRequest request,
) async {
  final plan = await planRequest(target.profile, request);
  return plan.payload;
}

/// 提取各协议最终 HTTP 载荷中的顶层系统指令正文，并校验其字段形状。
String _extractSystemPrompt(
  _ProtocolTarget target,
  Map<String, dynamic> payload,
) {
  switch (target.protocol) {
    case ApiProtocol.openaiCompletions:
      final messages = (payload['messages'] as List)
          .cast<Map<String, dynamic>>();
      final expectedRole = target.expectDeveloperRole ? 'developer' : 'system';
      expect(messages.first['role'], expectedRole, reason: target.label);
      return messages.first['content'] as String;
    case ApiProtocol.openaiResponses:
      final input = (payload['input'] as List).cast<Map<String, dynamic>>();
      expect(input.first['role'], 'developer', reason: target.label);
      return input.first['content'] as String;
    case ApiProtocol.anthropicMessages:
      final system = (payload['system'] as List).cast<Map<String, dynamic>>();
      expect(system, hasLength(1), reason: target.label);
      expect(system.single['type'], 'text', reason: target.label);
      return system.single['text'] as String;
    case ApiProtocol.googleGenerativeAi:
      final instruction = payload['systemInstruction'] as Map<String, dynamic>;
      final parts = (instruction['parts'] as List).cast<Map<String, dynamic>>();
      expect(parts, hasLength(1), reason: target.label);
      return parts.single['text'] as String;
  }
}

/// 递归提取协议消息流文本（不含顶层系统指令字段）用于检查位置与出现次数。
String _messageStreamJson(
  _ProtocolTarget target,
  Map<String, dynamic> payload,
) => switch (target.protocol) {
  ApiProtocol.openaiCompletions => jsonEncode(
    (payload['messages'] as List).skip(1).toList(),
  ),
  ApiProtocol.openaiResponses => jsonEncode(
    (payload['input'] as List).skip(1).toList(),
  ),
  ApiProtocol.anthropicMessages => jsonEncode(payload['messages']),
  ApiProtocol.googleGenerativeAi => jsonEncode(payload['contents']),
};

/// 核验四协议各自的角色交替、工具调用/结果紧邻配对与边界约束。
void _assertProtocolStructuralValidity(
  _ProtocolTarget target,
  Map<String, dynamic> payload, {
  required List<String> expectedCallIds,
  Map<String, String> expectedCallNames = const {},
}) {
  switch (target.protocol) {
    case ApiProtocol.openaiCompletions:
      final messages = (payload['messages'] as List)
          .cast<Map<String, dynamic>>();
      final observedCallIds = <String>[];
      final observedToolResultIds = <String>[];
      for (var i = 0; i < messages.length; i++) {
        final msg = messages[i];
        final toolCalls = (msg['tool_calls'] as List?)
            ?.cast<Map<String, dynamic>>();
        if (toolCalls != null && toolCalls.isNotEmpty) {
          expect(msg['role'], 'assistant', reason: target.label);
          final expectedBatch = [for (final c in toolCalls) c['id'] as String];
          observedCallIds.addAll(expectedBatch);
          // OpenAI Completions 要求 assistant(tool_calls) 后紧跟全部配对的 role=tool 消息。
          final actualBatch = <String>[];
          for (var j = 1; j <= expectedBatch.length; j++) {
            expect(
              i + j,
              lessThan(messages.length),
              reason: '${target.label}: 缺少紧邻 tool 回执',
            );
            final toolMsg = messages[i + j];
            expect(
              toolMsg['role'],
              'tool',
              reason:
                  '${target.label}: assistant(tool_calls) 与 tool 之间不得插入其他角色',
            );
            actualBatch.add(toolMsg['tool_call_id'] as String);
          }
          expect(actualBatch, expectedBatch, reason: target.label);
          observedToolResultIds.addAll(actualBatch);
          i += expectedBatch.length;
        } else {
          expect(
            msg['role'],
            isNot('tool'),
            reason: '${target.label}: 不得出现孤立的 role=tool 消息',
          );
        }
      }
      expect(observedCallIds, expectedCallIds, reason: target.label);
      expect(observedToolResultIds, expectedCallIds, reason: target.label);

    case ApiProtocol.openaiResponses:
      final input = (payload['input'] as List).cast<Map<String, dynamic>>();
      expect(
        input.map((e) => e['role']).whereType<String>(),
        everyElement(isNot('tool')),
        reason: target.label,
      );
      final callIds = <String>[];
      final outputIds = <String>[];
      for (var i = 0; i < input.length; i++) {
        final item = input[i];
        if (item['type'] == 'function_call') {
          callIds.add(item['call_id'] as String);
        } else if (item['type'] == 'function_call_output') {
          outputIds.add(item['call_id'] as String);
        }
      }
      expect(callIds, expectedCallIds, reason: target.label);
      expect(outputIds, expectedCallIds, reason: target.label);
      // 每个 function_call_output 必须在对应 function_call 之后。
      for (final id in expectedCallIds) {
        final callIdx = input.indexWhere(
          (e) => e['type'] == 'function_call' && e['call_id'] == id,
        );
        final outIdx = input.indexWhere(
          (e) => e['type'] == 'function_call_output' && e['call_id'] == id,
        );
        expect(callIdx, greaterThan(0), reason: target.label);
        expect(outIdx, greaterThan(callIdx), reason: target.label);
      }

    case ApiProtocol.anthropicMessages:
      final messages = (payload['messages'] as List)
          .cast<Map<String, dynamic>>();
      expect(messages, isNotEmpty, reason: target.label);
      expect(messages.first['role'], 'user', reason: target.label);
      for (var i = 1; i < messages.length; i++) {
        expect(
          messages[i]['role'],
          isNot(messages[i - 1]['role']),
          reason: '${target.label}: Anthropic 要求严格 user/assistant 交替',
        );
      }
      final observedCallIds = <String>[];
      final observedResultIds = <String>[];
      for (var i = 0; i < messages.length; i++) {
        final msg = messages[i];
        final blocks = (msg['content'] as List).cast<Map<String, dynamic>>();
        if (msg['role'] == 'assistant') {
          final toolUses = blocks
              .where((b) => b['type'] == 'tool_use')
              .toList();
          if (toolUses.isNotEmpty) {
            final expectedBatch = [for (final u in toolUses) u['id'] as String];
            observedCallIds.addAll(expectedBatch);
            expect(i + 1, lessThan(messages.length), reason: target.label);
            final next = messages[i + 1];
            expect(next['role'], 'user', reason: target.label);
            final nextBlocks = (next['content'] as List)
                .cast<Map<String, dynamic>>();
            // Anthropic 规范：合并后的 user 轮必须把所有 tool_result 放在 text 之前。
            var seenNonToolResult = false;
            final actualBatch = <String>[];
            for (final block in nextBlocks) {
              if (block['type'] == 'tool_result') {
                expect(
                  seenNonToolResult,
                  isFalse,
                  reason: '${target.label}: tool_result 必须位于合并 user 轮的文本块之前',
                );
                actualBatch.add(block['tool_use_id'] as String);
              } else {
                seenNonToolResult = true;
              }
            }
            expect(actualBatch, expectedBatch, reason: target.label);
            observedResultIds.addAll(actualBatch);
          }
        }
      }
      expect(observedCallIds, expectedCallIds, reason: target.label);
      expect(observedResultIds, expectedCallIds, reason: target.label);
      expect(
        '"cache_control"'.allMatches(jsonEncode(payload)).length,
        lessThanOrEqualTo(3),
        reason: target.label,
      );

    case ApiProtocol.googleGenerativeAi:
      final contents = (payload['contents'] as List)
          .cast<Map<String, dynamic>>();
      expect(contents, isNotEmpty, reason: target.label);
      expect(contents.first['role'], 'user', reason: target.label);
      bool isFunctionResponseTurn(Map<String, dynamic> turn) {
        final parts = (turn['parts'] as List).cast<Map<String, dynamic>>();
        return parts.isNotEmpty &&
            parts.every((p) => p.containsKey('functionResponse'));
      }

      for (var i = 0; i < contents.length; i++) {
        final turn = contents[i];
        final parts = (turn['parts'] as List).cast<Map<String, dynamic>>();
        final hasFuncResp = parts.any((p) => p.containsKey('functionResponse'));
        if (hasFuncResp) {
          // Gemini functionResponse 轮不得混入 text 或 inline_data。
          expect(
            parts.every((p) => p.containsKey('functionResponse')),
            isTrue,
            reason: '${target.label}: functionResponse 轮不得与非函数响应 part 混拼',
          );
          expect(turn['role'], 'user', reason: target.label);
        }
        if (i > 0) {
          final prev = contents[i - 1];
          // 不得出现连续两条 model 轮。
          if (turn['role'] == 'model') {
            expect(
              prev['role'],
              'user',
              reason: '${target.label}: 不得出现连续 model 轮',
            );
          }
          // 不得出现连续两条普通非工具 user 轮（允许 functionResponse 轮后跟单条普通 user 轮）。
          if (turn['role'] == 'user' &&
              !isFunctionResponseTurn(turn) &&
              prev['role'] == 'user' &&
              !isFunctionResponseTurn(prev)) {
            fail('${target.label}: 连续两条非工具 user 轮未合并（index=$i）');
          }
        }
      }

      final observedNames = <String>[];
      final observedRespNames = <String>[];
      final observedIds = <String>[];
      final observedRespIds = <String>[];
      for (var i = 0; i < contents.length; i++) {
        final turn = contents[i];
        final parts = (turn['parts'] as List).cast<Map<String, dynamic>>();
        final calls = [
          for (final p in parts)
            if (p['functionCall'] case final Map<String, dynamic> fc) fc,
        ];
        if (calls.isNotEmpty) {
          expect(turn['role'], 'model', reason: target.label);
          expect(
            i,
            greaterThan(0),
            reason: '${target.label}: functionCall 轮前必须存在 user 或结果轮',
          );
          expect(contents[i - 1]['role'], 'user', reason: target.label);
          expect(i + 1, lessThan(contents.length), reason: target.label);
          final respTurn = contents[i + 1];
          expect(
            isFunctionResponseTurn(respTurn),
            isTrue,
            reason: '${target.label}: functionCall 后必须紧邻纯净 functionResponse 轮',
          );
          final respParts = (respTurn['parts'] as List)
              .cast<Map<String, dynamic>>();
          expect(respParts, hasLength(calls.length), reason: target.label);
          for (var k = 0; k < calls.length; k++) {
            final call = calls[k];
            final resp =
                respParts[k]['functionResponse'] as Map<String, dynamic>;
            expect(resp['name'], call['name'], reason: target.label);
            observedNames.add(call['name'] as String);
            observedRespNames.add(resp['name'] as String);
            if (target.expectGemini3NativeToolImages) {
              expect(call['id'], isNotNull, reason: target.label);
              expect(resp['id'], call['id'], reason: target.label);
              observedIds.add(call['id'] as String);
              observedRespIds.add(resp['id'] as String);
            }
          }
        }
      }
      if (target.expectGemini3NativeToolImages) {
        expect(observedIds, expectedCallIds, reason: target.label);
        expect(observedRespIds, expectedCallIds, reason: target.label);
      }
      if (expectedCallNames.isNotEmpty) {
        final expectedNames = [
          for (final id in expectedCallIds) expectedCallNames[id]!,
        ];
        expect(observedNames, expectedNames, reason: target.label);
        expect(observedRespNames, expectedNames, reason: target.label);
      }
  }
}

Future<Attachment> _writeTempPng(
  Directory dir,
  String id,
  int red,
  int green,
) async {
  final bytes = img.encodePng(
    img.Image(width: 1, height: 1)..setPixelRgb(0, 0, red, green, 0),
  );
  final file = await File(p.join(dir.path, '$id.png')).writeAsBytes(bytes);
  return Attachment(
    id: id,
    kind: AttachmentKind.artifact,
    name: '$id.png',
    mimeType: 'image/png',
    size: bytes.length,
    localPath: file.path,
    createdAt: _createdAt,
  );
}

void main() {
  group('四协议 × Chat/Agent 稳定系统提示词 6 段装配契约', () {
    const globalSettings = GlobalPersonalizationSettings(
      personalizationEnabled: true,
      memoryEnabled: true,
      preferences: UserPreferences(
        customInstructions: '重要结论附带可复现依据，避免空泛套话。',
        preferredLanguage: '简体中文',
        verbosity: ResponseVerbosity.detailed,
        tone: CommunicationTone.warm,
        styleNotes: '结构化分点说明',
      ),
    );
    final normalPolicy = resolveEffectiveContextPolicy(global: globalSettings);

    test(
      '完整 6 段按固定顺序且仅出现一次（结构化分项覆盖 + 旧 identity/persona 合并 + 不含 avatar/bio）',
      () async {
        final assistant = Assistant(
          id: 'a-full-6',
          name: '星衡',
          avatar: '星印展示徽章',
          bio: '仅用于助手选择器展示的简介文案',
          identity: '资深系统架构师',
          persona: '重视边界条件与可维护性',
          styleOverride: const AssistantStyleOverride(
            verbosity: ResponseVerbosity.concise,
          ).encode(),
          systemPrompt: '审查协议载荷时优先核对字段顺序与调用 ID 配对。',
          createdAt: _createdAt,
        );

        for (final mode in ConversationMode.values) {
          final assembled = PromptAssembler.assemble(
            conversationMode: mode,
            assistant: assistant,
            globalSettings: globalSettings,
            policy: normalPolicy,
          );
          final modePrompt = mode == ConversationMode.chat
              ? BuiltinBehaviorTemplates.chatModePrompt
              : BuiltinBehaviorTemplates.agentModePrompt;
          final otherModePrompt = mode == ConversationMode.chat
              ? BuiltinBehaviorTemplates.agentModePrompt
              : BuiltinBehaviorTemplates.chatModePrompt;

          for (final target in _allTargets()) {
            final payload = await _serialize(
              target,
              ChatRequest(
                modelId: target.modelId,
                systemPrompt: assembled.text,
                messages: const [
                  ResolvedMessage(
                    role: ChatRole.user,
                    parts: [ResolvedText('你好')],
                  ),
                ],
              ),
            );
            final sys = _extractSystemPrompt(target, payload);
            final tag = '${target.label} × ${mode.name}';

            // 6 段顺序与精确单次出现
            final idxShared = sys.indexOf(
              BuiltinBehaviorTemplates.sharedDialoguePrompt,
            );
            final idxMode = sys.indexOf(modePrompt);
            final idxIdentity = sys.indexOf('[助手身份与人格]\n你的名字是「星衡」。');
            final idxCustomSystem = sys.indexOf('审查协议载荷时优先核对字段顺序与调用 ID 配对。');
            final idxUserInst = sys.indexOf('[用户自定义指令]\n重要结论附带可复现依据，避免空泛套话。');
            final idxUserStyle = sys.indexOf('[用户交流风格偏好]\n');

            expect(idxShared, 0, reason: tag);
            expect(idxMode, greaterThan(idxShared), reason: tag);
            expect(idxIdentity, greaterThan(idxMode), reason: tag);
            expect(idxCustomSystem, greaterThan(idxIdentity), reason: tag);
            expect(idxUserInst, greaterThan(idxCustomSystem), reason: tag);
            expect(idxUserStyle, greaterThan(idxUserInst), reason: tag);

            expect(
              BuiltinBehaviorTemplates.sharedDialoguePrompt
                  .allMatches(sys)
                  .length,
              1,
              reason: tag,
            );
            expect(modePrompt.allMatches(sys).length, 1, reason: tag);
            expect(sys, isNot(contains(otherModePrompt)), reason: tag);
            expect('你的名字是「星衡」。'.allMatches(sys).length, 1, reason: tag);
            expect(
              '资深系统架构师\n\n重视边界条件与可维护性'.allMatches(sys).length,
              1,
              reason: tag,
            );
            expect(
              '审查协议载荷时优先核对字段顺序与调用 ID 配对。'.allMatches(sys).length,
              1,
              reason: tag,
            );
            expect(
              '重要结论附带可复现依据，避免空泛套话。'.allMatches(sys).length,
              1,
              reason: tag,
            );
            expect('[用户交流风格偏好]'.allMatches(sys).length, 1, reason: tag);

            // 分项风格覆盖：verbosity 被助手覆盖为简洁，未覆盖的语言/语气/补充说明继承全局
            expect(sys, contains('助手交流风格：详略：简洁'), reason: tag);
            expect(sys, contains('首选语言：简体中文'), reason: tag);
            expect(sys, contains('语气：温和细致'), reason: tag);
            expect(sys, contains('结构化分点说明'), reason: tag);
            expect(sys, isNot(contains('详略：详细')), reason: tag);
            expect(
              '默认风格仅作常规参考；用户本轮明确指定的语言、格式与读者优先。'.allMatches(sys).length,
              1,
              reason: tag,
            );

            // avatar 与 bio 绝不进入最终网络载荷
            final rawJson = jsonEncode(payload);
            expect(rawJson, isNot(contains('星印展示徽章')), reason: tag);
            expect(rawJson, isNot(contains('仅用于助手选择器展示的简介文案')), reason: tag);
          }
        }
      },
    );

    test('仅填名称助手与旧自由文本 styleOverride 在四协议 × Chat/Agent 下均按契约序列化', () async {
      final nameOnlyAssistant = Assistant(
        id: 'a-name-only',
        name: '墨云',
        systemPrompt: '',
        createdAt: _createdAt,
      );
      final legacyStyleAssistant = Assistant(
        id: 'a-legacy-style',
        name: '旧格',
        styleOverride: '先给三点要点，避免感叹号',
        systemPrompt: '',
        createdAt: _createdAt,
      );

      for (final mode in ConversationMode.values) {
        final nameOnlyPrompt = PromptAssembler.assemble(
          conversationMode: mode,
          assistant: nameOnlyAssistant,
          globalSettings: const GlobalPersonalizationSettings(),
          policy: normalPolicy,
        );
        final legacyPrompt = PromptAssembler.assemble(
          conversationMode: mode,
          assistant: legacyStyleAssistant,
          globalSettings: globalSettings,
          policy: normalPolicy,
        );

        for (final target in _canonicalFourTargets()) {
          final tag = '${target.label} × ${mode.name}';

          final namePayload = await _serialize(
            target,
            ChatRequest(
              modelId: target.modelId,
              systemPrompt: nameOnlyPrompt.text,
              messages: const [
                ResolvedMessage(
                  role: ChatRole.user,
                  parts: [ResolvedText('你好')],
                ),
              ],
            ),
          );
          final nameSys = _extractSystemPrompt(target, namePayload);
          expect(
            '[助手身份与人格]\n你的名字是「墨云」。'.allMatches(nameSys).length,
            1,
            reason: tag,
          );
          expect(nameSys, isNot(contains('助手交流风格：')), reason: tag);

          final legacyPayload = await _serialize(
            target,
            ChatRequest(
              modelId: target.modelId,
              systemPrompt: legacyPrompt.text,
              messages: const [
                ResolvedMessage(
                  role: ChatRole.user,
                  parts: [ResolvedText('你好')],
                ),
              ],
            ),
          );
          final legacySys = _extractSystemPrompt(target, legacyPayload);
          expect(legacySys, contains('助手交流风格：先给三点要点，避免感叹号'), reason: tag);
          expect(
            legacySys,
            contains('[用户自定义指令]\n重要结论附带可复现依据，避免空泛套话。'),
            reason: tag,
          );
          expect(legacySys, isNot(contains('[用户交流风格偏好]')), reason: tag);
          expect(legacySys, isNot(contains('首选语言：简体中文')), reason: tag);
        }
      }
    });

    test('暂停个性化与临时会话剥离用户段但保留助手身份、风格与系统提示词（四协议 × Chat/Agent）', () async {
      final assistant = Assistant(
        id: 'a-privacy',
        name: '静默审阅',
        persona: '专注安全边界审查',
        styleOverride: const AssistantStyleOverride(
          tone: CommunicationTone.professional,
        ).encode(),
        systemPrompt: '每条风险注明触发条件。',
        createdAt: _createdAt,
      );
      final pausedPolicy = resolveEffectiveContextPolicy(
        global: globalSettings.copyWith(personalizationEnabled: false),
      );
      final tempPolicy = resolveEffectiveContextPolicy(
        global: globalSettings,
        isTemporarySession: true,
      );

      for (final mode in ConversationMode.values) {
        for (final policy in [pausedPolicy, tempPolicy]) {
          final assembled = PromptAssembler.assemble(
            conversationMode: mode,
            assistant: assistant,
            globalSettings: globalSettings,
            policy: policy,
          );
          for (final target in _canonicalFourTargets()) {
            final payload = await _serialize(
              target,
              ChatRequest(
                modelId: target.modelId,
                systemPrompt: assembled.text,
                messages: const [
                  ResolvedMessage(
                    role: ChatRole.user,
                    parts: [ResolvedText('审阅一下')],
                  ),
                ],
              ),
            );
            final sys = _extractSystemPrompt(target, payload);
            final raw = jsonEncode(payload);
            final tag =
                '${target.label} × ${mode.name} × temp=${policy.isTemporarySession}';

            expect(sys, contains('你的名字是「静默审阅」。'), reason: tag);
            expect(sys, contains('专注安全边界审查'), reason: tag);
            expect(sys, contains('助手交流风格：语气：专业严谨'), reason: tag);
            expect(sys, contains('每条风险注明触发条件。'), reason: tag);
            expect(raw, isNot(contains('重要结论附带可复现依据')), reason: tag);
            expect(raw, isNot(contains('[用户自定义指令]')), reason: tag);
            expect(raw, isNot(contains('[用户交流风格偏好]')), reason: tag);
          }
        }
      }
    });
  });

  group('四协议 × Chat/Agent 动态快照与连续 user 消息', () {
    test('personalization_snapshot 紧贴锚定用户消息之前，不污染顶层系统指令且满足各协议合并规则', () async {
      const runtimeMsg = ResolvedMessage(
        role: ChatRole.system,
        runtimeContextSections: {'permissions'},
        parts: [
          ResolvedText(
            '<phase_runtime_context section="permissions">审批模式</phase_runtime_context>',
          ),
        ],
      );
      const snapshotMsg = ResolvedMessage(
        role: ChatRole.user,
        runtimeContextSections: {'personalization_snapshot'},
        isDynamicContext: true,
        snapshotVersion: 'snap-v1',
        parts: [
          ResolvedText(
            '<phase_reference_context section="personalization_snapshot" version="snap-v1">\n'
            '[用户资料与记忆摘要]\n- 称呼：小林\n'
            '</phase_reference_context>',
          ),
        ],
      );
      const anchorUser = ResolvedMessage(
        sourceMessageId: 'u0',
        role: ChatRole.user,
        parts: [ResolvedText('帮我整理本周架构评审纪要')],
      );

      final attached = attachDynamicContextSnapshot(
        const [runtimeMsg, anchorUser],
        snapshotMsg,
        anchorUserMessageId: 'u0',
      );
      expect(attached, hasLength(3));
      expect(attached[1].isDynamicContext, isTrue);
      expect(attached[2].sourceMessageId, 'u0');

      for (final mode in ConversationMode.values) {
        final systemPrompt = PromptAssembler.assemble(
          conversationMode: mode,
          assistant: null,
          globalSettings: const GlobalPersonalizationSettings(),
          policy: resolveEffectiveContextPolicy(
            global: const GlobalPersonalizationSettings(),
          ),
        ).text;

        for (final target in _allTargets()) {
          final payload = await _serialize(
            target,
            ChatRequest(
              modelId: target.modelId,
              systemPrompt: systemPrompt,
              messages: attached,
            ),
          );
          final tag = '${target.label} × ${mode.name}';

          // 顶层系统指令保持纯净，不含动态快照
          final sys = _extractSystemPrompt(target, payload);
          expect(sys, isNot(contains('personalization_snapshot')), reason: tag);
          expect(sys, isNot(contains('称呼：小林')), reason: tag);

          final streamJson = _messageStreamJson(target, payload);
          expect(
            'personalization_snapshot'.allMatches(streamJson).length,
            1,
            reason: tag,
          );
          expect('帮我整理本周架构评审纪要'.allMatches(streamJson).length, 1, reason: tag);
          expect(
            streamJson.indexOf('personalization_snapshot'),
            lessThan(streamJson.indexOf('帮我整理本周架构评审纪要')),
            reason: tag,
          );

          _assertProtocolStructuralValidity(
            target,
            payload,
            expectedCallIds: const [],
          );

          switch (target.protocol) {
            case ApiProtocol.openaiCompletions:
              final msgs = (payload['messages'] as List)
                  .cast<Map<String, dynamic>>();
              expect(msgs[2]['role'], 'user', reason: tag);
              expect(
                msgs[2]['content'],
                contains('personalization_snapshot'),
                reason: tag,
              );
              expect(msgs[3]['role'], 'user', reason: tag);
              expect(msgs[3]['content'], '帮我整理本周架构评审纪要', reason: tag);
            case ApiProtocol.openaiResponses:
              final input = (payload['input'] as List)
                  .cast<Map<String, dynamic>>();
              expect(input[2]['role'], 'user', reason: tag);
              expect(
                jsonEncode(input[2]),
                contains('personalization_snapshot'),
                reason: tag,
              );
              expect(input[3]['role'], 'user', reason: tag);
              expect(
                jsonEncode(input[3]),
                contains('帮我整理本周架构评审纪要'),
                reason: tag,
              );
            case ApiProtocol.anthropicMessages:
              final msgs = (payload['messages'] as List)
                  .cast<Map<String, dynamic>>();
              expect(msgs, hasLength(1), reason: tag);
              expect(msgs.single['role'], 'user', reason: tag);
              final texts = (msgs.single['content'] as List)
                  .map((b) => (b as Map)['text'] as String)
                  .toList();
              expect(texts, hasLength(3), reason: tag);
              expect(texts[0], contains('section="permissions"'), reason: tag);
              expect(
                texts[1],
                contains('personalization_snapshot'),
                reason: tag,
              );
              expect(texts[2], '帮我整理本周架构评审纪要', reason: tag);
            case ApiProtocol.googleGenerativeAi:
              final contents = (payload['contents'] as List)
                  .cast<Map<String, dynamic>>();
              expect(contents, hasLength(1), reason: tag);
              expect(contents.single['role'], 'user', reason: tag);
              final texts = (contents.single['parts'] as List)
                  .map((p) => (p as Map)['text'] as String)
                  .toList();
              expect(texts, hasLength(3), reason: tag);
              expect(texts[0], contains('section="permissions"'), reason: tag);
              expect(
                texts[1],
                contains('personalization_snapshot'),
                reason: tag,
              );
              expect(texts[2], '帮我整理本周架构评审纪要', reason: tag);
          }
        }
      }
    });
  });

  group('四协议 × Chat/Agent 多步工具循环、视觉图投影与尾部 memory_delta', () {
    late Directory tempDir;
    late Attachment screen1;
    late Attachment screen2;
    late String screen2Base64;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('phase_proto_loop_');
      screen1 = await _writeTempPng(tempDir, 'screen_1', 255, 0);
      screen2 = await _writeTempPng(tempDir, 'screen_2', 0, 255);
      screen2Base64 = base64Encode(await File(screen2.localPath).readAsBytes());
    });

    tearDown(() async {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('两步工具循环 + 视觉图最小保留投影 + 尾部 memory_delta 在四协议下均合法且配对完整', () async {
      final session = RunDynamicContextSession();
      const frozenSnapshot = ResolvedMessage(
        role: ChatRole.user,
        runtimeContextSections: {'personalization_snapshot'},
        isDynamicContext: true,
        snapshotVersion: 'snap-loop-v1',
        parts: [
          ResolvedText(
            '<phase_reference_context section="personalization_snapshot" version="snap-loop-v1">\n'
            '[长期记忆]\n- [全局·偏好·#m1·v1] 原先偏好详细说明\n'
            '</phase_reference_context>',
          ),
        ],
      );
      session.freeze(
        dynamicMessage: frozenSnapshot,
        diagnostics: ContextAssemblyDiagnostics(
          assembledAt: _createdAt,
          snapshotVersion: 'snap-loop-v1',
          authorizationFingerprint: 'auth-loop',
          isTemporarySession: false,
          personalizationEnabled: true,
          isOrdinaryQa: false,
          explicitRecallCue: false,
          budget: ContextBudgetAllocation.empty,
          traces: const [
            ContextTraceItem(
              candidateId: 'memory:m1',
              sourceKind: ContextSourceKind.longTermMemory,
              bucket: ContextBudgetBucket.longTermMemory,
              title: '偏好',
              version: '1',
              estimatedTokens: 20,
              relevance: 0.9,
              selected: true,
              reason: '命中',
            ),
          ],
          sourceErrors: const {},
          durationMs: 1,
        ),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-loop',
        isTemporarySession: false,
        activeSummaryId: null,
        anchorUserMessageId: 'u-loop',
        snapshotTokens: 40,
      );
      session.recordMemoryMutation(
        const MemoryMutationEvent(
          action: MemoryMutationAction.update,
          memoryId: 'm1',
          newRevision: 2,
        ),
      );
      final delta = session.buildMemoryDeltaMessage();
      expect(delta, isNotNull);

      final rawLoopMessages = [
        const ResolvedMessage(
          sourceMessageId: 'u-loop',
          role: ChatRole.user,
          parts: [ResolvedText('检查两步页面并把我的偏好改成简洁')],
        ),
        const ResolvedMessage(
          sourceMessageId: 'a-step-1',
          role: ChatRole.assistant,
          parts: [
            ResolvedToolCall(
              callId: 'call_mem_1',
              toolName: 'update_memory',
              arguments: {'id': 'm1', 'content': '偏好简洁回答'},
              providerData: {'thoughtSignature': 'sig-step-1'},
            ),
            ResolvedToolCall(
              callId: 'call_vis_1',
              toolName: 'capture_screen',
              arguments: {},
            ),
          ],
        ),
        const ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call_mem_1',
              content: '{"id":"m1","revision":2}',
            ),
          ],
        ),
        ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call_vis_1',
              content: '{"step":1}',
              images: [screen1],
              visualImageTurnId: 'turn-1',
            ),
          ],
        ),
        const ResolvedMessage(
          sourceMessageId: 'a-step-2',
          role: ChatRole.assistant,
          parts: [
            ResolvedToolCall(
              callId: 'call_vis_2',
              toolName: 'capture_screen',
              arguments: {},
              providerData: {'thoughtSignature': 'sig-step-2'},
            ),
          ],
        ),
        ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call_vis_2',
              content: '{"step":2}',
              images: [screen2],
              visualImageTurnId: 'turn-2',
            ),
          ],
        ),
      ];

      final attached = attachDynamicContextSnapshot(
        rawLoopMessages,
        session.frozenDynamicMessage,
        anchorUserMessageId: session.anchorUserMessageId,
        trailingDeltaMessage: delta,
      );
      final projected = projectVisualToolImages(
        attached,
        policy: VisualImageRetentionPolicy.minimal,
      );

      // 核验 projectVisualToolImages 完整保留动态快照与增量标记。
      expect(projected.first.isDynamicContext, isTrue);
      expect(projected.first.snapshotVersion, 'snap-loop-v1');
      expect(projected.first.runtimeContextSections, {
        'personalization_snapshot',
      });
      expect(projected.last.isDynamicContext, isTrue);
      expect(projected.last.runtimeContextSections, {'memory_delta'});

      const tools = [
        _StubTool('update_memory', '更新长期记忆'),
        _StubTool('capture_screen', '截取屏幕'),
      ];
      const expectedIds = ['call_mem_1', 'call_vis_1', 'call_vis_2'];
      const expectedNames = {
        'call_mem_1': 'update_memory',
        'call_vis_1': 'capture_screen',
        'call_vis_2': 'capture_screen',
      };

      for (final mode in ConversationMode.values) {
        final systemPrompt = PromptAssembler.assemble(
          conversationMode: mode,
          assistant: null,
          globalSettings: const GlobalPersonalizationSettings(),
          policy: resolveEffectiveContextPolicy(
            global: const GlobalPersonalizationSettings(),
          ),
        ).text;

        for (final target in _allTargets()) {
          final payload = await _serialize(
            target,
            ChatRequest(
              modelId: target.modelId,
              systemPrompt: systemPrompt,
              tools: tools,
              messages: projected,
            ),
          );
          final tag = '${target.label} × ${mode.name}';

          _assertProtocolStructuralValidity(
            target,
            payload,
            expectedCallIds: expectedIds,
            expectedCallNames: expectedNames,
          );

          final streamJson = _messageStreamJson(target, payload);
          expect(
            'personalization_snapshot'.allMatches(streamJson).length,
            1,
            reason: tag,
          );
          expect('memory_delta'.allMatches(streamJson).length, 1, reason: tag);
          expect(streamJson, contains('记忆 #m1 已更新（v2）'), reason: tag);
          // 旧轮截图已省略为占位说明，最新轮截图保留 base64
          expect(
            streamJson,
            contains('[历史截图已省略：screen_1.png，当前上下文仅保留近期画面]'),
            reason: tag,
          );
          expect(streamJson, contains(screen2Base64), reason: tag);

          // 逐协议检查尾部 memory_delta 位置与图片载体
          switch (target.protocol) {
            case ApiProtocol.openaiCompletions:
              final msgs = (payload['messages'] as List)
                  .cast<Map<String, dynamic>>();
              expect(msgs.last['role'], 'user', reason: tag);
              expect(
                msgs.last['content'],
                contains('memory_delta'),
                reason: tag,
              );
              // 工具图片观察位于 role=tool 之后、memory_delta 之前
              final obsMsg = msgs[msgs.length - 2];
              expect(obsMsg['role'], 'user', reason: tag);
              expect(jsonEncode(obsMsg), contains(screen2Base64), reason: tag);
            case ApiProtocol.openaiResponses:
              final input = (payload['input'] as List)
                  .cast<Map<String, dynamic>>();
              expect(input.last['role'], 'user', reason: tag);
              expect(
                jsonEncode(input.last),
                contains('memory_delta'),
                reason: tag,
              );
              final vis2Out = input.singleWhere(
                (e) =>
                    e['type'] == 'function_call_output' &&
                    e['call_id'] == 'call_vis_2',
              );
              expect(
                jsonEncode(vis2Out['output']),
                contains(screen2Base64),
                reason: tag,
              );
            case ApiProtocol.anthropicMessages:
              final msgs = (payload['messages'] as List)
                  .cast<Map<String, dynamic>>();
              final tailBlocks = (msgs.last['content'] as List)
                  .cast<Map<String, dynamic>>();
              expect(tailBlocks[0]['type'], 'tool_result', reason: tag);
              expect(tailBlocks[0]['tool_use_id'], 'call_vis_2', reason: tag);
              expect(
                jsonEncode(tailBlocks[0]['content']),
                contains(screen2Base64),
                reason: tag,
              );
              expect(tailBlocks[1]['type'], 'text', reason: tag);
              expect(
                tailBlocks[1]['text'],
                contains('memory_delta'),
                reason: tag,
              );
            case ApiProtocol.googleGenerativeAi:
              final contents = (payload['contents'] as List)
                  .cast<Map<String, dynamic>>();
              expect(contents.last['role'], 'user', reason: tag);
              final tailParts = (contents.last['parts'] as List)
                  .cast<Map<String, dynamic>>();
              expect(
                jsonEncode(tailParts),
                contains('memory_delta'),
                reason: tag,
              );
              if (target.expectGemini3NativeToolImages) {
                // Gemini 3: 最新图在 functionResponse.parts，memory_delta 独立成后一 user 轮。
                final prevResp =
                    (contents[contents.length - 2]['parts'] as List).single
                        as Map<String, dynamic>;
                expect(
                  jsonEncode(prevResp['functionResponse']['parts']),
                  contains(screen2Base64),
                  reason: tag,
                );
                expect(tailParts, hasLength(1), reason: tag);
              } else {
                // Gemini 2.5: 图片观察与 memory_delta 合并进同一条后置非工具 user 轮。
                expect(
                  jsonEncode(tailParts),
                  contains(screen2Base64),
                  reason: tag,
                );
                expect(
                  tailParts.any((p) => p.containsKey('inline_data')),
                  isTrue,
                  reason: tag,
                );
                expect(
                  tailParts.last['text'] as String,
                  contains('memory_delta'),
                  reason: tag,
                );
              }
          }
        }
      }
    });
  });

  group('四协议 × Chat/Agent Steer 切题重检与预览/发送一致性（端到端）', () {
    late Directory dir;
    late AppDatabase db;
    late WorkspaceRepository workspaces;
    late ConversationRepository conversations;
    late MemoryRepository memories;
    late PersonalizationRepository personalization;
    late AssistantRepository assistants;
    late AgentRunRepository runs;
    late AgentContextRepository summaries;
    late ModelRequestRepository requests;
    late SecureKeyStorage keys;
    late ChatContextCoordinator coordinator;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('phase_proto_e2e_');
      db = openAppDatabase(
        path: p.join(dir.path, 'phase.sqlite'),
        hexKey: '0123456789abcdef' * 4,
        background: false,
      );
      workspaces = WorkspaceRepository(db, dir);
      conversations = ConversationRepository(db, workspaces: workspaces);
      memories = MemoryRepository(db);
      personalization = PersonalizationRepository(db);
      assistants = AssistantRepository(db);
      runs = AgentRunRepository(db);
      summaries = AgentContextRepository(db);
      requests = ModelRequestRepository(db);
      keys = SecureKeyStorage(FakeSecureStorage());
      coordinator = ChatContextCoordinator(
        conversations: conversations,
        runs: runs,
        summaries: summaries,
        requests: requests,
        keys: keys,
        buildProvider: (profile, _) => _NoopAiProvider(profile.protocol),
        personalization: personalization,
        assistants: assistants,
        memories: memories,
      );
    });

    tearDown(() async {
      await db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<AgentRun> createRun({
      required String runId,
      required String conversationId,
      required String inputMessageId,
      required _ProtocolTarget target,
      required ConversationMode mode,
      required Assistant? assistant,
      required GlobalPersonalizationSettings global,
    }) async {
      final policy = resolveEffectiveContextPolicy(
        global: global,
        assistantPolicy: assistant?.contextPolicy,
        legacyAssistantMemoryScope:
            assistant?.memoryScope ?? MemoryScope.assistantAndGlobal,
      );
      final assembled = PromptAssembler.assemble(
        conversationMode: mode,
        assistant: assistant,
        globalSettings: global,
        policy: policy,
      );
      final run = AgentRun(
        id: runId,
        conversationId: conversationId,
        assistantId: assistant?.id,
        inputMessageId: inputMessageId,
        createdAt: _createdAt,
        status: RunStatus.running,
        configuration: RunConfiguration(
          conversationMode: mode,
          connection: RunConnection(
            profileId: target.profile.id,
            protocol: target.protocol.name,
            baseUrl: target.profile.baseUrl,
            requiresKey: false,
          ),
          modelSelection: ModelSelection(
            profileId: target.profile.id,
            modelId: target.modelId,
            maxOutputTokens: 512,
          ),
          systemPrompt: assembled.text,
          memoryScope: assistant?.memoryScope ?? MemoryScope.assistantAndGlobal,
          effectiveContextPolicy: policy,
          contextWindow: 16000,
          catalogMaxOutputTokens: 512,
        ),
      );
      await runs.create(run);
      return run;
    }

    test('多步工具后 Steer 切题重检：旧快照零残影，新快照重锚定且四协议调用配对完整', () async {
      const global = GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
      );
      await personalization.save(global);
      await memories.add(
        content: 'SQLite 数据库加密迁移规范：每次升级必须保持幂等并补齐回滚测试',
        category: MemoryCategory.project,
        sourceType: MemorySourceType.userExplicit,
      );
      await memories.add(
        content: '京都旅行偏好：喜欢住在鸭川沿岸的日式旅馆并避开早高峰',
        category: MemoryCategory.preference,
        sourceType: MemorySourceType.userExplicit,
      );

      final conv = await conversations.createConversation(title: 'Steer 四协议');
      final u1 = ChatMessage(
        id: 'steer-u1',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我排查 SQLite 数据库加密迁移失败的原因')],
        createdAt: _createdAt,
      );
      await conversations.appendMessage(u1);
      final u2 = ChatMessage(
        id: 'steer-u2',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '换个话题，帮我安排下周去京都旅行的旅馆和行程')],
        createdAt: _createdAt.add(const Duration(minutes: 1)),
      );

      final targets = [
        ..._canonicalFourTargets(),
        _allTargets().firstWhere(
          (t) => t.label == 'googleGenerativeAi(gemini-2.5)',
        ),
      ];

      // 1. 先执行一轮完整 coordinator + RunDynamicContextSession 冻结与 Steer 切题重检。
      final driverTarget = targets.first;
      final driverSelection = ChatModelSelection(
        profile: driverTarget.profile,
        model: driverTarget.modelId,
        supportsReasoning: false,
        supportsImages: true,
        supportsTools: true,
        effort: ReasoningEffort.off,
      );

      for (final mode in ConversationMode.values) {
        final run = await createRun(
          runId: 'run-steer-${mode.name}',
          conversationId: conv.id,
          inputMessageId: u1.id,
          target: driverTarget,
          mode: mode,
          assistant: null,
          global: global,
        );
        final session = RunDynamicContextSession();

        // Step 1: 冻结 SQLite 话题快照
        final step1Built = await coordinator.buildForRun(
          run: run,
          selection: driverSelection,
          registry: ToolRegistry(const []),
          tools: const [],
          provider: _NoopAiProvider(driverTarget.protocol),
          messages: [
            ResolvedMessage(
              sourceMessageId: u1.id,
              role: ChatRole.user,
              parts: [ResolvedText(u1.text)],
            ),
          ],
          attachments: const {},
          cancellation: RunCancellation(),
          dynamicSession: session,
        );
        expect(step1Built.personalizationDiagnostics!.snapshotReused, isFalse);
        expect(
          jsonEncode(
            step1Built.preparedRequest!.messages
                .where((m) => m.isDynamicContext)
                .map((m) => (m.parts.single as ResolvedText).text)
                .toList(),
          ),
          contains('每次升级必须保持幂等并补齐回滚测试'),
        );

        // Step 2: 工具调用循环复用冻结快照
        final toolLoopMessages = [
          ResolvedMessage(
            sourceMessageId: u1.id,
            role: ChatRole.user,
            parts: [ResolvedText(u1.text)],
          ),
          const ResolvedMessage(
            sourceMessageId: 'steer-a1',
            role: ChatRole.assistant,
            parts: [
              ResolvedToolCall(
                callId: 'call_sql_1',
                toolName: 'read_file',
                arguments: {'path': 'app_database.dart'},
              ),
            ],
          ),
          const ResolvedMessage(
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'call_sql_1',
                content: '{"schemaVersion":27}',
              ),
            ],
          ),
        ];
        final step2Built = await coordinator.buildForRun(
          run: run,
          selection: driverSelection,
          registry: ToolRegistry(const []),
          tools: const [],
          provider: _NoopAiProvider(driverTarget.protocol),
          messages: toolLoopMessages,
          attachments: const {},
          cancellation: RunCancellation(),
          dynamicSession: session,
        );
        expect(step2Built.personalizationDiagnostics!.snapshotReused, isTrue);

        // Step 3: Steer 切题，失效旧快照并重锚定到 u2（覆盖“紧随工具结果后 Steer”与“回复后 Steer”两种位置）
        if (mode == ConversationMode.chat) {
          await conversations.appendMessage(u2);
        }
        final steerVariants = [
          (
            name: 'after-tool',
            messages: [
              ...toolLoopMessages,
              ResolvedMessage(
                sourceMessageId: u2.id,
                role: ChatRole.user,
                parts: [ResolvedText(u2.text)],
              ),
            ],
          ),
          (
            name: 'after-assistant',
            messages: [
              ...toolLoopMessages,
              const ResolvedMessage(
                sourceMessageId: 'steer-a2',
                role: ChatRole.assistant,
                parts: [ResolvedText('我已检查迁移脚本。')],
              ),
              ResolvedMessage(
                sourceMessageId: u2.id,
                role: ChatRole.user,
                parts: [ResolvedText(u2.text)],
              ),
            ],
          ),
        ];

        for (final variant in steerVariants) {
          session.invalidateForTopicShift();
          final rebuilt = await coordinator.buildForRun(
            run: run,
            selection: driverSelection,
            registry: ToolRegistry(const []),
            tools: const [_StubTool('read_file', '读取文件')],
            provider: _NoopAiProvider(driverTarget.protocol),
            messages: variant.messages,
            attachments: const {},
            cancellation: RunCancellation(),
            dynamicSession: session,
          );
          expect(rebuilt.personalizationDiagnostics!.snapshotReused, isFalse);
          expect(session.anchorUserMessageId, u2.id);

          final builtRequest = rebuilt.preparedRequest!;
          for (final target in targets) {
            final payload = await _serialize(
              target,
              ChatRequest(
                modelId: target.modelId,
                systemPrompt: builtRequest.systemPrompt,
                tools: builtRequest.tools,
                messages: builtRequest.messages,
              ),
            );
            final tag = '${target.label} × ${mode.name} × ${variant.name}';

            _assertProtocolStructuralValidity(
              target,
              payload,
              expectedCallIds: const ['call_sql_1'],
              expectedCallNames: const {'call_sql_1': 'read_file'},
            );

            final streamJson = _messageStreamJson(target, payload);
            // 旧快照零残影，新快照唯一且位于 Steer 消息之前
            expect(
              streamJson,
              isNot(contains('每次升级必须保持幂等并补齐回滚测试')),
              reason: tag,
            );
            expect(streamJson, contains('鸭川沿岸的日式旅馆'), reason: tag);
            expect(
              'personalization_snapshot'.allMatches(streamJson).length,
              1,
              reason: tag,
            );
            expect(
              streamJson.indexOf('personalization_snapshot'),
              lessThan(streamJson.indexOf('换个话题，帮我安排下周去京都旅行的旅馆和行程')),
              reason: tag,
            );
            // 新快照必须位于旧工具调用结果之后（重锚定到 u2，而非停留在 u1 之前）
            expect(
              streamJson.indexOf('personalization_snapshot'),
              greaterThan(streamJson.indexOf('schemaVersion')),
              reason: tag,
            );
          }
        }
      }
    });

    test(
      '预览（prepare/previewNextTurn）与实际发送（buildForRun）在四协议 × Chat/Agent 下装配一致',
      () async {
        const global = GlobalPersonalizationSettings(
          personalizationEnabled: true,
          memoryEnabled: true,
          preferences: UserPreferences(
            customInstructions: '回答保持结构化并给出验证步骤',
            preferredLanguage: '简体中文',
            verbosity: ResponseVerbosity.detailed,
            tone: CommunicationTone.warm,
          ),
        );
        await personalization.save(global);
        final assistant = Assistant(
          id: 'a-parity',
          name: '明鉴',
          persona: '偏重协议边界与一致性核对',
          styleOverride: const AssistantStyleOverride(
            verbosity: ResponseVerbosity.concise,
          ).encode(),
          systemPrompt: '所有分析都必须标出协议字段名称。',
          contextPolicy: const AssistantContextPolicy(),
          memoryScope: MemoryScope.assistantAndGlobal,
          createdAt: _createdAt,
        );
        await assistants.save(assistant);
        await memories.add(
          content: '称呼：小林',
          category: MemoryCategory.fact,
          sourceType: MemorySourceType.userExplicit,
          pinned: true,
        );
        await memories.add(
          content: 'Flutter 项目偏好使用 Riverpod 3 注解与 Drift 加密库',
          category: MemoryCategory.project,
          sourceType: MemorySourceType.userExplicit,
        );

        final conv = await conversations.createConversation(
          title: '预览与发送一致性',
          assistantId: assistant.id,
        );
        final userMsg = ChatMessage(
          id: 'parity-u1',
          conversationId: conv.id,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [
            TextPart(text: '帮我核对 Flutter 项目里 Drift 与 Riverpod 的上下文装配'),
          ],
          createdAt: _createdAt,
        );
        await conversations.appendMessage(userMsg);
        final thread = (await conversations.getThread(conv.id))!;

        for (final mode in ConversationMode.values) {
          final policy = resolveEffectiveContextPolicy(
            global: global,
            assistantPolicy: assistant.contextPolicy,
            legacyAssistantMemoryScope: assistant.memoryScope,
          );
          final assembledRef = PromptAssembler.assemble(
            conversationMode: mode,
            assistant: assistant,
            globalSettings: global,
            policy: policy,
          );

          for (final target in _canonicalFourTargets()) {
            final tag = '${target.label} × ${mode.name}';
            final selection = ChatModelSelection(
              profile: target.profile,
              model: target.modelId,
              supportsReasoning: false,
              supportsImages: true,
              supportsTools: false,
              effort: ReasoningEffort.off,
            );
            final runConfig = RunConfiguration(
              conversationMode: mode,
              connection: RunConnection(
                profileId: target.profile.id,
                protocol: target.protocol.name,
                baseUrl: target.profile.baseUrl,
                requiresKey: false,
              ),
              modelSelection: ModelSelection(
                profileId: target.profile.id,
                modelId: target.modelId,
                maxOutputTokens: 512,
              ),
              systemPrompt: assembledRef.text,
              memoryScope: assistant.memoryScope,
              effectiveContextPolicy: policy,
              contextWindow: 16000,
              catalogMaxOutputTokens: 512,
              supportsTools: false,
              generativeUiEnabled: false,
              writingBlockEnabled: false,
            );

            // 1. 预览路径（prepare + previewNextTurn）
            final previewSpec = ChatRunPreview(
              runConfig,
              ChatToolCatalog(
                registry: ToolRegistry(const []),
                snapshots: const [],
                enabledTools: const {},
                policies: const {},
                mcpServers: const [],
              ),
            );
            final prepared = await coordinator.prepare(
              thread: thread,
              selection: selection,
              assistantId: assistant.id,
              preview: previewSpec,
            );
            final preview = await coordinator.previewNextTurn(
              prepared,
              RunCancellation(),
            );
            expect(await summaries.list(conv.id), isEmpty, reason: tag);
            expect(await requests.list(conv.id), isEmpty, reason: tag);

            // 2. 实际发送路径（buildForRun）
            final run = AgentRun(
              id: 'run-parity-${target.protocol.name}-${mode.name}',
              conversationId: conv.id,
              assistantId: assistant.id,
              inputMessageId: userMsg.id,
              createdAt: _createdAt,
              status: RunStatus.running,
              configuration: runConfig,
            );
            await runs.create(run);
            final resolved = await coordinator.resolve(
              messages: thread.branch,
              attachments: const {},
              selection: selection,
              registry: ToolRegistry(const []),
            );
            final actual = await coordinator.buildForRun(
              run: run,
              selection: selection,
              registry: ToolRegistry(const []),
              tools: const [],
              provider: _NoopAiProvider(target.protocol),
              messages: resolved,
              attachments: const {},
              cancellation: RunCancellation(),
            );

            // 稳定系统提示词、激活模块顺序与最终序列化系统字段完全一致
            expect(
              preview.assembledPrompt!.text,
              actual.preparedRequest!.systemPrompt,
              reason: tag,
            );
            expect(
              prepared.request.systemPrompt,
              actual.preparedRequest!.systemPrompt,
              reason: tag,
            );
            final previewActiveIds = [
              for (final t in preview.assembledPrompt!.traces)
                if (t.status == PromptModuleStatus.active) t.id,
            ];
            final refActiveIds = [
              for (final t in assembledRef.traces)
                if (t.status == PromptModuleStatus.active) t.id,
            ];
            expect(previewActiveIds, refActiveIds, reason: tag);

            final previewPayload = await _serialize(target, prepared.request);
            final actualPayload = await _serialize(
              target,
              actual.preparedRequest!,
            );
            expect(
              _extractSystemPrompt(target, previewPayload),
              _extractSystemPrompt(target, actualPayload),
              reason: tag,
            );

            // 相同本地数据快照下动态快照版本与内容一致，且执行意图区分清晰
            expect(
              preview.personalizationDiagnostics!.snapshotVersion,
              actual.personalizationDiagnostics!.snapshotVersion,
              reason: tag,
            );
            expect(
              preview.personalizationDiagnostics!.executionIntent,
              'preview',
              reason: tag,
            );
            expect(
              preview.personalizationDiagnostics!.isLocalEstimate,
              isTrue,
              reason: tag,
            );
            expect(
              actual.personalizationDiagnostics!.executionIntent,
              'actualSend',
              reason: tag,
            );
            expect(
              actual.personalizationDiagnostics!.isLocalEstimate,
              isFalse,
              reason: tag,
            );
            expect(
              _messageStreamJson(target, previewPayload),
              _messageStreamJson(target, actualPayload),
              reason: tag,
            );
          }
        }
      },
    );
  });
}
