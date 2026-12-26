import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../data/models/tool_call_record.dart';
import '../execution/execution_controller.dart';
import '../mcp/mcp_secret_request.dart';
import '../tools/ask_question_models.dart';
import '../tools/tool_executor.dart';
import '../tools/tool_question_panel.dart';
import 'chat_controller.dart';
import 'mcp_secret_input_sheet.dart';
import 'tool_confirmation_sheet.dart';

/// 供消息列表内工具卡片与运行状态条直接执行授权决定、提交问题回答或打开完整底板。
class ToolConfirmationActions {
  const ToolConfirmationActions({
    required this.openSheet,
    required this.allowOnce,
    required this.allowForRun,
    required this.reject,
    required this.stopRun,
    required this.activeConfirmation,
    required this.visibleCardIds,
    required this.isCardVisible,
    this.activeQuestions = const {},
    this.submitQuestion,
    this.openQuestionSheet,
    this.visibleQuestionIds = const {},
    this.isQuestionCardVisible,
  });

  final VoidCallback openSheet;
  final bool Function(String runId, String toolCallId) allowOnce;
  final bool Function(String runId, String toolCallId) allowForRun;
  final bool Function(String runId, String toolCallId) reject;
  final void Function(String runId) stopRun;
  final ToolConfirmationRequest? activeConfirmation;
  final Set<String> visibleCardIds;
  final bool Function(String toolCallId) isCardVisible;
  final Map<String, AskQuestionRequest> activeQuestions;
  final bool Function(
    String runId,
    String toolCallId,
    AskQuestionResponse response,
  )?
  submitQuestion;
  final void Function(String toolCallId)? openQuestionSheet;
  final Set<String> visibleQuestionIds;
  final bool Function(String toolCallId)? isQuestionCardVisible;

  AskQuestionRequest? questionFor(String toolCallId) =>
      activeQuestions[toolCallId];
}

/// 标记当前页面已承载行内工具确认卡片（如聊天页）：处于前台时不自动弹出全屏确认底板，
/// 仅在用户主动点「详情」或离开聊天页时才以底部面板承接。
class ToolConfirmationInlineScope extends StatefulWidget {
  const ToolConfirmationInlineScope({required this.child, super.key});

  final Widget child;

  @override
  State<ToolConfirmationInlineScope> createState() =>
      _ToolConfirmationInlineScopeState();
}

class _ToolConfirmationInlineScopeState
    extends State<ToolConfirmationInlineScope> {
  _ToolConfirmationHostState? _host;
  bool _active = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final host = ToolConfirmationHost._hostOf(context);
    final active = TickerMode.valuesOf(context).enabled;
    if (!identical(_host, host)) {
      _host?.setInlineSurfaceActive(this, false);
      _host = host;
      _active = false;
    }
    if (_active != active) {
      _active = active;
      _host?.setInlineSurfaceActive(this, active);
    }
  }

  @override
  void dispose() {
    _host?.setInlineSurfaceActive(this, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 应用级展示端：聊天页内优先在消息列表卡片直接确认，仅在点「详情」或离开聊天页时弹底板。
class ToolConfirmationHost extends ConsumerStatefulWidget {
  const ToolConfirmationHost({
    required this.navigatorKey,
    required this.child,
    super.key,
  });
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  static ToolConfirmationActions? actionsOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_ConfirmationPresentation>()
      ?.actions;

  static VoidCallback? reopenOf(BuildContext context) =>
      actionsOf(context)?.openSheet;

  /// 由正在视口中渲染的待确认工具卡片登记，避免顶部状态条重复提示。
  static void Function(String? toolCallId)? inlineCardReporterOf(
    BuildContext context,
    Object token,
  ) {
    final host = _hostOf(context);
    if (host == null) return null;
    return (toolCallId) => host.setInlineCardVisible(token, toolCallId);
  }

  /// 由正在视口中渲染的活跃提问卡片登记，避免顶部状态条重复提示。
  static void Function(String? toolCallId)? inlineQuestionReporterOf(
    BuildContext context,
    Object token,
  ) {
    final host = _hostOf(context);
    if (host == null) return null;
    return (toolCallId) => host.setInlineQuestionVisible(token, toolCallId);
  }

  static _ToolConfirmationHostState? _hostOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ConfirmationPresentation>()?.host;

  @override
  ConsumerState<ToolConfirmationHost> createState() =>
      _ToolConfirmationHostState();
}

class _ToolConfirmationHostState extends ConsumerState<ToolConfirmationHost>
    with WidgetsBindingObserver {
  ModalBottomSheetRoute<ToolConfirmationOutcome>? _route;
  ToolConfirmationRequest? _shown;
  ModalBottomSheetRoute<McpSecretInputResult>? _secretRoute;
  McpSecretInputRequest? _shownSecret;
  ModalBottomSheetRoute<AskQuestionResponse>? _questionRoute;
  AskQuestionRequest? _shownQuestion;
  String? _dismissedId;
  String? _dismissedQuestionId;
  bool _manualOpen = false;
  String? _manualOpenQuestionId;
  final Set<Object> _inlineSurfaces = {};
  final Map<Object, String> _visibleCards = {};
  Set<String> _visibleCardIds = const {};
  final Map<Object, String> _visibleQuestions = {};
  Set<String> _visibleQuestionIds = const {};
  bool _visibleCardNotifyScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        didChangeAppLifecycleState(
          WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      _dismissedId = null;
      _dismissedQuestionId = null;
    }
    ref.read(executionControllerProvider.notifier).setForeground(foreground);
    _scheduleSync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final route = _route;
    _route = null;
    final secretRoute = _secretRoute;
    _secretRoute = null;
    final questionRoute = _questionRoute;
    _questionRoute = null;
    // 不在祖先销毁过程中修改 Navigator；仍挂接时在下一帧移除这一条路由。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route?.navigator != null && route!.isActive) {
        route.navigator!.removeRoute(route);
      }
      if (secretRoute?.navigator != null && secretRoute!.isActive) {
        secretRoute.navigator!.removeRoute(secretRoute);
      }
      if (questionRoute?.navigator != null && questionRoute!.isActive) {
        questionRoute.navigator!.removeRoute(questionRoute);
      }
    });
    super.dispose();
  }

  void setInlineSurfaceActive(Object token, bool active) {
    final changed = active
        ? _inlineSurfaces.add(token)
        : _inlineSurfaces.remove(token);
    if (changed) _scheduleSync();
  }

  void setInlineCardVisible(Object token, String? toolCallId) {
    final prev = _visibleCards[token];
    if (prev == toolCallId) return;
    if (toolCallId == null) {
      _visibleCards.remove(token);
    } else {
      _visibleCards[token] = toolCallId;
    }
    _scheduleVisibilityNotify();
  }

  void setInlineQuestionVisible(Object token, String? toolCallId) {
    final prev = _visibleQuestions[token];
    if (prev == toolCallId) return;
    if (toolCallId == null) {
      _visibleQuestions.remove(token);
    } else {
      _visibleQuestions[token] = toolCallId;
    }
    _scheduleVisibilityNotify();
  }

  void _scheduleVisibilityNotify() {
    if (_visibleCardNotifyScheduled) return;
    _visibleCardNotifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibleCardNotifyScheduled = false;
      if (!mounted) return;
      final nextCards = Set<String>.unmodifiable(_visibleCards.values);
      final nextQuestions = Set<String>.unmodifiable(_visibleQuestions.values);
      if (_sameSet(nextCards, _visibleCardIds) &&
          _sameSet(nextQuestions, _visibleQuestionIds)) {
        return;
      }
      setState(() {
        _visibleCardIds = nextCards;
        _visibleQuestionIds = nextQuestions;
      });
    });
  }

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  void _scheduleSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _openSheet() {
    _dismissedId = null;
    _manualOpen = true;
    _scheduleSync();
  }

  void _openQuestionSheet(String toolCallId) {
    _dismissedQuestionId = null;
    _manualOpenQuestionId = toolCallId;
    _scheduleSync();
  }

  void _sync() {
    final state = ref.read(executionControllerProvider);
    _syncConfirmation(state);
    _syncSecretInput(state);
    _syncQuestion(state);
  }

  void _syncConfirmation(ExecutionState state) {
    final request = state.foreground ? state.confirmation : null;
    if (_route != null && (!identical(_shown, request) || request == null)) {
      final old = _route!;
      _route = null;
      _shown = null;
      _manualOpen = false;
      if (old.isCurrent) {
        old.navigator?.pop();
      } else if (old.isActive) {
        old.navigator?.removeRoute(old);
      }
    }
    if (request == null || _route != null) {
      return;
    }
    // 聊天页处于前台时由消息列表卡片直接承接确认，仅在主动点「详情」或处于非聊天页时弹底板。
    final inChatInline = _inlineSurfaces.isNotEmpty;
    if (!_manualOpen && (inChatInline || request.record.id == _dismissedId)) {
      return;
    }
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    _manualOpen = false;
    FocusManager.instance.primaryFocus?.unfocus();
    final executionNotifier = ref.read(executionControllerProvider.notifier);
    final isChildRun = executionNotifier.isChildRun(request.record.runId);
    final childTaskTitle = executionNotifier.childTaskTitleOf(
      request.record.runId,
    );
    final chatState = ref.read(chatControllerProvider);
    final confirmationAttachments =
        chatState.sessions.values
            .where((s) => s.runningRunId == request.record.runId)
            .firstOrNull
            ?.attachments ??
        chatState.attachments;
    final route = AppOptionSheetRoute<ToolConfirmationOutcome>(
      backgroundColor: Colors.transparent,
      builder: (_) => ToolConfirmationSheet(
        request: request,
        isChildRun: isChildRun,
        childTaskTitle: childTaskTitle,
        attachments: confirmationAttachments,
      ),
      sheetAnimationStyle: AppMotion.sheetStyle(navigator.context),
      barrierLabel: MaterialLocalizations.of(navigator.context)
          .modalBarrierDismissLabel,
    );
    _route = route;
    _shown = request;
    unawaited(
      navigator.push(route).then((outcome) {
        if (!mounted || !identical(_route, route)) return;
        _route = null;
        _shown = null;
        _dismissedId = request.record.id;
        final controller = ref.read(executionControllerProvider.notifier);
        if (!ref.read(executionControllerProvider).foreground) return;
        switch (outcome) {
          case ToolConfirmationOutcome.allowOnce:
            controller.decide(
              request.record.runId,
              request.record.id,
              ToolDecision.approved,
            );
          case ToolConfirmationOutcome.allowApplicationOperationsForRun:
            controller.decide(
              request.record.runId,
              request.record.id,
              ToolDecision.approvedForRun,
            );
          case ToolConfirmationOutcome.reject:
            controller.decide(
              request.record.runId,
              request.record.id,
              ToolDecision.rejected,
            );
          case ToolConfirmationOutcome.stopTask:
            controller.stopRootRun(request.record.runId);
          case ToolConfirmationOutcome.expired:
          case null:
            // 关闭只是未决定。到期/停止由应用级控制器收口。
            break;
        }
        _scheduleSync();
      }),
    );
  }

  void _syncSecretInput(ExecutionState state) {
    final request = state.foreground ? state.secretInput : null;
    if (_secretRoute != null &&
        (!identical(_shownSecret, request) || request == null)) {
      final old = _secretRoute!;
      _secretRoute = null;
      _shownSecret = null;
      if (old.isCurrent) {
        old.navigator?.pop();
      } else if (old.isActive) {
        old.navigator?.removeRoute(old);
      }
    }
    if (request == null || _secretRoute != null) {
      return;
    }
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final route = AppOptionSheetRoute<McpSecretInputResult>(
      backgroundColor: Colors.transparent,
      builder: (_) => McpSecretInputSheet(request: request),
      sheetAnimationStyle: AppMotion.sheetStyle(navigator.context),
      barrierLabel: MaterialLocalizations.of(navigator.context)
          .modalBarrierDismissLabel,
    );
    _secretRoute = route;
    _shownSecret = request;
    unawaited(
      navigator.push(route).then((result) {
        if (!mounted || !identical(_secretRoute, route)) return;
        _secretRoute = null;
        _shownSecret = null;
        if (!ref.read(executionControllerProvider).foreground) return;
        final controller = ref.read(executionControllerProvider.notifier);
        if (result != null && result.submitted) {
          controller.submitSecretInput(
            request.runId,
            request.toolCallId,
            result,
          );
        } else {
          controller.cancelSecretInput(request.runId, request.toolCallId);
        }
        _scheduleSync();
      }),
    );
  }

  void _syncQuestion(ExecutionState state) {
    final targetId = _manualOpenQuestionId;
    final request = !state.foreground
        ? null
        : (targetId != null
              ? state.userQuestions[targetId]
              : state.activeQuestion);
    if (_questionRoute != null &&
        (!identical(_shownQuestion, request) || request == null)) {
      final old = _questionRoute!;
      _questionRoute = null;
      _shownQuestion = null;
      _manualOpenQuestionId = null;
      if (old.isCurrent) {
        old.navigator?.pop();
      } else if (old.isActive) {
        old.navigator?.removeRoute(old);
      }
    }
    if (request == null || _questionRoute != null) {
      return;
    }
    // 聊天页处于前台时由消息列表卡片直接作答，仅在主动点顶部提示条或离开聊天页时弹底板。
    final inChatInline = _inlineSurfaces.isNotEmpty;
    final manual = _manualOpenQuestionId == request.toolCallId;
    if (!manual &&
        (inChatInline || request.toolCallId == _dismissedQuestionId)) {
      return;
    }
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    _manualOpenQuestionId = null;
    FocusManager.instance.primaryFocus?.unfocus();
    final controller = ref.read(executionControllerProvider.notifier);
    final route = AppOptionSheetRoute<AskQuestionResponse>(
      backgroundColor: Colors.transparent,
      builder: (_) => ToolQuestionSheet(
        request: request,
        onSubmit: (response) => controller.submitQuestionAnswer(
          request.runId,
          request.toolCallId,
          response,
        ),
      ),
      sheetAnimationStyle: AppMotion.sheetStyle(navigator.context),
      barrierLabel: MaterialLocalizations.of(navigator.context)
          .modalBarrierDismissLabel,
    );
    _questionRoute = route;
    _shownQuestion = request;
    unawaited(
      navigator.push(route).then((result) {
        if (!mounted || !identical(_questionRoute, route)) return;
        _questionRoute = null;
        _shownQuestion = null;
        if (result == null) {
          // 仅关闭底板不等于不回答，问题继续挂在消息列表中等待用户作答。
          _dismissedQuestionId = request.toolCallId;
        }
        _scheduleSync();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeConfirmation = ref.watch(
      executionControllerProvider.select((state) => state.confirmation),
    );
    final activeQuestions = ref.watch(
      executionControllerProvider.select((state) => state.userQuestions),
    );
    ref.listen(
      executionControllerProvider.select(
        (state) => (
          confirmation: state.confirmation,
          secretInput: state.secretInput,
          userQuestions: state.userQuestions,
          foreground: state.foreground,
          failure: state.failure,
        ),
      ),
      (previous, next) {
        if (previous?.confirmation?.record.id != next.confirmation?.record.id) {
          _manualOpen = false;
        }
        if (_manualOpenQuestionId != null &&
            !next.userQuestions.containsKey(_manualOpenQuestionId)) {
          _manualOpenQuestionId = null;
        }
        _scheduleSync();
        if (next.failure != null &&
            !identical(previous?.failure, next.failure)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final context = widget.navigatorKey.currentContext;
            if (context != null) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                buildAppSnackBar(content: Text(next.failure!.userMessage)),
              );
            }
          });
        }
      },
    );
    final controller = ref.read(executionControllerProvider.notifier);
    return _ConfirmationPresentation(
      host: this,
      actions: ToolConfirmationActions(
        openSheet: _openSheet,
        allowOnce: (runId, toolCallId) =>
            controller.decide(runId, toolCallId, ToolDecision.approved),
        allowForRun: (runId, toolCallId) =>
            controller.decide(runId, toolCallId, ToolDecision.approvedForRun),
        reject: (runId, toolCallId) =>
            controller.decide(runId, toolCallId, ToolDecision.rejected),
        stopRun: controller.stopRootRun,
        activeConfirmation: activeConfirmation,
        visibleCardIds: _visibleCardIds,
        isCardVisible: (toolCallId) => _visibleCards.containsValue(toolCallId),
        activeQuestions: activeQuestions,
        submitQuestion: controller.submitQuestionAnswer,
        openQuestionSheet: _openQuestionSheet,
        visibleQuestionIds: _visibleQuestionIds,
        isQuestionCardVisible: (toolCallId) =>
            _visibleQuestions.containsValue(toolCallId),
      ),
      child: widget.child,
    );
  }
}

class _ConfirmationPresentation extends InheritedWidget {
  const _ConfirmationPresentation({
    required this.host,
    required this.actions,
    required super.child,
  });

  final _ToolConfirmationHostState host;
  final ToolConfirmationActions actions;

  @override
  bool updateShouldNotify(_ConfirmationPresentation oldWidget) =>
      oldWidget.actions.activeConfirmation?.record.id !=
          actions.activeConfirmation?.record.id ||
      !identical(oldWidget.actions.visibleCardIds, actions.visibleCardIds) ||
      !identical(oldWidget.actions.activeQuestions, actions.activeQuestions) ||
      !identical(
        oldWidget.actions.visibleQuestionIds,
        actions.visibleQuestionIds,
      );
}
