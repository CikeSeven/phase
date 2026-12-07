package app.xiangyue.phase.accessibility

import app.xiangyue.phase.bridge.*
import org.junit.Assert.*
import org.junit.Test

class OverlayEngineAndModelTest {

    @Test fun springPhysicsMatchesFourPresetsAndCriticalNeverOvershoots() {
        val springs = listOf(
            OverlaySpring.STANDARD_EXPAND,
            OverlaySpring.STANDARD_AVOID,
            OverlaySpring.BOUNCE,
            OverlaySpring.SNAP,
            OverlaySpring.CRITICAL,
        )
        for (spring in springs) {
            assertEquals(0f, spring.evaluate(0f), 1e-4f)
            assertEquals(1f, spring.evaluate(1f), 1e-4f)
        }
        val bouncePeak = (1..99).maxOf { OverlaySpring.BOUNCE.evaluate(it / 100f) }
        val standardPeak = (1..99).maxOf { OverlaySpring.STANDARD_EXPAND.evaluate(it / 100f) }
        val criticalPeak = (1..99).maxOf { OverlaySpring.CRITICAL.evaluate(it / 100f) }
        assertTrue("回弹弹簧应有明显超调: $bouncePeak", bouncePeak > 1.08f)
        assertTrue("标准弹簧应有轻度超调: $standardPeak", standardPeak > 1.02f && standardPeak < bouncePeak)
        assertTrue("临界阻尼弹簧不应超调: $criticalPeak", criticalPeak <= 1.001f)
    }

    @Test fun layoutEngineHandlesCardWidthEdgeDockingAndAutoExpand() {
        val engine = OverlayLayoutEngine()
        assertEquals(320, engine.cardWidth(screenWidthPx = 412, safeAreaWidthPx = 412, dp320 = 320, dp32 = 32))
        assertEquals(288, engine.cardWidth(screenWidthPx = 320, safeAreaWidthPx = 320, dp320 = 320, dp32 = 32))

        // 用户收成结扣后，常规状态保持结扣；遇到强制展开场景时自动弹回线卡
        engine.setUserMode(OverlayMode.PILL)
        assertEquals(OverlayMode.PILL, engine.syncModeForScene(forceExpand = false))
        assertEquals(OverlayMode.CARD, engine.syncModeForScene(forceExpand = true))
        assertEquals(OverlayMode.PILL, engine.syncModeForScene(forceExpand = false))

        // 把结扣拖过右边缘 >= 24px 收成贴边半隐小签；拖入屏幕 >= 24px 弹回结扣
        val safe = OverlayRect(0, 40, 390, 820)
        assertEquals(
            OverlayMode.EDGE_TAB,
            engine.settleDrag(OverlayMode.PILL, dragX = 270, dragY = 300, width = 150, height = 44, screenWidthPx = 390, safeArea = safe, edgeThresholdPx = 24),
        )
        assertTrue(engine.dockRight)
        val tabFrame = engine.place(OverlayMode.EDGE_TAB, 390, safe, 28, 64, edgeMarginPx = 8)
        assertEquals(390 - 28, tabFrame.x)

        assertEquals(
            OverlayMode.PILL,
            engine.settleDrag(OverlayMode.EDGE_TAB, dragX = 330, dragY = 300, width = 28, height = 64, screenWidthPx = 390, safeArea = safe, edgeThresholdPx = 24),
        )
    }

    @Test fun layoutEngineAvoidsTargetByMovingToOppositeHalfOrCollapsingToPill() {
        val engine = OverlayLayoutEngine()
        val safe = OverlayRect(0, 48, 390, 820)
        val bottomCard = TaskPanelFrame(x = 62, y = 500, width = 320, height = 320)

        // 1. 落点不重叠时不移动
        val clear = engine.resolveAvoidance(
            currentFrame = bottomCard,
            currentMode = OverlayMode.CARD,
            targetRegions = listOf(OverlayLayoutEngine.pointRegion(100, 120, 24)),
            screenWidthPx = 390,
            safeArea = safe,
            pillWidth = 180,
            pillHeight = 44,
            edgeMarginPx = 8,
            bufferPx = 12,
        )
        assertFalse(clear.moved)

        // 2. 落点落在下半屏线卡内：移至上半屏顶部
        val shifted = engine.resolveAvoidance(
            currentFrame = bottomCard,
            currentMode = OverlayMode.CARD,
            targetRegions = listOf(OverlayLayoutEngine.pointRegion(180, 620, 24)),
            screenWidthPx = 390,
            safeArea = safe,
            pillWidth = 180,
            pillHeight = 44,
            edgeMarginPx = 8,
            bufferPx = 12,
        )
        assertTrue(shifted.moved)
        assertEquals(OverlayMode.CARD, shifted.targetMode)
        assertEquals(safe.top, shifted.targetFrame.y)

        // 3. 上下两半屏都存在落点：降级收成结扣并避开落点
        val collapsed = engine.resolveAvoidance(
            currentFrame = bottomCard,
            currentMode = OverlayMode.CARD,
            targetRegions = listOf(
                OverlayRect(20, 100, 370, 260),
                OverlayRect(20, 520, 370, 760),
            ),
            screenWidthPx = 390,
            safeArea = safe,
            pillWidth = 180,
            pillHeight = 44,
            edgeMarginPx = 8,
            bufferPx = 12,
        )
        assertTrue(collapsed.moved)
        assertEquals(OverlayMode.PILL, collapsed.targetMode)
        assertEquals(44, collapsed.targetFrame.height)
    }

    @Test fun modelBuilderFoldsFinishedPhasesIntoStitchRowAndAppliesQiaoyueThreadColors() {
        val snapshot = TaskPanelSnapshot(
            runId = "run-1",
            phase = TaskPanelPhase.EXECUTING_TOOL,
            status = "正在输入文本",
            messages = emptyList(),
            taskTitle = "在示例商城搜索 500ml 保温杯，把评分最高的加入购物车",
            targetPackageName = "com.example.mall",
            targetAppName = "示例商城",
            stepCount = 4L,
            startedAtMs = 1_000L,
            steps = phoneRunSteps(lastInputStatus = TaskPanelStepStatus.RUNNING),
            terminalState = TaskPanelTerminalState.RUNNING,
            observingCapture = false,
        )

        val model = OverlayStateModelBuilder.build(
            snapshot = snapshot,
            confirmation = null,
            finished = false,
            continuing = false,
            submitting = false,
            nowMs = 85_000L,
        )

        assertEquals(OverlayScene.RUNNING, model.scene)
        assertEquals("运行中", model.badgeText)
        assertEquals("第 4 步 · 1:24", model.headerMeta)
        val items = model.timeline.items
        assertEquals(
            listOf("stitch", "head/think/m2/r0", "tool/3", "head/think/m3/r0", "tool/4"),
            items.map { it.id },
        )
        val stitch = items.first() as StitchSummaryItem
        assertEquals("已完成 1 段", stitch.title)
        assertEquals("· 2 步 · 4 秒", stitch.meta)
        assertEquals(
            listOf(StitchKind.THINK, StitchKind.ACT, StitchKind.ACT, StitchKind.CUR),
            stitch.stitches.map { it.kind },
        )
        val running = items.last() as StepItem
        assertEquals(KnotKind.RUN, running.knot)
        assertTrue(running.breathe)
        // 连向活跃末结的线段呈茜色、末结之下不画线，更早段为丝线色。
        assertEquals(ThreadSegmentStyle.ACCENT, running.topLine)
        assertEquals(ThreadSegmentStyle.NONE, running.bottomLine)
        assertEquals(ThreadSegmentStyle.ACCENT, items[3].bottomLine)
        assertEquals(ThreadSegmentStyle.THREAD, stitch.bottomLine)
        // 段内补充思考呈紧凑行，已完成工具退为丝线色菱形。
        assertTrue((items[3] as PhaseHeadItem).compact)
        assertEquals(KnotKind.TOOL_DONE, (items[2] as StepItem).knot)
        assertEquals("运行中 · 输入文本", model.announcement)
        assertEquals("输入月白 500ml", model.pillLabel)
    }

    @Test fun modelBuilderCoversConfirmHandoffObservingAndAllTerminalStates() {
        // 1. 等你确认：参数块 + 等你确认胶囊 + 自动展开 + 贴边倒计时数字
        val confirm = ExecutionConfirmation(
            runId = "run-1",
            toolCallId = "call-12",
            toolName = "click_node",
            summary = "在商品详情页点击「加入购物车」",
            arguments = mapOf("packageName" to "com.example.mall", "nodeId" to "n12"),
            targetLabel = "按钮「加入购物车」",
            expiresAtMs = 42_000L,
            applicationOperationsForRun = true,
            targetPackageName = "com.example.mall",
            targetNodeLabel = "按钮「加入购物车」",
            targetBounds = listOf(700L, 2180L, 924L, 2252L),
            targetPoint = listOf(812L, 2216L),
        )
        val confirmModel = OverlayStateModelBuilder.build(
            snapshot = TaskPanelSnapshot(
                runId = "run-1",
                phase = TaskPanelPhase.PREPARING_TOOL,
                status = "等你确认",
                messages = emptyList(),
                stepCount = 12L,
                startedAtMs = 0L,
                steps = listOf(
                    TaskPanelStep("t1", TaskPanelStepKind.THINKING, "已思考", detail = "月白有货", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 0L, durationMs = 1400L, hasScreenshot = false),
                ),
                terminalState = TaskPanelTerminalState.RUNNING,
                observingCapture = false,
            ),
            confirmation = confirm,
            finished = false,
            continuing = false,
            submitting = false,
            nowMs = 0L,
        )
        assertEquals(OverlayScene.CONFIRM, confirmModel.scene)
        assertTrue(confirmModel.requiresAutoExpand)
        assertTrue(confirmModel.confirmCanApproveForRun)
        assertEquals("42", confirmModel.edgeTabCountdown)
        val confirmRow = confirmModel.timeline.items.last() as StepItem
        assertEquals(KnotKind.RING, confirmRow.knot)
        assertEquals(MetaTone.COUNTDOWN_PILL, confirmRow.metaTone)
        assertEquals("等你确认 · 42 秒", confirmRow.meta)
        assertEquals(ThreadSegmentStyle.ACCENT, confirmRow.topLine)
        assertEquals(ThreadSegmentStyle.NONE, confirmRow.bottomLine)
        // 快照只带最近步骤时，更早的 11 步以针脚行计数呈现。
        assertEquals(listOf("stitch", "head/t1", "tool/call-12"), confirmModel.timeline.items.map { it.id })
        assertEquals("已完成 11 步", (confirmModel.timeline.items.first() as StitchSummaryItem).title)
        assertEquals("已思考 1 秒", (confirmModel.timeline.items[1] as PhaseHeadItem).thinkingLabel)
        assertEquals("等你确认 · 点击控件", confirmModel.announcement)
        assertEquals(listOf("应用", "控件", "坐标"), confirmModel.confirmParams.map { it.key })
        assertEquals("812, 2216", confirmModel.confirmParams[2].value)

        // 2. 截图观察看图态：徽章「观察中」+ 段内紧凑思考行扫光「正在看图…」；被截掉的早期步骤计入针脚行
        val observeModel = OverlayStateModelBuilder.build(
            snapshot = TaskPanelSnapshot(
                runId = "run-1",
                phase = TaskPanelPhase.THINKING,
                status = "正在看图",
                messages = listOf(TaskPanelMessage("r1", TaskPanelMessageKind.REASONING, "思考", "读到 6 个商品")),
                stepCount = 8L,
                startedAtMs = 0L,
                steps = listOf(
                    TaskPanelStep("c1", TaskPanelStepKind.TOOL, "截图观察", toolName = "capture_screen", detail = "整屏 · 1080×2400", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 1000L, durationMs = 300L, hasScreenshot = true),
                ),
                terminalState = TaskPanelTerminalState.RUNNING,
                observingCapture = true,
            ),
            confirmation = null,
            finished = false,
            continuing = false,
            submitting = false,
            nowMs = 71_000L,
        )
        assertEquals(OverlayScene.OBSERVING, observeModel.scene)
        assertEquals("观察中", observeModel.badgeText)
        val observeItems = observeModel.timeline.items
        val hidden = observeItems.first() as StitchSummaryItem
        assertEquals("已完成 7 步", hidden.title)
        assertTrue((observeItems[1] as StepItem).showThumb)
        val looking = observeItems.last() as PhaseHeadItem
        assertTrue(looking.thinkingLive)
        assertEquals("正在看图… 0 秒", looking.thinkingLabel)
        assertEquals(KnotKind.THINK_LIVE, looking.knot)
        // 读屏播报不含逐秒计时。
        assertEquals("观察中 · 正在看图…", observeModel.announcement)

        // 3. 已中断：前段收进针脚行，末段保持展开，失败结之下延出虚线引向中断说明；用时停在结束时刻
        val failModel = OverlayStateModelBuilder.build(
            snapshot = TaskPanelSnapshot(
                runId = "run-1",
                phase = TaskPanelPhase.EXECUTING_TOOL,
                status = "截图观察失败",
                messages = emptyList(),
                stepCount = 3L,
                startedAtMs = 1_000L,
                steps = listOf(
                    TaskPanelStep("think/a", TaskPanelStepKind.THINKING, "已思考", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 1_000L, durationMs = 900L, hasScreenshot = false),
                    TaskPanelStep("s1", TaskPanelStepKind.TOOL, "点击控件", toolName = "click_node", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 2_000L, durationMs = 600L, hasScreenshot = false),
                    TaskPanelStep("s2", TaskPanelStepKind.TOOL, "截图观察", toolName = "capture_screen", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 3_000L, durationMs = 300L, hasScreenshot = true),
                    TaskPanelStep("think/b", TaskPanelStepKind.THINKING, "已思考", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 4_000L, durationMs = 900L, hasScreenshot = false),
                    TaskPanelStep("s3", TaskPanelStepKind.TOOL, "截图观察", toolName = "capture_screen", detail = "前台不是示例商城", status = TaskPanelStepStatus.FAILED, startedAtMs = 6_000L, hasScreenshot = false),
                ),
                terminalState = TaskPanelTerminalState.FAILED,
                failureTitle = "前台切到了「电话」",
                failureDetail = "来电打断了操作，剩余步骤未执行，已完成的 2 步结果保留。回到相月可重试。",
                observingCapture = false,
            ),
            confirmation = null,
            finished = true,
            continuing = false,
            submitting = false,
            nowMs = 156_000L,
            finishedAtMs = 13_000L,
        )
        assertEquals(OverlayScene.FAILED, failModel.scene)
        assertTrue(failModel.requiresAutoExpand)
        assertEquals("3 步 · 用时 12 秒", failModel.headerMeta)
        assertEquals("前台切到了「电话」", failModel.failureTitle)
        val failItems = failModel.timeline.items
        assertEquals(listOf("stitch", "head/think/b", "s3"), failItems.map { it.id })
        val failStitch = failItems.first() as StitchSummaryItem
        assertEquals("已中断", failStitch.title)
        assertEquals("1 项执行失败", failStitch.failureNote)
        val failRow = failItems.last() as StepItem
        assertEquals(KnotKind.FAIL, failRow.knot)
        assertEquals(ThreadSegmentStyle.THREAD, failRow.topLine)
        assertEquals(ThreadSegmentStyle.DASH, failRow.bottomLine)

        // 4. 已完成：全部阶段收进针脚行，最终回答落结束结，苔色徽章与结扣；用时停在结束时刻
        val doneSteps = phoneRunSteps(lastInputStatus = TaskPanelStepStatus.SUCCEEDED) + TaskPanelStep(
            "text/m4/t0", TaskPanelStepKind.TEXT, "相月",
            detail = "已加入购物车。\n- 月白 500ml · 评分 4.9",
            status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 0L, hasScreenshot = false,
        )
        val doneModel = OverlayStateModelBuilder.build(
            snapshot = TaskPanelSnapshot(
                runId = "run-1",
                phase = TaskPanelPhase.RESPONDING,
                status = "已完成",
                messages = emptyList(),
                stepCount = 4L,
                startedAtMs = 1_000L,
                steps = doneSteps,
                terminalState = TaskPanelTerminalState.COMPLETED,
                observingCapture = false,
            ),
            confirmation = null,
            finished = true,
            continuing = false,
            submitting = false,
            nowMs = 900_000L,
            finishedAtMs = 43_000L,
        )
        assertEquals(OverlayScene.DONE, doneModel.scene)
        assertEquals(BadgeTone.READY, doneModel.badgeTone)
        assertEquals("4 步 · 用时 42 秒", doneModel.headerMeta)
        assertEquals(KnotKind.DONE_DOT, doneModel.pillKnot)
        assertEquals("继续追问…", doneModel.composerPlaceholder)
        val doneStitch = doneModel.timeline.items.first() as StitchSummaryItem
        assertEquals("工作了 42 秒", doneStitch.title)
        assertEquals("· 4 步", doneStitch.meta)
        assertEquals("打开 1 个应用 · 截图 1 次 · 点击 1 次 · 输入 1 次", doneStitch.summary)
        val answer = doneModel.timeline.items.last() as AnswerItem
        assertEquals("已加入购物车。\n- 月白 500ml · 评分 4.9", answer.text)
        assertTrue(answer.ended)
        assertEquals(ThreadSegmentStyle.THREAD, answer.topLine)
        assertFalse(doneModel.timeline.items.any { it is StepItem })
    }

    /** 手机任务典型序列：思考 → 旁白 → 打开应用 → 截图 → 思考 → 点击 → 段内思考 → 输入。 */
    private fun phoneRunSteps(lastInputStatus: TaskPanelStepStatus) = listOf(
        TaskPanelStep("think/m1/r0", TaskPanelStepKind.THINKING, "已思考", detail = "先打开商城", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 1_000L, durationMs = 1_400L, hasScreenshot = false),
        TaskPanelStep("text/m1/t0", TaskPanelStepKind.TEXT, "相月", detail = "我先打开示例商城。", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 0L, hasScreenshot = false),
        TaskPanelStep("tool/1", TaskPanelStepKind.TOOL, "打开应用", toolName = "open_app", detail = "示例商城", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 3_000L, durationMs = 900L, hasScreenshot = false),
        TaskPanelStep("tool/2", TaskPanelStepKind.TOOL, "截图观察", toolName = "capture_screen", detail = "整屏", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 5_000L, durationMs = 400L, hasScreenshot = true),
        TaskPanelStep("think/m2/r0", TaskPanelStepKind.THINKING, "已思考", detail = "搜索框在顶部", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 6_000L, durationMs = 2_000L, hasScreenshot = false),
        TaskPanelStep("tool/3", TaskPanelStepKind.TOOL, "点击控件", toolName = "click_node", detail = "搜索框", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 9_000L, durationMs = 600L, hasScreenshot = false),
        TaskPanelStep("think/m3/r0", TaskPanelStepKind.THINKING, "已思考", detail = "输入关键词", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 10_000L, durationMs = 800L, hasScreenshot = false),
        TaskPanelStep(
            "tool/4", TaskPanelStepKind.TOOL, "输入文本", toolName = "input_text", detail = "月白 500ml",
            status = lastInputStatus, startedAtMs = 80_000L,
            durationMs = if (lastInputStatus == TaskPanelStepStatus.RUNNING) null else 700L,
            hasScreenshot = false,
        ),
    )
}
