import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';

/// 测试异步等待工具：统一隔离 FakeAsync 与真实 I/O（文件、SQLite、本地 HTTP、子进程）的时序差异。
///
/// 输入：待满足的条件函数、真实挂钟超时上限与单步泵帧间隔。
/// 输出：条件成立即返回；超过真实挂钟上限则按需 fail。
/// 副作用：推进 WidgetTester 帧时钟或在真实事件循环中做短暂退避。

/// 在非 widget 测试中按真实挂钟上限轮询条件，避免 CI 负载抖动导致固定短循环超时。
Future<void> waitUntilCondition(
  FutureOr<bool> Function() condition, {
  String reason = '等待条件超时',
  Duration timeout = const Duration(seconds: 10),
  Duration pollInterval = const Duration(milliseconds: 10),
}) async {
  final elapsed = Stopwatch()..start();
  while (true) {
    if (await condition()) return;
    if (elapsed.elapsed >= timeout) {
      fail('等待超时（${elapsed.elapsedMilliseconds}ms）：$reason');
    }
    await Future<void>.delayed(pollInterval);
  }
}

/// 在 FakeAsync widget 测试中等待依赖真实异步（磁盘 I/O、Drift SQLite、本地回环 HTTP）的条件成立。
///
/// 前几次循环以 `Duration.zero` 快速让出事件循环，正常路径不增加耗时；
/// 若真实 I/O（如 `fsync` 或并发 SQLite 写入）尚未完成，则转入短暂真实等待，
/// 同时以 [maxVirtualAdvance] 限制虚拟时钟累计推进量，防止误触发业务倒计时（如 60 秒确认期限）。
Future<void> pumpUntil(
  WidgetTester tester,
  FutureOr<bool> Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 15),
  Duration step = const Duration(milliseconds: 30),
  Duration maxVirtualAdvance = const Duration(seconds: 12),
  bool failOnTimeout = true,
}) async {
  final elapsed = Stopwatch()..start();
  var virtualAdvanced = Duration.zero;
  var attempt = 0;
  while (true) {
    final realPause = attempt < 4
        ? Duration.zero
        : attempt < 20
        ? const Duration(milliseconds: 5)
        : const Duration(milliseconds: 20);
    await tester.runAsync(() => Future<void>.delayed(realPause));
    final pumpStep = virtualAdvanced < maxVirtualAdvance ? step : Duration.zero;
    await tester.pump(pumpStep);
    virtualAdvanced += pumpStep;
    final outcome = condition();
    final ready = outcome is Future<bool>
        ? (await tester.runAsync(() => outcome) ?? false)
        : outcome;
    if (ready) return;
    if (elapsed.elapsed >= timeout) {
      if (failOnTimeout) {
        fail('等待超时（${elapsed.elapsedMilliseconds}ms）：$reason');
      }
      return;
    }
    attempt++;
  }
}

/// 在 FakeAsync widget 测试收尾阶段关闭 Drift 数据库，同时推进流清理计时器并等待真实落盘关闭。
Future<void> closeDatabaseInWidgetTest(
  WidgetTester tester,
  AppDatabase database, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  var closed = false;
  unawaited(database.close().then((_) => closed = true));
  await pumpUntil(
    tester,
    () => closed,
    reason: '数据库未在预期时间内关闭',
    timeout: timeout,
    step: const Duration(milliseconds: 20),
  );
}
