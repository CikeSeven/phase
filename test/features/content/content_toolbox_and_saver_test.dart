import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/core/widgets/icons/qiaoyue_animated_icon.dart';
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
        expect(find.byType(SnackBar), findsNothing);
        final copiedIcon = tester.widget<QiaoyueAnimatedIcon>(
          find.descendant(
            of: find.byKey(const ValueKey('copy-message')),
            matching: find.byType(QiaoyueAnimatedIcon),
          ),
        );
        expect(copiedIcon.motion, same(QiaoyueMotions.copy));
        expect(copiedIcon.trigger, isNotNull);
        expect(copiedIcon.restIcon, same(QiaoyueIcons.confirm));
        expect(
          copiedIcon.color,
          brightness == Brightness.dark
              ? QiaoyueColors.dark.ready
              : QiaoyueColors.light.ready,
        );

        await tester.pump(QiaoyueMotions.copy.duration);
        final resetIcon = tester.widget<QiaoyueAnimatedIcon>(
          find.descendant(
            of: find.byKey(const ValueKey('copy-message')),
            matching: find.byType(QiaoyueAnimatedIcon),
          ),
        );
        expect(resetIcon.trigger, isNull);
        expect(resetIcon.restIcon, same(QiaoyueIcons.copy));

        await tester.tap(find.byKey(const ValueKey('fork-message-m1')));
        await tester.tap(find.byKey(const ValueKey('regenerate-message')));
        await tester.pump();
        expect(forked, 1);
        expect(regenerated, 1);
        expect(find.text('1/2'), findsOneWidget);
      });
    }

    testWidgets('复制失败时提示错误且不切换为已复制状态', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              throw PlatformException(code: 'clipboard_error');
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ContentToolbox(text: '复制失败测试')),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('copy-message')));
      await tester.pumpAndSettle();
      expect(find.text('复制失败，请重试'), findsOneWidget);
      final icon = tester.widget<QiaoyueAnimatedIcon>(
        find.descendant(
          of: find.byKey(const ValueKey('copy-message')),
          matching: find.byType(QiaoyueAnimatedIcon),
        ),
      );
      expect(icon.trigger, isNull);
      expect(icon.restIcon, same(QiaoyueIcons.copy));
    });

    testWidgets('减少动画时复制直接展示静态确认态并在回执结束后复原', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Scaffold(body: ContentToolbox(text: '减少动画复制')),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('copy-message')));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.descendant(
            of: find.byKey(const ValueKey('copy-message')),
            matching: find.byType(QiaoyueAnimatedIcon),
          ),
          matching: find.byType(CustomPaint),
        ),
      );
      final painter = paint.painter! as QiaoyueMotionPainter;
      expect(painter.time.value, isNull);
      expect(painter.restIcon, same(QiaoyueIcons.confirm));

      await tester.pump(QiaoyueMotions.copy.duration);
      final reset = tester.widget<QiaoyueAnimatedIcon>(
        find.descendant(
          of: find.byKey(const ValueKey('copy-message')),
          matching: find.byType(QiaoyueAnimatedIcon),
        ),
      );
      expect(reset.restIcon, same(QiaoyueIcons.copy));
    });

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
