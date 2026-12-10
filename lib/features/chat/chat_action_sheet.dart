import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/icons/icons.dart';

class ChatSheetAction<T> {
  const ChatSheetAction({
    required this.value,
    required this.label,
    required this.icon,
    this.key,
    this.description,
    this.enabled = true,
  });

  final T value;
  final String label;
  final QiaoyueIconData icon;
  final Key? key;
  final String? description;
  final bool enabled;
}

/// 消息操作与导出格式共用的紧凑面板；短窗口整体滚动，选择只返回一次。
class ChatActionSheet<T> extends StatefulWidget {
  const ChatActionSheet({
    required this.title,
    required this.actions,
    super.key,
  });

  final String title;
  final List<ChatSheetAction<T>> actions;

  @override
  State<ChatActionSheet<T>> createState() => _ChatActionSheetState<T>();
}

class _ChatActionSheetState<T> extends State<ChatActionSheet<T>> {
  bool _closing = false;

  void _select([T? value]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: LayoutBuilder(
        builder: (context, constraints) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: constraints.maxHeight * 0.85),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                0,
                AppSpacing.page,
                AppSpacing.xl,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            widget.title,
                            style: QiaoyueTypography.serif(
                              fontSize: 18,
                              height: 26,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: _select,
                        icon: QiaoyueIcon(
                          QiaoyueIcons.close,
                          size: 20,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.s),
                  QiaoyueGroupedCard(
                    children: [
                      for (final action in widget.actions)
                        InkWell(
                          key: action.key,
                          onTap: action.enabled
                              ? () => _select(action.value)
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                ExcludeSemantics(
                                  child: Container(
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: action.enabled
                                          ? qy.user
                                          : qy.disBg,
                                      borderRadius: AppRadius.innerAll,
                                    ),
                                    alignment: Alignment.center,
                                    child: QiaoyueIcon(
                                      action.icon,
                                      size: 18,
                                      color: action.enabled ? qy.ink : qy.disFg,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        action.label,
                                        style: TextStyle(
                                          fontSize: 15,
                                          height: 21 / 15,
                                          fontWeight: FontWeight.w500,
                                          color: action.enabled
                                              ? qy.ink
                                              : qy.disFg,
                                        ),
                                      ),
                                      if (action.description
                                          case final text?) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          text,
                                          style: TextStyle(
                                            fontSize: 13,
                                            height: 18 / 13,
                                            color: action.enabled
                                                ? qy.ink2
                                                : qy.disFg,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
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
