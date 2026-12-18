package app.xiangyue.phase.execution

import app.xiangyue.phase.bridge.MessageNotificationKind
import app.xiangyue.phase.bridge.MessageNotificationPayload
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MessageNotificationCenterTest {
    @Test
    fun ongoingNotificationUsesFixedTitleAndReplacesBodyWithLatestPreview() {
        assertEquals("相月", ExecutionService.ONGOING_TITLE)

        val singleInitial = ExecutionService.formatOngoingBody(
            runs = listOf(ExecutionService.RunEntry(deviceTask = false, isChat = true)),
            processes = emptyList(),
        )
        assertEquals("消息生成中", singleInitial)

        val singlePreview = ExecutionService.formatOngoingBody(
            runs = listOf(
                ExecutionService.RunEntry(
                    deviceTask = false,
                    isChat = true,
                    previewText = "好的，下面给出重构后的通知方案。",
                    updatedAtMs = 100L,
                ),
            ),
            processes = emptyList(),
        )
        assertEquals("好的，下面给出重构后的通知方案。", singlePreview)

        val multiInitial = ExecutionService.formatOngoingBody(
            runs = listOf(
                ExecutionService.RunEntry(deviceTask = false, isChat = true),
                ExecutionService.RunEntry(deviceTask = false, isChat = true),
            ),
            processes = emptyList(),
        )
        assertEquals("2 条消息生成中", multiInitial)

        val multiLatest = ExecutionService.formatOngoingBody(
            runs = listOf(
                ExecutionService.RunEntry(
                    deviceTask = false,
                    isChat = true,
                    previewText = "第一条会话的回复",
                    updatedAtMs = 100L,
                ),
                ExecutionService.RunEntry(
                    deviceTask = false,
                    isChat = true,
                    previewText = "第二条会话的最新回复",
                    updatedAtMs = 200L,
                ),
            ),
            processes = emptyList(),
        )
        assertEquals("第二条会话的最新回复", multiLatest)

        val processOnly = ExecutionService.formatOngoingBody(
            runs = emptyList(),
            processes = listOf("交互终端"),
        )
        assertEquals("交互终端", processOnly)
    }

    @Test
    fun alertDispatcherSuppressesForegroundAndIsolatesConversations() {
        val posted = mutableListOf<PostedMessageAlert>()
        val cancelled = mutableListOf<String>()
        val dispatcher = MessageAlertDispatcher(posted::add, cancelled::add)

        // 前台运行完成或失败均不弹窗。
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-fg",
                conversationId = "conv-1",
                title = "通知设计",
                body = "正文内容",
                kind = MessageNotificationKind.COMPLETED,
            ),
            isForeground = true,
        )
        assertTrue(posted.isEmpty())

        // 后台多会话完成各自独立发送，互不覆盖，空正文兜底为「已生成新内容」。
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-1",
                conversationId = "conv-1",
                title = "会话一",
                body = "第一行\n第二行",
                kind = MessageNotificationKind.COMPLETED,
            ),
            isForeground = false,
        )
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-2",
                conversationId = "conv-2",
                title = "   ",
                body = "",
                kind = MessageNotificationKind.COMPLETED,
            ),
            isForeground = false,
        )

        assertEquals(2, posted.size)
        assertEquals("conv:conv-1", posted[0].tag)
        assertEquals("会话一", posted[0].title)
        assertEquals("回复完成", posted[0].subText)
        assertEquals("第一行\n第二行", posted[0].body)
        assertFalse(posted[0].silent)

        assertEquals("conv:conv-2", posted[1].tag)
        assertEquals("新对话", posted[1].title)
        assertEquals("已生成新内容", posted[1].body)
        assertFalse(posted[1].silent)

        dispatcher.clearConversation("conv-1")
        assertEquals(listOf("conv:conv-1"), cancelled)
    }

    @Test
    fun retryFailuresAlertOnceAndFinalFailureUpdatesSilently() {
        val posted = mutableListOf<PostedMessageAlert>()
        val cancelled = mutableListOf<String>()
        val dispatcher = MessageAlertDispatcher(posted::add, cancelled::add)

        // 多次重试仅第一次在后台弹出提醒。
        repeat(3) {
            dispatcher.dispatch(
                MessageNotificationPayload(
                    runId = "run-retry",
                    conversationId = "conv-r",
                    title = "排障会话",
                    body = "网络超时\n正在自动重试",
                    kind = MessageNotificationKind.RETRYING,
                ),
                isForeground = false,
            )
        }
        assertEquals(1, posted.size)
        assertEquals("回复失败", posted[0].subText)
        assertFalse(posted[0].silent)

        // 全部重试耗尽彻底失败时，静默更新同一条通知，不再二次响铃弹窗。
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-retry",
                conversationId = "conv-r",
                title = "排障会话",
                body = "网络连接失败",
                kind = MessageNotificationKind.FAILED,
            ),
            isForeground = false,
        )
        assertEquals(2, posted.size)
        assertTrue(posted[1].silent)
        assertEquals("网络连接失败", posted[1].body)

        // 已落终态失败通知后，clearRun 不应误删该失败通知。
        dispatcher.clearRun("run-retry", stoppedByUser = true)
        assertTrue(cancelled.isEmpty())
    }

    @Test
    fun retryRecoveredByCompletionAlertsAndManualStopCancelsStaleRetry() {
        val posted = mutableListOf<PostedMessageAlert>()
        val cancelled = mutableListOf<String>()
        val dispatcher = MessageAlertDispatcher(posted::add, cancelled::add)

        // 场景 A：首次重试失败后最终成功，弹出回复完成通知替换旧通知。
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-recover",
                conversationId = "conv-a",
                title = "恢复会话",
                body = "服务繁忙\n正在自动重试",
                kind = MessageNotificationKind.RETRYING,
            ),
            isForeground = false,
        )
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-recover",
                conversationId = "conv-a",
                title = "恢复会话",
                body = "最终已成功生成回答",
                kind = MessageNotificationKind.COMPLETED,
            ),
            isForeground = false,
        )
        assertEquals(2, posted.size)
        assertEquals("回复完成", posted[1].subText)
        assertFalse(posted[1].silent)

        // 场景 B：后台重试中被用户手动停止，清除残留的重试提醒。
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-stop",
                conversationId = "conv-b",
                title = "取消会话",
                body = "网络断开\n正在自动重试",
                kind = MessageNotificationKind.RETRYING,
            ),
            isForeground = false,
        )
        dispatcher.clearRun("run-stop", stoppedByUser = true)
        assertEquals(listOf("conv:conv-b"), cancelled)

        // 场景 C：无重试直接失败时正常弹出一次提醒。
        dispatcher.dispatch(
            MessageNotificationPayload(
                runId = "run-direct-fail",
                conversationId = "conv-c",
                title = "报错会话",
                body = "API 密钥无效",
                kind = MessageNotificationKind.FAILED,
            ),
            isForeground = false,
        )
        assertEquals("conv:conv-c", posted.last().tag)
        assertFalse(posted.last().silent)
    }
}
