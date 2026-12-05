import 'package:flutter/material.dart';

import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月分组区块标题（13/18 w600 次要文字），可选副标题与右侧操作。
class AppSection extends StatelessWidget {
  const AppSection({
    required this.title,
    required this.child,
    super.key,
    this.subtitle,
    this.action,
  });

  final String title;
  final String? subtitle;
  final Widget? action;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.l,
            runSpacing: AppSpacing.xs,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        fontWeight: FontWeight.w600,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
              ?action,
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        child,
      ],
    );
  }
}
