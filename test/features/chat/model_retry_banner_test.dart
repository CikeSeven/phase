import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/chat/chat_retry_message.dart';
import 'package:phase/features/chat/chat_retry_message_bubble.dart';
import 'package:phase/features/chat/model_retry.dart';
import 'package:phase/features/chat/model_retry_status.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('自动重试提示 $dark：320dp/2x 字号可换行，收尾后移除', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late StateSetter update;
      var retry = ModelRetryState(
        attempt: 1,
        maxRetries: 2,
        delay: const Duration(seconds: 2),
        retryAt: DateTime.now().add(const Duration(seconds: 2)),
        message: '服务商暂时不可用，请稍后再试',
      );
      var active = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  if (!active) return const SizedBox.shrink();
                  return ChatRetryMessageBubble(
                    message: ChatRetryMessage(
                      conversationId: 'c1',
                      retry: retry,
                      createdAt: DateTime(2026),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ModelRetryStatus), findsOneWidget);
      expect(find.text('服务商暂时不可用，请稍后再试'), findsOneWidget);
      expect(find.textContaining('自动重试 1/2'), findsOneWidget);
      expect(tester.takeException(), isNull);
      update(() {
        retry = const ModelRetryState(
          attempt: 1,
          maxRetries: 2,
          delay: Duration(seconds: 2),
          phase: ModelRetryPhase.requesting,
          message: '服务商暂时不可用，请稍后再试',
        );
      });
      await tester.pump();
      expect(find.text('正在重试 1/2'), findsOneWidget);
      update(() => active = false);
      await tester.pump();
      expect(find.byType(ModelRetryStatus), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
