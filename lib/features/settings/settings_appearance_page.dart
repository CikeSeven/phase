import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'theme_mode_controller.dart';
import 'theme_mode_dialog.dart';
import 'theme_preview.dart';

/// 巧月外观与关于页：3 张直观主题预览单选卡 + 版本与开源许可。
class SettingsAppearancePage extends ConsumerStatefulWidget {
  const SettingsAppearancePage({super.key});

  @override
  ConsumerState<SettingsAppearancePage> createState() =>
      _SettingsAppearancePageState();
}

class _SettingsAppearancePageState
    extends ConsumerState<SettingsAppearancePage> {
  bool _saving = false;

  Future<void> _select(ThemeMode mode) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(themeModeControllerProvider.notifier).setThemeMode(mode);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? '主题未能保存：${error.userMessage}' : '主题未能保存',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final current = ref.watch(themeModeControllerProvider);
    const orderedModes = [ThemeMode.light, ThemeMode.dark, ThemeMode.system];

    return AppScaffold(
      title: '外观',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const QiaoyueSectionHeader(title: '主题'),
          const SizedBox(height: 8),
          Row(
            children: [
              for (var i = 0; i < orderedModes.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: _ThemeRadioCard(
                    mode: orderedModes[i],
                    selected: current == orderedModes[i],
                    onTap: _saving ? null : () => _select(orderedModes[i]),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '跟随系统时，深浅色随手机设置切换，正在进行的对话不受影响。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '关于'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.info,
                title: '版本',
                trailingText: '1.0.0+1 · 开发预览版',
                showChevron: false,
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.fileText,
                title: '开源许可',
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: '相月',
                  applicationVersion: '1.0.0+1',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ThemeRadioCard extends StatelessWidget {
  const _ThemeRadioCard({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  final ThemeMode mode;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    return Semantics(
      selected: selected,
      button: true,
      label: themeModeLabel(mode),
      child: AnimatedContainer(
        duration: reduced ? Duration.zero : AppMotion.colorTransition,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: qy.surface,
          borderRadius: AppRadius.panelAll,
          border: Border.all(
            color: selected ? qy.ink : qy.line,
            width: selected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExcludeSemantics(
                    child: ThemePreview(mode: mode, height: 120),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      AnimatedContainer(
                        duration: reduced
                            ? Duration.zero
                            : AppMotion.snapDuration,
                        curve: AppMotion.snapCurve,
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: qy.surface,
                          border: Border.all(
                            color: selected ? qy.ink : qy.outline,
                            width: selected ? 6 : 2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          themeModeLabel(mode),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
