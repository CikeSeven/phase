import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/features/tools/tool.dart';

import 'skill_test_support.dart';

class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this.assets);
  final Map<String, String> assets;

  @override
  Future<ByteData> load(String key) async {
    final content = assets[key];
    if (content == null) throw FlutterError('Missing asset $key');
    final bytes = Uint8List.fromList(content.codeUnits);
    return ByteData.sublistView(bytes);
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final content = assets[key];
    if (content == null) throw FlutterError('Missing asset $key');
    return content;
  }
}

void main() {
  late SkillFixture fixture;
  setUp(() {
    fixture = SkillFixture();
  });
  tearDown(() => fixture.close());

  test('扁平目录安装、持久化与同名冲突保护，安装不自动绑定助手', () async {
    final assistants = AssistantRepository(fixture.database);
    final assistant = await assistants.ensureDefault();
    final skill = await fixture.install();
    expect((await assistants.getById(assistant.id))!.skillIds, isEmpty);
    expect(
      skill.snapshot.installedPath,
      p.join(fixture.repository.root.path, skill.slug),
    );
    expect(skill.snapshot.guestPath, '/skills/${skill.slug}');
    expect(
      await File(p.join(skill.snapshot.installedPath, 'SKILL.md')).exists(),
      isTrue,
    );
    await expectLater(
      fixture.install(),
      throwsA(
        isA<SkillFailure>().having((e) => e.code, 'code', 'duplicateName'),
      ),
    );
    await assistants.save(assistant.copyWith(skillIds: {skill.id}));
    expect((await assistants.getById(assistant.id))!.skillIds, {skill.id});
  });

  test(
    'createOrUpdate、writeResource、readResourceText 与 deleteResource 协同工作',
    () async {
      final created = await fixture.repository.createOrUpdate(
        name: 'note-helper',
        description: '整理笔记的规范',
        body: '# 步骤\n\n保持简洁。',
        files: {'references/style.md': '使用短句'},
      );
      expect(created.slug, 'note-helper');
      expect(
        created.snapshot.resources.keys,
        containsAll(['SKILL.md', 'references/style.md']),
      );

      final loaded = await fixture.repository.readResourceText(
        created.id,
        'references/style.md',
      );
      expect(loaded.content, '使用短句');
      expect(loaded.editable, isTrue);

      await fixture.repository.writeResource(
        created.id,
        'references/style.md',
        '使用短句与项目符号',
      );
      expect(
        (await fixture.repository.readResourceText(
          created.id,
          'references/style.md',
        )).content,
        '使用短句与项目符号',
      );

      // 修改 SKILL.md 时同步更新 description。
      await fixture.repository.writeResource(
        created.id,
        'SKILL.md',
        '---\nname: note-helper\ndescription: 更新后的描述\n---\n新正文',
      );
      expect(
        (await fixture.repository.get(created.id))!.snapshot.description,
        '更新后的描述',
      );

      await expectLater(
        fixture.repository.deleteResource(created.id, 'SKILL.md'),
        throwsA(
          isA<SkillFailure>().having(
            (e) => e.code,
            'code',
            'cannotDeleteEntry',
          ),
        ),
      );
      final afterDelete = await fixture.repository.deleteResource(
        created.id,
        'references/style.md',
      );
      expect(afterDelete.snapshot.resources.keys, ['SKILL.md']);
    },
  );

  test('syncFromDisk 自动发现外部写入、更新与移除的 Skill 目录', () async {
    final extDir = Directory(
      p.join(fixture.repository.root.path, 'shell-skill'),
    );
    await extDir.create(recursive: true);
    await File(
      p.join(extDir.path, 'SKILL.md'),
    ).writeAsString('---\nname: shell-skill\ndescription: 外部写入的技能\n---\n内容 A');

    final synced = await fixture.repository.syncFromDisk();
    expect(synced.map((e) => e.slug), contains('shell-skill'));
    expect(
      (await fixture.repository.findByNameOrId('SHELL-SKILL'))?.slug,
      'shell-skill',
    );

    // 外部修改 frontmatter 后同步更新。
    await File(
      p.join(extDir.path, 'SKILL.md'),
    ).writeAsString('---\nname: shell-skill\ndescription: 外部修改后的描述\n---\n内容 B');
    await fixture.repository.syncFromDisk();
    expect(
      (await fixture.repository.get('shell-skill'))!.snapshot.description,
      '外部修改后的描述',
    );

    // 外部删除目录后同步清理 DB 索引。
    await extDir.delete(recursive: true);
    await fixture.repository.syncFromDisk();
    expect(await fixture.repository.get('shell-skill'), isNull);
  });

  test('内置 skill-creator 仅首次引导，用户删除后不会重复创建', () async {
    final bundle = _FakeAssetBundle({
      'assets/skills/skill-creator/SKILL.md':
          '---\nname: skill-creator\ndescription: 创建新技能的指南\n---\n# 指南',
    });
    final repo = SkillRepository(
      fixture.database,
      Directory(p.join(fixture.directory.path, 'seeded-skills')),
      bundledAssets: bundle,
    );
    await repo.initialize();
    final seeded = await repo.get('skill-creator');
    expect(seeded, isNotNull);
    expect(seeded!.snapshot.builtin, isTrue);

    await repo.delete('skill-creator');
    expect(await repo.get('skill-creator'), isNull);

    // 再次初始化不应重新写入。
    await repo.initialize();
    expect(await repo.get('skill-creator'), isNull);
  });

  test('旧版 versions/ 目录在初始化时自动迁移至扁平目录', () async {
    final legacyRoot = Directory(p.join(fixture.directory.path, 'legacy'));
    final oldVersionDir = Directory(
      p.join(legacyRoot.path, 'versions', 'old-id', 'rev1'),
    );
    await oldVersionDir.create(recursive: true);
    await File(p.join(oldVersionDir.path, 'SKILL.md')).writeAsString(
      '---\nname: migrated-skill\ndescription: 旧版迁移技能\n---\n旧版正文',
    );
    await File(p.join(oldVersionDir.path, 'notes.txt')).writeAsString('附注');

    final newRoot = Directory(p.join(fixture.directory.path, 'flat'));
    final repo = SkillRepository(
      fixture.database,
      newRoot,
      legacyRoot: legacyRoot,
    );
    await repo.initialize();
    final migrated = await repo.findByNameOrId('migrated-skill');
    expect(migrated, isNotNull);
    expect(migrated!.slug, 'migrated-skill');
    expect(
      await File(p.join(newRoot.path, 'migrated-skill', 'notes.txt'))
          .readAsString(),
      '附注',
    );
  });

  test('删除立即解绑助手并删除目录；停用保留助手绑定', () async {
    final first = await fixture.install();
    final assistants = AssistantRepository(fixture.database);
    final assistant = await assistants.ensureDefault();
    await assistants.save(assistant.copyWith(skillIds: {first.id}));

    await fixture.repository.setEnabled(first.id, false);
    expect((await fixture.repository.get(first.id))!.enabled, isFalse);
    expect((await assistants.getById(assistant.id))!.skillIds, {first.id});

    await fixture.repository.delete(first.id);
    expect(await fixture.repository.get(first.id), isNull);
    expect((await assistants.getById(assistant.id))!.skillIds, isEmpty);
    expect(await Directory(first.snapshot.installedPath).exists(), isFalse);
  });

  test('取消更新保留原目录与助手绑定', () async {
    final first = await fixture.install();
    final assistants = AssistantRepository(fixture.database);
    final assistant = (await assistants.ensureDefault()).copyWith(
      skillIds: {first.id},
    );
    await assistants.save(assistant);
    final prepared = await fixture.prepare(text: '$sampleSkill\n新版本');
    await expectLater(
      fixture.repository.install(
        prepared,
        RunCancellation()..cancel(),
        replaceId: first.id,
      ),
      throwsA(isA<ToolCancelled>()),
    );
    await prepared.discard();
    expect(
      await File(p.join(first.snapshot.installedPath, 'SKILL.md'))
          .readAsString(),
      sampleSkill,
    );
    expect((await assistants.getById(assistant.id))!.skillIds, {first.id});
  });
}
