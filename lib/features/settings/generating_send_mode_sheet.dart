import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/generating_send_mode.dart';
import 'generating_send_mode_controller.dart';
import '../../core/widgets/icons/icons.dart';

QiaoyueIconData generatingSendModeIcon(GeneratingSendMode mode) =>
    switch (mode) {
      GeneratingSendMode.tapQueueLongPressSteer => QiaoyueIcons.queueSend,
      GeneratingSendMode.tapSteerLongPressQueue => QiaoyueIcons.steerSend,
    };

/// 巧月「生成中发送方式」底板：设置首页与设置搜索共用，修改后立即生效。
Future<void> showGeneratingSendModeSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final current = ref.read(generatingSendModeControllerProvider);
  final selected = await showAppOptionSheet<GeneratingSendMode>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      final qy = sheetContext.qy;
      return AppSheet(
        title: '生成中发送方式',
        subtitle: '回复生成期间，输入内容后单击与长按发送按钮的触发模式',
        scrollableChild: false,
        fitContent: true,
        child: QiaoyueGroupedCard(
          children: [
            for (final option in GeneratingSendMode.values)
              ColoredBox(
                color: option == current ? qy.sel : Colors.transparent,
                child: QiaoyueSettingsRow(
                  key: ValueKey('generating-send-mode-option-${option.name}'),
                  icon: generatingSendModeIcon(option),
                  title: option.label,
                  subtitle: option.description,
                  trailingText: option == current ? '当前' : null,
                  showChevron: false,
                  onTap: () => Navigator.of(sheetContext).pop(option),
                ),
              ),
          ],
        ),
      );
    },
  );
  if (selected == null || selected == current || !context.mounted) return;
  try {
    await ref
        .read(generatingSendModeControllerProvider.notifier)
        .setMode(selected);
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      buildAppSnackBar(
        content: Text(error is Failure ? error.userMessage : '生成中发送方式保存失败，请重试'),
      ),
    );
  }
}
