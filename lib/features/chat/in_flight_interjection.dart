import 'chat_message_queue.dart';

/// 运行中用户发送消息的本地确定性路由语义（D15，零额外模型意图分类请求）。
enum InterjectionIntent {
  /// 语义 4：纯短暂停指令，协作停止当前流/步骤并将关联队列置 `paused = true`。
  pause,

  /// 语义 5：纯短取消指令，立即触发取消、暂停队列并在检查点写入显式取消标记。
  cancel,

  /// 语义 1/2/3/6：带业务上下文的补充、修改要求、临时插话/问进度或替换目标，走 Steer 通道。
  steer,

  /// 语义 7：显式排队执行新的独立任务，不中断当前运行。
  queue,
}

/// 运行中插话路由器与一次性轻量上下文提示构造器。
abstract final class InFlightInterjectionRouter {
  static const _pauseCommands = {
    '暂停',
    '先暂停',
    '暂停一下',
    '先停一下',
    '停一下',
    '等一下',
    '先等等',
    '稍等',
    '稍等一下',
    'pause',
    'holdon',
    'wait',
    'waitasec',
  };

  static const _cancelCommands = {
    '取消',
    '取消吧',
    '取消任务',
    '算了',
    '算了吧',
    '别做了',
    '不做了',
    '不用了',
    '停止',
    '停吧',
    '终止',
    'cancel',
    'stop',
    'abort',
    'nevermind',
    'nvm',
  };

  static final _stripPunctAndSpace = RegExp(
    r'[\s\u3000.,!?。，！？、；;：:~～…\-"'
    "'"
    r'()（）【】\[\]]+',
  );

  /// 确定性分类运行中用户消息：仅极短且无附件的纯停/取消口令直接触发宿主暂停或取消；
  /// 含业务上下文的任何句子均走 Steer，由模型在执行边界自然承接。
  static InterjectionIntent classify(
    String rawText, {
    bool hasAttachments = false,
    bool explicitQueue = false,
  }) {
    if (explicitQueue) return InterjectionIntent.queue;
    if (hasAttachments) return InterjectionIntent.steer;
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return InterjectionIntent.steer;
    final normalized = trimmed
        .replaceAll(_stripPunctAndSpace, '')
        .toLowerCase();
    if (normalized.isEmpty || normalized.length > 10) {
      return InterjectionIntent.steer;
    }
    if (_pauseCommands.contains(normalized)) return InterjectionIntent.pause;
    if (_cancelCommands.contains(normalized)) return InterjectionIntent.cancel;
    return InterjectionIntent.steer;
  }

  /// 为通过 Steer 注入的新消息构造一次性极简运行态提示（不追加防御性说教）。
  static String buildRuntimeHint(List<QueuedChatMessage> steers) {
    final count = steers.length;
    return '<phase_runtime_context section="interjection">\n'
        '用户在任务执行过程中新发送了 $count 条消息。'
        '先自然回应这条消息，再按以下情况衔接后续步骤：'
        '若是补充信息或修改要求，按最新要求覆盖冲突旧约束并继续剩余步骤；'
        '若是临时插话或询问进度，简短回答后继续原任务；'
        '若是切换为全新目标，直接转向新目标推进。\n'
        '</phase_runtime_context>';
  }

  /// 为显式取消任务构造极简运行态记录，供后续对话与压缩检查点识别。
  static String buildCancellationNotice() =>
      '<phase_runtime_context section="task_cancellation">\n'
      '用户已取消当前任务。后续若用户仅说“继续”，不要自动重启本次已取消事项。\n'
      '</phase_runtime_context>';
}
