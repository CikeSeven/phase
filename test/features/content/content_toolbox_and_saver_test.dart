import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/features/content/content_file_saver.dart';
import 'package:phase/features/content/content_toolbox.dart';

void main() {
  group('ContentToolbox', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('渲染复制/分叉/重新生成按钮并触发回调，分叉中禁用防重复点击 ($brightness)', (
        tester,
      ) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText = (call.arguments as Map)['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        var forked = 0;
        var regenerated = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(
              body: ContentToolbox(
                text: '相月回复正文',
                forkMessageId: 'm1',
                onFork: () => forked++,
                onRegenerate: () => regenerated++,
                trailing: const Text('1/2'),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('copy-message')));
        await tester.pump();
        expect(copiedText, '相月回复正文');

        await tester.tap(find.byKey(const ValueKey('fork-message-m1')));
        await tester.tap(find.byKey(const ValueKey('regenerate-message')));
        await tester.pump();
        expect(forked, 1);
        expect(regenerated, 1);
        expect(find.text('1/2'), findsOneWidget);
      });
    }

    testWidgets('forkBusy 为 true 时禁用分叉按钮', (tester) async {
      var forked = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ContentToolbox(
              text: '正文',
              forkMessageId: 'm2',
              forkBusy: true,
              onFork: () => forked++,
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('fork-message-m2')));
      await tester.pump();
      expect(forked, 0);
    });
  });

  group('saveContentFile', () {
    test('附件原文件不存在时抛出明确 OperationFailure', () async {
      final dir = Directory.systemTemp.createTempSync('phase_content_missing');
      addTearDown(() => dir.deleteSync(recursive: true));
      final missing = Attachment(
        id: 'a1',
        conversationId: 'c1',
        kind: AttachmentKind.image,
        name: 'missing.png',
        mimeType: 'image/png',
        size: 128,
        localPath: '${dir.path}/does_not_exist.png',
        createdAt: DateTime.now(),
      );
      await expectLater(
        saveContentFile(missing),
        throwsA(isA<OperationFailure>()),
      );
    });
  });
}
