import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'browser_api.g.dart';
import 'browser_driver.dart';

/// 弹出内置浏览器数据清理底板（Cookie / 站点存储 / 网页缓存），供设置页与工作台更多菜单共用。
Future<bool> showBrowserClearDataSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final hasScaffold = Scaffold.maybeOf(context) != null;
  final messenger = hasScaffold ? ScaffoldMessenger.maybeOf(context) : null;
  final cleared = await showAppOptionSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => const _BrowserClearDataSheet(),
  );
  if (cleared == true && messenger != null) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(buildAppSnackBar(content: const Text('已清理所选浏览数据')));
  }
  return cleared == true;
}

class _BrowserClearDataSheet extends ConsumerStatefulWidget {
  const _BrowserClearDataSheet();

  @override
  ConsumerState<_BrowserClearDataSheet> createState() =>
      _BrowserClearDataSheetState();
}

class _BrowserClearDataSheetState
    extends ConsumerState<_BrowserClearDataSheet> {
  bool _clearCookies = true;
  bool _clearStorage = true;
  bool _clearCache = true;
  bool _busy = false;

  bool get _hasSelection => _clearCookies || _clearStorage || _clearCache;

  Future<void> _submit() async {
    if (_busy || !_hasSelection) return;
    setState(() => _busy = true);
    final messenger = Scaffold.maybeOf(context) != null
        ? ScaffoldMessenger.maybeOf(context)
        : null;
    try {
      final result = await ref
          .read(browserDriverProvider)
          .clearData(
            BrowserClearDataRequest(
              clearCookies: _clearCookies,
              clearStorage: _clearStorage,
              clearCache: _clearCache,
            ),
          );
      if (!mounted) return;
      if (!result.ok) {
        setState(() => _busy = false);
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text(result.errorMessage ?? '清理浏览数据失败，请重试'),
            ),
          );
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '清理浏览数据失败'),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: '清理浏览数据',
      scrollableChild: false,
      fitContent: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('browser-clear-cookies-row'),
                icon: LucideIcons.keyRound,
                title: 'Cookie 与登录态',
                subtitle: '清理后已登录网站需要重新登录',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _clearCookies,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _clearCookies = v),
                ),
                onTap: _busy
                    ? null
                    : () => setState(() => _clearCookies = !_clearCookies),
              ),
              QiaoyueSettingsRow(
                key: const ValueKey('browser-clear-storage-row'),
                icon: LucideIcons.database,
                title: '站点本地存储',
                subtitle: '清理网页 LocalStorage 与离线存储',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _clearStorage,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _clearStorage = v),
                ),
                onTap: _busy
                    ? null
                    : () => setState(() => _clearStorage = !_clearStorage),
              ),
              QiaoyueSettingsRow(
                key: const ValueKey('browser-clear-cache-row'),
                icon: LucideIcons.trash2,
                title: '网页缓存与临时文件',
                subtitle: '清理网页资源缓存、临时截图与下载缓存',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _clearCache,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _clearCache = v),
                ),
                onTap: _busy
                    ? null
                    : () => setState(() => _clearCache = !_clearCache),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '清理仅作用于内置浏览器数据，不会删除已保存到工作区或会话中的文件。',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink3),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => Navigator.of(context).pop(false),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    foregroundColor: qy.ink,
                    side: BorderSide(color: qy.outline),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('browser-clear-data-confirm'),
                  onPressed: (_busy || !_hasSelection)
                      ? null
                      : () => unawaited(_submit()),
                  style: AppControlStyle.madderConfirm(context),
                  child: Text(_busy ? '清理中…' : '立即清理'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
