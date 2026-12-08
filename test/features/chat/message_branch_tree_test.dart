import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/features/chat/chat_projection.dart';
import 'package:phase/features/chat/chat_state.dart';
import 'package:phase/features/chat/message_branch_tree.dart';

void main() {
  final baseTime = DateTime(2026, 12, 8, 10);

  ConversationThread makeThread(List<ChatMessage> messages, String currentId) {
    final byId = {for (final m in messages) m.id: m};
    final branch = <ChatMessage>[];
    String? cursor = currentId;
    final seen = <String>{};
    while (cursor != null && seen.add(cursor)) {
      final m = byId[cursor];
      if (m == null) break;
      branch.add(m);
      cursor = m.parentId;
    }
    return ConversationThread(
      conversation: Conversation(
        id: 'c1',
        title: '分支测试',
        createdAt: baseTime,
        updatedAt: baseTime,
        currentMessageId: currentId,
      ),
      messages: messages,
      branch: branch.reversed.toList(),
      currentMessageId: currentId,
    );
  }

  ChatMessage msg(
    String id, {
    String? parentId,
    String? runId,
    required ChatRole role,
    required List<MessagePart> parts,
    MessageStatus status = MessageStatus.completed,
    int seconds = 0,
  }) => ChatMessage(
    id: id,
    conversationId: 'c1',
    parentId: parentId,
    runId: runId,
    role: role,
    status: status,
    parts: parts,
    createdAt: baseTime.add(Duration(seconds: seconds)),
  );

  test('穿透不同隐形 system(runtimeContext) 夹层识别 AI 重生成同级分支，并忽略空残枝', () {
    final messages = [
      msg(
        'u1',
        role: ChatRole.user,
        parts: const [TextPart(text: '问')],
        seconds: 0,
      ),
      // 分支 1：带隐形 runtimeContext 节点 s1
      msg(
        's1',
        parentId: 'u1',
        role: ChatRole.system,
        parts: const [RuntimeContextPart(section: 'env', text: '<ctx1/>')],
        seconds: 1,
      ),
      msg(
        'a1',
        parentId: 's1',
        runId: 'r1',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '回答 1')],
        seconds: 2,
      ),
      // 空残枝：仅写了 s-orphan 后取消，没有可见后代，不应计入分支总数
      msg(
        's-orphan',
        parentId: 'u1',
        role: ChatRole.system,
        parts: const [RuntimeContextPart(section: 'env', text: '<orphan/>')],
        seconds: 3,
      ),
      // 分支 2：带另一条隐形 runtimeContext 节点 s2
      msg(
        's2',
        parentId: 'u1',
        role: ChatRole.system,
        parts: const [RuntimeContextPart(section: 'env', text: '<ctx2/>')],
        seconds: 4,
      ),
      msg(
        'a2',
        parentId: 's2',
        runId: 'r2',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '回答 2')],
        seconds: 5,
      ),
    ];

    final thread = makeThread(messages, 'a2');
    final visible = visibleMessages(thread, const ChatState());
    final projection = computeBranchProjection(
      thread: thread,
      visibleMessages: visible,
      isGeneratingThisConversation: false,
    );

    final aiInfo = projection.byVisibleId['a2']!;
    expect(aiInfo.anchorParentId, 'u1');
    expect(aiInfo.currentBranchRootId, 's2');
    expect(aiInfo.siblingRootIds, ['s1', 's2']);
    expect(aiInfo.currentIndex, 1);
    expect(aiInfo.totalCount, 2);
    expect(aiInfo.hasSiblings, isTrue);
    expect(aiInfo.previousRootId, 's1');
    expect(aiInfo.nextRootId, isNull);
    expect(aiInfo.canFork, isTrue);
    expect(aiInfo.branchTailMessageId, 'a2');
    expect(projection.rawToVisibleId['s2'], 'a2');
  });

  test('多轮工具调用合并后精确推导 branchTailMessageId、rawToVisibleId 与未闭合工具防护', () {
    final closedMessages = [
      msg(
        'u1',
        role: ChatRole.user,
        parts: const [TextPart(text: '查文件')],
        seconds: 0,
      ),
      msg(
        'a1-head',
        parentId: 'u1',
        runId: 'r1',
        role: ChatRole.assistant,
        parts: const [ToolCallPart(toolCallId: 'tc1')],
        seconds: 1,
      ),
      msg(
        't1',
        parentId: 'a1-head',
        runId: 'r1',
        role: ChatRole.tool,
        parts: const [ToolResultPart(toolCallId: 'tc1')],
        seconds: 2,
      ),
      msg(
        'a1-tail',
        parentId: 't1',
        runId: 'r1',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '已查完')],
        seconds: 3,
      ),
    ];

    final closedThread = makeThread(closedMessages, 'a1-tail');
    final visible = visibleMessages(closedThread, const ChatState());
    expect(visible.map((m) => m.id), ['u1', 'a1-head']);

    final proj = computeBranchProjection(
      thread: closedThread,
      visibleMessages: visible,
      isGeneratingThisConversation: false,
    );
    final info = proj.byVisibleId['a1-head']!;
    expect(info.branchTailMessageId, 'a1-tail');
    expect(info.canFork, isTrue);
    expect(proj.rawToVisibleId['a1-tail'], 'a1-head');
    expect(proj.rawToVisibleId['t1'], 'a1-head');

    // 生成中时禁用 Fork。
    final busyProj = computeBranchProjection(
      thread: closedThread,
      visibleMessages: visible,
      isGeneratingThisConversation: true,
    );
    expect(busyProj.byVisibleId['a1-head']!.canFork, isFalse);

    // 未闭合工具调用时禁用 Fork。
    final unclosedThread = makeThread(closedMessages.sublist(0, 2), 'a1-head');
    final unclosedVisible = visibleMessages(unclosedThread, const ChatState());
    final unclosedProj = computeBranchProjection(
      thread: unclosedThread,
      visibleMessages: unclosedVisible,
      isGeneratingThisConversation: false,
    );
    expect(unclosedProj.byVisibleId['a1-head']!.canFork, isFalse);
  });

  test('用户编辑重发分支识别与首选叶子记忆/跨分支搜索叶子解析', () {
    final messages = [
      // 分支 1：u1a -> a1a -> u2a -> a2a
      msg(
        'u1a',
        role: ChatRole.user,
        parts: const [TextPart(text: '旧问法')],
        seconds: 0,
      ),
      msg(
        'a1a',
        parentId: 'u1a',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '旧答')],
        seconds: 1,
      ),
      msg(
        'u2a',
        parentId: 'a1a',
        role: ChatRole.user,
        parts: const [TextPart(text: '深层追问 1')],
        seconds: 2,
      ),
      msg(
        'a2a',
        parentId: 'u2a',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '深层回答 1')],
        seconds: 3,
      ),
      // 分支 1 下的另一条更晚子枝：a1a -> u2b -> a2b
      msg(
        'u2b',
        parentId: 'a1a',
        role: ChatRole.user,
        parts: const [TextPart(text: '深层追问 2')],
        seconds: 10,
      ),
      msg(
        'a2b',
        parentId: 'u2b',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '深层回答 2')],
        seconds: 11,
      ),
      // 分支 2：u1b -> a1b
      msg(
        'u1b',
        role: ChatRole.user,
        parts: const [TextPart(text: '新问法')],
        seconds: 20,
      ),
      msg(
        'a1b',
        parentId: 'u1b',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '新答')],
        seconds: 21,
      ),
    ];

    final thread = makeThread(messages, 'a1b');
    final visible = visibleMessages(thread, const ChatState());
    final proj = computeBranchProjection(
      thread: thread,
      visibleMessages: visible,
      isGeneratingThisConversation: false,
    );

    final u1bInfo = proj.byVisibleId['u1b']!;
    expect(u1bInfo.siblingRootIds, ['u1a', 'u1b']);
    expect(u1bInfo.currentIndex, 1);
    expect(u1bInfo.previousRootId, 'u1a');
    expect(u1bInfo.canFork, isFalse);

    // 切回 u1a 时：若记忆了 a2a 则恢复 a2a；未记忆则走向最新活动叶子 a2b。
    expect(
      resolvePreferredLeaf(
        allMessages: messages,
        branchRootId: 'u1a',
        preferredLeafId: 'a2a',
      ),
      'a2a',
    );
    expect(
      resolvePreferredLeaf(
        allMessages: messages,
        branchRootId: 'u1a',
        preferredLeafId: 'a1b', // 不在 u1a 子树内，回退到最新叶子
      ),
      'a2b',
    );
    expect(
      resolveLeafForMessage(allMessages: messages, targetMessageId: 'u2a'),
      'a2a',
    );
  });
}
