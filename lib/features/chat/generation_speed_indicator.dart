import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/frosted_surface.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_popup_transition.dart';
import '../../data/models/generation_speed.dart';
import '../../data/repositories/model_request_repository.dart';
import '../settings/generation_speed_display_controller.dart';
import 'chat_controller.dart';
import 'generation_speed_popover.dart';
import 'usage/usage_panel.dart';

/// 仅监听指定会话当前是否存在可展示的生成速度，供 [ChatInputBar] 窄屏布局决策使用，
/// 避免流式每 250ms 跳动时触发整个输入栏重建。
bool watchHasVisibleGenerationSpeed(
  WidgetRef ref,
  String? conversationId, {
  bool hidden = false,
}) {
  if (hidden) return false;
  final enabled = ref.watch(generationSpeedDisplayControllerProvider);
  if (!enabled) return false;
  final hasLive = ref.watch(
    chatControllerProvider.select((state) {
      final speed = _sessionSpeedFor(state, conversationId);
      return speed != null;
    }),
  );
  if (hasLive) return true;
  if (conversationId == null) return false;
  return ref.watch(
    conversationRequestsProvider(conversationId).select(
      (async) => switch (async) {
        AsyncData(:final value) =>
          latestGenerationSpeedFromRequests(value) != null,
        _ => false,
      },
    ),
  );
}

GenerationSpeedSnapshot? _sessionSpeedFor(
  ChatState state,
  String? conversationId,
) {
  if (conversationId == null) {
    return state.activeConversationId == null ? state.generationSpeed : null;
  }
  final session = state.sessions[conversationId];
  if (session != null) return session.generationSpeed;
  return state.activeConversationId == conversationId
      ? state.generationSpeed
      : null;
}

/// 聊天输入栏左侧（`+` 按钮右侧）的模型生成速度读数与点按详情浮层。
///
/// 输入：当前会话 ID [conversationId]、是否因缺配置隐藏 [hidden] 以及打开浮层前回调 [onBeforeOpen]。
/// 输出：常态无外框的巧月小菱形结 + 等宽数字 `xx.x tok/s`（生成中结为茜色，完成后退为淡丝线）；
/// 出现/隐藏采用临界弹簧水平伸缩与淡入淡出（退场遵循起手即动规范）。
/// 副作用：点按弹出巧月锚点浮层查看 TTFT、解码耗时、输出 token 与多步加权平均，可跳转用量明细。
class GenerationSpeedIndicator extends ConsumerStatefulWidget {
  const GenerationSpeedIndicator({
    required this.conversationId,
    this.hidden = false,
    this.onBeforeOpen,
    super.key,
  });

  final String? conversationId;
  final bool hidden;
  final VoidCallback? onBeforeOpen;

  @override
  ConsumerState<GenerationSpeedIndicator> createState() =>
      _GenerationSpeedIndicatorState();
}

class _GenerationSpeedIndicatorState
    extends ConsumerState<GenerationSpeedIndicator>
    with TickerProviderStateMixin {
  late final AnimationController _visibilityController;

  late final AnimationController _popoverMotion;
  final _overlay = OverlayPortalController();
  LocalHistoryEntry? _history;

  bool _visible = false;
  bool _reduceMotion = false;
  GenerationSpeedSnapshot? _displayed;

  @override
  void initState() {
    super.initState();
    _visibilityController = AnimationController(vsync: this, value: 0)
      ..addStatusListener(_onVisibilityStatusChanged);
    _popoverMotion = AnimationController(
      vsync: this,
      duration: AppMotion.menuOpen,
      reverseDuration: AppMotion.menuClose,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduce(context);
    if (reduced != _reduceMotion) {
      _reduceMotion = reduced;
      if (_reduceMotion) {
        _visibilityController.value = _visible ? 1 : 0;
      }
    }
  }

  @override
  void didUpdateWidget(GenerationSpeedIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId ||
        (widget.hidden && !oldWidget.hidden)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _closePopover();
      });
    }
  }

  @override
  void dispose() {
    _removeHistory();
    _visibilityController.removeStatusListener(_onVisibilityStatusChanged);
    _visibilityController.dispose();
    _popoverMotion.dispose();
    super.dispose();
  }

  void _onVisibilityStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    if (!_visible && _visibilityController.value == 0) {
      setState(() => _displayed = null);
    }
  }

  void _syncVisibility(bool shouldShow) {
    if (_visible == shouldShow) return;
    _visible = shouldShow;
    if (!shouldShow && _overlay.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _closePopover();
      });
    }
    if (_reduceMotion) {
      _visibilityController.value = shouldShow ? 1 : 0;
    } else {
      // 使用 animateTo 直接沿正向时间收敛，保证退场起手即动且中途反向连续不跳变。
      _visibilityController.animateTo(
        shouldShow ? 1 : 0,
        duration: shouldShow
            ? AppMotion.expansionOpen
            : AppMotion.expansionClose,
        curve: AppMotion.criticalCurve,
      );
    }
  }

  void _removeHistory() {
    final entry = _history;
    _history = null;
    entry?.remove();
  }

  Future<void> _closePopover() async {
    if (!_overlay.isShowing) return;
    _removeHistory();
    if (!AppMotion.reduce(context)) {
      try {
        await _popoverMotion.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
    } else {
      _popoverMotion.value = 0;
    }
    if (mounted && _popoverMotion.value == 0 && _history == null) {
      setState(_overlay.hide);
    }
  }

  void _togglePopover() {
    if (_overlay.isShowing &&
        _popoverMotion.status != AnimationStatus.reverse) {
      _closePopover();
      return;
    }
    widget.onBeforeOpen?.call();
    final route = ModalRoute.of(context);
    if (route != null) {
      late final LocalHistoryEntry entry;
      entry = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (_history == entry) {
            _history = null;
            _closePopover();
          }
        },
      );
      _history = entry;
      route.addLocalHistoryEntry(entry);
    }
    setState(_overlay.show);
    if (AppMotion.reduce(context)) {
      _popoverMotion.value = 1;
    } else {
      _popoverMotion.forward();
    }
  }

  GenerationSpeedSnapshot? _resolveSnapshot() {
    if (widget.hidden) return null;
    final enabled = ref.watch(generationSpeedDisplayControllerProvider);
    if (!enabled) return null;
    final conversationId = widget.conversationId;
    final live = ref.watch(
      chatControllerProvider.select(
        (state) => _sessionSpeedFor(state, conversationId),
      ),
    );
    if (live != null && live.isStreaming) return live;
    final persisted = conversationId == null
        ? null
        : ref.watch(
            conversationRequestsProvider(conversationId).select(
              (async) => switch (async) {
                AsyncData(:final value) => latestGenerationSpeedFromRequests(
                  value,
                ),
                _ => null,
              },
            ),
          );
    return persisted ?? live;
  }

  @override
  Widget build(BuildContext context) {
    final resolved = _resolveSnapshot();
    final shouldShow = resolved != null;
    if (resolved != null) {
      _displayed = resolved;
    }
    _syncVisibility(shouldShow);

    final shown = _displayed;
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final label = shown == null
        ? ''
        : formatTokensPerSecond(shown.tokensPerSecond);
    final semanticLabel = shown == null
        ? '生成速度'
        : shown.isStreaming
        ? '正在生成，$label'
        : '上次生成速度 $label';

    final chip = shown == null
        ? const SizedBox.shrink()
        : TextFieldTapRegion(
            child: OverlayPortal.overlayChildLayoutBuilder(
              controller: _overlay,
              overlayChildBuilder: (context, info) =>
                  _buildPopoverOverlay(context, info, shown),
              child: Semantics(
                button: true,
                label: semanticLabel,
                hint: '查看生成速度与首字延迟明细',
                expanded: _overlay.isShowing,
                excludeSemantics: true,
                child: AnimatedContainer(
                  duration: reduced ? Duration.zero : AppMotion.colorTransition,
                  curve: Curves.easeOut,
                  decoration: BoxDecoration(
                    color: _overlay.isShowing ? qy.user : Colors.transparent,
                    borderRadius: AppRadius.innerAll,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: const ValueKey('chat-generation-speed'),
                      borderRadius: AppRadius.innerAll,
                      onTap: _togglePopover,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 40),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            6,
                            8,
                            8,
                            8,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              ExcludeSemantics(
                                child: Transform.rotate(
                                  angle: math.pi / 4,
                                  child: AnimatedContainer(
                                    key: const ValueKey(
                                      'chat-generation-speed-knot',
                                    ),
                                    duration: reduced
                                        ? Duration.zero
                                        : AppMotion.lineColorFade,
                                    curve: Curves.easeOut,
                                    width: 5,
                                    height: 5,
                                    decoration: BoxDecoration(
                                      color: shown.isStreaming
                                          ? qy.accent
                                          : qy.thread,
                                      borderRadius: BorderRadius.circular(1),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              AnimatedDefaultTextStyle(
                                duration: reduced
                                    ? Duration.zero
                                    : AppMotion.lineColorFade,
                                curve: Curves.easeOut,
                                style: QiaoyueTypography.mono(
                                  fontSize: 12,
                                  height: 18,
                                  fontWeight: FontWeight.w500,
                                  color: shown.isStreaming ? qy.ink : qy.ink2,
                                ),
                                child: Text(
                                  label,
                                  key: const ValueKey(
                                    'chat-generation-speed-text',
                                  ),
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _visibilityController,
        child: chip,
        builder: (context, child) {
          final progress = _visibilityController.value.clamp(0.0, 1.0);
          if (!_visible && progress == 0) {
            return const SizedBox.shrink();
          }
          return IgnorePointer(
            ignoring: !_visible,
            child: ExcludeSemantics(
              excluding: !_visible,
              child: ClipRect(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: progress,
                  child: Opacity(opacity: progress, child: child),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPopoverOverlay(
    BuildContext context,
    OverlayChildLayoutInfo info,
    GenerationSpeedSnapshot snapshot,
  ) {
    final qy = context.qy;
    final media = MediaQuery.of(context);
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final width = math.min(
      252.0,
      info.overlaySize.width - media.padding.horizontal - AppSpacing.xl,
    );
    final bottom = math.min(
      anchor.top - AppSpacing.s,
      info.overlaySize.height - media.viewInsets.bottom,
    );
    final maxHeight = math.max(0.0, bottom - media.padding.top - AppSpacing.m);
    final left = anchor.left.clamp(
      media.padding.left + AppSpacing.m,
      info.overlaySize.width - media.padding.right - AppSpacing.m - width,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: ModalBarrier(
            onDismiss: _closePopover,
            semanticsLabel: '关闭生成速度详情',
          ),
        ),
        Positioned(
          left: left,
          width: width,
          bottom: info.overlaySize.height - bottom,
          child: AppPopupTransition(
            alignment: Alignment.bottomLeft,
            progress: _popoverMotion,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: Material(
                key: const ValueKey('generation-speed-popover'),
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
                    child: GenerationSpeedDetailsContent(
                      snapshot: snapshot,
                      onOpenDetails: widget.conversationId == null
                          ? null
                          : (presetMap) async {
                              await _closePopover();
                              if (!mounted) return;
                              final id = widget.conversationId;
                              if (id == null) return;
                              await showUsageSheet(
                                this.context,
                                conversationId: id,
                                runId: snapshot.runId,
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
  }
}
