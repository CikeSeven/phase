import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/features/skills/skill_package.dart';
import 'package:phase/features/tools/tool.dart';

import 'skill_test_support.dart';

void main() {
  late SkillFixture fixture;
  setUp(() {
    fixture = SkillFixture();
  });
  tearDown(() => fixture.close());

  test('本地目录解析 YAML 多行说明与脚本，不执行脚本，生成合法 slug', () async {
    final marker = File('${fixture.directory.path}/executed');
    final package = await fixture.prepare(
      text: '---\nname: 整理文档\ndescription: |\n  第一行\n  第二行\nallowed-tools: [shell]\n---\n指导',
      files: {'scripts/run.sh': utf8.encode('touch ${marker.path}')},
    );
    expect(package.name, '整理文档');
    expect(package.description, '第一行\n第二行');
    expect(package.slug, isNotEmpty);
    expect(package.resources.keys, containsAll(['SKILL.md', 'scripts/run.sh']));
    expect(await marker.exists(), isFalse);
  });

  for (final wrapped in [false, true]) {
    test('ZIP 导入与目录资源一致，包装目录 $wrapped', () async {
      final source = await fixture.prepare(
        files: {'resources/sample.txt': utf8.encode('月相')},
      );
      final prefix = wrapped ? 'document/' : '';
      final zip = await fixture.zip(
        Archive()
          ..add(ArchiveFile.string('${prefix}SKILL.md', sampleSkill))
          ..add(ArchiveFile.string('${prefix}resources/sample.txt', '月相')),
      );
      final prepared = await fixture.repository.packages.prepare(
        zip.path,
        zip: true,
        cancellation: RunCancellation(),
      );
      expect(prepared.name, source.name);
      expect(prepared.resources.keys.toSet(), source.resources.keys.toSet());
      expect(
        await File('${prepared.directory.path}/SKILL.md').readAsString(),
        sampleSkill,
      );
      await prepared.discard();
    });
  }

  for (final path in [
    '../escape',
    '/absolute',
    'a/../../escape',
    'a\\escape',
    'C:/escape',
    'a//b',
    'a/./b',
  ]) {
    test('ZIP 拒绝路径 $path，清理 staging', () async {
      final zip = await fixture.zip(
        Archive()
          ..add(ArchiveFile.string('SKILL.md', sampleSkill))
          ..add(ArchiveFile.string(path, 'bad')),
      );
      if (path.contains('\\')) {
        // 编码器规范化反斜杠；还原真实不安全文件名再验证导入器。
        final bytes = await zip.readAsBytes();
        final normalized = utf8.encode(path.replaceAll('\\', '/'));
        for (var i = 0; i <= bytes.length - normalized.length; i++) {
          if (List.generate(normalized.length, (j) => bytes[i + j]).join(',') ==
              normalized.join(',')) {
            bytes.setRange(i, i + normalized.length, utf8.encode(path));
          }
        }
        await zip.writeAsBytes(bytes);
      }
      await expectLater(
        fixture.repository.packages.prepare(
          zip.path,
          zip: true,
          cancellation: RunCancellation(),
        ),
        throwsA(isA<SkillFailure>()),
      );
      expect(
        await fixture.repository.packages.stagingRoot.list().toList(),
        isEmpty,
      );
    });
  }

  test('不跟随目录内符号链接', () async {
    final source = await fixture.source();
    await Link('${source.path}/external').create(fixture.directory.path);
    await expectLater(
      fixture.repository.packages.prepare(
        source.path,
        zip: false,
        cancellation: RunCancellation(),
      ),
      throwsA(
        isA<SkillFailure>().having((e) => e.code, 'code', 'linkUnsupported'),
      ),
    );
  });

  test('ZIP 链接在解压前拒绝', () async {
    final file = ArchiveFile.string('link', '../outside')..mode = 0xa1ff;
    final zip = await fixture.zip(
      Archive()
        ..add(ArchiveFile.string('SKILL.md', sampleSkill))
        ..add(file),
    );
    await expectLater(
      fixture.repository.packages.prepare(
        zip.path,
        zip: true,
        cancellation: RunCancellation(),
      ),
      throwsA(isA<SkillFailure>()),
    );
  });

  test('单文件超限与损坏 ZIP 都失败并清理 staging', () async {
    final zip = await fixture.zip(
      Archive()
        ..add(ArchiveFile.string('SKILL.md', sampleSkill))
        ..add(
          ArchiveFile.bytes('large', List.filled(SkillLimits.fileBytes + 1, 0)),
        ),
    );
    await expectLater(
      fixture.repository.packages.prepare(
        zip.path,
        zip: true,
        cancellation: RunCancellation(),
      ),
      throwsA(
        isA<SkillFailure>().having((e) => e.code, 'code', 'packageTooLarge'),
      ),
    );
    await zip.writeAsString('broken');
    await expectLater(
      fixture.repository.packages.prepare(
        zip.path,
        zip: true,
        cancellation: RunCancellation(),
      ),
      throwsA(isA<SkillFailure>()),
    );
    expect(
      await fixture.repository.packages.stagingRoot.list().toList(),
      isEmpty,
    );
  });

  for (final text in [
    '无 frontmatter',
    '---\nname: a\n---\n缺少说明',
    '---\nname: [a]\ndescription: b\n---\n错误类型',
    '---\nname: a\nname: b\ndescription: c\n---\n重复键',
  ]) {
    test('无效 frontmatter 抛出 SkillFailure：$text', () async {
      await expectLater(
        fixture.prepare(text: text),
        throwsA(isA<SkillFailure>()),
      );
    });
  }

  test('buildSkillMarkdown 生成合法 frontmatter 并可无损解析', () {
    final built = buildSkillMarkdown(
      name: 'daily-brief',
      description: '整理每日简报与待办',
      body: '# 步骤\n\n1. 收集摘要',
    );
    final parsed = parseSkillFrontmatter(built);
    expect(parsed.name, 'daily-brief');
    expect(parsed.description, '整理每日简报与待办');
    expect(parsed.body, contains('# 步骤'));
  });

  test('parseGitHubSkillUrl 解析仓库、子目录、blob 与简写格式并拒绝非法链接', () {
    final tree = parseGitHubSkillUrl(
      'https://github.com/anthropics/skills/tree/main/skills/docx',
    )!;
    expect(tree.owner, 'anthropics');
    expect(tree.repo, 'skills');
    expect(tree.ref, 'main');
    expect(tree.subDir, 'skills/docx');

    final blob = parseGitHubSkillUrl(
      'https://github.com/owner/repo/blob/dev/my-skill/SKILL.md',
    )!;
    expect(blob.ref, 'dev');
    expect(blob.subDir, 'my-skill');

    final shorthand = parseGitHubSkillUrl('owner/repo/skills/writer')!;
    expect(shorthand.owner, 'owner');
    expect(shorthand.repo, 'repo');
    expect(shorthand.ref, isNull);
    expect(shorthand.subDir, 'skills/writer');

    expect(parseGitHubSkillUrl('https://gitlab.com/owner/repo'), isNull);
    expect(parseGitHubSkillUrl('not-a-repo'), isNull);
  });

  test('已经取消的导入不落半成品', () async {
    final source = await fixture.source();
    await expectLater(
      fixture.repository.packages.prepare(
        source.path,
        zip: false,
        cancellation: RunCancellation()..cancel(),
      ),
      throwsA(isA<ToolCancelled>()),
    );
    expect(await fixture.repository.list(), isEmpty);
  });
}
