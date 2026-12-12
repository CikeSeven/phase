import 'dart:async';

import '../../../core/error/provider_error.dart';
import '../tools/tool.dart';

/// 当前模型轮的有限重试，不重放此前的工具动作。
class ModelRetryPolicy {
  const ModelRetryPolicy({
    this.maxRetries = 5,
    this.baseDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(seconds: 60),
  });

  final int maxRetries;
  final Duration baseDelay;
  final Duration maxDelay;

  /// retry 从 1 开始；过长的服务端等待不截短后提前发送。
  Duration? delayFor(ProviderError error, int retry) {
    if (!error.retryable || retry < 1 || retry > maxRetries) return null;
    final serverDelay = error.retryAfter;
    if (serverDelay != null && serverDelay > maxDelay) return null;
    var delay = baseDelay;
    for (var index = 1; index < retry && delay < maxDelay; index++) {
      delay *= 2;
    }
    if (delay > maxDelay) delay = maxDelay;
    if (serverDelay != null && serverDelay > delay) delay = serverDelay;
    return delay;
  }
}

enum ModelRetryPhase { waiting, requesting }

class ModelRetryState {
  const ModelRetryState({
    required this.attempt,
    required this.maxRetries,
    required this.delay,
    this.phase = ModelRetryPhase.waiting,
    this.retryAt,
    this.message = '',
  });

  final int attempt;
  final int maxRetries;
  final Duration delay;
  final ModelRetryPhase phase;
  final DateTime? retryAt;
  final String message;
}

/// 停止时销毁退避定时器，不等到下一次请求才检查取消。
/// 若传入 [wakeSignal]（如回到前台或网络恢复），在短暂防抖后可提前唤醒进入重试；
/// 若传入 [immediateWake]（用户主动点按「立即重试」），则无防抖立刻结束等待。
Future<void> waitForModelRetry(
  Duration delay,
  RunCancellation cancellation, {
  Stream<void>? wakeSignal,
  Future<void>? immediateWake,
}) async {
  if (cancellation.isCancelled) return;
  final done = Completer<void>();
  void finish() {
    if (!done.isCompleted) done.complete();
  }

  final timer = Timer(delay, finish);
  StreamSubscription<void>? wakeSub;
  Timer? wakeGuard;
  if (immediateWake != null) {
    unawaited(immediateWake.then((_) => finish(), onError: (_) {}));
  }
  if (wakeSignal != null) {
    final startedAt = DateTime.now();
    wakeSub = wakeSignal.listen((_) {
      if (done.isCompleted || cancellation.isCancelled) return;
      final elapsed = DateTime.now().difference(startedAt);
      const minGuard = Duration(milliseconds: 250);
      if (elapsed >= minGuard) {
        finish();
      } else {
        wakeGuard ??= Timer(minGuard - elapsed, finish);
      }
    });
  }
  try {
    await Future.any([done.future, cancellation.whenCancelled]);
  } finally {
    timer.cancel();
    wakeGuard?.cancel();
    await wakeSub?.cancel();
  }
}
