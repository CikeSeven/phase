import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/chat_projection.dart';
import 'package:phase/features/chat/chat_state.dart';
import 'package:phase/features/chat/conversation_status.dart';

void main() {
  final baseTime = DateTime(2026, 12, 9, 12, 0);
  const workspace = WorkspaceSnapshot(
    id: 'ws-1',
    name: 'Test Workspace',
    rootPath: '/tmp/ws',
    environmentRoot: '/tmp/rootfs',
    environmentRevision: 'fixture',
  );

  CommandTask makeTask({
    required String id,
    required String? toolCallId,
    String conversationId = 'c-1',
    CommandTaskStatus status = CommandTaskStatus.running,
    bool notifyOnCompletion = true,
    TaskCompletionDelivery completionDelivery = TaskCompletionDelivery.none,
  }) => CommandTask(
    id: id,
    conversationId: conversationId,
    workspace: workspace,
    title: 'job-$id',
    command: 'sleep 10',
    cwd: '/tmp/ws',
    createdAt: baseTime,
    toolCallId: toolCallId,
    status: status,
    notifyOnCompletion: notifyOnCompletion,
    completionDelivery: completionDelivery,
  );

  ConversationThread makeThread(List<ChatMessage> branch) => ConversationThread(
    conversation: Conversation(
      id: 'c-1',
      title: 'Test',
      createdAt: baseTime,
      updatedAt: baseTime,
      currentMessageId: branch.isEmpty ? null : branch.last.id,
    ),
    messages: branch,
    branch: branch,
  );

  bool uiParityCheck(
    List<ChatMessage> branch,
    List<CommandTask> tasks, {
    bool completionsPaused = false,
    bool hasCompletionError = false,
  }) {
    final visible = visibleMessages(makeThread(branch), const ChatState());
    final tail = visible.isEmpty ? null : visible.last;
    final fromMerged =
        tail != null &&
        hasAwaitingBackgroundTasks(
          message: tail,
          tasks: tasks,
          completionsPaused: completionsPaused,
          hasCompletionError: hasCompletionError,
        );
    final fromBranch = hasAwaitingBackgroundTasksForBranch(
      conversationId: 'c-1',
      branch: branch,
      tasks: tasks,
      completionsPaused: completionsPaused,
      hasCompletionError: hasCompletionError,
    );
    expect(fromBranch, fromMerged);
    return fromBranch;
  }

  group('conversation_status 与消息投影同源一致性', () {
    test('单次运行多步工具轮与后台任务合并归组，识别末尾回答归属的活跃/pending 后台任务', () {
      final branch = [
        ChatMessage(
          id: 'u1',
          conversationId: 'c-1',
          role: ChatRole.user,
          parts: const [TextPart(text: '启动构建')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a1',
          parentId: 'u1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [ToolCallPart(toolCallId: 'tc-1')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 't1',
          parentId: 'a1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.tool,
          parts: [
            const ToolResultPart(toolCallId: 'tc-1'),
            TextPart(
              text: jsonEncode({'taskId': 'task-1', 'background': true}),
            ),
          ],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a2',
          parentId: 't1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '已在后台启动，完成后继续。')],
          createdAt: baseTime,
        ),
      ];

      expect(
        uiParityCheck(branch, [makeTask(id: 'task-1', toolCallId: 'tc-1')]),
        isTrue,
      );
      expect(
        uiParityCheck(branch, [
          makeTask(
            id: 'task-1',
            toolCallId: 'tc-1',
            status: CommandTaskStatus.succeeded,
            completionDelivery: TaskCompletionDelivery.pending,
          ),
        ]),
        isTrue,
      );
      expect(
        uiParityCheck(branch, [
          makeTask(id: 'task-1', toolCallId: 'tc-1', notifyOnCompletion: false),
        ]),
        isFalse,
      );
      expect(
        uiParityCheck(branch, [
          makeTask(
            id: 'task-1',
            toolCallId: 'tc-1',
            status: CommandTaskStatus.succeeded,
            completionDelivery: TaskCompletionDelivery.delivered,
          ),
        ]),
        isFalse,
      );
      expect(
        uiParityCheck(branch, [
          makeTask(id: 'task-1', toolCallId: 'tc-1'),
        ], completionsPaused: true),
        isFalse,
      );
      expect(
        uiParityCheck(branch, [
          makeTask(id: 'task-1', toolCallId: 'tc-1'),
        ], hasCompletionError: true),
        isFalse,
      );
    });

    test('后台续答并入同一回答区时保留前后两段任务归属；新用户消息会截断归属', () {
      final continuationBranch = [
        ChatMessage(
          id: 'u1',
          conversationId: 'c-1',
          role: ChatRole.user,
          parts: const [TextPart(text: '先编译再测试')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a1',
          parentId: 'u1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [ToolCallPart(toolCallId: 'tc-1')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'tool1',
          parentId: 'a1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.tool,
          parts: [
            const ToolResultPart(toolCallId: 'tc-1'),
            TextPart(
              text: jsonEncode({'taskId': 'task-1', 'background': true}),
            ),
          ],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a2',
          parentId: 'tool1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '编译已放到后台。')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'sys1',
          parentId: 'a2',
          runId: 'r2',
          conversationId: 'c-1',
          role: ChatRole.system,
          parts: [
            RuntimeContextPart(
              section: 'task_completion',
              text:
                  '<phase_runtime_context section="task_completion">\n'
                  '${jsonEncode({
                    'tasks': [
                      {'taskId': 'task-1'},
                    ],
                  })}\n'
                  '</phase_runtime_context>',
            ),
          ],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a3',
          parentId: 'sys1',
          runId: 'r2',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [ToolCallPart(toolCallId: 'tc-2')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'tool2',
          parentId: 'a3',
          runId: 'r2',
          conversationId: 'c-1',
          role: ChatRole.tool,
          parts: [
            const ToolResultPart(toolCallId: 'tc-2'),
            TextPart(
              text: jsonEncode({'taskId': 'task-2', 'background': true}),
            ),
          ],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a4',
          parentId: 'tool2',
          runId: 'r2',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '测试已放到后台。')],
          createdAt: baseTime,
        ),
      ];

      expect(
        resolveAwaitingTailToolCallIds(continuationBranch),
        equals({'tc-1', 'tc-2'}),
      );
      expect(
        uiParityCheck(continuationBranch, [
          makeTask(
            id: 'task-1',
            toolCallId: 'tc-1',
            status: CommandTaskStatus.succeeded,
            completionDelivery: TaskCompletionDelivery.delivered,
          ),
          makeTask(id: 'task-2', toolCallId: 'tc-2'),
        ]),
        isTrue,
      );

      // 新用户输入截断回答区：旧任务 task-2 不再归属新回复。
      final interruptedBranch = [
        ...continuationBranch,
        ChatMessage(
          id: 'u2',
          parentId: 'a4',
          conversationId: 'c-1',
          role: ChatRole.user,
          parts: const [TextPart(text: '插一条独立提问')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a5',
          parentId: 'u2',
          runId: 'r3',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '这是独立回答。')],
          createdAt: baseTime,
        ),
      ];

      expect(resolveAwaitingTailToolCallIds(interruptedBranch), isEmpty);
      expect(
        uiParityCheck(interruptedBranch, [
          makeTask(id: 'task-2', toolCallId: 'tc-2'),
        ]),
        isFalse,
      );
    });

    test('隐藏重试失败记录不影响归组，末尾失败或取消回答不再等待后台任务', () {
      final recoveredRetryBranch = [
        ChatMessage(
          id: 'u1',
          conversationId: 'c-1',
          role: ChatRole.user,
          parts: const [TextPart(text: '跑任务')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a1',
          parentId: 'u1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [ToolCallPart(toolCallId: 'tc-1')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a_fail',
          parentId: 'a1',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          status: MessageStatus.failed,
          parts: const [],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 's_fail',
          parentId: 'a_fail',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: const [TextPart(text: '临时网络失败')],
          createdAt: baseTime,
        ),
        ChatMessage(
          id: 'a2',
          parentId: 's_fail',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '重试成功，等待后台。')],
          createdAt: baseTime,
        ),
      ];
      expect(
        uiParityCheck(recoveredRetryBranch, [
          makeTask(id: 'task-1', toolCallId: 'tc-1'),
        ]),
        isTrue,
      );

      final cancelledTailBranch = [
        ...recoveredRetryBranch.take(4),
        ChatMessage(
          id: 'a2',
          parentId: 's_fail',
          runId: 'r1',
          conversationId: 'c-1',
          role: ChatRole.assistant,
          status: MessageStatus.cancelled,
          parts: const [TextPart(text: '已手动停止')],
          createdAt: baseTime,
        ),
      ];
      expect(
        uiParityCheck(cancelledTailBranch, [
          makeTask(id: 'task-1', toolCallId: 'tc-1'),
        ]),
        isFalse,
      );
    });
  });

  group('ChatState 统一会话状态机', () {
    test('conversationPhase、isConversationActive 与未读完成态保持一致', () {
      const base = ChatState(
        activeConversationId: 'c-active',
        completedConversationIds: {'c-bg'},
        awaitingBackgroundTaskConversationIds: {'c-bg'},
      );

      expect(
        base.conversationPhase('c-bg'),
        ConversationActivityPhase.awaitingBackgroundTasks,
      );
      expect(base.isConversationRunning('c-bg'), isFalse);
      expect(base.isConversationAwaitingBackgroundTasks('c-bg'), isTrue);
      expect(base.isConversationActive('c-bg'), isTrue);
      // 仍在等待后台任务时，不得被判为未读已完成。
      expect(base.isConversationCompleted('c-bg'), isFalse);

      final status = base.statusForConversation('c-bg');
      expect(status.phase, ConversationActivityPhase.awaitingBackgroundTasks);
      expect(status.usesQueueComposer, isTrue);
      expect(status.isCompletedUnread, isFalse);

      // 后台任务续答结束后转为 idle，此时才体现已完成未读态。
      final settled = base.copyWith(
        awaitingBackgroundTaskConversationIds: const {},
      );
      expect(settled.conversationPhase('c-bg'), ConversationActivityPhase.idle);
      expect(settled.isConversationActive('c-bg'), isFalse);
      expect(settled.isConversationCompleted('c-bg'), isTrue);

      // 切换会话保留 awaitingBackgroundTaskConversationIds 与非空队列。
      final withQueue = base.updateConversation(
        'c-bg',
        (s) => s.copyWith(
          messageQueue: ConversationMessageQueueState(
            queuedMessages: [
              QueuedChatMessage(
                id: 'q1',
                conversationId: 'c-bg',
                text: '待发',
                createdAt: baseTime,
              ),
            ],
          ),
        ),
      );
      final switched = withQueue.selectConversation('c-other');
      expect(switched.awaitingBackgroundTaskConversationIds, contains('c-bg'));
      expect(
        switched.forConversation('c-bg').messageQueue.queuedMessages,
        hasLength(1),
      );
    });
  });
}
