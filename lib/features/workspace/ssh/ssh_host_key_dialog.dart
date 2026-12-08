import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../data/models/ssh_profile.dart';

/// 首次连接 SSH 主机时展示 TOFU 公钥指纹核验对话框。
Future<bool> showSshHostKeyDialog(
  BuildContext context,
  SshHostKeyChallenge challenge,
) async {
  final accepted = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final qy = dialogContext.qy;
      return AppDialog(
        title: challenge.isMismatch ? '主机密钥指纹已变化' : '验证 SSH 主机指纹',
        icon: challenge.isMismatch
            ? LucideIcons.shieldAlert
            : LucideIcons.shieldCheck,
        tone: challenge.isMismatch ? AppTone.error : AppTone.primary,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              challenge.isMismatch
                  ? '远端主机 ${challenge.host}:${challenge.port} 返回的公钥指纹与此前信任的记录不一致，已拒绝自动连接。'
                  : '首次连接 ${challenge.host}:${challenge.port}，核对以下主机公钥指纹是否与目标服务器一致：',
              style: TextStyle(fontSize: 14, height: 21 / 14, color: qy.ink3),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(
                  color: challenge.isMismatch ? qy.errBorder : qy.line,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    challenge.keyType,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 16,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    challenge.fingerprint,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(challenge.isMismatch ? '关闭' : '取消'),
          ),
          if (!challenge.isMismatch)
            FilledButton(
              style: AppControlStyle.inkPrimary(dialogContext, compact: true),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('信任并继续'),
            ),
        ],
      );
    },
  );
  return accepted ?? false;
}
