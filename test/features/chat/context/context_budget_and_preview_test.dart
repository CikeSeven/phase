import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_policy.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/context_configuration.dart';
import 'package:phase/features/chat/context/context_meter.dart';
import 'package:phase/features/chat/context/prompt_assembly.dart';
import 'package:phase/features/tools/tool.dart';

import '../../../support/test_database.dart';
import '../../tools/tool_loop_harness.dart';

class _StubToolDef implements ToolDefinition {
  const _StubToolDef(this.name);

  @override
  final String name;
  @override
  String get description => 'stub tool description for $name';
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'query': {'type': 'string'},
    },
  };
  @override
  Set<String> get requiredCapabilities => const {};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;
  @override
  String describeAction(Map<String, dynamic> arguments) => name;
}

void main() {
  group('ContextBudgetGovernance 10 类分项与 7 级受保护裁剪', () {
    test('独立统计 10 类上下文分项且算法版本为 v2', () {
      expect(ContextMeasurement.algorithmVersion, 2);

      const assembled = AssembledSystemPrompt(
        text: '行为\n人格\n指令',
        mode: ConversationMode.chat,
        builtinVersion: '0.5',
        traces: [
          PromptModuleTrace(
            id: 'shared_behavior',
            label: '共享对话规范',
            source: PromptModuleSource.builtinTemplate,
            status: PromptModuleStatus.active,
            estimatedTokens: 30,
          ),
          PromptModuleTrace(
            id: 'assistant_identity',
            label: '助手身份与人格',
            source: PromptModuleSource.assistantIdentity,
            status: PromptModuleStatus.active,
            estimatedTokens: 45,
          ),
          PromptModuleTrace(
            id: 'user_instructions',
            label: '用户全局指令',
            source: PromptModuleSource.userCustomInstructions,
            status: PromptModuleStatus.active,
            estimatedTokens: 20,
          ),
        ],
        behaviorPromptTokens: 30,
        assistantPersonaTokens: 45,
        userInstructionsTokens: 20,
      );

      final request = ChatRequest(
        modelId: 'gpt-test',
        systemPrompt: assembled.text,
        tools: const [_StubToolDef('web_search')],
        messages: [
          const ResolvedMessage(
            role: ChatRole.system,
            runtimeContextSections: {'environment'},
            parts: [
              ResolvedText(
                '<phase_runtime_context>env</phase_runtime_context>',
              ),
            ],
          ),
          const ResolvedMessage(
            role: ChatRole.system,
            isDynamicContext: true,
            parts: [ResolvedText('长期记忆片段：偏好简洁风格')],
          ),
          const ResolvedMessage(
            role: ChatRole.assistant,
            parts: [
              ResolvedText(
                '<phase-draft id="d1" title="周报">本周进展正文</phase-draft>',
              ),
              ResolvedToolCall(
                callId: 'c_search',
                toolName: 'tool_search',
                arguments: {'query': 'browser'},
              ),
            ],
          ),
          const ResolvedMessage(
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'c_search',
                content: '{"tools":[{"name":"browser"}]}',
                isError: false,
              ),
            ],
          ),
          const ResolvedMessage(
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'c_read',
                content: 'file contents here',
                isError: false,
              ),
            ],
          ),
          const ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedText('普通历史对话提问')],
          ),
        ],
      );

      final breakdown = ContextBudgetGovernance.analyze(
        request: request,
        assembledPrompt: assembled,
        outputReserveTokens: 4096,
        marginTokens: 1024,
      );

      expect(breakdown.behaviorPromptTokens, greaterThan(0));
      expect(breakdown.assistantPersonaTokens, greaterThan(0));
      expect(breakdown.userInstructionsTokens, greaterThan(0));
      expect(breakdown.dynamicMemoryAndRecallTokens, greaterThan(0));
      expect(breakdown.toolDefinitionsAndDiscoveryTokens, greaterThan(0));
      expect(breakdown.runtimeEnvironmentTokens, greaterThan(0));
      expect(breakdown.historyAndSummaryTokens, greaterThan(0));
      expect(breakdown.structuredBlocksTokens, greaterThan(0));
      expect(breakdown.attachmentsAndToolResultsTokens, greaterThan(0));
      expect(breakdown.outputAndReasoningReserveTokens, 5120);
      expect(breakdown.labeledEntries, hasLength(10));

      final restored = ContextTokenBreakdown.fromJson(breakdown.toJson());
      expect(restored.totalInputTokens, breakdown.totalInputTokens);
      expect(
        restored.outputAndReasoningReserveTokens,
        breakdown.outputAndReasoningReserveTokens,
      );
    });

    test('7 级超限裁剪保护最新消息与冻结草稿，折叠旧进度、旧块、动态记忆与过期发现结果且保持工具配对', () {
      final messages = [
        ResolvedMessage(
          sourceMessageId: 'old-progress',
          role: ChatRole.assistant,
          parts: [
            ResolvedText('正在排查步骤细节 ' * 40),
            const ResolvedToolCall(
              callId: 'call-discovery',
              toolName: 'tool_search',
              arguments: {'query': 'mcp'},
            ),
          ],
        ),
        ResolvedMessage(
          sourceMessageId: 'old-discovery-res',
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call-discovery',
              content: '{"schema": "${'a' * 1200}"}',
              isError: false,
            ),
          ],
        ),
        ResolvedMessage(
          sourceMessageId: 'old-block',
          role: ChatRole.assistant,
          parts: [
            ResolvedText(
              '<phase-ui version="1" id="old">${'x' * 900}</phase-ui>',
            ),
          ],
        ),
        ResolvedMessage(
          sourceMessageId: 'dyn-mem',
          role: ChatRole.system,
          isDynamicContext: true,
          parts: [ResolvedText('动态记忆条目 ' * 160)],
        ),
        const ResolvedMessage(
          sourceMessageId: 'active-draft-user',
          role: ChatRole.user,
          parts: [
            ResolvedText(
              '<writing_block_context draft_id="mail-1">必须绝对保留的正在编辑草稿正文</writing_block_context>',
            ),
          ],
        ),
        const ResolvedMessage(
          sourceMessageId: 'tail-user',
          role: ChatRole.user,
          parts: [ResolvedText('请帮我把上面这份草稿改得更正式')],
        ),
      ];

      final trimmed = ContextBudgetGovernance.applyOverflowTrimming(
        messages: messages,
        fixedPrefixTokens: 50,
        inputBudget: 260,
        protectedMessageIds: const {'tail-user'},
      );

      expect(
        trimmed.appliedActions,
        containsAll([
          ContextTrimAction.foldHistoricalProgress,
          ContextTrimAction.summarizeOlderStructuredBlocks,
          ContextTrimAction.shrinkDynamicMemory,
          ContextTrimAction.archiveStaleToolDiscovery,
        ]),
      );
      // 冻结草稿与最新用户请求绝对受保护
      final allText = trimmed.messages
          .expand((m) => m.parts.whereType<ResolvedText>())
          .map((p) => p.text)
          .join('\n');
      expect(allText, contains('必须绝对保留的正在编辑草稿正文'));
      expect(allText, contains('请帮我把上面这份草稿改得更正式'));
      // 工具调用与归档结果保持 callId 闭合配对
      final callIds = trimmed.messages
          .expand((m) => m.parts.whereType<ResolvedToolCall>())
          .map((c) => c.callId)
          .toSet();
      final resultIds = trimmed.messages
          .expand((m) => m.parts.whereType<ResolvedToolResult>())
          .map((r) => r.callId)
          .toSet();
      expect(callIds, resultIds);
    });

    test('超限裁剪不误伤宿主运行态 generative_ui 规范与用户消息中的标签文本', () {
      final runtimeSpec =
          '<phase_runtime_context section="generative_ui">\n'
          '生成式 UI 基础规范示例：<phase-ui version="1" id="demo">${'a' * 400}</phase-ui>\n'
          '</phase_runtime_context>';
      final userQuote =
          '请帮我排查下面这段模板为何无法渲染：<phase-ui version="1" id="u">${'b' * 320}</phase-ui>';
      final messages = [
        ResolvedMessage(
          sourceMessageId: 'rt-1',
          role: ChatRole.system,
          runtimeContextSections: const {'generative_ui'},
          parts: [ResolvedText(runtimeSpec)],
        ),
        ResolvedMessage(
          sourceMessageId: 'u-1',
          role: ChatRole.user,
          parts: [ResolvedText(userQuote)],
        ),
        ResolvedMessage(
          sourceMessageId: 'a-old',
          role: ChatRole.assistant,
          parts: [
            ResolvedText(
              '<phase-ui version="1" id="old">${'c' * 400}</phase-ui>',
            ),
          ],
        ),
        const ResolvedMessage(
          sourceMessageId: 'u-2',
          role: ChatRole.user,
          parts: [ResolvedText('继续')],
        ),
        const ResolvedMessage(
          sourceMessageId: 'a-2',
          role: ChatRole.assistant,
          parts: [ResolvedText('好的')],
        ),
      ];

      final trimmed = ContextBudgetGovernance.applyOverflowTrimming(
        messages: messages,
        fixedPrefixTokens: 50,
        inputBudget: 200,
        protectedMessageIds: const {'a-2'},
      );

      expect(
        trimmed.appliedActions,
        contains(ContextTrimAction.summarizeOlderStructuredBlocks),
      );
      expect(
        (trimmed.messages[0].parts.single as ResolvedText).text,
        runtimeSpec,
      );
      expect(
        (trimmed.messages[1].parts.single as ResolvedText).text,
        userQuote,
      );
      expect(
        (trimmed.messages[2].parts.single as ResolvedText).text,
        contains('"trimmed":true'),
      );
    });

    test('inputBudget <= 0 时明确拒绝并说明原因', () {
      final res = ContextBudgetGovernance.applyOverflowTrimming(
        messages: const [],
        fixedPrefixTokens: 100,
        inputBudget: 0,
        protectedMessageIds: const {},
      );
      expect(res.fitsBudget, isFalse);
      expect(res.appliedActions, [ContextTrimAction.rejected]);
      expect(res.rejectionReason, isNotNull);
    });
  });

  group('ChatContextCoordinator.previewNextTurn 严格只读', () {
    test('零模型调用、零写库、零写诊断且 inputBudget <= 0 返回 budgetWarning 不崩溃', () async {
      final fixture = createTestDatabase(name: 'preview_next_turn');
      final db = fixture.database;
      addTearDown(() async {
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });

      final convRepo = ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, fixture.directory),
      );
      final runsRepo = AgentRunRepository(db);
      final summariesRepo = AgentContextRepository(db);
      final requestsRepo = ModelRequestRepository(db);

      final conv = await convRepo.createConversation(title: '只读预览测试');
      final u1 = await convRepo.appendMessage(
        ChatMessage(
          id: 'u1',
          conversationId: conv.id,
          role: ChatRole.user,
          parts: const [TextPart(text: '你好，帮我看看预算')],
          createdAt: DateTime(2026, 5, 1),
        ),
      );

      final provider = ScriptedProvider(ApiProtocol.openaiCompletions);
      var diagnosticsWrites = 0;
      final coordinator = ChatContextCoordinator(
        conversations: convRepo,
        runs: runsRepo,
        summaries: summariesRepo,
        requests: requestsRepo,
        keys: SecureKeyStorage(),
        buildProvider: (_, _) => provider,
        onDiagnostics: (_, _) => diagnosticsWrites++,
      );

      final profile = ProviderProfile(
        id: 'p1',
        name: 'test',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://example.invalid/v1',
        createdAt: DateTime(2026, 5, 1),
      );
      final tinyConfig = RunConfiguration(
        connection: RunConnection(
          profileId: profile.id,
          protocol: profile.protocol.name,
          baseUrl: profile.baseUrl,
          requiresKey: true,
        ),
        modelSelection: ModelSelection(
          profileId: profile.id,
          modelId: 'm1',
          maxOutputTokens: 4096,
        ),
        contextWindow: 2048, // 故意小于输出预留 4096，令 inputBudget <= 0
        contextPolicy: const ContextPolicy(margin: 1024),
        systemPrompt: '系统行为模板',
        conversationMode: ConversationMode.chat,
      );

      final prepared = PreparedContext(
        assistantId: null,
        conversationId: conv.id,
        branchHeadId: u1.id,
        profile: profile,
        configuration: tinyConfig,
        protectedIds: {u1.id},
        reloadMessages: () async => const [],
        assembledPrompt: const AssembledSystemPrompt(
          text: '系统行为模板',
          mode: ConversationMode.chat,
          builtinVersion: '0.5',
          traces: [
            PromptModuleTrace(
              id: 'shared_behavior',
              label: '共享对话规范',
              source: PromptModuleSource.builtinTemplate,
              status: PromptModuleStatus.active,
              estimatedTokens: 25,
            ),
          ],
          behaviorPromptTokens: 25,
          assistantPersonaTokens: 0,
          userInstructionsTokens: 0,
        ),
        request: ChatRequest(
          modelId: 'm1',
          systemPrompt: '系统行为模板',
          maxOutputTokens: 4096,
          messages: const [
            ResolvedMessage(
              sourceMessageId: 'u1',
              role: ChatRole.user,
              parts: [ResolvedText('你好，帮我看看预算')],
            ),
          ],
        ),
      );

      final preview = await coordinator.previewNextTurn(
        prepared,
        RunCancellation(),
      );

      // 不抛异常，返回清晰预算告警
      expect(preview.budgetWarning, isNotNull);
      expect(preview.breakdown.behaviorPromptTokens, greaterThan(0));
      expect(preview.breakdown.historyAndSummaryTokens, greaterThan(0));
      expect(preview.moduleOrder, isNotEmpty);
      // 绝对零副作用：零模型请求、零写诊断、零写摘要表
      expect(provider.requests, isEmpty);
      expect(diagnosticsWrites, 0);
      expect(await summariesRepo.list(conv.id), isEmpty);
      expect(await requestsRepo.list(conv.id), isEmpty);
    });

    test('超限裁剪 Stage 1 降级历史视觉截图到 minimal，真正释放图像预算而非空操作', () {
      Attachment img(String id) => Attachment(
        id: id,
        kind: AttachmentKind.image,
        name: '$id.png',
        mimeType: 'image/png',
        size: 1024,
        localPath: '/tmp/$id.png',
        createdAt: DateTime(2026),
      );
      final messages = <ResolvedMessage>[
        for (var i = 0; i < 4; i++) ...[
          ResolvedMessage(
            sourceMessageId: 'a$i',
            role: ChatRole.assistant,
            parts: [
              ResolvedToolCall(
                callId: 'c$i',
                toolName: 'capture_screen',
                arguments: const {},
              ),
            ],
          ),
          ResolvedMessage(
            sourceMessageId: 't$i',
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'c$i',
                content: 'ok',
                visualImageTurnId: 'a$i',
                images: [img('shot_$i')],
              ),
            ],
          ),
        ],
      ];
      final beforeImages = messages
          .expand((m) => m.parts)
          .whereType<ResolvedToolResult>()
          .fold<int>(0, (sum, r) => sum + r.images.length);
      expect(beforeImages, 4);

      final result = ContextBudgetGovernance.applyOverflowTrimming(
        messages: messages,
        fixedPrefixTokens: 0,
        inputBudget: 2500,
        protectedMessageIds: const {},
      );
      final afterImages = result.messages
          .expand((m) => m.parts)
          .whereType<ResolvedToolResult>()
          .fold<int>(0, (sum, r) => sum + r.images.length);
      expect(
        result.appliedActions,
        contains(ContextTrimAction.downgradeOldVisualImages),
      );
      expect(afterImages, lessThan(beforeImages));
      expect(afterImages, 1);
    });
  });
}
