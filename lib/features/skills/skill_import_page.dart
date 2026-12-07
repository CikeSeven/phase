import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'skill_controller.dart';

enum _SkillImportMode { paste, github, local }

const _skillTemplate = '''---
name: my-skill
description: 简述该技能的适用场景与核心能力
---

# 目标

描述使用本技能时应遵循的步骤与约定。
''';

/// Skill 新建与导入页：支持粘贴/编写 SKILL.md、GitHub 链接下载、本地文件夹或 ZIP 导入。
class SkillImportPage extends ConsumerStatefulWidget {
  const SkillImportPage({super.key, this.replaceId, this.initialMode});

  final String? replaceId;
  final String? initialMode;

  @override
  ConsumerState<SkillImportPage> createState() => _SkillImportPageState();
}

class _SkillImportPageState extends ConsumerState<SkillImportPage> {
  late _SkillImportMode _mode;
  final _markdownController = TextEditingController();
  final _githubController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _mode = switch (widget.initialMode) {
      'paste' => _SkillImportMode.paste,
      'github' => _SkillImportMode.github,
      'local' || 'dir' || 'zip' => _SkillImportMode.local,
      _ =>
        widget.replaceId == null
            ? _SkillImportMode.paste
            : _SkillImportMode.local,
    };
  }

  @override
  void dispose() {
    _markdownController.dispose();
    _githubController.dispose();
    super.dispose();
  }

  Future<void> _saveMarkdown() async {
    final raw = _markdownController.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(content: const Text('请先输入或粘贴 SKILL.md 内容')),
      );
      return;
    }
    FocusScope.of(context).unfocus();
    final provider = skillImportControllerProvider(widget.replaceId);
    final installed = await ref.read(provider.notifier).importMarkdown(raw);
    if (!mounted || installed == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      buildAppSnackBar(
        content: Text(
          widget.replaceId == null
              ? '已创建「${installed.snapshot.name}」，可在助手中启用'
              : '已更新「${installed.snapshot.name}」',
        ),
      ),
    );
    context.pop();
  }

  Future<void> _fetchGitHub() async {
    final url = _githubController.text.trim();
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(content: const Text('请输入 GitHub 仓库或目录链接')),
      );
      return;
    }
    FocusScope.of(context).unfocus();
    await ref
        .read(skillImportControllerProvider(widget.replaceId).notifier)
        .fetchGitHub(url);
  }

  Future<void> _installPrepared() async {
    final provider = skillImportControllerProvider(widget.replaceId);
    final installed = await ref.read(provider.notifier).install();
    if (!mounted || installed == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      buildAppSnackBar(
        content: Text(
          widget.replaceId == null
              ? '已安装「${installed.snapshot.name}」，可在助手中选择使用范围'
              : '已更新「${installed.snapshot.name}」',
        ),
      ),
    );
    context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final provider = skillImportControllerProvider(widget.replaceId);
    final state = ref.watch(provider);
    final controller = ref.read(provider.notifier);
    final package = state.package;
    final previous = widget.replaceId == null
        ? null
        : ref
              .watch(skillControllerProvider(widget.replaceId!))
              .asData
              ?.value
              ?.snapshot;

    final monoStyle = QiaoyueTypography.mono(
      fontSize: 13,
      height: 20,
      color: qy.ink,
      tabular: false,
    );

    Widget? bottomBar;
    if (_mode == _SkillImportMode.paste) {
      bottomBar = AppBottomBar(
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const ValueKey('save-skill-markdown'),
            style: AppControlStyle.inkPrimary(context),
            onPressed: state.busy ? null : _saveMarkdown,
            icon: state.busy
                ? const AppLoadingIndicator.small()
                : const Icon(LucideIcons.check, size: 18),
            label: Text(widget.replaceId == null ? '保存 Skill' : '覆盖更新'),
          ),
        ),
      );
    } else if (package != null) {
      bottomBar = AppBottomBar(
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const ValueKey('install-skill'),
            style: AppControlStyle.inkPrimary(context),
            onPressed: state.busy ? null : _installPrepared,
            icon: state.busy
                ? const AppLoadingIndicator.small()
                : const Icon(LucideIcons.check, size: 18),
            label: Text(widget.replaceId == null ? '安装' : '覆盖更新'),
          ),
        ),
      );
    }

    return AppScaffold(
      title: widget.replaceId == null ? '新建 / 导入 Skill' : '更新 Skill',
      bottomBar: bottomBar,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          QiaoyueSegmentedControl<_SkillImportMode>(
            value: _mode,
            options: const [
              (value: _SkillImportMode.paste, label: '粘贴 / 新建'),
              (value: _SkillImportMode.github, label: 'GitHub'),
              (value: _SkillImportMode.local, label: '目录 / ZIP'),
            ],
            onChanged: state.busy
                ? null
                : (next) => setState(() => _mode = next),
          ),
          const SizedBox(height: 16),
          if (_mode == _SkillImportMode.paste) ...[
            Row(
              children: [
                const Expanded(
                  child: QiaoyueFieldLabel('SKILL.md 内容', requiredField: true),
                ),
                TextButton(
                  key: const ValueKey('insert-skill-template'),
                  onPressed: state.busy
                      ? null
                      : () => setState(() {
                          _markdownController.text = _skillTemplate;
                        }),
                  child: Text(
                    '插入模板',
                    style: TextStyle(fontSize: 13, color: qy.accent),
                  ),
                ),
              ],
            ),
            TextField(
              key: const ValueKey('skill-markdown-input'),
              controller: _markdownController,
              enabled: !state.busy,
              minLines: 10,
              maxLines: 22,
              style: monoStyle,
              decoration: const InputDecoration(
                hintText:
                    '---\nname: my-skill\ndescription: 一句话说明用途\n---\n\n# 指令内容',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '支持 YAML frontmatter（name / description），保存后将写入 /skills/<名称>/SKILL.md。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ] else if (_mode == _SkillImportMode.github) ...[
            const QiaoyueFieldLabel('GitHub 链接', requiredField: true),
            TextField(
              key: const ValueKey('skill-github-url'),
              controller: _githubController,
              enabled: !state.busy,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              style: monoStyle,
              onSubmitted: (_) => _fetchGitHub(),
              decoration: const InputDecoration(
                hintText: 'https://github.com/owner/repo/tree/main/skills/name',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '支持完整目录链接、SKILL.md 链接或 owner/repo[/path] 简写；将下载包含 SKILL.md 的完整目录。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('fetch-github-skill'),
                style: AppControlStyle.inkPrimary(context, compact: true),
                onPressed: state.busy ? null : _fetchGitHub,
                icon: const Icon(LucideIcons.download, size: 16),
                label: const Text('拉取并预览'),
              ),
            ),
          ] else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '选择包含 SKILL.md 的本地目录或 .zip 压缩包。导入后保留独立副本。',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 20 / 13.5,
                  color: qy.ink2,
                ),
              ),
            ),
            const SizedBox(height: 12),
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  key: const ValueKey('pick-skill-zip'),
                  icon: LucideIcons.folderArchive,
                  title: '选择 ZIP',
                  subtitle: '导入打包好的 .zip 文件',
                  onTap: state.busy ? null : () => controller.pick(true),
                ),
                QiaoyueSettingsRow(
                  key: const ValueKey('pick-skill-directory'),
                  icon: LucideIcons.folderOpen,
                  title: '选择目录',
                  subtitle: '导入包含 SKILL.md 的本地文件夹',
                  onTap: state.busy ? null : () => controller.pick(false),
                ),
              ],
            ),
          ],
          if (state.busy) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.panelAll,
                border: Border.all(color: qy.line),
              ),
              child: Row(
                children: [
                  const AppLoadingIndicator.small(),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      state.phase.isEmpty ? '正在读取…' : state.phase,
                      style: TextStyle(fontSize: 13.5, color: qy.ink),
                    ),
                  ),
                  TextButton(
                    onPressed: controller.cancel,
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          ] else if (state.phase.isNotEmpty &&
              package == null &&
              _mode != _SkillImportMode.paste) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                state.phase,
                style: TextStyle(fontSize: 13, color: qy.ink2),
              ),
            ),
          ],
          if (state.error != null) ...[
            const SizedBox(height: 14),
            QiaoyueStatusBanner(
              icon: LucideIcons.circleAlert,
              title: state.error!,
              tone: QiaoyuePillTone.warning,
            ),
          ],
          if (_mode != _SkillImportMode.paste && package != null) ...[
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '待安装预览'),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.cardAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    package.name,
                    style: QiaoyueTypography.serif(
                      fontSize: 18,
                      height: 26,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  if (package.description.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      package.description,
                      style: TextStyle(
                        fontSize: 14,
                        height: 21 / 14,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    '/skills/${package.slug} · ${package.source}',
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink2,
                      tabular: false,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${package.resources.length} 个文件 · '
                    '${(package.resources.values.fold<int>(0, (n, r) => n + r.size) / 1024).toStringAsFixed(1)} KiB',
                    style: TextStyle(fontSize: 12.5, color: qy.ink2),
                  ),
                  if (previous != null) ...[
                    const SizedBox(height: 10),
                    const QiaoyueDashedDivider(),
                    const SizedBox(height: 10),
                    Text(
                      '新增 ${package.resources.keys.where((k) => !previous.resources.containsKey(k)).length} · '
                      '保留/覆盖 ${package.resources.keys.where((k) => previous.resources.containsKey(k)).length} · '
                      '移除 ${previous.resources.keys.where((k) => !package.resources.containsKey(k)).length} 个文件',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            QiaoyueGroupedCard(
              children: [
                Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                    childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                    title: Text(
                      '包内文件（${package.resources.length}）',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    children: [
                      for (final path
                          in package.resources.keys.toList()..sort())
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              path,
                              style: QiaoyueTypography.mono(
                                fontSize: 12.5,
                                height: 18,
                                color: qy.ink3,
                                tabular: false,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
