import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/tool_discovery_strategy.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/features/chat/extensions_picker_sheet.dart';
import 'package:phase/features/chat/mcp_secret_input_sheet.dart';
import 'package:phase/features/mcp/mcp_json_import_sheet.dart';
import 'package:phase/features/mcp/mcp_secret_request.dart';
import 'package:phase/features/mcp/mcp_servers_page.dart';
import 'package:phase/features/skills/skill_resource_page.dart';

import '../mcp/mcp_memory_transport.dart';
import '../tools/tool_loop_harness.dart';

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(condition(), isTrue, reason: '等待真实文件与数据库 IO 完成');
}

Future<void> _pumpIo(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('McpSecretInputSheet 空提交校验、安全提交与取消 (dark=$dark)', (
      tester,
    ) async {
      McpSecretInputResult? result;
      const req = McpSecretInputRequest(
        runId: 'r1',
        toolCallId: 'c1',
        serverId: 'srv-1',
        serverName: 'GitHub MCP',
        fields: [
          McpSecretField(
            kind: McpSecretFieldKind.bearer,
            key: 'Authorization',
            label: '访问令牌',
          ),
          McpSecretField(
            kind: McpSecretFieldKind.env,
            key: 'GITHUB_TOKEN',
            label: 'GitHub Token',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await Navigator.of(context)
                      .push<McpSecretInputResult>(
                        MaterialPageRoute(
                          builder: (_) => const Scaffold(
                            body: McpSecretInputSheet(request: req),
                          ),
                        ),
                      );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // 空提交展示校验错误，不关闭面板
      await tester.tap(find.byKey(const ValueKey('mcp-secret-submit')));
      await tester.pumpAndSettle();
      expect(find.textContaining('请至少填写一项凭据'), findsOneWidget);
      expect(result, isNull);

      // 填写字段后提交
      await tester.enterText(
        find.byKey(const ValueKey('mcp-secret-field-bearer-Authorization')),
        'bearer-val',
      );
      await tester.enterText(
        find.byKey(const ValueKey('mcp-secret-field-env-GITHUB_TOKEN')),
        'ghp-val',
      );
      await tester.tap(find.byKey(const ValueKey('mcp-secret-submit')));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.submitted, isTrue);
      expect(result!.bearer, 'bearer-val');
      expect(result!.envSecrets, {'GITHUB_TOKEN': 'ghp-val'});
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('ExtensionsPickerSheet 在聊天中快速切换助手的 Skill 与 MCP 绑定', (
    tester,
  ) async {
    late ToolLoopHarness h;
    late String skillId;
    late String mcpId;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create();
      final skills = await h.container.read(skillRepositoryProvider.future);
      final created = await skills.createOrUpdate(
        name: 'quick-skill',
        description: '快捷扩展测试',
        body: '内容',
      );
      skillId = created.id;
      final mcpRepo = await h.container.read(
        mcpServerRepositoryProvider.future,
      );
      final saved = await mcpRepo.save(McpMemoryTransport().profile());
      mcpId = saved.id;
      final assistants = await h.container.read(
        assistantRepositoryProvider.future,
      );
      await assistants.ensureDefault();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ExtensionsPickerSheet()),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(ValueKey('ext-skill-$skillId')).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();

    // 切换 Skill 绑定
    await tester.tap(find.byKey(ValueKey('ext-skill-$skillId')));
    await _pumpIo(tester);
    await tester.pumpAndSettle();

    final assistants = (await tester.runAsync(
      () => h.container.read(assistantRepositoryProvider.future),
    ))!;
    final afterSkill = (await tester.runAsync(assistants.ensureDefault))!;
    expect(afterSkill.skillIds, {skillId});

    // 切换到 MCP Tab 并绑定 MCP 服务
    await tester.tap(find.text('MCP'));
    await _pumpUntil(
      tester,
      () => find.byKey(ValueKey('ext-mcp-$mcpId')).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('ext-mcp-$mcpId')));
    await _pumpIo(tester);
    await tester.pumpAndSettle();

    final afterMcp = (await tester.runAsync(assistants.ensureDefault))!;
    expect(afterMcp.mcpServerIds, {mcpId});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpIo(tester);
  });

  testWidgets('SkillResourcePage 支持在线编辑并保存回磁盘', (tester) async {
    late ToolLoopHarness h;
    late String skillId;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create();
      final skills = await h.container.read(skillRepositoryProvider.future);
      final created = await skills.createOrUpdate(
        name: 'editable-skill',
        description: '在线编辑测试',
        body: '初始内容',
      );
      skillId = created.id;
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: SkillResourcePage(id: skillId, path: 'SKILL.md'),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.textContaining('初始内容').evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('skill-resource-toggle-edit')));
    await tester.pumpAndSettle();

    const edited = '---\nname: editable-skill\ndescription: 已更新描述\n---\n编辑后的正文';
    await tester.enterText(
      find.byKey(const ValueKey('skill-resource-editor')),
      edited,
    );
    await tester.tap(find.byKey(const ValueKey('skill-resource-save')));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('skill-resource-editor'))
          .evaluate()
          .isEmpty,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('编辑后的正文'), findsOneWidget);

    final loaded = (await tester.runAsync(() async {
      final skills = await h.container.read(skillRepositoryProvider.future);
      return skills.readResourceText(skillId, 'SKILL.md');
    }))!;
    expect(loaded.content, edited);
    expect(loaded.entry.snapshot.description, '已更新描述');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpIo(tester);
  });

  testWidgets('McpJsonImportSheet 粘贴导入标准 JSON 与 McpServersPage 暴露模式持久化', (
    tester,
  ) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create();
      await (await h.container.read(assistantRepositoryProvider.future))
          .ensureDefault();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const McpServersPage(),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('mcp-empty-import-json'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mcp-empty-import-json')));
    await tester.pumpAndSettle();
    expect(find.byType(McpJsonImportSheet), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('mcp-json-input')),
      '{"mcpServers":{"demo-npx":{"command":"npx","args":["-y","@demo/mcp"]}}}',
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('demo-npx'),
      120,
      scrollable: find
          .descendant(
            of: find.descendant(
              of: find.byType(McpJsonImportSheet),
              matching: find.byType(ListView),
            ),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('demo-npx'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mcp-json-import-submit')));
    await _pumpUntil(
      tester,
      () => find.byType(McpJsonImportSheet).evaluate().isEmpty,
    );
    await _pumpIo(tester);
    await tester.pumpAndSettle();

    final list = (await tester.runAsync(() async {
      final mcpRepo = await h.container.read(
        mcpServerRepositoryProvider.future,
      );
      return mcpRepo.list();
    }))!;
    expect(list.single.profile.name, 'demo-npx');

    // 切换统一工具发现策略为 MCP代理，验证新旧偏好同步持久化
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mcp-exposure-mode')),
      150,
    );
    await tester.tap(find.text('MCP代理'));
    await _pumpIo(tester);
    await tester.pumpAndSettle();

    expect(
      h.container.read(settingsStorageProvider).readToolDiscoveryStrategy(),
      ToolDiscoveryStrategy.mcpProxyOnly,
    );
    expect(
      h.container.read(settingsStorageProvider).readMcpToolExposureMode(),
      McpToolExposureMode.proxy,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpIo(tester);
  });
}
