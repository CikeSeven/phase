import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/chat_horizontal_drag_priority.dart';
import 'package:phase/features/chat/chat_selection_area.dart';
import 'package:phase/features/chat/message_bubble.dart';

const _viewSize = Size(360, 780);
const _androidTouchSlop = 8.0;
const _drawerTouchSlop = 36.0;

class _SelectionDrawerHarness extends StatefulWidget {
  const _SelectionDrawerHarness({
    required this.selectionController,
    required this.body,
  });

  final ChatSelectionController selectionController;
  final Widget body;

  @override
  State<_SelectionDrawerHarness> createState() =>
      _SelectionDrawerHarnessState();
}

class _SelectionDrawerHarnessState extends State<_SelectionDrawerHarness> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;
  bool _dark = false;
  bool _landscape = false;

  void setDark(bool value) => setState(() => _dark = value);
  void setLandscape(bool value) => setState(() => _landscape = value);

  ScaffoldState get scaffold => _scaffoldKey.currentState!;

  @override
  Widget build(BuildContext context) {
    const contentSettings = DeviceGestureSettings(touchSlop: _androidTouchSlop);
    final drawerSettings = _drawerOpen
        ? contentSettings
        : const DeviceGestureSettings(touchSlop: _drawerTouchSlop);
    return MaterialApp(
      theme: (_dark ? AppTheme.dark() : AppTheme.light()).copyWith(
        platform: TargetPlatform.android,
      ),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            size: _landscape
                ? Size(_viewSize.height, _viewSize.width)
                : _viewSize,
            gestureSettings: drawerSettings,
          ),
          child: child!,
        );
      },
      home: ChatHorizontalDragPriority(
        guardDrawerOpening: !_drawerOpen,
        child: ChatSelectionScope(
          controller: widget.selectionController,
          child: Scaffold(
            key: _scaffoldKey,
            drawerEnableOpenDragGesture: true,
            drawerEdgeDragWidth: _viewSize.width,
            onDrawerChanged: (open) => setState(() => _drawerOpen = open),
            drawer: const Drawer(width: 280, child: SizedBox.expand()),
            body: Builder(
              builder: (context) => MediaQuery(
                // 与 ChatPage._ChatContentGestureSettings 一致：仅恢复手势阈值，保留方向等媒体信息。
                data: MediaQuery.of(context)
                    .copyWith(gestureSettings: contentSettings),
                child: ChatHorizontalDragRegion(child: widget.body),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StaticSelectionBody extends StatelessWidget {
  const _StaticSelectionBody();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: _viewSize.width,
        height: 320,
        child: ChatSelectionArea(
          child: const Padding(
            padding: EdgeInsets.all(20),
            child: Text(
              '这是助手回复正文，用于在 Android 上验证独立重建后仍可侧滑打开侧栏。',
              key: ValueKey('selectable-reply'),
              style: TextStyle(fontSize: 16, height: 1.5),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _swipeRightFrom(
  WidgetTester tester,
  Offset start, {
  bool settle = true,
}) async {
  final gesture = await tester.startGesture(
    start,
    kind: PointerDeviceKind.touch,
  );
  // 先越过 Android 系统 8dp touchSlop，再越过侧栏 36dp 门槛，模拟真实连续拖拽。
  await gesture.moveBy(const Offset(12, 0));
  await tester.pump();
  await gesture.moveBy(const Offset(40, 0));
  await tester.pump();
  await gesture.moveBy(const Offset(180, 0));
  await tester.pump();
  await gesture.up();
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }
}

void main() {
  Future<(_SelectionDrawerHarnessState, ChatSelectionController)> pumpHarness(
    WidgetTester tester, {
    required Widget body,
    bool settle = true,
  }) async {
    tester.view.physicalSize = _viewSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final selectionController = ChatSelectionController();
    addTearDown(selectionController.dispose);
    await tester.pumpWidget(
      _SelectionDrawerHarness(
        selectionController: selectionController,
        body: body,
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    final state = tester.state<_SelectionDrawerHarnessState>(
      find.byType(_SelectionDrawerHarness),
    );
    return (state, selectionController);
  }

  testWidgets(
    'Android 助手消息流式更新并完成后仍可通过正文右滑打开侧栏',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final message = ValueNotifier<ChatMessage>(
        ChatMessage(
          id: 'assistant-1',
          conversationId: 'conv-1',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          parts: const [TextPart(text: '流式回复第一段内容')],
          createdAt: DateTime(2026),
        ),
      );
      addTearDown(message.dispose);

      final (host, _) = await pumpHarness(
        tester,
        // 流式生成光标是无限闪烁动画，生成期间不用 pumpAndSettle。
        settle: false,
        body: ValueListenableBuilder<ChatMessage>(
          valueListenable: message,
          builder: (_, value, _) => Align(
            alignment: Alignment.topLeft,
            child: MessageBubble(
              message: value,
              isRunning: value.status == MessageStatus.streaming,
            ),
          ),
        ),
      );

      // 首次构建后右滑可打开侧栏。
      await _swipeRightFrom(
        tester,
        tester.getCenter(find.byKey(const ValueKey('message-markdown'))),
        settle: false,
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      host.scaffold.closeDrawer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(host.scaffold.isDrawerOpen, isFalse);

      // 流式输出增量重建期间即可正常右滑打开侧栏。
      message.value = message.value.copyWith(
        parts: const [TextPart(text: '流式回复第一段内容，继续补充第二段正文……')],
      );
      await tester.pump();
      await _swipeRightFrom(
        tester,
        tester.getCenter(find.byKey(const ValueKey('message-markdown'))),
        settle: false,
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      host.scaffold.closeDrawer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(host.scaffold.isDrawerOpen, isFalse);

      // 结束生成再次重建后，仍可在正文区域右滑打开侧栏。
      message.value = message.value.copyWith(
        status: MessageStatus.completed,
        parts: const [
          TextPart(text: '流式回复第一段内容，继续补充第二段正文……\n\n最终回复已完成，用于在正文区域测试侧滑。'),
        ],
      );
      await tester.pumpAndSettle();

      await _swipeRightFrom(
        tester,
        tester.getCenter(find.byKey(const ValueKey('message-markdown'))),
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Android 切换浅深色主题仅重建 SelectionArea 后仍可通过右滑打开侧栏',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      // const 子树确保 ChatSelectionArea 自身不被宿主重建，只由 Theme 触发 SelectionArea 重建。
      final (host, _) = await pumpHarness(
        tester,
        body: const _StaticSelectionBody(),
      );

      host.setDark(true);
      await tester.pumpAndSettle();

      await _swipeRightFrom(
        tester,
        tester.getCenter(find.byKey(const ValueKey('selectable-reply'))),
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      host.scaffold.closeDrawer();
      await tester.pumpAndSettle();

      host.setDark(false);
      await tester.pumpAndSettle();

      await _swipeRightFrom(
        tester,
        tester.getCenter(find.byKey(const ValueKey('selectable-reply'))),
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Android 仅方向变化触发 SelectableRegion 独立重建后仍可通过右滑打开侧栏',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      // const 子树 + 固定尺寸 SizedBox：仅 MediaQuery.orientation 变化触发 SelectableRegion 重建。
      final (host, _) = await pumpHarness(
        tester,
        body: const _StaticSelectionBody(),
      );

      host.setLandscape(true);
      await tester.pumpAndSettle();

      await _swipeRightFrom(
        tester,
        tester.getCenter(find.byKey(const ValueKey('selectable-reply'))),
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Android 重建后长按选中正文与清空选区仍正常工作',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final text = ValueNotifier<String>('selectable hello world');
      addTearDown(text.dispose);
      final (_, selectionController) = await pumpHarness(
        tester,
        body: ValueListenableBuilder<String>(
          valueListenable: text,
          builder: (_, value, _) => Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: _viewSize.width,
              height: 200,
              child: ChatSelectionArea(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(value, key: const ValueKey('selectable-reply')),
                ),
              ),
            ),
          ),
        ),
      );

      text.value = 'selectable updated content';
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(const ValueKey('selectable-reply')));
      await tester.pumpAndSettle();
      expect(selectionController.hasSelection, isTrue);

      selectionController.clearSelection();
      await tester.pumpAndSettle();
      expect(selectionController.hasSelection, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Android 用户消息支持长按选中、短按展开左侧按钮且右滑仍可打开侧栏',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final userMessage = ChatMessage(
        id: 'user-android-1',
        conversationId: 'conv-1',
        role: ChatRole.user,
        parts: const [TextPart(text: '这是一条用户消息，测试 Android 长按选区、短按按钮与右滑侧栏。')],
        createdAt: DateTime(2026),
      );
      final (host, selectionController) = await pumpHarness(
        tester,
        body: Align(
          alignment: Alignment.topLeft,
          child: MessageBubble(message: userMessage, onEditUserMessage: () {}),
        ),
      );

      // 1. 右滑可正常打开侧栏。
      await _swipeRightFrom(
        tester,
        tester.getCenter(
          find.byKey(const ValueKey('user-message-bubble-user-android-1')),
        ),
      );
      expect(host.scaffold.isDrawerOpen, isTrue);
      host.scaffold.closeDrawer();
      await tester.pumpAndSettle();
      expect(host.scaffold.isDrawerOpen, isFalse);

      // 2. 长按可选中用户消息正文且不误触展开左侧按钮。
      await tester.longPress(
        find.byKey(const ValueKey('user-message-bubble-user-android-1')),
      );
      await tester.pumpAndSettle();
      expect(selectionController.hasSelection, isTrue);
      expect(
        find.byKey(const ValueKey('edit-user-message-user-android-1')),
        findsNothing,
      );

      // 3. 清除选区后短按可在左侧展开编辑与复制按钮。
      selectionController.clearSelection();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('user-message-bubble-user-android-1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('edit-user-message-user-android-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('copy-user-message-user-android-1')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
