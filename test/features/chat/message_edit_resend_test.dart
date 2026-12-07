import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/app.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_editing_banner.dart';
import 'package:phase/features/chat/chat_input_surface.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';

class _ScriptedProvider implements AiProvider {
  final List<String> replies = [];
  final List<ChatRequest> requests = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    requests.add(request);
    final reply = replies.isEmpty ? '默认回复' : replies.removeAt(0);
    return Stream<ChatChunk>.fromIterable([
      const PartStart(partId: 'text-0', kind: PartKind.text),
      TextDelta(partId: 'text-0', text: reply),
      PartEnd(
        partId: 'text-0',
        part: TextPart(text: reply),
      ),
      const ResponseEnd(),
    ]);
  }
}

void main() {
  Future<
    ({ProviderContainer container, AppDatabase db, _ScriptedProvider provider})
  >
  pumpFullChat(WidgetTester tester, {Size size = const Size(390, 844)}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);

    final tempDir = Directory.systemTemp.createTempSync('phase_edit_resend');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    final keys = SecureKeyStorage(FakeSecureStorage());
    final provider = _ScriptedProvider();
    await tester.runAsync(() async {
      final profile = await ProviderProfileRepository(db, keys).createProfile(
        name: '编辑重发测试',
        baseUrl: 'https://example.invalid/v1',
        protocol: ApiProtocol.openaiCompletions,
        defaultModel: 'test-model',
        models: const [ProfileModel(id: 'test-model', enabled: true)],
      );
      await keys.write(profile.id, 'test-only');
    });

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        conversationTitleGeneratorProvider.overrideWith((ref) async => null),
        channelDriverProvider.overrideWith((ref) {
          final driver = FakeChannelDriver();
          ref.onDispose(() => unawaited(driver.dispose()));
          return driver;
        }),
        commandChannelDriverProvider.overrideWith((ref) {
          final driver = FakeCommandChannelDriver();
          ref.onDispose(() => unawaited(driver.dispose()));
          return driver;
        }),
        modelCatalogProvider.overrideWith((ref) async => ModelCatalog.empty),
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        secureKeyStorageProvider.overrideWith((ref) => keys),
        workspaceRepositoryProvider.overrideWith(
          (ref) => WorkspaceRepository(db, tempDir),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) =>
              AttachmentStorage(Directory(p.join(tempDir.path, 'attachments'))),
        ),
        aiProviderFactoryProvider.overrideWith(
          (ref) =>
              (_, _) => provider,
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const PhaseApp()),
    );
    await pumpUntil(
      tester,
      () => container.read(modelSelectionProvider).value != null,
      reason: '等待模型选择就绪',
    );
    await _settle(tester);

    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await closeDatabaseInWidgetTest(tester, db);
    });
    return (container: container, db: db, provider: provider);
  }

  testWidgets('端到端：点击用户消息展示左侧按钮、进入编辑不回退、取消清空输入、发送完成分叉重发', (tester) async {
    final harness = await pumpFullChat(tester);
    harness.provider.replies.addAll(['第一次回复', '第二次回复', '修订后的新回复']);

    // 发送两轮消息。
    final inputFinder = find.byKey(const ValueKey('chat-message-input'));
    await tester.enterText(inputFinder, '第一条提问\n带换行内容');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await pumpUntil(
      tester,
      () => find.text('第一次回复', findRichText: true).evaluate().isNotEmpty,
      reason: '等待第一轮回复完成',
    );
    await _settle(tester);

    await tester.enterText(inputFinder, '第二条提问');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await pumpUntil(
      tester,
      () => find.text('第二次回复', findRichText: true).evaluate().isNotEmpty,
      reason: '等待第二轮回复完成',
    );
    await _settle(tester);

    // 第二轮发出后新轮次置顶，向上滚回以便同时看到第一轮与第二轮消息。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
    await _settle(tester);

    // AI 消息结尾不含「更多」按钮。
    expect(find.byKey(const ValueKey('more-message-actions')), findsNothing);
    expect(find.byKey(const ValueKey('copy-message')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('regenerate-message')), findsOneWidget);

    final userBubbles = tester
        .widgetList<MessageBubble>(find.byType(MessageBubble))
        .where((b) => b.message.role == ChatRole.user)
        .toList();
    expect(userBubbles, hasLength(2));
    final firstId = userBubbles[0].message.id;
    final secondId = userBubbles[1].message.id;

    // 1. 点击第一条用户消息：在左侧展示编辑和复制按钮；点第二条时第一条自动收起。
    await tester.tap(find.byKey(ValueKey('user-message-bubble-$firstId')));
    await _settle(tester);
    expect(find.byKey(ValueKey('edit-user-message-$firstId')), findsOneWidget);
    expect(find.byKey(ValueKey('copy-user-message-$firstId')), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('user-message-bubble-$secondId')));
    await _settle(tester);
    expect(find.byKey(ValueKey('edit-user-message-$firstId')), findsNothing);
    expect(find.byKey(ValueKey('edit-user-message-$secondId')), findsOneWidget);

    // 2. 切回第一条并点击编辑按钮：不回退历史消息、原文回填输入框、输入栏上方伸出单行引用栏。
    await tester.tap(find.byKey(ValueKey('user-message-bubble-$firstId')));
    await _settle(tester);
    await tester.tap(find.byKey(ValueKey('edit-user-message-$firstId')));
    await _settle(tester);

    // 四条消息均未回退（同时输入框内也已回填原正文）。
    expect(
      find.descendant(
        of: find.byType(ChatTranscript),
        matching: find.text('第一条提问\n带换行内容'),
      ),
      findsOneWidget,
    );
    expect(find.text('第一次回复', findRichText: true), findsOneWidget);
    expect(find.text('第二条提问'), findsOneWidget);
    expect(find.text('第二次回复', findRichText: true), findsOneWidget);

    // 输入框已填入旧消息正文。
    final inputField = tester.widget<TextField>(inputFinder);
    expect(inputField.controller?.text, '第一条提问\n带换行内容');

    // 顶部编辑引用栏位于输入表面正上方、单行省略展示「编辑消息：第一条提问 带换行内容」。
    final bannerFinder = find.byKey(const ValueKey('chat-editing-banner'));
    final previewFinder = find.byKey(const ValueKey('chat-editing-preview'));
    final cancelFinder = find.byKey(const ValueKey('chat-cancel-edit'));
    expect(bannerFinder, findsOneWidget);
    expect(previewFinder, findsOneWidget);
    expect(cancelFinder, findsOneWidget);

    final bannerRect = tester.getRect(bannerFinder);
    final surfaceRect = tester.getRect(find.byType(ChatInputSurface));
    expect(bannerRect.bottom, closeTo(surfaceRect.top, 1.0));

    final previewText = tester.widget<Text>(previewFinder);
    expect(previewText.maxLines, 1);
    expect(previewText.overflow, TextOverflow.ellipsis);
    expect(previewText.textSpan?.toPlainText(), '编辑消息：第一条提问 带换行内容');
    expect(
      tester.getRect(cancelFinder).left,
      greaterThan(tester.getRect(previewFinder).right - 1),
    );

    // 3. 点按最右侧叉图标：取消编辑重发并清空输入框，历史消息保持不动。
    await tester.tap(cancelFinder);
    await _settle(tester);
    expect(find.byKey(const ValueKey('chat-editing-banner')), findsNothing);
    expect(tester.widget<TextField>(inputFinder).controller?.text, isEmpty);
    expect(find.text('第二条提问'), findsOneWidget);

    // 4. 再次进入第一条消息的编辑，修改文本并发送：分叉重发并清空输入与引用栏。
    await tester.tap(find.byKey(ValueKey('user-message-bubble-$firstId')));
    await _settle(tester);
    await tester.tap(find.byKey(ValueKey('edit-user-message-$firstId')));
    await _settle(tester);

    await tester.enterText(inputFinder, '修订后的第一条提问');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await pumpUntil(
      tester,
      () => find.text('修订后的新回复', findRichText: true).evaluate().isNotEmpty,
      reason: '等待编辑重发后的新回复完成',
    );
    await _settle(tester);

    expect(find.byKey(const ValueKey('chat-editing-banner')), findsNothing);
    expect(tester.widget<TextField>(inputFinder).controller?.text, isEmpty);
    expect(find.text('修订后的第一条提问'), findsOneWidget);
    expect(find.text('修订后的新回复', findRichText: true), findsOneWidget);
    // 旧的第一轮与第二轮不再出现在当前分支。
    expect(find.text('第一次回复', findRichText: true), findsNothing);
    expect(find.text('第二条提问'), findsNothing);
    expect(find.text('第二次回复', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑态下点击新会话自动退出编辑并清空输入框', (tester) async {
    final harness = await pumpFullChat(tester);
    harness.provider.replies.add('回复内容');

    final inputFinder = find.byKey(const ValueKey('chat-message-input'));
    await tester.enterText(inputFinder, '原始问题');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await pumpUntil(
      tester,
      () => find.text('回复内容', findRichText: true).evaluate().isNotEmpty,
      reason: '等待回复完成',
    );
    await _settle(tester);

    final userId = tester
        .widgetList<MessageBubble>(find.byType(MessageBubble))
        .firstWhere((b) => b.message.role == ChatRole.user)
        .message
        .id;
    await tester.tap(find.byKey(ValueKey('user-message-bubble-$userId')));
    await _settle(tester);
    await tester.tap(find.byKey(ValueKey('edit-user-message-$userId')));
    await _settle(tester);

    expect(find.byKey(const ValueKey('chat-editing-banner')), findsOneWidget);
    expect(tester.widget<TextField>(inputFinder).controller?.text, '原始问题');

    await tester.tap(find.byTooltip('新会话'));
    await _settle(tester);

    expect(find.byKey(const ValueKey('chat-editing-banner')), findsNothing);
    expect(tester.widget<TextField>(inputFinder).controller?.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  test('纯附件用户消息的编辑引用预览回退展示附件名称', () {
    final attachment = Attachment(
      id: 'att-1',
      kind: AttachmentKind.image,
      name: 'diagram.png',
      mimeType: 'image/png',
      size: 1024,
      localPath: '/tmp/diagram.png',
      createdAt: DateTime(2026),
    );
    final single = ChatEditingTarget(
      message: ChatMessage(
        id: 'u-att',
        conversationId: 'c1',
        role: ChatRole.user,
        parts: const [ImagePart(attachmentId: 'att-1')],
        createdAt: DateTime(2026),
      ),
      attachments: [attachment],
      revision: 1,
    );
    expect(single.previewText, 'diagram.png');

    final multi = ChatEditingTarget(
      message: single.message,
      attachments: [attachment, attachment],
      revision: 2,
    );
    expect(multi.previewText, 'diagram.png 等 2 个附件');
  });

  for (final width in [320.0, 360.0]) {
    for (final scale in [1.3, 2.0]) {
      testWidgets('浅深色主题 $width dp ${scale}x 下用户左侧按钮与顶部编辑引用栏均无溢出', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final msg = ChatMessage(
          id: 'u-long',
          conversationId: 'c1',
          role: ChatRole.user,
          parts: const [
            TextPart(
              text: '这是一条比较长的用户消息正文，用来验证在窄屏和大字号下展开左侧按钮以及顶部编辑引用栏时不会发生溢出。',
            ),
          ],
          createdAt: DateTime(2026),
        );
        final target = ChatEditingTarget(
          message: msg,
          attachments: const [],
          revision: 1,
        );

        for (final theme in [AppTheme.light(), AppTheme.dark()]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: Column(
                  children: [
                    Expanded(
                      child: ChatTranscript(
                        key: ValueKey(theme.brightness),
                        conversationId: 'c1',
                        messages: [msg],
                        editingMessageId: msg.id,
                        onEditUserMessage: (_, _) {},
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ChatEditingBanner(target: target, onCancel: () {}),
                          const ChatInputSurface(
                            focused: true,
                            child: SizedBox(height: 64),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey('user-message-bubble-u-long')),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('edit-user-message-u-long')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('copy-user-message-u-long')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('chat-editing-preview')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('chat-cancel-edit')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
  }
}
