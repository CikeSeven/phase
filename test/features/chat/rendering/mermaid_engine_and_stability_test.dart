import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/rendering/mermaid_render_engine.dart';
import 'package:webview_flutter/webview_flutter.dart';

const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

/// Deterministic in-memory fake worker bridge exercising the FULL real
/// [MermaidRenderEngine] queue, JSON protocol, LRU cache, timeout reset, and widget tree.
final class _FakeMermaidWorker implements MermaidWorkerBridge {
  _FakeMermaidWorker(this.onMessage, this.onJob);

  final void Function(String message) onMessage;
  final Future<void> Function(
    Map<String, dynamic> req,
    void Function(String msg) reply,
  )
  onJob;
  bool disposed = false;
  int dispatchedCount = 0;

  @override
  Future<void> dispatchJob(String payloadJson) async {
    dispatchedCount++;
    final req = jsonDecode(payloadJson) as Map<String, dynamic>;
    unawaited(onJob(req, onMessage));
  }

  @override
  void dispose() {
    disposed = true;
  }
}

Widget _wrapSingle(
  Widget child, {
  Brightness brightness = Brightness.light,
  Size size = const Size(360, 780),
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    MermaidRenderEngine.setWorkerBridgeFactoryForTest(null);
  });

  group('MermaidRenderEngine Headless Worker Queue, LRU & Fault Recovery', () {
    test('initializes single worker once, serializes 10 jobs, and coalesces concurrent identical requests', () async {
      var workerCreations = 0;
      var activeJobs = 0;
      var maxConcurrentJobs = 0;
      final processedSources = <String>[];

      MermaidRenderEngine.setWorkerBridgeFactoryForTest((onMessage) async {
        workerCreations++;
        final worker = _FakeMermaidWorker(onMessage, (req, reply) async {
          activeJobs++;
          if (activeJobs > maxConcurrentJobs) maxConcurrentJobs = activeJobs;
          final id = req['id'] as int;
          final src = req['source'] as String;
          processedSources.add(src);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          activeJobs--;
          reply(
            jsonEncode({
              'id': id,
              'width': 420,
              'height': 260,
              'pngBase64': _tinyPngBase64,
              'svg': '<svg viewBox="0 0 420 260"></svg>',
            }),
          );
        });
        scheduleMicrotask(() => onMessage('worker:ready'));
        return worker;
      });

      // 5 simultaneous callers requesting the exact same diagram must coalesce into 1 job.
      final coalesced = await Future.wait([
        for (var i = 0; i < 5; i++)
          MermaidRenderEngine.render(
            source: 'flowchart LR\n  A-->B',
            qy: QiaoyueColors.light,
            brightness: Brightness.light,
          ),
      ]);
      expect(workerCreations, 1);
      expect(processedSources, hasLength(1));
      for (final r in coalesced) {
        expect(r.hasImage, isTrue);
        expect(r.width, 420);
        expect(r.height, 260);
      }

      // 10 distinct concurrent diagrams must serialize strictly (maxConcurrentJobs == 1)
      // on the exact same worker instance.
      final batch = await Future.wait([
        for (var i = 0; i < 10; i++)
          MermaidRenderEngine.render(
            source: 'flowchart TD\n  N$i-->M$i',
            qy: QiaoyueColors.light,
            brightness: Brightness.light,
          ),
      ]);
      expect(batch, hasLength(10));
      expect(workerCreations, 1);
      expect(maxConcurrentJobs, 1);
      expect(processedSources, hasLength(11));

      // Synchronous Frame-0 cache hits must return immediately for cached items.
      expect(
        MermaidRenderEngine.getCached(
          'flowchart LR\n  A-->B',
          Brightness.light,
        ),
        isNotNull,
      );
      // Dark theme uses a distinct cache key and must not reuse light bitmap.
      expect(
        MermaidRenderEngine.getCached('flowchart LR\n  A-->B', Brightness.dark),
        isNull,
      );
    });

    test('48-entry LRU cache evicts least-recently-used entry on 49th render and keeps touched entries', () async {
      MermaidRenderEngine.setWorkerBridgeFactoryForTest((onMessage) async {
        final worker = _FakeMermaidWorker(onMessage, (req, reply) async {
          reply(
            jsonEncode({
              'id': req['id'],
              'width': 300,
              'height': 180,
              'pngBase64': _tinyPngBase64,
            }),
          );
        });
        scheduleMicrotask(() => onMessage('worker:ready'));
        return worker;
      });

      for (var i = 0; i < 48; i++) {
        await MermaidRenderEngine.render(
          source: 'graph TD\n  A$i-->B$i',
          qy: QiaoyueColors.light,
          brightness: Brightness.light,
        );
      }
      expect(MermaidRenderEngine.cacheLengthForTest, 48);

      // Touch entry 0 so entry 1 becomes the oldest LRU entry.
      expect(
        MermaidRenderEngine.getCached('graph TD\n  A0-->B0', Brightness.light),
        isNotNull,
      );

      // Insert 49th entry -> evicts entry 1, keeps entry 0 and entry 48.
      await MermaidRenderEngine.render(
        source: 'graph TD\n  A48-->B48',
        qy: QiaoyueColors.light,
        brightness: Brightness.light,
      );
      expect(MermaidRenderEngine.cacheLengthForTest, 48);
      expect(
        MermaidRenderEngine.getCached('graph TD\n  A0-->B0', Brightness.light),
        isNotNull,
      );
      expect(
        MermaidRenderEngine.getCached('graph TD\n  A1-->B1', Brightness.light),
        isNull,
      );
      expect(
        MermaidRenderEngine.getCached(
          'graph TD\n  A48-->B48',
          Brightness.light,
        ),
        isNotNull,
      );
    });

    test('syntax error, malformed bridge frame, and render timeout recover cleanly without poisoning cache or worker', () async {
      var workerCreations = 0;
      var disposedCount = 0;
      var failSyntaxOnce = true;
      var hangOnce = true;

      MermaidRenderEngine.setWorkerBridgeFactoryForTest((onMessage) async {
        workerCreations++;
        late final _FakeMermaidWorker worker;
        worker = _FakeMermaidWorker(onMessage, (req, reply) async {
          final id = req['id'] as int;
          final src = req['source'] as String;
          // Emit malformed noise frames before real response to verify resilience.
          reply('{not-valid-json');
          reply('{"id":"wrong-type"}');
          reply('{"id":999999,"width":10,"height":10}');

          if (src.contains('SYNTAX_ERR') && failSyntaxOnce) {
            failSyntaxOnce = false;
            reply(jsonEncode({'id': id, 'error': 'Syntax error in text'}));
            return;
          }
          if (src.contains('HANG_ONCE') && hangOnce) {
            hangOnce = false;
            // Never reply -> triggers timeout + worker reset.
            return;
          }
          reply(
            jsonEncode({
              'id': id,
              'width': 320,
              'height': 200,
              'pngBase64': _tinyPngBase64,
            }),
          );
        });
        scheduleMicrotask(() => onMessage('worker:ready'));
        return _DisposeSpyWorker(worker, () => disposedCount++);
      }, timeoutOverride: const Duration(milliseconds: 60));

      // 1. Syntax error throws FormatException and is NOT cached.
      await expectLater(
        MermaidRenderEngine.render(
          source: 'SYNTAX_ERR',
          qy: QiaoyueColors.light,
          brightness: Brightness.light,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        MermaidRenderEngine.getCached('SYNTAX_ERR', Brightness.light),
        isNull,
      );

      // Retrying the same source after transient failure succeeds cleanly.
      final retried = await MermaidRenderEngine.render(
        source: 'SYNTAX_ERR',
        qy: QiaoyueColors.light,
        brightness: Brightness.light,
      );
      expect(retried.hasImage, isTrue);

      // 2. Timeout resets the hung worker and spawns a fresh worker on next job.
      await expectLater(
        MermaidRenderEngine.render(
          source: 'HANG_ONCE',
          qy: QiaoyueColors.light,
          brightness: Brightness.light,
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(disposedCount, 1);

      final recovered = await MermaidRenderEngine.render(
        source: 'HANG_ONCE',
        qy: QiaoyueColors.light,
        brightness: Brightness.light,
      );
      expect(recovered.hasImage, isTrue);
      expect(workerCreations, 2);
    });
  });

  group('Real ChatTranscript Anti-Flicker & Multi-Mermaid Scroll Stability', () {
    testWidgets(
      '12 Mermaid diagrams across a scrolling ChatTranscript render via live headless engine with ZERO eviction, ZERO WebViewWidget, and ZERO height-collapse flicker',
      (tester) async {
        var workerBootCount = 0;
        MermaidRenderEngine.setWorkerBridgeFactoryForTest((onMessage) async {
          workerBootCount++;
          final worker = _FakeMermaidWorker(onMessage, (req, reply) async {
            final id = req['id'] as int;
            final src = req['source'] as String;
            final isTall = src.contains('TALL_');
            final isWide = src.contains('WIDE_');
            final isForeign = src.contains('FOREIGN_');
            await Future<void>.delayed(const Duration(milliseconds: 2));
            reply(
              jsonEncode({
                'id': id,
                'width': isWide ? 1400 : 320,
                'height': isTall ? 1500 : 220,
                'pngBase64': isForeign ? null : _tinyPngBase64,
                'svg': '<svg viewBox="0 0 320 220"></svg>',
              }),
            );
          });
          scheduleMicrotask(() => onMessage('worker:ready'));
          return worker;
        });

        // Build 12 rich messages containing 12 distinct Mermaid diagrams (tall, wide, normal, foreignObject).
        final messages = <ChatMessage>[
          for (var i = 0; i < 12; i++) ...[
            ChatMessage(
              id: 'u-$i',
              conversationId: 'mermaid-scroll-conv',
              role: ChatRole.user,
              parts: [TextPart(text: '请绘制架构图 #$i')],
              createdAt: DateTime(2026),
            ),
            ChatMessage(
              id: 'a-$i',
              conversationId: 'mermaid-scroll-conv',
              role: ChatRole.assistant,
              parts: [
                TextPart(
                  text:
                      '### 图表 #$i 说明\n\n'
                      '```mermaid\n'
                      'flowchart ${i % 3 == 0 ? 'TD' : 'LR'}\n'
                      '  ${i % 4 == 0 ? 'TALL_' : (i % 4 == 1 ? 'WIDE_' : (i % 4 == 2 ? 'FOREIGN_' : 'STD_'))}$i[节点 $i] --> End$i[结束]\n'
                      '```\n\n'
                      '下方正文内容稳定锚定 #$i。',
                ),
              ],
              createdAt: DateTime(2026),
            ),
          ],
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: MediaQuery(
              data: const MediaQueryData(size: Size(390, 844)),
              child: Scaffold(
                body: ChatTranscript(
                  conversationId: 'mermaid-scroll-conv',
                  messages: messages,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 50));

        expect(tester.takeException(), isNull);
        expect(find.byType(WebViewWidget), findsNothing);
        expect(find.textContaining('离屏回收'), findsNothing);

        final scrollableFinder = find.byType(Scrollable).first;
        final scrollState = tester.state<ScrollableState>(scrollableFinder);
        final pos = scrollState.position;

        // Sweep steadily up toward history and back down 30 times, verifying:
        // - Zero PlatformView / WebViewWidget ever enters the list
        // - Zero "离屏回收" eviction text ever appears
        // - Idle scroll offset never spontaneously oscillates or flashes
        for (var step = 0; step < 15; step++) {
          final target = (pos.pixels - 360).clamp(
            pos.minScrollExtent,
            pos.maxScrollExtent,
          );
          pos.jumpTo(target);
          await tester.pump(const Duration(milliseconds: 20));
          await tester.pump(const Duration(milliseconds: 20));
          expect(tester.takeException(), isNull);
          expect(find.byType(WebViewWidget), findsNothing);
          expect(find.textContaining('离屏回收'), findsNothing);
        }

        // Pause idle for 5 frames and verify scroll position is rock-steady (no bounce/flicker).
        await tester.pumpAndSettle(const Duration(milliseconds: 30));
        final idlePixels = pos.pixels;
        for (var f = 0; f < 5; f++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            (pos.pixels - idlePixels).abs(),
            lessThan(0.5),
            reason: 'Idle transcript must never oscillate or jump',
          );
        }

        // Sweep back down to latest.
        for (var step = 0; step < 15; step++) {
          final target = (pos.pixels + 360).clamp(
            pos.minScrollExtent,
            pos.maxScrollExtent,
          );
          pos.jumpTo(target);
          await tester.pump(const Duration(milliseconds: 20));
          expect(find.byType(WebViewWidget), findsNothing);
          expect(find.textContaining('离屏回收'), findsNothing);
        }

        await tester.pumpAndSettle(const Duration(milliseconds: 30));
        expect(workerBootCount, 1);
        expect(find.byType(Image), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'all Mermaid shapes (tall, wide, tiny, foreignObject, syntax error, theme switch) render cleanly at 360x780 & 2.0x textScale',
      (tester) async {
        MermaidRenderEngine.setWorkerBridgeFactoryForTest((onMessage) async {
          final worker = _FakeMermaidWorker(onMessage, (req, reply) async {
            final id = req['id'] as int;
            final src = req['source'] as String;
            if (src.contains('BAD_SYNTAX')) {
              reply(jsonEncode({'id': id, 'error': 'Parse error on line 1'}));
              return;
            }
            if (src.contains('FOREIGN_SVG')) {
              reply(
                jsonEncode({
                  'id': id,
                  'width': 400,
                  'height': 300,
                  'pngBase64': null,
                  'svg': '<svg><foreignObject>hi</foreignObject></svg>',
                }),
              );
              return;
            }
            final isTall = src.contains('TALL_DIAG');
            final isWide = src.contains('WIDE_DIAG');
            final isTiny = src.contains('TINY_DIAG');
            reply(
              jsonEncode({
                'id': id,
                'width': isWide ? 2400 : (isTiny ? 60 : 300),
                'height': isTall ? 2000 : (isTiny ? 40 : 200),
                'pngBase64': _tinyPngBase64,
              }),
            );
          });
          scheduleMicrotask(() => onMessage('worker:ready'));
          return worker;
        });

        const doc = '''
```mermaid
flowchart TD
  TALL_DIAG --> B
```

```mermaid
flowchart LR
  WIDE_DIAG --> B
```

```mermaid
flowchart LR
  TINY_DIAG --> B
```

```mermaid
mindmap
  FOREIGN_SVG
```

```mermaid
BAD_SYNTAX
```
''';

        for (final brightness in [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            _wrapSingle(
              const ChatMarkdown(text: doc),
              brightness: brightness,
              size: const Size(360, 780),
              textScale: 2.0,
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 50));

          expect(tester.takeException(), isNull);
          expect(find.byType(Image), findsNWidgets(3));
          expect(find.text('图幅较长已完整缩放 · 点按全屏放大查看细节'), findsOneWidget);
          expect(find.text('图幅较宽已完整缩放 · 点按全屏放大查看细节'), findsOneWidget);
          expect(find.text('图表已就绪 · 点按全屏缩放查看'), findsOneWidget);
          expect(find.text('Parse error on line 1'), findsOneWidget);
          expect(find.textContaining('离屏回收'), findsNothing);
        }

        // Tap the tall diagram's footer bar -> opens fullscreen bottom-panel PageRoute with InteractiveViewer.
        await tester.tap(find.text('图幅较长已完整缩放 · 点按全屏放大查看细节'));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byIcon(LucideIcons.zoomIn), findsNothing);
        expect(find.byIcon(LucideIcons.zoomOut), findsNothing);
        expect(find.byIcon(LucideIcons.imageDown), findsOneWidget);
        await tester.tap(find.byIcon(LucideIcons.rotateCcw));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(LucideIcons.x));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'unmounting a Mermaid card during in-flight render does not throw setState after dispose and warms cache for Frame-0 return',
      (tester) async {
        final gate = Completer<void>();
        MermaidRenderEngine.setWorkerBridgeFactoryForTest((onMessage) async {
          final worker = _FakeMermaidWorker(onMessage, (req, reply) async {
            await gate.future;
            reply(
              jsonEncode({
                'id': req['id'],
                'width': 320,
                'height': 200,
                'pngBase64': _tinyPngBase64,
              }),
            );
          });
          scheduleMicrotask(() => onMessage('worker:ready'));
          return worker;
        });

        const src = 'flowchart LR\n  Mount --> Unmount';
        const doc = '```mermaid\n$src\n```';

        await tester.pumpWidget(_wrapSingle(const ChatMarkdown(text: doc)));
        await tester.pump(); // starts post-frame render
        expect(find.text('正在渲染 Mermaid 图表…'), findsOneWidget);

        // Unmount before the headless render finishes.
        await tester.pumpWidget(_wrapSingle(const SizedBox.shrink()));
        gate.complete();
        await tester.pump(const Duration(milliseconds: 20));
        expect(tester.takeException(), isNull);

        // Scrolling back hits synchronous Frame-0 cache immediately (no loading indicator!).
        await tester.pumpWidget(_wrapSingle(const ChatMarkdown(text: doc)));
        expect(find.byType(Image), findsOneWidget);
        expect(find.text('正在渲染 Mermaid 图表…'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'fullscreen Mermaid and SVG viewers support AppPageTransitionsBuilder exit motion, Android Predictive Back preview, and never reopen soft keyboard on close',
      (tester) async {
        const screenSize = Size(390, 844);
        tester.view.physicalSize = screenSize;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const mermaidSrc = 'flowchart LR\n  A --> B';
        MermaidRenderEngine.putCachedForTest(
          mermaidSrc,
          Brightness.light,
          MermaidRenderResult(
            width: 320,
            height: 180,
            pngBytes: base64Decode(_tinyPngBase64),
          ),
        );

        final inputFocus = FocusNode();
        addTearDown(inputFocus.dispose);

        const doc =
            '''
```mermaid
$mermaidSrc
```

```svg
<svg viewBox="0 0 80 40" xmlns="http://www.w3.org/2000/svg">
  <rect width="80" height="40" fill="#4A6B82"/>
</svg>
```
''';

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Column(
                children: [
                  const Expanded(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.all(12),
                      child: ChatMarkdown(text: doc),
                    ),
                  ),
                  TextField(focusNode: inputFocus),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Focus the chat input field (simulating user tapping input, then dismissing IME while FocusNode still held focus).
        inputFocus.requestFocus();
        await tester.pump();
        expect(inputFocus.hasFocus, isTrue);

        // 1. Open Mermaid fullscreen viewer -> must unfocus TextField immediately and expose Predictive Back.
        await tester.tap(find.byType(Image).first);
        await tester.pumpAndSettle();
        expect(inputFocus.hasFocus, isFalse);

        final mermaidScaffold = find.byType(Scaffold).last;
        final route =
            ModalRoute.of(tester.element(mermaidScaffold))! as PageRoute<void>;
        expect(route.popGestureEnabled, isTrue);

        // Trigger Android Predictive Back gesture preview -> scales around bottomCenter & shifts downward.
        const codec = StandardMethodCodec();
        Future<void> sendBack(
          String method, [
          Map<String, Object>? args,
        ]) async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flutter/backgesture',
            codec.encodeMethodCall(MethodCall(method, args)),
            (_) {},
          );
        }

        await sendBack('startBackGesture', {
          'touchOffset': <double>[0, 360],
          'progress': 0.0,
          'swipeEdge': 0,
        });
        await sendBack('updateBackGestureProgress', {
          'touchOffset': <double>[140, 480],
          'progress': 0.55,
          'swipeEdge': 0,
        });
        await tester.pump();
        final draggedRect = tester.getRect(mermaidScaffold);
        expect(draggedRect.width, lessThan(screenSize.width * 0.96));
        expect(draggedRect.center.dx, closeTo(screenSize.width / 2, 1.0));
        expect(draggedRect.center.dy, greaterThan(screenSize.height / 2));

        // Cancel gesture -> restores fullscreen without popping.
        await sendBack('cancelBackGesture');
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);

        // Close via close button -> verify docs/rules/motion.md downward exit starts immediately (>=40% shift at 20% duration).
        final openRect = tester.getRect(mermaidScaffold);
        await tester.tap(find.byIcon(LucideIcons.x));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 56)); // 20% of 280ms
        final earlyExitRect = tester.getRect(mermaidScaffold);
        expect(
          (earlyExitRect.top - openRect.top) / screenSize.height,
          greaterThanOrEqualTo(0.40),
          reason: '退场动效必须起手即动：前 20% 时长内向下位移推进 >= 40%',
        );
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsNothing);
        // Closing fullscreen viewer must NEVER re-focus the chat TextField / pop keyboard back up!
        expect(inputFocus.hasFocus, isFalse);

        // 2. Repeat focus + SVG fullscreen open/close check.
        inputFocus.requestFocus();
        await tester.pump();
        expect(inputFocus.hasFocus, isTrue);

        await tester.tap(find.byIcon(LucideIcons.maximize2).last);
        await tester.pumpAndSettle();
        expect(inputFocus.hasFocus, isFalse);
        final svgRoute =
            ModalRoute.of(tester.element(find.byType(InteractiveViewer)))!
                as PageRoute<void>;
        expect(svgRoute.popGestureEnabled, isTrue);

        await tester.tap(find.byIcon(LucideIcons.x));
        await tester.pumpAndSettle();
        expect(inputFocus.hasFocus, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

final class _DisposeSpyWorker implements MermaidWorkerBridge {
  _DisposeSpyWorker(this._inner, this._onDispose);

  final MermaidWorkerBridge _inner;
  final VoidCallback _onDispose;

  @override
  Future<void> dispatchJob(String payloadJson) =>
      _inner.dispatchJob(payloadJson);

  @override
  void dispose() {
    _onDispose();
    _inner.dispose();
  }
}
