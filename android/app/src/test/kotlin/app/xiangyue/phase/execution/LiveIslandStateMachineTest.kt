package app.xiangyue.phase.execution

import app.xiangyue.phase.bridge.LiveIslandConfirmation
import app.xiangyue.phase.bridge.LiveIslandPhase
import app.xiangyue.phase.bridge.LiveIslandRunSnapshot
import app.xiangyue.phase.bridge.LiveIslandSegmentKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveIslandStateMachineTest {
    private fun thinkingRun(
        runId: String,
        convId: String,
        title: String,
        heading: String = "拆分登录页的状态归属",
        startedAtMs: Long = 1_000L,
    ) = LiveIslandRunSnapshot(
        runId = runId,
        conversationId = convId,
        title = title,
        phase = LiveIslandPhase.THINKING,
        stepCount = 0L,
        primaryText = heading,
        secondaryText = null,
        segments = listOf(LiveIslandSegmentKind.THINK),
        startedAtMs = startedAtMs,
        durationMs = null,
        confirmation = null,
    )

    private fun toolRun(
        runId: String,
        convId: String,
        title: String,
        step: Long,
        text: String,
        device: Boolean = false,
        startedAtMs: Long = 1_000L,
    ) = LiveIslandRunSnapshot(
        runId = runId,
        conversationId = convId,
        title = title,
        phase = if (device) LiveIslandPhase.OPERATING_DEVICE else LiveIslandPhase.EXECUTING_TOOL,
        stepCount = step,
        primaryText = text,
        secondaryText = "读 4 个文件 · 改 2 个文件",
        segments = listOf(
            LiveIslandSegmentKind.THINK,
            LiveIslandSegmentKind.READ,
            LiveIslandSegmentKind.ACT,
            LiveIslandSegmentKind.EDIT,
        ),
        startedAtMs = startedAtMs,
        durationMs = null,
        confirmation = null,
    )

    private fun confirmRun(
        runId: String,
        convId: String,
        title: String,
        toolCallId: String,
        toolLabel: String,
        summary: String,
        expiresAtMs: Long = 0L,
    ) = LiveIslandRunSnapshot(
        runId = runId,
        conversationId = convId,
        title = title,
        phase = LiveIslandPhase.AWAITING_CONFIRMATION,
        stepCount = 4L,
        primaryText = summary,
        secondaryText = null,
        segments = listOf(LiveIslandSegmentKind.THINK, LiveIslandSegmentKind.ACT),
        startedAtMs = 1_000L,
        durationMs = null,
        confirmation = LiveIslandConfirmation(
            runId = runId,
            toolCallId = toolCallId,
            toolLabel = toolLabel,
            summary = summary,
            expiresAtMs = expiresAtMs,
        ),
    )

    @Test
    fun idleBackgroundLeaveNeverPromotesAndActiveRunPrimesImmediately() {
        val sm = LiveIslandStateMachine()

        // 非生成状态离开应用：绝不上岛。
        val idleBg = sm.setForeground(false, nowMs = 10_000L)
        assertNull(idleBg.render)
        assertNull(idleBg.nextTimerDelayMs)

        // 回到前台并开始生成：立即产出静默模型以支持上滑 Home 原生入岛动画，且不响铃不弹窗。
        sm.setForeground(true, nowMs = 11_000L)
        val fgRun = sm.upsertRun(thinkingRun("r1", "c1", "重构登录模块"), nowMs = 12_000L)
        val fgModel = fgRun.render
        assertNotNull(fgModel)
        assertEquals("思考中", fgModel!!.chipText)
        assertEquals("思考中", fgModel.subText)
        assertEquals("重构登录模块", fgModel.contentTitle)
        assertEquals("拆分登录页的状态归属", fgModel.contentText)
        assertEquals("相月 · 运行中", fgModel.publicText)
        assertEquals(listOf("停止", "打开"), fgModel.actions.map { it.label })
        assertFalse(fgModel.shouldAlertOnce)

        // 离开相月立刻保持上岛（无 5 秒等待延迟）。
        val left = sm.setForeground(false, nowMs = 20_000L)
        assertNotNull(left.render)
        assertNull(left.nextTimerDelayMs)
        assertEquals("思考中", left.render!!.chipText)

        // 回到前台且在前景完成：不进入 4 秒完成态停留，也不发后台完成提醒。
        sm.setForeground(true, nowMs = 21_000L)
        val fgDone = sm.upsertRun(
            LiveIslandRunSnapshot(
                runId = "r1",
                conversationId = "c1",
                title = "重构登录模块",
                phase = LiveIslandPhase.COMPLETED,
                stepCount = 1L,
                primaryText = "已完成",
                secondaryText = null,
                segments = listOf(LiveIslandSegmentKind.THINK),
                startedAtMs = 12_000L,
                durationMs = 9_000L,
                confirmation = null,
            ),
            nowMs = 22_000L,
        )
        assertNull(fgDone.render)
        assertFalse(sm.hasActiveSpotlight())
        assertTrue(fgDone.handoffCompleted.isEmpty())
    }

    @Test
    fun confirmationSilentInForegroundAndAlertsOnceInBackground() {
        val sm = LiveIslandStateMachine()
        sm.setForeground(true, nowMs = 10_000L)
        sm.upsertRun(thinkingRun("r1", "c1", "重构登录模块"), nowMs = 10_500L)

        // 前台出现确认：不弹窗响铃，也不消耗首次提醒机会。
        val inFg = sm.upsertRun(
            confirmRun("r1", "c1", "重构登录模块", "tc-1", "执行命令", "$ rm -rf build"),
            nowMs = 10_800L,
        )
        assertFalse(inFg.render!!.shouldAlertOnce)

        // 离开应用后立刻单次提醒展开，且「允许一次」要求解锁鉴权。
        val first = sm.setForeground(false, nowMs = 11_000L)
        val model = first.render!!
        assertEquals("待确认", model.chipText)
        assertEquals("等你确认", model.subText)
        assertEquals("执行命令 · 重构登录模块", model.contentTitle)
        assertEquals("$ rm -rf build", model.contentText)
        assertEquals("相月 · 等你确认", model.publicText)
        assertEquals(LiveIslandMarker.CONFIRM_POINT, model.marker)
        assertTrue(model.shouldAlertOnce)
        assertEquals(listOf("拒绝", "允许一次", "详情"), model.actions.map { it.label })
        assertFalse(model.actions[0].authRequired)
        assertTrue(model.actions[1].authRequired)
        assertFalse(model.actions[2].authRequired)

        // 同一确认项再次刷新不再二次响铃/振动。
        val second = sm.upsertRun(
            confirmRun("r1", "c1", "重构登录模块", "tc-1", "执行命令", "$ rm -rf build"),
            nowMs = 12_000L,
        )
        assertFalse(second.render!!.shouldAlertOnce)
    }

    @Test
    fun multiSessionPriorityNextCycleQueuedConfirmationsAndHandoff() {
        val sm = LiveIslandStateMachine()
        sm.upsertRun(thinkingRun("r-think", "c-blog", "博客改版"), nowMs = 1_000L)
        sm.upsertRun(
            toolRun("r-tool", "c-auth", "重构登录模块", step = 4L, text = "运行测试 · flutter test"),
            nowMs = 1_100L,
        )
        val s1 = sm.setForeground(false, nowMs = 2_000L).render!!
        assertEquals("2项运行", s1.chipText)
        assertEquals("第 4 步 · 另 1 项", s1.subText)
        assertEquals("重构登录模块", s1.contentTitle)
        assertTrue(s1.contentText.contains("另 1 项：博客改版 · 思考中"))
        assertEquals(listOf("停止", "下一项", "打开"), s1.actions.map { it.label })
        assertEquals("相月 · 2 项运行", s1.publicText)

        // 点击「下一项」切到博客改版。
        val cycled = sm.cycleNext(nowMs = 7_500L).render!!
        assertEquals("r-think", cycled.primaryRunId)
        assertEquals("博客改版", cycled.contentTitle)
        assertTrue(cycled.contentText.contains("另 1 项：重构登录模块 · 第 4 步"))

        // S2 + S3：两项依次进入待确认，按 FIFO 排队展示 1 / 2 与剩余秒数。
        sm.upsertRun(
            confirmRun("r-tool", "c-auth", "重构登录模块", "tc-a", "执行命令", "清理旧构建并重新打包"),
            nowMs = 8_000L,
        )
        val s3 = sm.upsertRun(
            confirmRun(
                "r-think",
                "c-blog",
                "数据清洗",
                "tc-b",
                "写入文件",
                "写入 report.csv",
                expiresAtMs = 50_000L,
            ),
            nowMs = 8_000L,
        ).render!!
        assertEquals("2项待确认", s3.chipText)
        assertEquals("1 / 2", s3.subText)
        assertEquals("r-tool", s3.primaryRunId)
        assertEquals("相月 · 待确认", s3.publicText)
        assertTrue(s3.contentText.contains("排第 2：数据清洗 · 写入 report.csv · 剩余 42 秒"))
        assertEquals(listOf("拒绝", "允许一次", "详情"), s3.actions.map { it.label })

        // 两个确认处理完后回到运行态。
        sm.upsertRun(
            toolRun("r-tool", "c-auth", "重构登录模块", step = 5L, text = "运行测试"),
            nowMs = 9_000L,
        )
        sm.upsertRun(
            toolRun("r-think", "c-blog", "博客改版", step = 3L, text = "读取配置"),
            nowMs = 9_100L,
        )

        // S4：其中一个做完占主位 4 秒，4 秒后交还给另一个会话并移交普通完成提醒。
        val completedDecision = sm.upsertRun(
            LiveIslandRunSnapshot(
                runId = "r-tool",
                conversationId = "c-auth",
                title = "重构登录模块",
                phase = LiveIslandPhase.COMPLETED,
                stepCount = 5L,
                primaryText = "已拆成三个组件，6 个测试全部通过",
                secondaryText = "改 3 个文件 · 2 条命令",
                segments = listOf(LiveIslandSegmentKind.THINK, LiveIslandSegmentKind.EDIT),
                startedAtMs = 1_000L,
                durationMs = 134_000L,
                confirmation = null,
            ),
            nowMs = 10_000L,
        )
        val s4 = completedDecision.render!!
        assertEquals("完成", s4.chipText)
        assertEquals("用时 2 分 14 秒 · 另 1 项", s4.subText)
        assertEquals(LiveIslandMarker.DONE_CHECK, s4.marker)
        assertEquals(listOf("查看"), s4.actions.map { it.label })
        assertTrue(s4.contentText.contains("另 1 项：博客改版 · 第 3 步"))
        assertEquals(4_000L, completedDecision.nextTimerDelayMs)
        assertTrue(completedDecision.handoffCompleted.isEmpty())

        // 4 秒到期：交还给博客改版（单会话去掉计数），且已在岛上展示过完成态不再重复弹出常规完成通知。
        val afterHold = sm.onTimerTick(nowMs = 14_000L)
        assertTrue(afterHold.handoffCompleted.isEmpty())
        val remaining = afterHold.render!!
        assertEquals("第3步", remaining.chipText)
        assertEquals("博客改版", remaining.contentTitle)
        assertEquals("第 3 步", remaining.subText)

        // S5：剩余会话中断，立刻撤岛不再常驻。
        val failed = sm.upsertRun(
            LiveIslandRunSnapshot(
                runId = "r-think",
                conversationId = "c-blog",
                title = "博客改版",
                phase = LiveIslandPhase.FAILED,
                stepCount = 3L,
                primaryText = "网络中断",
                secondaryText = null,
                segments = emptyList(),
                startedAtMs = 1_000L,
                durationMs = null,
                confirmation = null,
            ),
            nowMs = 15_000L,
        )
        assertNull(failed.render)
    }

    @Test
    fun deviceOperationDismissSuppressionAndCompletedSpotlightReturnToForeground() {
        val sm = LiveIslandStateMachine()
        sm.upsertRun(
            toolRun("r-dev", "c-photo", "整理旅行照片", step = 6L, text = "点按「新建相册」", device = true),
            nowMs = 1_000L,
        )
        val dev = sm.setForeground(false, nowMs = 2_000L).render!!
        assertEquals("操作中", dev.chipText)
        assertEquals("相月 · 正在操作手机", dev.publicText)
        assertEquals(listOf("接管", "停止"), dev.actions.map { it.label })

        // 用户划掉后本回合不再重发升格；该回合后台完成时改走常规完成提醒兜底。
        val dismissed = sm.onUserDismissed(nowMs = 8_000L)
        assertNull(dismissed.render)
        val laterUpdate = sm.upsertRun(
            toolRun("r-dev", "c-photo", "整理旅行照片", step = 7L, text = "输入相册名", device = true),
            nowMs = 9_000L,
        )
        assertNull(laterUpdate.render)
        val dismissedDone = sm.upsertRun(
            LiveIslandRunSnapshot(
                runId = "r-dev",
                conversationId = "c-photo",
                title = "整理旅行照片",
                phase = LiveIslandPhase.COMPLETED,
                stepCount = 7L,
                primaryText = "已整理完毕",
                secondaryText = null,
                segments = listOf(LiveIslandSegmentKind.ACT),
                startedAtMs = 1_000L,
                durationMs = 8_500L,
                confirmation = null,
            ),
            nowMs = 9_500L,
        )
        assertNull(dismissedDone.render)
        assertEquals(1, dismissedDone.handoffCompleted.size)
        assertEquals("c-photo", dismissedDone.handoffCompleted.first().conversationId)

        // 单会话后台完成：常驻留在岛上（无自动消失定时器，也不弹出重复完成通知），直到回到前台或查看才撤岛。
        sm.setForeground(true, nowMs = 10_000L)
        sm.removeRun("r-dev", nowMs = 10_000L, stoppedByUser = true)
        sm.upsertRun(thinkingRun("r-new", "c-new", "新会话"), nowMs = 11_000L)
        sm.setForeground(false, nowMs = 12_000L)
        val singleDone = sm.upsertRun(
            LiveIslandRunSnapshot(
                runId = "r-new",
                conversationId = "c-new",
                title = "新会话",
                phase = LiveIslandPhase.COMPLETED,
                stepCount = 2L,
                primaryText = "已整理完成",
                secondaryText = null,
                segments = listOf(LiveIslandSegmentKind.THINK),
                startedAtMs = 11_000L,
                durationMs = 7_000L,
                confirmation = null,
            ),
            nowMs = 18_000L,
        )
        assertNotNull(singleDone.render)
        assertEquals("完成", singleDone.render!!.chipText)
        assertNull(singleDone.nextTimerDelayMs)
        assertTrue(singleDone.handoffCompleted.isEmpty())
        assertTrue(sm.hasActiveSpotlight())
        val backHome = sm.setForeground(true, nowMs = 19_000L)
        assertNull(backHome.render)
        assertFalse(sm.hasActiveSpotlight())
        assertTrue(backHome.handoffCompleted.isEmpty())
    }

    @Test
    fun rendererUsesDesignSpecLightAndDarkNeedleColors() {
        assertEquals(0xFFD9A2A9.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.THINK, isNight = false))
        assertEquals(0xFFC98F97.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.READ, isNight = false))
        assertEquals(0xFF8C8476.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.ACT, isNight = false))
        assertEquals(0xFF1F2328.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.EDIT, isNight = false))
        assertEquals(0xFF9C4F1E.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.FAIL, isNight = false))

        assertEquals(0xFF7A4D53.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.THINK, isNight = true))
        assertEquals(0xFF9A6A70.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.READ, isNight = true))
        assertEquals(0xFF8C8372.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.ACT, isNight = true))
        assertEquals(0xFFEFE8DA.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.EDIT, isNight = true))
        assertEquals(0xFFF0A877.toInt(), LiveIslandNotificationRenderer.segmentColor(LiveIslandSegmentKind.FAIL, isNight = true))

        assertEquals(
            LiveIslandNotificationRenderer.ACCENT_LIGHT,
            LiveIslandNotificationRenderer.notificationAccentColor(LiveIslandPhase.THINKING),
        )
        assertEquals(
            LiveIslandNotificationRenderer.ACCENT_LIGHT,
            LiveIslandNotificationRenderer.notificationAccentColor(LiveIslandPhase.EXECUTING_TOOL),
        )
        assertEquals(
            LiveIslandNotificationRenderer.READY_LIGHT,
            LiveIslandNotificationRenderer.notificationAccentColor(LiveIslandPhase.COMPLETED),
        )
        assertEquals(
            LiveIslandNotificationRenderer.FAIL_LIGHT,
            LiveIslandNotificationRenderer.notificationAccentColor(LiveIslandPhase.FAILED),
        )
        assertEquals(
            app.xiangyue.phase.R.drawable.ic_notification_knot,
            LiveIslandNotificationRenderer.smallIconRes(LiveIslandPhase.THINKING),
        )
        assertEquals(
            app.xiangyue.phase.R.drawable.ic_notification_knot_done,
            LiveIslandNotificationRenderer.smallIconRes(LiveIslandPhase.COMPLETED),
        )
    }
}
