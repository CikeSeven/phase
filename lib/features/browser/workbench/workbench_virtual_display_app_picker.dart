import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/execution_setup_controller.dart';
import '../../../core/widgets/icons/icons.dart';

/// 巧月纯色圆角字块色板（遵循 DESIGN.md §1：不仿绘第三方商标，以低饱和矿植色呈现）。
const List<Color> _appBadgePalette = [
  Color(0xFF56708C),
  Color(0xFF5E6F64),
  Color(0xFF7A6352),
  Color(0xFF6C5D7B),
  Color(0xFF556E7A),
  Color(0xFF7C5E59),
  Color(0xFF5C6D58),
  Color(0xFF6D6354),
];

/// 以巧月底板弹出已安装可启动应用选择器，供用户在虚拟屏中一键启动或切换应用。
Future<InstalledApplication?> showVirtualDisplayAppPickerSheet(
  BuildContext context, {
  String? currentPackageName,
}) => showAppOptionSheet<InstalledApplication>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (sheetContext) => AppSheet(
    title: '在虚拟屏中打开应用',
    subtitle: '应用将运行在独立焦点虚拟屏内，不抢占主屏操作',
    scrollableChild: false,
    contentPadding: EdgeInsets.zero,
    child: VirtualDisplayAppPickerBody(
      currentPackageName: currentPackageName,
      onSelect: (app) => Navigator.of(sheetContext).pop(app),
    ),
  ),
);

/// 可内嵌于待启动态或底板中的已安装应用搜索列表（懒渲染、零多余重建）。
class VirtualDisplayAppPickerBody extends ConsumerStatefulWidget {
  const VirtualDisplayAppPickerBody({
    required this.onSelect,
    this.currentPackageName,
    this.appsLoader,
    super.key,
  });

  final ValueChanged<InstalledApplication> onSelect;
  final String? currentPackageName;
  final Future<List<InstalledApplication>> Function()? appsLoader;

  @override
  ConsumerState<VirtualDisplayAppPickerBody> createState() =>
      _VirtualDisplayAppPickerBodyState();
}

class _VirtualDisplayAppPickerBodyState
    extends ConsumerState<VirtualDisplayAppPickerBody> {
  final TextEditingController _searchController = TextEditingController();
  List<InstalledApplication> _allApps = const [];
  List<InstalledApplication> _filtered = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadApps());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadApps() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loader = widget.appsLoader;
      final raw = loader != null
          ? await loader()
          : await ref
                .read(executionSetupApiProvider)
                .installedApplications()
                .timeout(const Duration(seconds: 15));
      final launchable =
          raw
              .where((app) => app.launchable && app.packageName.isNotEmpty)
              .toList()
            ..sort((a, b) {
              if (a.isSystem != b.isSystem) return a.isSystem ? 1 : -1;
              return a.label.toLowerCase().compareTo(b.label.toLowerCase());
            });
      if (!mounted) return;
      _allApps = launchable;
      _applyFilter(_searchController.text);
      setState(() => _loading = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取应用列表失败，请检查「获取应用列表」权限';
      });
    }
  }

  void _applyFilter(String rawQuery) {
    final query = rawQuery.trim().toLowerCase();
    if (query.isEmpty) {
      _filtered = _allApps;
    } else {
      _filtered = _allApps
          .where(
            (app) =>
                app.label.toLowerCase().contains(query) ||
                app.packageName.toLowerCase().contains(query),
          )
          .toList(growable: false);
    }
  }

  Color _badgeColor(String pkg) =>
      _appBadgePalette[pkg.hashCode.abs() % _appBadgePalette.length];

  String _glyphFor(InstalledApplication app) {
    final label = app.label.trim();
    if (label.isNotEmpty) return label.characters.first.toUpperCase();
    final tail = app.packageName.split('.').lastOrNull ?? 'A';
    return tail.isNotEmpty ? tail.characters.first.toUpperCase() : 'A';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: QiaoyueSearchBar(
            key: const ValueKey('virtual-display-app-search'),
            controller: _searchController,
            hintText: '搜索应用名或包名',
            onChanged: (value) {
              setState(() => _applyFilter(value));
            },
            onClear: () {
              _searchController.clear();
              setState(() => _applyFilter(''));
            },
          ),
        ),
        Expanded(
          child: _loading
              ? Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: qy.accent,
                    ),
                  ),
                )
              : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        QiaoyueIcon(
                          QiaoyueIcons.error,
                          size: 24,
                          color: qy.err,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13.5, color: qy.ink2),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () => unawaited(_loadApps()),
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              : _filtered.isEmpty
              ? Center(
                  child: Text(
                    '没有匹配的可启动应用',
                    style: TextStyle(fontSize: 13.5, color: qy.ink2),
                  ),
                )
              : ListView.separated(
                  key: const ValueKey('virtual-display-app-list'),
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
                  itemCount: _filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final app = _filtered[index];
                    final selected =
                        app.packageName == widget.currentPackageName;
                    return Material(
                      color: selected ? qy.sel : qy.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: AppRadius.controlAll,
                        side: BorderSide(color: selected ? qy.ink : qy.line),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('vdisp-app-${app.packageName}'),
                        onTap: () => widget.onSelect(app),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              ExcludeSemantics(
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: _badgeColor(app.packageName),
                                    borderRadius: AppRadius.innerAll,
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    _glyphFor(app),
                                    style: QiaoyueTypography.serif(
                                      fontSize: 16,
                                      height: 20,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      app.label.isNotEmpty
                                          ? app.label
                                          : app.packageName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        height: 20 / 14.5,
                                        fontWeight: FontWeight.w500,
                                        color: qy.ink,
                                      ),
                                    ),
                                    Text(
                                      app.packageName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: QiaoyueTypography.mono(
                                        fontSize: 11.5,
                                        height: 16,
                                        color: qy.ink2,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              QiaoyueIcon(
                                selected
                                    ? QiaoyueIcons.confirm
                                    : QiaoyueIcons.openApp,
                                size: 16,
                                color: selected ? qy.accent : qy.ink2,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
