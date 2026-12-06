import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/permission_mode.dart';
import '../tools/tool_presentation.dart';
import 'default_permission_mode_controller.dart';

/// 巧月「默认权限」底板：设置首页与设置搜索共用，修改后仅影响新开会话（含未手改的空白草稿）。
Future<void> showDefaultPermissionModeSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final current = ref.read(defaultPermissionModeControllerProvider);
  final selected = await showAppOptionSheet<PermissionMode>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      final qy = sheetContext.qy;
      return AppSheet(
        title: '默认权限',
        subtitle: '新开会话默认采用此权限模式，已有会话不受影响',
        scrollableChild: false,
        fitContent: true,
        child: QiaoyueGroupedCard(
          children: [
            for (final option in PermissionMode.values)
              ColoredBox(
                color: option == current ? qy.sel : Colors.transparent,
                child: QiaoyueSettingsRow(
                  key: ValueKey('default-permission-option-${option.name}'),
                  icon: permissionModeIcon(option),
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
        .read(defaultPermissionModeControllerProvider.notifier)
        .setDefaultMode(selected);
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      buildAppSnackBar(
        content: Text(error is Failure ? error.userMessage : '默认权限保存失败，请重试'),
      ),
    );
  }
}
