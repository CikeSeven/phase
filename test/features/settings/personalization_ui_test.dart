import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/context_debug_sheet.dart';
import 'package:phase/features/settings/personalization_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_secure_storage.dart';

void main() {
  for (final (size, dark) in [
    (const Size(360, 800), false),
    (const Size(320, 740), true),
  ]) {
    testWidgets('个性化设置页完整保存用户资料与总开关（关闭不删数据）$size ${dark ? '深色' : '浅色'}', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('phase_pers_ui');
      final db = openAppDatabase(
        path: p.join(dir.path, 'phase.sqlite'),
        hexKey: '0123456789abcdef' * 4,
        background: false,
      );
      addTearDown(() async {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((ref) => prefs),
          appDatabaseProvider.overrideWith((ref) => db),
          secureKeyStorageProvider.overrideWith(
            (ref) => SecureKeyStorage(FakeSecureStorage()),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: const PersonalizationPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('个性化'), findsOneWidget);
      expect(find.text('启用个性化'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('personalization-nickname')),
        '小七',
      );
      await tester.enterText(
        find.byKey(const ValueKey('personalization-instructions')),
        '默认用简体中文先给结论',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('save-personalization')));
      await tester.pumpAndSettle();

      final saved = await PersonalizationRepository(db).load();
      expect(saved.profile.nickname, '小七');
      expect(saved.preferences.customInstructions, '默认用简体中文先给结论');
      expect(saved.personalizationEnabled, isTrue);

      // 关闭总开关并保存：仅暂停使用，资料保留。
      await tester.drag(
        find.byKey(const ValueKey('personalization-scroll')),
        const Offset(0, 600),
      );
      await tester.pumpAndSettle();
      final masterToggle = find.byKey(
        const ValueKey('personalization-master-toggle'),
      );
      await tester.ensureVisible(masterToggle);
      await tester.pumpAndSettle();
      await tester.tap(masterToggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-personalization')));
      await tester.pumpAndSettle();

      final paused = await PersonalizationRepository(db).load();
      expect(paused.personalizationEnabled, isFalse);
      expect(paused.profile.nickname, '小七');
      expect(paused.preferences.customInstructions, '默认用简体中文先给结论');
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await closeDatabaseInWidgetTest(tester, db);
    });
  }

  testWidgets('上下文调试面板展示脱敏装配来源、预算分桶与自动整理统计', (tester) async {
    final dir = Directory.systemTemp.createTempSync('phase_debug_ui');
    final db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    addTearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWith((ref) => db)],
    );
    container
        .read(contextDiagnosticsStoreProvider.notifier)
        .record(
          'conv-debug',
          ContextAssemblyDiagnostics(
            assembledAt: DateTime(2026, 6, 1),
            snapshotVersion: 'abc123def456',
            authorizationFingerprint: 'fp-1',
            isTemporarySession: false,
            personalizationEnabled: true,
            isOrdinaryQa: false,
            explicitRecallCue: true,
            budget: const ContextBudgetAllocation(
              effectiveInputWindow: 64000,
              availableRemainingTokens: 32000,
              totalBudgetTokens: 6400,
              usedTokens: 480,
              bucketBudgets: {
                ContextBudgetBucket.profileAndSummary: 1600,
                ContextBudgetBucket.longTermMemory: 2560,
                ContextBudgetBucket.recentConversations: 1280,
                ContextBudgetBucket.projectAndEnvironment: 960,
              },
              bucketUsed: {
                ContextBudgetBucket.profileAndSummary: 120,
                ContextBudgetBucket.longTermMemory: 360,
                ContextBudgetBucket.recentConversations: 0,
                ContextBudgetBucket.projectAndEnvironment: 0,
              },
              borrowedTokens: 0,
            ),
            traces: const [
              ContextTraceItem(
                candidateId: 'memory:m1',
                sourceKind: ContextSourceKind.longTermMemory,
                bucket: ContextBudgetBucket.longTermMemory,
                title: '全局记忆（偏好）',
                version: 'm:m1:v2',
                estimatedTokens: 360,
                relevance: 0.91,
                selected: true,
                reason: '中文全文索引命中',
              ),
            ],
            sourceErrors: const {},
            durationMs: 14,
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: ContextDebugPanel(conversationId: 'conv-debug'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('本轮装配概览'), findsOneWidget);
    expect(find.text('480 / 6400 token'), findsOneWidget);
    expect(find.textContaining('全局记忆（偏好）'), findsOneWidget);
    expect(find.text('中文全文索引命中'), findsOneWidget);
    expect(find.text('自动记忆整理'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await closeDatabaseInWidgetTest(tester, db);
  });
}
