import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/features/chat/conversation_action_menu.dart';
import 'package:phase/features/chat/conversation_export.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';

void main() {
  final sampleConversation = Conversation(
    id: 'conv-1',
    title: '周报整理',
    createdAt: DateTime(2026, 12, 13, 2, 15),
    updatedAt: DateTime(2026, 12, 13, 2, 15),
  );

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('导出会话后在提示条展示 Download 相对路径 ($brightness)', (tester) async {
      final exporter = _StubConversationExporter(
        (conversationId, format) async => ConversationExportResult(
          format: format,
          path: '/storage/emulated/0/Download/周报整理-20261213-021500.md',
          displayPath: 'Download/周报整理-20261213-021500.md',
          messageCount: 2,
          toolCallCount: 0,
        ),
      );
      final setupApi = _RecordingSetupApi();

      await _pumpMenu(
        tester,
        brightness: brightness,
        conversation: sampleConversation,
        exporter: exporter,
        setupApi: setupApi,
      );

      await tester.tap(
        find.byKey(ValueKey('conversation-menu-${sampleConversation.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('export-conversation-${sampleConversation.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('export-markdown')));
      await tester.pumpAndSettle();

      expect(
        find.text('已导出 Markdown：Download/周报整理-20261213-021500.md'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('下载目录权限永久拒绝时展示前往设置按钮并调用权限设置页 ($brightness)', (tester) async {
      final exporter = _StubConversationExporter(
        (_, _) async => throw const ExecutionFailure(
          ExecutionFailureCode.permissionRequired,
          detail: '存储权限已被设为不再询问，请前往系统设置开启',
        ),
      );
      final setupApi = _RecordingSetupApi();

      await _pumpMenu(
        tester,
        brightness: brightness,
        conversation: sampleConversation,
        exporter: exporter,
        setupApi: setupApi,
      );

      await tester.tap(
        find.byKey(ValueKey('conversation-menu-${sampleConversation.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('export-conversation-${sampleConversation.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('export-json')));
      await tester.pumpAndSettle();

      expect(find.text('存储权限已被设为不再询问，请前往系统设置开启'), findsOneWidget);
      await tester.tap(find.text('前往设置'));
      await tester.pumpAndSettle();

      expect(setupApi.openedScreens, [PermissionScreen.appSettings]);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _pumpMenu(
  WidgetTester tester, {
  required Brightness brightness,
  required Conversation conversation,
  required ConversationExporter exporter,
  required ExecutionSetupApi setupApi,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        conversationExporterProvider.overrideWith((ref) async => exporter),
        executionSetupApiProvider.overrideWithValue(setupApi),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: brightness == Brightness.dark
            ? ThemeMode.dark
            : ThemeMode.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: ConversationActionMenu(conversation: conversation),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _StubConversationExporter implements ConversationExporter {
  _StubConversationExporter(this._onExport);

  final Future<ConversationExportResult> Function(
    String conversationId,
    ConversationExportFormat format,
  )
  _onExport;

  @override
  Future<ConversationExportResult> export(
    String conversationId,
    ConversationExportFormat format,
  ) => _onExport(conversationId, format);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingSetupApi extends ExecutionSetupApi {
  final List<PermissionScreen> openedScreens = [];

  @override
  Future<void> openPermissionSettings(PermissionScreen screen) async {
    openedScreens.add(screen);
  }
}
