import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/features/skills/manage_skill_tool.dart';
import 'package:phase/features/tools/tool.dart';

import '../tools/tool_loop_harness.dart';
import 'skill_test_support.dart';

void main() {
  late SkillFixture fixture;
  late AssistantRepository assistants;
  late String assistantId;
  late ToolContext context;
  var mutatedCount = 0;

  setUp(() async {
    fixture = SkillFixture();
    assistants = AssistantRepository(fixture.database);
    final assistant = await assistants.ensureDefault();
    assistantId = assistant.id;
    mutatedCount = 0;
    context = ToolContext(
      conversationId: 'conv-1',
      runId: 'run-1',
      toolCallId: 'call-1',
      storage: ArtifactStorage(
        root: fixture.directory,
        loadAttachments: (_) async => const [],
        saveAttachment: (_) async {},
      ),
      attachments: const [],
    );
  });

  tearDown(() => fixture.close());

  ManageSkillTool buildTool() => ManageSkillTool(
    loadRepository: () async => fixture.repository,
    assistants: assistants,
    assistantId: assistantId,
    onMutated: () => mutatedCount++,
  );

  test(
    'manage_skill 完整生命周期：create / list / update / set_enabled / delete',
    () async {
      final tool = buildTool();

      final created = await tool.execute(
        {
          'action': 'create',
          'name': 'release-notes',
          'skillDescription': '按变更日志生成发布说明',
          'body': '# 流程\n1. 读取提交记录',
          'files': {'references/template.md': '## 模板'},
        },
        context,
        RunCancellation(),
      );
      expect(created.ok, isTrue);
      expect(mutatedCount, 1);
      final createdJson = jsonDecode(created.content) as Map<String, dynamic>;
      final createdSkill = createdJson['skill'] as Map<String, dynamic>;
      expect(createdSkill['slug'], 'release-notes');
      expect(createdSkill['path'], '/skills/release-notes');
      expect(createdSkill['boundToAssistant'], isTrue);
      expect((await assistants.getById(assistantId))!.skillIds, {
        'release-notes',
      });

      // 重复创建同名 Skill 失败
      final dup = await tool.execute(
        {
          'action': 'create',
          'name': 'release-notes',
          'skillDescription': '重复',
          'body': '正文',
        },
        context,
        RunCancellation(),
      );
      expect(dup.ok, isFalse);

      // list 列出已安装 Skill
      final listed = await tool.execute(
        {'action': 'list'},
        context,
        RunCancellation(),
      );
      expect(listed.ok, isTrue);
      final listJson = jsonDecode(listed.content) as Map<String, dynamic>;
      expect((listJson['skills'] as List), hasLength(1));

      // update 更新正文、新增脚本并删除旧参考文件
      final updated = await tool.execute(
        {
          'action': 'update',
          'name': 'release-notes',
          'skillDescription': '新版发布说明指南',
          'body': '# 新流程',
          'files': {
            'references/template.md': null,
            'scripts/format.py': 'print("ok")',
          },
        },
        context,
        RunCancellation(),
      );
      expect(updated.ok, isTrue);
      expect(mutatedCount, 2);
      final afterUpdate = (await fixture.repository.get('release-notes'))!;
      expect(afterUpdate.snapshot.description, '新版发布说明指南');
      expect(
        afterUpdate.snapshot.resources.keys,
        containsAll(['SKILL.md', 'scripts/format.py']),
      );
      expect(
        afterUpdate.snapshot.resources.containsKey('references/template.md'),
        isFalse,
      );

      // set_enabled 关闭当前助手绑定
      final toggled = await tool.execute(
        {
          'action': 'set_enabled',
          'name': 'release-notes',
          'enabled': true,
          'bindToAssistant': false,
        },
        context,
        RunCancellation(),
      );
      expect(toggled.ok, isTrue);
      expect((await assistants.getById(assistantId))!.skillIds, isEmpty);

      // delete 删除 Skill
      final deleted = await tool.execute(
        {'action': 'delete', 'name': 'release-notes'},
        context,
        RunCancellation(),
      );
      expect(deleted.ok, isTrue);
      expect(await fixture.repository.get('release-notes'), isNull);
    },
  );

  test('manage_skill 支持 import_dir，缺失目标返回失败', () async {
    final tool = buildTool();
    final src = await fixture.source(
      text: '---\nname: local-kit\ndescription: 本地导入技能\n---\n步骤内容',
      files: {'references/a.txt': utf8.encode('hello')},
    );
    final imported = await tool.execute(
      {'action': 'import_dir', 'path': src.path},
      context,
      RunCancellation(),
    );
    expect(imported.ok, isTrue);
    expect(await fixture.repository.findByNameOrId('local-kit'), isNotNull);

    final missing = await tool.execute(
      {'action': 'delete', 'name': 'nonexistent'},
      context,
      RunCancellation(),
    );
    expect(missing.ok, isFalse);

    final badAction = await tool.execute(
      {'action': 'unknown'},
      context,
      RunCancellation(),
    );
    expect(badAction.ok, isFalse);
  });

  test('同一轮对话中 manage_skill 创建后下一轮立即热刷新并可直接 read_skill', () async {
    final h = await ToolLoopHarness.create();
    h.onConfirmation = (_) async => ToolDecision.approved;

    h.provider.turns.addAll([
      toolTurn(
        callId: 'c1',
        toolName: 'manage_skill',
        arguments: jsonEncode({
          'action': 'create',
          'name': 'hot-skill',
          'skillDescription': '测试同轮热刷新',
          'body': '同轮即可读取的专属指导内容',
        }),
      ),
      toolTurn(
        callId: 'c2',
        toolName: 'read_skill',
        arguments: jsonEncode({'name': 'hot-skill'}),
      ),
      textTurn('已创建并成功读取 hot-skill'),
    ]);

    await h.controller().send('帮我创建一个 hot-skill 并立即读取它');

    final records = await h.recordsByCall();
    expect(records['c1']!.status, ToolCallStatus.succeeded);
    expect(records['c2']!.status, ToolCallStatus.succeeded);
    expect(records['c2']!.result, contains('同轮即可读取的专属指导内容'));

    // 第二轮模型请求里应已包含增量注入的新 Skill 目录和 read_skill 工具。
    final secondRequest = h.provider.requests[1];
    expect(secondRequest.tools.any((t) => t.name == 'read_skill'), isTrue);
    expect((await h.latestRun()).status, RunStatus.completed);

    final repo = await h.container.read(skillRepositoryProvider.future);
    final saved = await repo.findByNameOrId('hot-skill');
    expect(saved, isNotNull);
    expect(
      await File(p.join(saved!.snapshot.installedPath, 'SKILL.md')).exists(),
      isTrue,
    );
  });

  test('manage_skill list 存在未绑定 Skill 时返回绑定提示，全部绑定后省略提示', () async {
    final tool = buildTool();
    final created = await tool.execute(
      {
        'action': 'create',
        'name': 'unbound-ops',
        'skillDescription': '仅全局安装暂未绑定助手',
        'body': '步骤说明',
        'bindToAssistant': false,
      },
      context,
      RunCancellation(),
    );
    expect(created.ok, isTrue);

    final listUnbound = await tool.execute(
      {'action': 'list'},
      context,
      RunCancellation(),
    );
    expect(listUnbound.ok, isTrue);
    final unboundJson = jsonDecode(listUnbound.content) as Map<String, dynamic>;
    expect(unboundJson['hint'], contains('bindToAssistant: true'));

    final bound = await tool.execute(
      {
        'action': 'set_enabled',
        'name': 'unbound-ops',
        'enabled': true,
        'bindToAssistant': true,
      },
      context,
      RunCancellation(),
    );
    expect(bound.ok, isTrue);

    final listBound = await tool.execute(
      {'action': 'list'},
      context,
      RunCancellation(),
    );
    final boundJson = jsonDecode(listBound.content) as Map<String, dynamic>;
    expect(boundJson.containsKey('hint'), isFalse);
  });
}
