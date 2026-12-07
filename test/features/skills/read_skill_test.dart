import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/features/skills/read_skill_tool.dart';
import 'package:phase/features/tools/tool.dart';

import 'skill_test_support.dart';

void main() {
  late SkillFixture fixture;
  setUp(() {
    fixture = SkillFixture();
  });
  tearDown(() => fixture.close());

  test('分页可无损重组 Unicode 和转义文本，并按明确路径读取资源与文件清单', () async {
    final content = '月🌙"\\\n' * 5000;
    final skill = await fixture.install(
      files: {'resources/long.txt': utf8.encode(content)},
    );
    final entryPage = await readSkillResource(
      skill.snapshot,
      'SKILL.md',
      cancellation: RunCancellation(),
    );
    expect(entryPage['path'], '/skills/${skill.slug}');
    expect(entryPage['files'], containsAll(['SKILL.md', 'resources/long.txt']));

    var offset = 0;
    final result = StringBuffer();
    do {
      final page = await readSkillResource(
        skill.snapshot,
        'resources/long.txt',
        offset: offset,
        cancellation: RunCancellation(),
      );
      expect(
        utf8.encode(jsonEncode(page)).length,
        lessThanOrEqualTo(12 * 1024),
      );
      result.write(page['content']);
      if (page['nextOffset'] == null) break;
      expect(page['nextOffset'] as int, greaterThan(offset));
      offset = page['nextOffset'] as int;
    } while (true);
    expect(result.toString(), content);
  });

  test('支持实时磁盘修改读取；缺失、越界、二进制与符号链接返回明确错误', () async {
    final skill = await fixture.install(
      files: {
        'resources/blob': [0, 255],
        'resources/file.txt': utf8.encode('原文'),
      },
    );
    for (final path in [
      '../SKILL.md',
      '/SKILL.md',
      'missing',
      'resources/blob',
    ]) {
      await expectLater(
        readSkillResource(
          skill.snapshot,
          path,
          cancellation: RunCancellation(),
        ),
        throwsA(isA<SkillFailure>()),
      );
    }

    // 实时修改磁盘文件无需 SHA-256 校验，立即可读到最新内容。
    final file = File('${skill.snapshot.installedPath}/resources/file.txt');
    await file.writeAsString('实时更新的内容');
    final live = await readSkillResource(
      skill.snapshot,
      'resources/file.txt',
      cancellation: RunCancellation(),
    );
    expect(live['content'], '实时更新的内容');

    await file.delete();
    await expectLater(
      readSkillResource(
        skill.snapshot,
        'resources/file.txt',
        cancellation: RunCancellation(),
      ),
      throwsA(
        isA<SkillFailure>().having((e) => e.code, 'code', 'missingResource'),
      ),
    );

    await Link(file.path).create('${skill.snapshot.installedPath}/SKILL.md');
    await expectLater(
      readSkillResource(
        skill.snapshot,
        'resources/file.txt',
        cancellation: RunCancellation(),
      ),
      throwsA(isA<SkillFailure>().having((e) => e.code, 'code', 'invalidPath')),
    );
  });

  test('read_skill 支持 name / slug / skillId 读取，并遵守助手绑定与全局开关', () async {
    final first = await fixture.install(
      files: {'scripts/run.sh': utf8.encode('echo ready')},
    );
    final second = await fixture.install(
      text: sampleSkill.replaceAll('整理文档', '另一个 Skill'),
    );
    final assistants = AssistantRepository(fixture.database);
    var assistant = (await assistants.ensureDefault()).copyWith(
      skillIds: {first.id},
    );
    await assistants.save(assistant);
    final tool = ReadSkillTool(
      loadRepository: () async => fixture.repository,
      assistants: assistants,
      assistantId: assistant.id,
    );
    final storage = ArtifactStorage(
      root: fixture.directory,
      loadAttachments: (_) async => [],
      saveAttachment: (_) async {},
    );
    final context = ToolContext(
      conversationId: 'c',
      runId: 'r',
      toolCallId: 't',
      storage: storage,
      attachments: [],
    );

    // 按可读名称读取
    final byName = await tool.execute(
      {'name': first.snapshot.name},
      context,
      RunCancellation(),
    );
    expect(byName.ok, isTrue);
    expect(byName.content, contains('读取文档中的实际内容'));

    // 按兼容 skillId 读取脚本
    final script = await tool.execute(
      {'skillId': first.id, 'relativePath': 'scripts/run.sh'},
      context,
      RunCancellation(),
    );
    expect(script.ok, isTrue);
    expect(script.content, contains('echo ready'));

    // 未绑定助手的 Skill 被拒绝
    final denied = await tool.execute(
      {'name': second.snapshot.name},
      context,
      RunCancellation(),
    );
    expect(denied.errorCode, 'skillDenied');

    // 解绑后不可读取
    assistant = assistant.copyWith(skillIds: {second.id});
    await assistants.save(assistant);
    final removed = await tool.execute(
      {'skillId': first.id},
      context,
      RunCancellation(),
    );
    expect(removed.errorCode, 'skillDenied');

    // 重新绑定但全局停用后返回 skillDisabled
    await assistants.save(assistant.copyWith(skillIds: {first.id}));
    await fixture.repository.setEnabled(first.id, false);
    final disabled = await tool.execute(
      {'skillId': first.id},
      context,
      RunCancellation(),
    );
    expect(disabled.errorCode, 'skillDisabled');
  });
}
