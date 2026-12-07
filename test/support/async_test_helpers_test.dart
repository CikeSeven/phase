import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'async_test_helpers.dart';
import 'test_database.dart';

void main() {
  testWidgets('pumpUntil 等待真实慢 I/O 且不超过虚拟时钟推进上限', (tester) async {
    var timerFired = false;
    final guardTimer = Timer(const Duration(seconds: 10), () {
      timerFired = true;
    });
    addTearDown(guardTimer.cancel);

    final notifier = ValueNotifier<String>('pending');
    addTearDown(notifier.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<String>(
          valueListenable: notifier,
          builder: (_, value, _) => Text(value),
        ),
      ),
    );

    Timer? realTimer;
    await tester.runAsync(() async {
      realTimer = Timer(const Duration(milliseconds: 120), () {
        notifier.value = 'ready';
      });
    });
    addTearDown(() => realTimer?.cancel());

    await pumpUntil(
      tester,
      () => find.text('ready').evaluate().isNotEmpty,
      reason: '慢异步状态未就绪',
      timeout: const Duration(seconds: 5),
      maxVirtualAdvance: const Duration(seconds: 2),
    );

    expect(find.text('ready'), findsOneWidget);
    expect(timerFired, isFalse);
  });

  testWidgets('pumpUntil 在 failOnTimeout=false 时按真实挂钟超时返回，不误触发后续业务计时器', (
    tester,
  ) async {
    var expired = false;
    final guardTimer = Timer(const Duration(seconds: 5), () {
      expired = true;
    });
    addTearDown(guardTimer.cancel);

    await tester.pumpWidget(const SizedBox.shrink());
    final sw = Stopwatch()..start();
    await pumpUntil(
      tester,
      () => false,
      reason: '预期超时',
      timeout: const Duration(milliseconds: 150),
      maxVirtualAdvance: const Duration(milliseconds: 300),
      failOnTimeout: false,
    );
    sw.stop();

    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(140));
    expect(expired, isFalse);
  });

  testWidgets('closeDatabaseInWidgetTest 可在 FakeAsync 下稳定关闭 Drift 数据库', (
    tester,
  ) async {
    final fixture = createTestDatabase(name: 'async_helper');
    addTearDown(() => fixture.directory.deleteSync(recursive: true));
    await tester.pumpWidget(const SizedBox.shrink());
    await closeDatabaseInWidgetTest(tester, fixture.database);
  });

  test('waitUntilCondition 支持异步就绪与超时失败边界', () async {
    var ready = false;
    Timer(const Duration(milliseconds: 25), () => ready = true);
    await waitUntilCondition(
      () => ready,
      timeout: const Duration(seconds: 2),
      pollInterval: const Duration(milliseconds: 5),
    );
    expect(ready, isTrue);

    await expectLater(
      waitUntilCondition(
        () => false,
        reason: '永不成立',
        timeout: const Duration(milliseconds: 40),
        pollInterval: const Duration(milliseconds: 5),
      ),
      throwsA(isA<TestFailure>()),
    );
  });
}
