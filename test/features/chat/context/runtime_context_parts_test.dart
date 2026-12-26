import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/ssh_profile.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/features/chat/context/context_configuration.dart';
import 'package:phase/features/generative_ui/engine/ui_prompt_spec.dart';

void main() {
  RunConfiguration makeConfig({
    ConversationMode conversationMode = ConversationMode.chat,
    bool supportsTools = true,
    Set<String> enabledTools = const {'web_search', 'read_file', 'shell'},
    List<ToolSnapshot>? snapshots,
    WorkspaceSnapshot? workspace,
    bool generativeUiEnabled = true,
    bool writingBlockEnabled = true,
    String? projectId,
  }) => RunConfiguration(
    conversationMode: conversationMode,
    supportsTools: supportsTools,
    enabledTools: enabledTools,
    toolSnapshots:
        snapshots ??
        [
          ToolSnapshot(
            name: 'web_search',
            description: '搜索网页',
            inputSchema: const {'type': 'object'},
            source: const ToolSource(
              kind: ToolSourceKind.builtIn,
              id: 'builtIn',
              originalName: 'web_search',
              definitionRevision: 'r1',
              effectClass: ToolEffectClass.readOnly,
            ),
            promptSnippet: '搜索网页中的最新信息与来源',
            promptGuidelines: const ['引用网页内容时以 Markdown 链接标注 URL 来源。'],
          ),
          ToolSnapshot(
            name: 'shell',
            description: '执行命令',
            inputSchema: const {'type': 'object'},
            source: const ToolSource(
              kind: ToolSourceKind.builtIn,
              id: 'builtIn',
              originalName: 'shell',
              definitionRevision: 'r2',
              effectClass: ToolEffectClass.mutating,
            ),
            promptSnippet: '在当前环境执行 shell 命令',
            promptGuidelines: const ['优先使用相对路径执行命令。'],
          ),
        ],
    workspace: workspace,
    generativeUiEnabled: generativeUiEnabled,
    writingBlockEnabled: writingBlockEnabled,
    projectId: projectId,
    connection: const RunConnection(
      profileId: 'p1',
      protocol: 'openaiCompletions',
      baseUrl: 'https://example.com',
      requiresKey: false,
    ),
    modelSelection: const ModelSelection(profileId: 'p1', modelId: 'm1'),
    systemPrompt: 'sys',
  );

  test('Chat 模式下省略空 Skills、未开虚拟屏、空白默认工作区与大量冗余 promptSnippet', () {
    final defaultSessionWorkspace = WorkspaceSnapshot(
      id: 'ws-1',
      name: '会话工作区',
      kind: WorkspaceKind.session,
      rootPath: '/tmp/ws',
      environmentRoot: '/tmp/rootfs',
      environmentRevision: 'r1',
    );
    final parts = contextRuntimeParts(
      makeConfig(
        conversationMode: ConversationMode.chat,
        workspace: defaultSessionWorkspace,
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      ),
    );
    final bySection = {for (final p in parts) p.section: p.text};

    expect(bySection.containsKey('skills'), isFalse);
    expect(bySection.containsKey('environment'), isFalse);
    expect(bySection.containsKey('generative_ui'), isFalse);
    expect(bySection.containsKey('writing_block'), isFalse);
    expect(bySection['tools'], isNot(contains('在当前环境执行 shell 命令')));
    expect(bySection['tools'], contains('Markdown 链接'));
  });

  test('无工具且历史未发过时省略 tools/permissions/skills，曾发过后撤权则补发最小失效声明', () {
    final freshParts = contextRuntimeParts(
      makeConfig(
        supportsTools: false,
        enabledTools: const {},
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      ),
    );
    expect(freshParts, isEmpty);

    final revokedParts = contextRuntimeParts(
      makeConfig(
        supportsTools: false,
        enabledTools: const {},
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      ),
      previouslyEmittedSections: const {
        'tools',
        'permissions',
        'environment',
        'skills',
        'generative_ui',
        'writing_block',
      },
    );
    final bySection = {for (final p in revokedParts) p.section: p.text};
    expect(bySection['tools'], contains('当前无可调用工具'));
    expect(bySection['skills'], contains('已停用所有 Skill'));
    expect(bySection['generative_ui'], contains('已停用生成式 UI'));
    expect(bySection['writing_block'], contains('已停用可编辑文案块'));
    expect(bySection['environment'], contains('无额外工作区'));
  });

  test('Agent 模式与显式绑定项目的 Chat 模式保留工作区环境说明', () {
    final projectWorkspace = WorkspaceSnapshot(
      id: 'ws-p',
      name: '项目工作区',
      kind: WorkspaceKind.project,
      rootPath: '/tmp/project',
      environmentRoot: '/tmp/rootfs',
      environmentRevision: 'r1',
    );
    final parts = contextRuntimeParts(
      makeConfig(
        conversationMode: ConversationMode.chat,
        workspace: projectWorkspace,
        projectId: 'proj-1',
      ),
    );
    final bySection = {for (final p in parts) p.section: p.text};
    expect(bySection['environment'], isNotNull);
    expect(bySection['environment'], isNot(contains('未开放虚拟屏控制')));
  });

  test('生成式 UI 常驻基础规范兼容无工具模型，且作为稳定前缀在后续轮次不重复发射', () {
    // 1. 启用 UI 且暴露 read_ui_spec：注入常驻基础规范 + 进阶按需提示
    final withToolParts = contextRuntimeParts(
      makeConfig(
        supportsTools: true,
        enabledTools: const {'web_search', ReadUiSpecTool.toolName},
        generativeUiEnabled: true,
      ),
    );
    final withToolUi = withToolParts
        .firstWhere((p) => p.section == 'generative_ui')
        .text;
    expect(withToolUi, contains('Slider('));
    expect(withToolUi, contains('Segmented('));
    expect(withToolUi, contains('read_ui_spec'));

    // 2. 启用 UI 但不支持工具：仍注入完整基础规范，不提及 read_ui_spec
    final noToolParts = contextRuntimeParts(
      makeConfig(
        supportsTools: false,
        enabledTools: const {},
        generativeUiEnabled: true,
      ),
    );
    final noToolUi = noToolParts
        .firstWhere((p) => p.section == 'generative_ui')
        .text;
    expect(noToolUi, contains('Slider('));
    expect(noToolUi, contains('Segmented('));
    expect(noToolUi, contains('<phase-ui'));
    expect(noToolUi, isNot(contains('read_ui_spec')));

    // 3. 稳定前缀：第二轮配置未变时，RuntimeContextPart.changes 不重复发射 generative_ui
    final secondTurnChanges = RuntimeContextPart.changes(
      withToolParts,
      contextRuntimeParts(
        makeConfig(
          supportsTools: true,
          enabledTools: const {'web_search', ReadUiSpecTool.toolName},
          generativeUiEnabled: true,
        ),
      ),
    );
    expect(
      secondTurnChanges.where((p) => p.section == 'generative_ui'),
      isEmpty,
    );
  });

  test('有工具时 Chat 与 Agent 模式均注入媒体呈现规则，SSH 远程工作区仅引导 attachment 引用', () {
    final chatLocal = contextRuntimeParts(
      makeConfig(
        conversationMode: ConversationMode.chat,
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      ),
    );
    final chatTools = chatLocal.firstWhere((p) => p.section == 'tools').text;
    expect(chatTools, contains(mediaPresentationGuideline));
    expect(chatTools, contains('![说明](相对路径或 attachment:<ID>)'));
    expect(chatTools, contains('[文件名](相对路径或 attachment:<ID>)'));

    final agentLocal = contextRuntimeParts(
      makeConfig(
        conversationMode: ConversationMode.agent,
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      ),
    );
    final agentTools = agentLocal.firstWhere((p) => p.section == 'tools').text;
    expect(agentTools, contains(mediaPresentationGuideline));

    final sshWorkspace = WorkspaceSnapshot(
      id: 'ws-ssh',
      name: '远端开发机',
      kind: WorkspaceKind.project,
      rootPath: '/tmp/ssh-ws',
      environmentRoot: null,
      environmentRevision: null,
      sshProfileId: 'ssh-1',
      sshProfile: SshProfile(
        id: 'ssh-1',
        name: 'GPU 主机',
        host: '10.0.0.2',
        username: 'dev',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    final remoteParts = contextRuntimeParts(
      makeConfig(
        conversationMode: ConversationMode.agent,
        workspace: sshWorkspace,
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      ),
    );
    final remoteTools = remoteParts
        .firstWhere((p) => p.section == 'tools')
        .text;
    expect(remoteTools, contains(remoteMediaPresentationGuideline));
    expect(remoteTools, contains('![说明](attachment:<ID>)'));
    expect(remoteTools, isNot(contains(mediaPresentationGuideline)));

    // 无暴露工具时 toolUsagePrompt 返回空串，避免空壳注入。
    expect(
      toolUsagePrompt(
        makeConfig(
          supportsTools: true,
          enabledTools: const {},
          snapshots: const [],
        ),
      ),
      isEmpty,
    );
  });
}
