import 'package:flutter/widgets.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_dialog_reveal.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/media_generation.dart';
import '../../data/repositories/media_generation_repository.dart';
import 'media_generation_settings_dialog.dart';

/// 保留入口，表单关闭时收回选中的那一行。两个入口共用相同的几何定位。
class MediaSettingsCard extends StatefulWidget {
  const MediaSettingsCard({required this.repositories, super.key});
  final List<MediaGenerationRepository> repositories;

  @override
  State<MediaSettingsCard> createState() => _MediaSettingsCardState();
}

class _MediaSettingsCardState extends State<MediaSettingsCard> {
  MediaGenerationKind? _active;
  Animation<double>? _background;

  Future<void> _open(
    BuildContext row,
    MediaGenerationRepository repo,
    Widget preview,
  ) async {
    if (_active != null) return;
    final box = row.findRenderObject() as RenderBox;
    final bounds = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    final first = repo == widget.repositories.first;
    final last = repo == widget.repositories.last;
    const radius = Radius.circular(AppRadius.panel);
    final origin = AppDialogOrigin(
      bounds: bounds,
      corners: BorderRadius.vertical(
        top: first ? radius : Radius.zero,
        bottom: last ? radius : Radius.zero,
      ),
      // 设置行的图标居中，弹窗图标距左上角各 24dp，两者均为 36dp。
      headerOffset: Offset(
        AppSpacing.xl - 14,
        AppSpacing.xl + 18 - bounds.height / 2,
      ),
      child: DefaultTextStyle(
        style: DefaultTextStyle.of(row).style,
        child: preview,
      ),
      onTransition: (progress) => setState(() {
        _active = repo.kind;
        // 按卡片实际位移交接。首尾在原位重叠时保留底行，避免最后一帧闪白。
        _background = progress.drive(
          TweenSequence<double>([
            TweenSequenceItem(
              tween: Tween<double>(
                begin: 1,
                end: 0,
              ).chain(CurveTween(curve: Curves.easeOut)),
              weight: 8,
            ),
            TweenSequenceItem(tween: ConstantTween(0), weight: 56),
            TweenSequenceItem(
              tween: CurveTween(curve: Curves.easeInOut),
              weight: 36,
            ),
          ]),
        );
      }),
    );
    try {
      await showAppDialog<void>(
        context: row,
        origin: origin,
        builder: (_) => MediaGenerationSettingsDialog(repository: repo),
      );
    } finally {
      if (mounted) {
        setState(() {
          _active = null;
          _background = null;
        });
      }
    }
  }

  String _subtitleFor(MediaGenerationSettings? settings) {
    if (settings == null) return '未设置';
    final model = settings.target.modelId;
    if (settings.imagePresets.isNotEmpty) {
      return '$model 等 ${settings.imagePresets.length + 1} 个模型';
    }
    final protocol =
        settings.video?.protocol.label ?? settings.image?.protocol.label;
    return protocol != null ? '$model · $protocol' : model;
  }

  @override
  Widget build(BuildContext context) => QiaoyueGroupedCard(
    children: [
      for (final repo in widget.repositories)
        Builder(
          builder: (row) {
            final settings = repo.read();
            QiaoyueSettingsRow option([VoidCallback? onTap]) =>
                QiaoyueSettingsRow(
                  icon: repo.kind == MediaGenerationKind.image
                      ? QiaoyueIcons.image
                      : QiaoyueIcons.video,
                  title: repo.kind.label,
                  subtitle: _subtitleFor(settings),
                  showChevron: true,
                  onTap: onTap,
                );
            return FadeTransition(
              opacity: _active == repo.kind
                  ? _background!
                  : const AlwaysStoppedAnimation(1),
              child: option(() => _open(row, repo, option())),
            );
          },
        ),
    ],
  );
}
