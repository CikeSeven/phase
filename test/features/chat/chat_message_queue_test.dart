import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/tools/agent_loop.dart';

class _FakeLoopHost implements AgentLoopHost {
  _FakeLoopHost(this.turns);

  final List<StreamedTurn> turns;
  final executedCalls = <String>[];
  final finishedTurns = <String>[];
  AgentFinishReason? finishReason;
  int streamCount = 0;

  @override
  bool isCancelled = false;

  @override
  Future<StreamedTurn> streamTurn() async {
    streamCount++;
    return turns.removeAt(0);
  }

  @override
  Future<ExecutedTool> executeTool(ToolCall call, StreamedTurn turn) async {
    executedCalls.add(call.callId);
    onAfterTool?.call(call.callId);
    return ExecutedTool(callId: call.callId, content: 'ok', isError: false);
  }

  void Function(String callId)? onAfterTool;

  @override
  Future<void> finishTurn(StreamedTurn turn) async {
    finishedTurns.add(turn.messageId);
  }

  @override
  Future<void> finish(AgentFinishReason reason) async {
    finishReason = reason;
  }
}

QueuedChatMessage _msg(
  String id,
  String text, {
  String conversationId = 'c1',
  QueuedMessageKind kind = QueuedMessageKind.queue,
  List<Attachment> attachments = const [],
}) => QueuedChatMessage(
  id: id,
  conversationId: conversationId,
  text: text,
  attachments: attachments,
  createdAt: DateTime(2026),
  kind: kind,
);

void main() {
  group('ChatMessageQueueStore', () {
    test('排队入队按逐条出队、支持删除与原位恢复撤销', () {
      final store = ChatMessageQueueStore();
      store.enqueue(_msg('m1', '第一条'));
      store.enqueue(_msg('m2', '第二条'));
      store.enqueue(_msg('m3', '第三条'));

      expect(store.stateFor('c1').queuedMessages.map((e) => e.id), [
        'm1',
        'm2',
        'm3',
      ]);

      final removed = store.remove('c1', 'm2');
      expect(removed?.message.id, 'm2');
      expect(removed?.index, 1);
      expect(store.stateFor('c1').queuedMessages.map((e) => e.id), [
        'm1',
        'm3',
      ]);

      store.restore(removed!.message, index: removed.index);
      expect(store.stateFor('c1').queuedMessages.map((e) => e.id), [
        'm1',
        'm2',
        'm3',
      ]);

      expect(store.takeNextQueued('c1')?.id, 'm1');
      expect(store.takeNextQueued('c1')?.id, 'm2');
      expect(store.takeNextQueued('c1')?.id, 'm3');
      expect(store.takeNextQueued('c1'), isNull);
      expect(store.stateFor('c1').isEmpty, isTrue);
    });

    test('提升排队项为引导与中断暂停回退队列保持顺序且阻止自动出队', () {
      final store = ChatMessageQueueStore();
      store.enqueue(_msg('m1', '第一条'));
      store.enqueue(_msg('m2', '第二条'));

      final promoted = store.promoteQueuedToSteer('c1', 'm2');
      expect(promoted?.isSteering, isTrue);
      expect(store.hasPendingSteers('c1'), isTrue);
      expect(store.stateFor('c1').allItems.map((e) => e.id), ['m2', 'm1']);

      // 手动停止/失败后：未发出的引导项退回队首，整队进入 paused。
      final paused = store.pauseAfterInterruption('c1');
      expect(paused.paused, isTrue);
      expect(paused.pendingSteers, isEmpty);
      expect(paused.queuedMessages.map((e) => e.id), ['m2', 'm1']);
      expect(store.hasAutoDequeueableMessage('c1'), isFalse);
      expect(store.takeNextQueued('c1'), isNull);

      store.resume('c1');
      expect(store.hasAutoDequeueableMessage('c1'), isTrue);
      expect(store.takeNextQueued('c1')?.id, 'm2');
    });

    test('不同会话队列严格隔离，删除会话不影响其他会话', () {
      final store = ChatMessageQueueStore();
      store.enqueue(_msg('a1', '会话A', conversationId: 'a'));
      store.enqueue(_msg('b1', '会话B', conversationId: 'b'));
      store.clearConversation('a');
      expect(store.stateFor('a').isEmpty, isTrue);
      expect(store.stateFor('b').queuedMessages.single.id, 'b1');
    });
  });

  group('AgentLoop steer 调度', () {
    test('模型轮被软打断（steered=true）时继续下一轮且不消耗轮次上限', () async {
      final host = _FakeLoopHost([
        const StreamedTurn(
          messageId: 'a1',
          parts: [TextPart(text: '半截回答')],
          toolCalls: [],
          steered: true,
        ),
        const StreamedTurn(
          messageId: 'a2',
          parts: [TextPart(text: '按引导改后的完整回答')],
          toolCalls: [],
        ),
      ]);

      await AgentLoop(host, maxTurns: 1).run();
      expect(host.streamCount, 2);
      expect(host.finishReason, AgentFinishReason.completed);
    });

    test('多工具批次中首个工具完成后收到引导：跳过剩余工具并立刻进入下一轮', () async {
      var hasSteer = false;
      final skipped = <String>[];
      final host = _FakeLoopHost([
        const StreamedTurn(
          messageId: 'a1',
          parts: [],
          toolCalls: [
            ToolCall(callId: 'c1', toolName: 't1', arguments: {}),
            ToolCall(callId: 'c2', toolName: 't2', arguments: {}),
            ToolCall(callId: 'c3', toolName: 't3', arguments: {}),
          ],
        ),
        const StreamedTurn(
          messageId: 'a2',
          parts: [TextPart(text: '已按引导调整')],
          toolCalls: [],
        ),
      ]);
      host.onAfterTool = (id) {
        if (id == 'c1') hasSteer = true;
      };

      await AgentLoop(
        host,
        maxTurns: 2,
        hasPendingSteering: () {
          // 下一轮 streamTurn 消费前返回 true，模拟进入第二轮后已消费。
          if (host.streamCount >= 2) return false;
          return hasSteer;
        },
        skipTool: (call, _) async => skipped.add(call.callId),
      ).run();

      expect(host.executedCalls, ['c1']);
      expect(skipped, ['c2', 'c3']);
      expect(host.streamCount, 2);
      expect(host.finishReason, AgentFinishReason.completed);
    });

    test('外部取消优先于引导，不继续下一轮', () async {
      final host = _FakeLoopHost([
        const StreamedTurn(
          messageId: 'a1',
          parts: [TextPart(text: '输出')],
          toolCalls: [],
          cancelled: true,
          steered: true,
        ),
      ])..isCancelled = true;

      await AgentLoop(host, hasPendingSteering: () => true).run();
      expect(host.streamCount, 0);
      expect(host.finishReason, AgentFinishReason.cancelled);
    });
  });
}
