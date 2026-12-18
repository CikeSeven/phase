import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/generation_speed.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_input_bar.dart';
import 'package:phase/features/chat/generation_speed_indicator.dart';
import 'package:phase/features/settings/generation_speed_display_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_secure_storage.dart';

class _FixedChatController extends ChatController {
  _FixedChatController(this._initial);

  final ChatState _initial;

  @override
  ChatState build() => _initial;

  void setTestState(ChatState next) => state = next;
}

Future<
  ({
    ProviderContainer container,
    AppDatabase db,
    String conversationId,
    _FixedChatController chatController,
    Directory tempDir,
  })
>
_createHarness(
  WidgetTester tester, {
  required ChatState initialChatState,
  bool speedDisplayEnabled = true,
  ModelRequestTiming? persistedTiming,
}) async {
  SharedPreferences.setMockInitialValues({
    'generation_speed_display_v1': speedDisplayEnabled,
  });
  final prefs = await SharedPreferences.getInstance();
  final tempDir = Directory.systemTemp.createTempSync('phase_speed_ui_');
  final db = openAppDatabase(
    path: '${tempDir.path}/phase.sqlite',
    hexKey: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    background: false,
  );
  final workspaces = WorkspaceRepository(db, tempDir);
  final conversations = ConversationRepository(db, workspaces: workspaces);
  final profiles = ProviderProfileRepository(
    db,
    SecureKeyStorage(FakeSecureStorage()),
  );
  late final String conversationId;
  await tester.runAsync(() async {
    final profile = await profiles.createProfile(
      name: 'TestProvider',
      baseUrl: 'https://example.invalid/v1',
      protocol: ApiProtocol.openaiCompletions,
      defaultModel: 'gpt-5',
      models: const [ProfileModel(id: 'gpt-5', enabled: true)],
    );
    await prefs.setString('last_profile_id', profile.id);
    await prefs.setString('last_model', 'gpt-5');

    final conv = await conversations.createConversation(title: '测速会话');
    conversationId = conv.id;
    if (persistedTiming != null) {
      final reqRepo = ModelRequestRepository(db);
      await reqRepo.prepare(
        ModelRequestRecord(
          id: 'req-persisted',
          conversationId: conv.id,
          runId: 'run-1',
          profileId: profile.id,
          protocol: ApiProtocol.openaiCompletions.name,
          requestedModelId: 'gpt-5',
          createdAt: DateTime(2026, 12, 18, 22),
        ),
      );
      await reqRepo.start('req-persisted');
      await reqRepo.settle(
        'req-persisted',
        status: ModelRequestStatus.completed,
        usage: TokenUsage(
          promptTokens: 100,
          outputTokens: persistedTiming.outputTokens,
          reasoningTokens: persistedTiming.reasoningTokens,
        ),
        revision: 1,
        usageComplete: true,
        timing: persistedTiming,
      );
    }
  });

  final chatController = _FixedChatController(
    initialChatState
        .selectConversation(conversationId)
        .copyWith(generationSpeed: initialChatState.generationSpeed),
  );
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      appDatabaseProvider.overrideWith((_) async => db),
      attachmentStorageProvider.overrideWith(
        (_) async => AttachmentStorage(tempDir),
      ),
      workspaceRepositoryProvider.overrideWith((_) async => workspaces),
      secureKeyStorageProvider.overrideWithValue(
        SecureKeyStorage(FakeSecureStorage()),
      ),
      modelCatalogProvider.overrideWith((_) async => ModelCatalog.empty),
      chatControllerProvider.overrideWith(() => chatController),
    ],
  );
  container.read(activeConversationProvider.notifier).open(conversationId);
  return (
    container: container,
    db: db,
    conversationId: conversationId,
    chatController: chatController,
    tempDir: tempDir,
  );
}

Widget _wrapApp(
  ProviderContainer container,
  Widget child, {
  ThemeMode themeMode = ThemeMode.light,
  double width = 390,
  double textScale = 1.0,
  ValueChanged<bool>? onCanHandlePopChanged,
}) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    theme: AppTheme.light(),
    darkTheme: AppTheme.dark(),
    themeMode: themeMode,
    onNavigationNotification: onCanHandlePopChanged == null
        ? null
        : (notification) {
            onCanHandlePopChanged(notification.canHandlePop);
            return true;
          },
    home: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 844),
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  ),
);

void main() {
  group('GenerationSpeedIndicator 与 ChatInputBar 集成', () {
    testWidgets('速度读数位于加号右侧、模式左侧，浅/深主题色彩符合巧月规范并可展开详情浮层', (tester) async {
      const liveSnapshot = GenerationSpeedSnapshot(
        tokensPerSecond: 64.5,
        isStreaming: true,
        tokenSource: OutputTokenSource.estimated,
        durationBasis: GenerationDurationBasis.decode,
        outputTokens: 129,
        reasoningTokens: 45,
        firstTokenLatencyMs: 680,
        decodeDurationMs: 2000,
        effectiveDurationMs: 2000,
        requestId: 'req-live',
        runId: 'run-1',
        modelId: 'gpt-5',
        runRequestCount: 2,
        runAverageTokensPerSecond: 58.2,
      );
      final h = await _createHarness(
        tester,
        initialChatState: const ChatState(
          isGenerating: true,
          generationSpeed: liveSnapshot,
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        h.container.dispose();
        await closeDatabaseInWidgetTest(tester, h.db);
        h.tempDir.deleteSync(recursive: true);
      });

      final canHandlePopEvents = <bool>[];
      for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
        await tester.pumpWidget(
          _wrapApp(
            h.container,
            const ChatInputBar(),
            themeMode: themeMode,
            onCanHandlePopChanged: canHandlePopEvents.add,
          ),
        );
        await tester.pumpAndSettle();

        final attachRect = tester.getRect(
          find.byKey(const ValueKey('chat-attach')),
        );
        final speedFinder = find.byKey(const ValueKey('chat-generation-speed'));
        final modeRect = tester.getRect(
          find.byKey(const ValueKey('chat-agent-mode')),
        );
        expect(speedFinder, findsOneWidget);
        final speedRect = tester.getRect(speedFinder);

        // 紧贴加号右侧且位于右侧权限模式按钮之前，纵向居中齐平
        expect(speedRect.left, greaterThanOrEqualTo(attachRect.right - 1));
        expect(speedRect.right, lessThanOrEqualTo(modeRect.left + 1));
        expect((speedRect.center.dy - attachRect.center.dy).abs(), lessThan(4));
        expect(find.text('64.5 tok/s'), findsOneWidget);

        final ctx = tester.element(speedFinder);
        final qy = ctx.qy;
        final knot = tester.widget<AnimatedContainer>(
          find.byKey(const ValueKey('chat-generation-speed-knot')),
        );
        expect((knot.decoration! as BoxDecoration).color, qy.accent);
      }

      // 切换为收口态后结退为淡丝线、文字切为次墨
      h.chatController.setTestState(
        h.chatController.state.copyWith(
          isGenerating: false,
          generationSpeed: liveSnapshot.copyWith(
            isStreaming: false,
            tokenSource: OutputTokenSource.reported,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final settledCtx = tester.element(
        find.byKey(const ValueKey('chat-generation-speed')),
      );
      final settledKnot = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('chat-generation-speed-knot')),
      );
      expect(
        (settledKnot.decoration! as BoxDecoration).color,
        settledCtx.qy.thread,
      );

      // 点按打开详情浮层：同步通知系统可接管返回键，且不含标题与已删字段
      canHandlePopEvents.clear();
      await tester.tap(find.byKey(const ValueKey('chat-generation-speed')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('generation-speed-popover')),
        findsOneWidget,
      );
      expect(canHandlePopEvents, isNotEmpty);
      expect(canHandlePopEvents.last, isTrue);
      expect(find.text('生成速度'), findsNothing);
      expect(find.text('本次速度'), findsOneWidget);
      expect(find.text('首字延迟'), findsOneWidget);
      expect(find.text('680 ms'), findsOneWidget);
      expect(find.text('本轮平均（2 步）'), findsOneWidget);
      expect(find.text('58.2 tok/s'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('open-speed-usage-details')),
        findsNothing,
      );
      expect(find.text('明细'), findsNothing);
      expect(find.text('统计口径'), findsNothing);
      expect(find.text('解码耗时'), findsNothing);
      expect(find.text('请求耗时'), findsNothing);
      expect(find.text('输出量'), findsNothing);
      expect(find.text('2.00 s'), findsNothing);
      expect(find.text('129 token（含思考 45）'), findsNothing);

      // 按系统返回键关闭浮层而非退出路由，并恢复系统返回接管态
      canHandlePopEvents.clear();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('generation-speed-popover')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chat-generation-speed')),
        findsOneWidget,
      );
      expect(canHandlePopEvents, isNotEmpty);
      expect(canHandlePopEvents.last, isFalse);

      // 点按遮罩关闭同样恢复返回接管态
      canHandlePopEvents.clear();
      await tester.tap(find.byKey(const ValueKey('chat-generation-speed')));
      await tester.pumpAndSettle();
      expect(canHandlePopEvents.last, isTrue);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('generation-speed-popover')),
        findsNothing,
      );
      expect(canHandlePopEvents.last, isFalse);
    });

    testWidgets('窄屏与大字号下自适应折行无溢出，历史会话自动从数据库还原落地速度', (tester) async {
      final h = await _createHarness(
        tester,
        initialChatState: const ChatState(),
        persistedTiming: const ModelRequestTiming(
          firstTokenLatencyMs: 420,
          decodeDurationMs: 2000,
          totalDurationMs: 2420,
          effectiveDurationMs: 2000,
          durationBasis: GenerationDurationBasis.decode,
          outputTokens: 150,
          localOutputTokens: 149,
          tokenSource: OutputTokenSource.reported,
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        h.container.dispose();
        await closeDatabaseInWidgetTest(tester, h.db);
        h.tempDir.deleteSync(recursive: true);
      });

      // 320dp 极窄屏 + 1.35x 字体缩放不应产生任何 RenderFlex 溢出异常
      await tester.pumpWidget(
        _wrapApp(
          h.container,
          const ChatInputBar(),
          width: 320,
          textScale: 1.35,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('75.0 tok/s'), findsOneWidget);

      // 360dp 单行下宽数字速度读数按可用空档自适应，不挤压权限模式按钮导致溢出
      h.chatController.setTestState(
        h.chatController.state.copyWith(
          generationSpeed: const GenerationSpeedSnapshot(
            tokensPerSecond: 1234.0,
            isStreaming: true,
            tokenSource: OutputTokenSource.estimated,
            durationBasis: GenerationDurationBasis.decode,
            outputTokens: 1234,
            firstTokenLatencyMs: 120,
            decodeDurationMs: 1000,
            effectiveDurationMs: 1000,
          ),
        ),
      );
      await tester.pumpWidget(
        _wrapApp(h.container, const ChatInputBar(), width: 360, textScale: 1.0),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('1234.0 tok/s'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-agent-mode')), findsOneWidget);
    });

    testWidgets('关闭显示开关时退场起手即动（前约 20% 时长收缩超 40%），中途反向连续不跳变', (tester) async {
      const snapshot = GenerationSpeedSnapshot(
        tokensPerSecond: 82.0,
        isStreaming: false,
        tokenSource: OutputTokenSource.reported,
        durationBasis: GenerationDurationBasis.decode,
        outputTokens: 164,
        firstTokenLatencyMs: 500,
        decodeDurationMs: 2000,
        effectiveDurationMs: 2000,
      );
      final h = await _createHarness(
        tester,
        initialChatState: const ChatState(generationSpeed: snapshot),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        h.container.dispose();
        await closeDatabaseInWidgetTest(tester, h.db);
        h.tempDir.deleteSync(recursive: true);
      });

      const indicatorKey = ValueKey('speed-motion-under-test');
      await tester.pumpWidget(
        _wrapApp(
          h.container,
          Row(
            children: [
              GenerationSpeedIndicator(
                key: indicatorKey,
                conversationId: h.conversationId,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final fullWidth = tester.getSize(find.byKey(indicatorKey)).width;
      expect(fullWidth, greaterThan(40));

      // 关闭开关触发退场（AppMotion.expansionClose = 280ms，约 20% = 56ms）
      await h.container
          .read(generationSpeedDisplayControllerProvider.notifier)
          .setEnabled(false);
      await tester.pump();
      await tester.pump(
        Duration(
          milliseconds: (AppMotion.expansionClose.inMilliseconds * 0.2).round(),
        ),
      );
      final after20Percent = tester.getSize(find.byKey(indicatorKey)).width;
      expect(after20Percent, lessThan(fullWidth * 0.6));
      expect(after20Percent, greaterThan(0));

      // 中途重新开启反向展开，下一帧应连续递增无跳变
      await h.container
          .read(generationSpeedDisplayControllerProvider.notifier)
          .setEnabled(true);
      await tester.pump();
      expect(
        tester.getSize(find.byKey(indicatorKey)).width,
        closeTo(after20Percent, 1.5),
      );
      await tester.pump(const Duration(milliseconds: 24));
      expect(
        tester.getSize(find.byKey(indicatorKey)).width,
        greaterThan(after20Percent),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(indicatorKey)).width,
        closeTo(fullWidth, 0.5),
      );
    });
  });
}
