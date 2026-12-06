import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/logger.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/repositories/skill_repository.dart';
import '../tools/tool.dart';
import 'read_skill_tool.dart';

class SkillResourcePage extends ConsumerStatefulWidget {
  const SkillResourcePage({super.key, required this.id, required this.path});
  final String id;
  final String path;
  @override
  ConsumerState<SkillResourcePage> createState() => _SkillResourcePageState();
}

class _SkillResourcePageState extends ConsumerState<SkillResourcePage> {
  final _cancellation = RunCancellation();
  final _scroll = ScrollController();
  final _previous = <int>[];
  SkillLease? _lease;
  Map<String, dynamic>? _page;
  String? _error;
  bool _busy = true;
  @override
  void initState() {
    super.initState();
    _read(0);
  }

  @override
  void dispose() {
    _cancellation.cancel();
    _scroll.dispose();
    final lease = _lease;
    if (lease != null) {
      unawaited(
        lease.close().catchError((Object _) {
          AppLogger.warning('Skill 查看结束后文件清理失败');
        }),
      );
    }
    super.dispose();
  }

  Future<void> _read(int offset) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repository = await ref.read(skillRepositoryProvider.future);
      _cancellation.throwIfCancelled();
      if (_lease == null) {
        final lease = await repository.acquire({widget.id}, enabledOnly: false);
        if (!mounted) {
          await lease.close();
          return;
        }
        _lease = lease;
      }
      final entry = await repository.get(widget.id);
      if (entry == null || entry.deleting || _lease!.skills.isEmpty) {
        throw const SkillFailure('deleted', 'Skill 已删除');
      }
      final page = await readSkillResource(
        _lease!.skills.single,
        widget.path,
        offset: offset,
        cancellation: _cancellation,
      );
      if (!mounted) return;
      setState(() {
        _page = page;
        _busy = false;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } on ToolCancelled {
      /* 页面关闭时终止读取。 */
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is Failure ? error.userMessage : '资源读取失败';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppScaffold(
      title: '资源查看',
      subtitle: widget.path,
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: AppLoadingIndicator()),
            ),
          if (_error != null) ...[
            QiaoyueStatusBanner(
              icon: LucideIcons.circleAlert,
              title: _error!,
              tone: QiaoyuePillTone.warning,
              action: TextButton(
                onPressed: () => _read(_page?['offset'] as int? ?? 0),
                child: const Text('重试'),
              ),
            ),
          ],
          if (_page != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${_page!['name']} · 版本 ${(_page!['revision'] as String).substring(0, 12)}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                  Text(
                    _page!['source'] as String,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink2,
                    ),
                  ),
                  if (_page!['execution'] != null)
                    Text(
                      _page!['execution'] as String,
                      style: TextStyle(fontSize: 12, color: qy.ink2),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.panelAll,
                border: Border.all(color: qy.line),
              ),
              child: SelectableText(
                _page!['content'] as String,
                style: QiaoyueTypography.mono(
                  fontSize: 12.5,
                  height: 20,
                  color: qy.ink,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_previous.isNotEmpty)
                  OutlinedButton(
                    style: AppControlStyle.secondaryOutlined(
                      context,
                      compact: true,
                    ),
                    onPressed: _busy
                        ? null
                        : () => _read(_previous.removeLast()),
                    child: const Text('上一段'),
                  ),
                if (_previous.isNotEmpty && _page!['nextOffset'] != null)
                  const SizedBox(width: 8),
                if (_page!['nextOffset'] != null)
                  FilledButton(
                    style: AppControlStyle.inkPrimary(context, compact: true),
                    onPressed: _busy
                        ? null
                        : () {
                            _previous.add(_page!['offset'] as int);
                            _read(_page!['nextOffset'] as int);
                          },
                    child: const Text('下一段'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
