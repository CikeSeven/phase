import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/frosted_surface.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_popup_transition.dart';
import '../../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_cost.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../chat_controller.dart';
import '../model_selection.dart';
import '../usage/usage_panel.dart';
import 'context_builder.dart';
import 'context_meter.dart';
import 'context_preview.dart';
import '../../../core/widgets/icons/icons.dart';

/// 巧月 16×16 上下文容量圆环（`ringTrack` 轨道 + `ink` 弧线，超限呈赭色）。
///
/// 直径与左侧权限模式按钮的 13 / 18 文字行等高，描边内收，视觉外径即 [diameter]。
class ContextUsageIndicator extends ConsumerStatefulWidget {
  const ContextUsageIndicator({
    required this.conversationId,
    this.submitting = false,
    super.key,
  });

  static const diameter = 16.0;
  static const strokeWidth = 3.0;
  final String? conversationId;
  final bool submitting;

  @override
  ConsumerState<ContextUsageIndicator> createState() =>
      _ContextUsageIndicatorState();
}

class _ContextUsageIndicatorState extends ConsumerState<ContextUsageIndicator>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: AppMotion.menuOpen,
    reverseDuration: AppMotion.menuClose,
  );
  final _overlay = OverlayPortalController();
  LocalHistoryEntry? _history;
  ContextMeasurement? _displayed;
  late bool _empty = widget.conversationId == null;

  void _syncAndroidBack() {
    // LocalHistoryEntry 增删不会自动触发 Navigator 的 NavigationNotification，
    // 首页根路由需显式同步 Android 返回接管态，避免按返回键直接退出应用。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      NavigationNotification(canHandlePop: Navigator.of(context).canPop())
          .dispatch(context);
    });
  }

  void _removeHistory({bool syncBack = true}) {
    final entry = _history;
    _history = null;
    entry?.remove();
    if (syncBack) _syncAndroidBack();
  }

  Future<void> _close() async {
    if (!_overlay.isShowing) return;
    _removeHistory();
    if (!AppMotion.reduce(context)) {
      try {
        await _motion.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
    } else {
      _motion.value = 0;
    }
    if (mounted && _motion.value == 0 && _history == null) {
      setState(_overlay.hide);
    }
  }

  void _toggle() {
    if (_overlay.isShowing && _motion.status != AnimationStatus.reverse) {
      _close();
      return;
    }
    if (_history == null) {
      final route = ModalRoute.of(context);
      if (route != null) {
        late final LocalHistoryEntry entry;
        entry = LocalHistoryEntry(
          impliesAppBarDismissal: false,
          onRemove: () {
            if (_history == entry) {
              _history = null;
              _close();
            }
          },
        );
        _history = entry;
        route.addLocalHistoryEntry(entry);
      }
    }
    _syncAndroidBack();
    setState(_overlay.show);
    if (AppMotion.reduce(context)) {
      _motion.value = 1;
    } else {
      _motion.forward();
    }
  }

  @override
  void didUpdateWidget(ContextUsageIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      final running = ref.read(chatControllerProvider);
      final adopting =
          oldWidget.conversationId == null &&
          widget.submitting &&
          (!running.isGenerating ||
              running.runningConversationId == widget.conversationId);
      if (!adopting) {
        _displayed = null;
        _empty = widget.conversationId == null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _close();
      });
    }
  }

  @override
  void dispose() {
    _removeHistory(syncBack: false);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final id = widget.conversationId;
    final preview = id == null
        ? const AsyncData<ContextBuild?>(null)
        : ref.watch(contextPreviewProvider(id));
    final generating = ref.watch(
      chatControllerProvider.select((s) => s.isGenerating),
    );
    final preparing = widget.submitting && !generating;
    final measured = preview.isLoading || preview.hasError
        ? null
        : preview.value?.measurement;
    if (!preparing && measured != null) {
      _displayed = measured;
      _empty = false;
    }
    final measurement = _displayed;
    final ratio = _empty
        ? 0.0
        : measurement == null || measurement.windowTokens <= 0
        ? null
        : measurement.estimatedInputTokens / measurement.windowTokens;
    final label = _percentage(ratio);

    return TextFieldTapRegion(
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _overlay,
        overlayChildBuilder: (context, info) {
          final media = MediaQuery.of(context);
          final anchor = MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          );
          final width = math.min(
            244.0,
            info.overlaySize.width - media.padding.horizontal - AppSpacing.xl,
          );
          final bottom = math.min(
            anchor.top - AppSpacing.s,
            info.overlaySize.height - media.viewInsets.bottom,
          );
          final height = math.max(
            0.0,
            bottom - media.padding.top - AppSpacing.m,
          );
          final left = (anchor.center.dx - width / 2).clamp(
            media.padding.left + AppSpacing.m,
            info.overlaySize.width - media.padding.right - AppSpacing.m - width,
          );
          return Stack(
            children: [
              Positioned.fill(
                child: ModalBarrier(
                  onDismiss: _close,
                  semanticsLabel: '关闭上下文用量',
                ),
              ),
              Positioned(
                left: left,
                width: width,
                bottom: info.overlaySize.height - bottom,
                child: AppPopupTransition(
                  alignment: Alignment.bottomCenter,
                  progress: _motion,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: height),
                    child: Material(
                      key: const ValueKey('context-usage-popover'),
                      color: Colors.transparent,
                      elevation: 6,
                      shadowColor: qy.shadow,
                      borderRadius: AppRadius.cardAll,
                      clipBehavior: Clip.antiAlias,
                      child: FrostedSurface(
                        borderRadius: AppRadius.cardAll,
                        color: qy.surface,
                        borderColor: qy.line,
                        blur: 0,
                        child: SingleChildScrollView(
                          primary: false,
                          padding: const EdgeInsets.all(14),
                          child: _ContextUsageDetails(
                            conversationId: widget.conversationId,
                            measurement: measurement,
                            empty: _empty,
                            failed: preview.hasError,
                            onOpenDetails: widget.conversationId == null
                                ? null
                                : (presetMap) async {
                                    await _close();
                                    if (!mounted) return;
                                    final conversationId =
                                        widget.conversationId;
                                    if (conversationId == null) return;
                                    await showUsageSheet(
                                      this.context,
                                      conversationId: conversationId,
                                      presetIdByProfileId: presetMap,
                                    );
                                  },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: Semantics(
          label: '上下文占用',
          value: _empty
              ? '0%'
              : measurement == null
              ? preview.hasError
                    ? '暂不可用'
                    : '待估算'
              : '预计 $label，已占用约 ${measurement.estimatedInputTokens} token，'
                    '${_windowSourceLabel(measurement.windowSource)} ${measurement.windowTokens} token',
          expanded: _overlay.isShowing,
          child: IconButton(
            key: const ValueKey('chat-context-usage'),
            onPressed: _toggle,
            style: IconButton.styleFrom(
              minimumSize: const Size.square(44),
              padding: EdgeInsets.zero,
            ),
            icon: ExcludeSemantics(
              child: SizedBox.square(
                dimension: ContextUsageIndicator.diameter,
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(
                    end: ratio != null && ratio >= 0.9 ? qy.err : qy.ink,
                  ),
                  duration: AppMotion.reduce(context)
                      ? Duration.zero
                      : AppMotion.lineColorFade,
                  curve: Curves.easeOut,
                  builder: (context, strokeColor, _) =>
                      TweenAnimationBuilder<double>(
                        key: ValueKey(id),
                        tween: Tween(begin: ratio ?? 0, end: ratio ?? 0),
                        duration: AppMotion.reduce(context)
                            ? Duration.zero
                            : AppMotion.toggleBounce,
                        curve: AppMotion.standardCurve,
                        builder: (context, value, _) =>
                            CircularProgressIndicator(
                              value: value.clamp(0.0, 1.0),
                              strokeWidth: ContextUsageIndicator.strokeWidth,
                              // 默认居中描边会外溢半个线宽，内收后视觉尺寸不超出 diameter。
                              strokeAlign:
                                  CircularProgressIndicator.strokeAlignInside,
                              strokeCap: StrokeCap.round,
                              color: strokeColor ?? qy.ink,
                              backgroundColor: qy.ringTrack,
                            ),
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _windowSourceLabel(ContextWindowSource source) => switch (source) {
  ContextWindowSource.user => '用户配置窗口',
  ContextWindowSource.catalog => '目录默认窗口',
  ContextWindowSource.localDefault => '本地默认窗口',
};

String _percentage(double? ratio) {
  if (ratio == null) return '—';
  if (ratio > 0 && ratio < .01) return '<1%';
  return '${(ratio * 100).round()}%';
}

class _ContextUsageDetails extends ConsumerWidget {
  const _ContextUsageDetails({
    required this.conversationId,
    required this.measurement,
    required this.empty,
    required this.failed,
    this.onOpenDetails,
  });

  final String? conversationId;
  final ContextMeasurement? measurement;
  final bool empty;
  final bool failed;
  final Future<void> Function(Map<String, String> presetMap)? onOpenDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final id = conversationId;
    final requests = id == null
        ? const AsyncData<List<ModelRequestRecord>>([])
        : ref.watch(conversationRequestsProvider(id));
    final selection = ref.watch(modelSelectionProvider).value;
    final catalog = ref.watch(modelCatalogProvider).value ?? ModelCatalog.empty;
    var window = measurement?.windowTokens;
    if (empty && selection != null) {
      final model = selection.profile.models
          .where((model) => model.id == selection.model)
          .firstOrNull;
      window = resolveContextLimits(
        presetId: selection.profile.presetId,
        modelId: selection.model,
        userContextWindow: model?.contextWindow,
        userMaxOutputTokens: model?.maxOutputTokens,
        catalog: catalog,
      ).contextWindow;
    }
    final loadedProfiles =
        ref.watch(providerProfilesProvider).value ?? const [];
    final presetMap = <String, String>{
      for (final profile in loadedProfiles) profile.id: profile.presetId,
      if (selection != null) selection.profile.id: selection.profile.presetId,
    };
    final unavailable = failed ? '暂不可用' : '待估算';
    final totals = requests.isLoading || requests.hasError
        ? null
        : RequestUsageTotals(requests.value ?? []);
    final cacheLabel = requests.hasError
        ? '读取失败'
        : totals == null
        ? '读取中…'
        : totals.cacheRequests.isEmpty
        ? '未提供'
        : cacheRateLabel(totals.cacheHitRate);
    final costTotals = totals == null
        ? null
        : summarizeRequestCosts(
            totals,
            catalog: catalog,
            presetIdByProfileId: presetMap,
          );
    final showCostMetric =
        id != null &&
        !requests.hasError &&
        costTotals != null &&
        costTotals.requestCount > 0 &&
        (costTotals.totalUsd != null || costTotals.unknownPriceRequests > 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '上下文用量',
                style: QiaoyueTypography.serif(
                  fontSize: 15,
                  height: 22,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
            if (onOpenDetails != null)
              InkWell(
                key: const ValueKey('open-usage-details-sheet'),
                borderRadius: AppRadius.tagAll,
                onTap: () => onOpenDetails!(presetMap),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '明细',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: qy.accent,
                        ),
                      ),
                      const SizedBox(width: 2),
                      QiaoyueIcon(
                        QiaoyueIcons.chevronRight,
                        size: 13,
                        color: qy.accent,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _Metric(
          label: '已占用上下文',
          value: empty
              ? '0 token'
              : measurement == null
              ? unavailable
              : '≈ ${measurement!.estimatedInputTokens} token',
        ),
        _Metric(
          label: '总上下文',
          value: window == null ? unavailable : '$window token',
        ),
        if (showCostMetric)
          _Metric(label: '会话预估费用', value: costCompactValueLabel(costTotals)),
        Semantics(
          label: totals == null
              ? null
              : '缓存用量覆盖 ${totals.cacheRequests.length}/${totals.requestCount} 次请求',
          child: _Metric(label: '缓存命中率', value: cacheLabel),
        ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 2,
          children: [
            Text(label, style: TextStyle(fontSize: 12.5, color: qy.ink2)),
            Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
