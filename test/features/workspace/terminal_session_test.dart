import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/workspace/terminal/interactive_terminal_view.dart';
import 'package:phase/features/workspace/terminal/terminal_backend.dart';
import 'package:phase/features/workspace/terminal/terminal_session.dart';
import 'package:phase/features/workspace/terminal/terminal_session_controller.dart';

class _FakeTerminalBackend implements TerminalBackend {
  _FakeTerminalBackend({
    this.kind = TerminalBackendKind.ubuntu,
    this.label = 'Ubuntu',
    this.initialCwd = '/root',
  });

  @override
  final TerminalBackendKind kind;
  @override
  final String label;
  @override
  final String initialCwd;

  int startCount = 0;
  int closeCount = 0;
  final List<Uint8List> writes = [];
  final List<(int rows, int cols)> resizes = [];

  void Function(Uint8List bytes)? _onOutput;
  void Function(TerminalExitInfo exit)? _onExit;

  @override
  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  }) async {
    startCount++;
    _onOutput = onOutput;
    _onExit = onExit;
  }

  void emitOutput(List<int> bytes) =>
      _onOutput?.call(Uint8List.fromList(bytes));
  void emitExit(TerminalExitInfo info) => _onExit?.call(info);

  @override
  Future<void> write(Uint8List bytes) async {
    writes.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> resize(int rows, int cols) async {
    resizes.add((rows, cols));
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

void main() {
  group('TerminalSession', () {
    test('增量 UTF-8 解码跨分片中文不乱码，并处理修饰键与防抖 resize', () async {
      final backend = _FakeTerminalBackend();
      final session = TerminalSession(
        id: 't1',
        initialKind: TerminalBackendKind.ubuntu,
        initialLabel: 'Ubuntu',
        initialCwd: '/root',
      );
      addTearDown(session.terminateAndDispose);

      await session.attachAndStart(backend);
      expect(session.snapshot.status, TerminalSessionStatus.connected);

      // 「你」= [0xE4, 0xBD, 0xA0] 分成 3 块写入，验证流式解码完整还原
      backend.emitOutput([0xE4]);
      backend.emitOutput([0xBD]);
      backend.emitOutput([0xA0, 0x21]); // "你!"
      expect(session.terminal.buffer.lines[0].getText().trim(), '你!');

      // 单次武装 CTRL：发送 'c' 转成 ETX (0x03) 并自动解除武装
      session.toggleCtrl();
      expect(session.snapshot.ctrlState, TerminalModifierState.armed);
      session.sendText('c');
      await Future<void>.delayed(Duration.zero);
      expect(backend.writes.last, [3]);
      expect(session.snapshot.ctrlState, TerminalModifierState.off);

      // 锁定 CTRL：连续发送 'a' / 'd' 均转控制码且保持锁定
      session.toggleCtrl(lock: true);
      expect(session.snapshot.ctrlState, TerminalModifierState.locked);
      session.sendText('a');
      session.sendText('d');
      await Future<void>.delayed(Duration.zero);
      expect(backend.writes[backend.writes.length - 2], [1]);
      expect(backend.writes.last, [4]);
      expect(session.snapshot.ctrlState, TerminalModifierState.locked);
      session.toggleCtrl(); // 关闭锁定
      expect(session.snapshot.ctrlState, TerminalModifierState.off);

      // 单次武装 ALT：发送 'f' 转 ESC + 'f'
      session.toggleAlt();
      session.sendText('f');
      await Future<void>.delayed(Duration.zero);
      expect(backend.writes.last, utf8.encode('\x1bf'));
      expect(session.snapshot.altState, TerminalModifierState.off);

      // sendInterrupt 发送 Ctrl-C
      session.sendInterrupt();
      await Future<void>.delayed(Duration.zero);
      expect(backend.writes.last, [3]);

      // 快速连续 resize 仅在 40ms 防抖后发送末次尺寸
      session.terminal.resize(90, 30);
      session.terminal.resize(100, 35);
      session.terminal.resize(120, 40);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(backend.resizes, [(40, 120)]);
    });

    test('重启后旧后端迟到退出回调被代际护栏忽略', () async {
      final first = _FakeTerminalBackend();
      final second = _FakeTerminalBackend();
      final session = TerminalSession(
        id: 't2',
        initialKind: TerminalBackendKind.ubuntu,
        initialLabel: 'Ubuntu',
        initialCwd: '/root',
      );
      addTearDown(session.terminateAndDispose);

      await session.attachAndStart(first);
      await session.attachAndStart(second);
      expect(first.closeCount, 1);
      expect(session.snapshot.status, TerminalSessionStatus.connected);

      // 旧后端迟到触发 onExit 不应污染新会话状态
      first.emitExit(const TerminalExitInfo(exitCode: 1));
      expect(session.snapshot.status, TerminalSessionStatus.connected);

      // 新后端正常退出应转入 exited
      second.emitExit(const TerminalExitInfo(exitCode: 0));
      expect(session.snapshot.status, TerminalSessionStatus.exited);
    });
  });

  group('TerminalSessionController', () {
    test('复用活跃会话、重启替换后端并在显式 closeSession 时销毁进程', () async {
      final created = <_FakeTerminalBackend>[];
      final container = ProviderContainer(
        overrides: [
          terminalBackendResolverProvider.overrideWithValue(({
            required String sessionId,
            workspace,
          }) async {
            final b = _FakeTerminalBackend(
              label: 'Backend-${created.length + 1}',
            );
            created.add(b);
            return b;
          }),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(terminalSessionControllerProvider.notifier);
      final s1 = ctrl.ensureSession(id: 'tab-1');
      final s1Again = ctrl.ensureSession(id: 'tab-1');
      expect(identical(s1, s1Again), isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(created.length, 1);
      expect(created.first.startCount, 1);
      expect(ctrl.hasAnyActive, isTrue);

      await ctrl.restartSession('tab-1');
      expect(created.length, 2);
      expect(created[0].closeCount, 1);
      expect(created[1].startCount, 1);

      await ctrl.closeSession('tab-1');
      expect(created[1].closeCount, 1);
      expect(ctrl.sessionFor('tab-1'), isNull);
    });
  });

  group('InteractiveTerminalView widget', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('深浅主题渲染顶栏、Extra-Keys 与退出重连横幅 ($brightness)', (tester) async {
        final backend = _FakeTerminalBackend(
          kind: TerminalBackendKind.ssh,
          label: 'prod-box',
          initialCwd: '/srv/app',
        );
        final session = TerminalSession(
          id: 'ui-$brightness',
          initialKind: TerminalBackendKind.ssh,
          initialLabel: 'prod-box',
          initialCwd: '/srv/app',
        );
        addTearDown(session.terminateAndDispose);
        await session.attachAndStart(backend);

        var restarted = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(
              body: InteractiveTerminalView(
                session: session,
                onRestart: () => restarted++,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('SSH'), findsOneWidget);
        expect(find.text('/srv/app'), findsOneWidget);
        expect(find.text('ESC'), findsOneWidget);
        expect(find.text('CTRL'), findsOneWidget);
        expect(find.text('^C'), findsOneWidget);

        // 点击 CTRL 武装并切换为激活状态
        await tester.tap(find.text('CTRL'));
        await tester.pump();
        expect(session.snapshot.ctrlState, TerminalModifierState.armed);

        // 后端退出后展示退出横幅与重启按钮
        backend.emitExit(const TerminalExitInfo(exitCode: 0));
        await tester.pump();
        expect(find.text('重新启动'), findsOneWidget);
        await tester.tap(find.text('重新启动'));
        await tester.pump();
        expect(restarted, 1);
      });
    }
  });
}
