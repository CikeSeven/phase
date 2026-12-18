import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/router/app_router.dart';
import 'core/router/settings_material_page.dart';
import 'core/theme/app_motion.dart';
import 'core/theme/app_theme.dart';
import 'data/repositories/conversation_repository.dart';
import 'data/repositories/personalization_repository.dart';
import 'features/execution/channel_driver.dart';
import 'features/execution/execution_controller.dart';
import 'features/settings/live_island_controller.dart';
import 'features/settings/predictive_back_controller.dart';
import 'features/settings/theme_mode_controller.dart';
import 'features/tools/run_recovery_controller.dart';
import 'features/chat/tool_confirmation_host.dart';
import 'features/tasks/command_task_controller.dart';
import 'features/chat/chat_controller.dart';
import 'features/chat/composer_draft_controller.dart';
import 'features/chat/context/request_debug_store.dart';
import 'features/memory/dreaming/dreaming_scheduler.dart';

/// 应用根组件：装配主题与路由。
class PhaseApp extends ConsumerStatefulWidget {
  const PhaseApp({super.key});

  @override
  ConsumerState<PhaseApp> createState() => _PhaseAppState();
}

class _PhaseAppState extends ConsumerState<PhaseApp>
    with WidgetsBindingObserver {
  StreamSubscription<NativeExecutionEvent>? _nativeEventSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final driver = ref.read(channelDriverProvider);
    _nativeEventSub = driver.events.listen((event) {
      if (!mounted) return;
      if (event is NativeOpenConversation) {
        unawaited(_openConversationFromNotification(event.conversationId));
      } else if (event is NativeRetryConversation) {
        unawaited(_retryConversationFromNotification(event.conversationId));
      }
    });
    // 错误保存在恢复控制器中，由聊天页提供重试入口。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(liveIslandControllerProvider.notifier).syncToNative();
      if ((!kIsWeb && Platform.isAndroid) || driver is! PigeonChannelDriver) {
        unawaited(
          driver
              .takePendingOpenConversation()
              .then((conversationId) {
                if (mounted &&
                    conversationId != null &&
                    conversationId.isNotEmpty) {
                  return _openConversationFromNotification(conversationId);
                }
              })
              .catchError((Object _) {}),
        );
        unawaited(
          driver
              .takePendingRetryConversation()
              .then((conversationId) {
                if (mounted &&
                    conversationId != null &&
                    conversationId.isNotEmpty) {
                  return _retryConversationFromNotification(conversationId);
                }
              })
              .catchError((Object _) {}),
        );
      }
      unawaited(
        ref
            .read(runRecoveryControllerProvider.notifier)
            .initialize()
            .catchError((Object _) {}),
      );
      unawaited(
        ref
            .read(chatControllerProvider.notifier)
            .initializeTaskContinuations()
            .catchError((Object _) {}),
      );
      unawaited(
        ref
            .read(chatControllerProvider.notifier)
            .initializePersistedQueues()
            .catchError((Object _) {}),
      );
      unawaited(
        ref
            .read(composerDraftControllerProvider.notifier)
            .initialize()
            .catchError((Object _) {}),
      );
      unawaited(
        ref
            .read(commandTaskControllerProvider.notifier)
            .initialize()
            .catchError((Object _) {}),
      );
      unawaited(
        ref
            .read(dreamingSchedulerProvider.future)
            .then((scheduler) => scheduler.recoverOnStartup())
            .catchError((Object _) {}),
      );
    });
  }

  @override
  void dispose() {
    unawaited(_nativeEventSub?.cancel());
    _nativeEventSub = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _openConversationFromNotification(String conversationId) async {
    try {
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (!mounted || thread == null) return;
      ref
          .read(executionControllerProvider.notifier)
          .clearConversationNotification(conversationId);
      final router = ref.read(appRouterProvider);
      final projectId = thread.conversation.projectId;
      if (projectId != null && projectId.isNotEmpty) {
        router.go('/projects/$projectId/conversations/$conversationId');
      } else {
        router.go('/');
        await ref
            .read(chatControllerProvider.notifier)
            .openConversation(conversationId);
      }
    } on Object {
      // 会话已删除或尚未就绪时保持当前页，不中断应用启动。
    }
  }

  Future<void> _retryConversationFromNotification(String conversationId) async {
    await _openConversationFromNotification(conversationId);
    if (!mounted) return;
    try {
      await ref.read(chatControllerProvider.notifier).retryFailedTurn();
    } on Object {
      // 重试前提不满足（例如已被手动恢复）时保持打开该会话即可。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(
        ref
            .read(composerDraftControllerProvider.notifier)
            .flushAll()
            .catchError((Object _) {}),
      );
    }
    ref.read(requestDebugStoreProvider.notifier).onAppLifecycleChanged(state);
    unawaited(
      ref
          .read(dreamingSchedulerProvider.future)
          .then((scheduler) => scheduler.onAppLifecycleChanged(state))
          .catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(personalizationSettingsProvider, (prev, next) {
      if (prev != null && prev.value != next.value) {
        ref
            .read(requestDebugStoreProvider.notifier)
            .onPermissionOrPrivacyRevoked();
      }
    });
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeControllerProvider);
    final settingsPredictiveBack = ref.watch(
      settingsPredictiveBackControllerProvider,
    );
    return MaterialApp.router(
      title: '相月',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      themeAnimationDuration: AppMotion.themeTransition,
      themeAnimationCurve: Curves.easeOut,
      routerConfig: router,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        // 顶栏推压缩卡或页面不含 AppBar 时兜底维持与当前主题一致的系统栏字标对比度。
        value: AppTheme.systemOverlayStyleFor(Theme.of(context).brightness),
        child: AppMotionTheme(
          child: SettingsPredictiveBackScope(
            enabled: settingsPredictiveBack,
            child: ToolConfirmationHost(
              navigatorKey: router.routerDelegate.navigatorKey,
              child: child!,
            ),
          ),
        ),
      ),
    );
  }
}
