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

    @Test fun modelBuilderFoldsMoreThanFiveStepsAndAppliesQiaoyueThreadColors() {
        val steps = (1..7).map { i ->
            TaskPanelStep(
                id = "tool/$i",
                kind = TaskPanelStepKind.TOOL,
                label = if (i % 2 == 0) "点击控件" else "截图观察",
                toolName = if (i % 2 == 0) "click_node" else "capture_screen",
                detail = "条目 $i",
                status = if (i == 7) TaskPanelStepStatus.RUNNING else TaskPanelStepStatus.SUCCEEDED,
                startedAtMs = 1000L * i,
                durationMs = if (i == 7) null else 600L,
                hasScreenshot = i % 2 == 1,
            )
        }
        val snapshot = TaskPanelSnapshot(
            runId = "run-1",
            phase = TaskPanelPhase.EXECUTING_TOOL,
            status = "正在点击控件",
            messages = listOf(TaskPanelMessage("m1", TaskPanelMessageKind.TEXT, "相月", "点开评分最高的详情页")),
            taskTitle = "在示例商城搜索 500ml 保温杯，把评分最高的加入购物车",
            targetPackageName = "com.example.mall",
            targetAppName = "示例商城",
            stepCount = 7L,
            startedAtMs = 1_000L,
            steps = steps,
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
        assertEquals("7 步 · 01:24", model.headerMeta)
        assertEquals(5, model.rows.size)
        assertEquals("前 3 步", model.rows.first().label)
        assertEquals(KnotKind.START, model.rows.first().knot)
        assertEquals(KnotKind.RUN, model.rows.last().knot)
        assertTrue(model.rows.last().breathe)
        // 连向活跃末节点的线段呈茜色，更早段为丝线色
        assertEquals(ThreadSegmentStyle.ACCENT, model.rows.last().topLine)
        assertEquals(ThreadSegmentStyle.ACCENT, model.rows[3].bottomLine)
        assertEquals(ThreadSegmentStyle.THREAD, model.rows[0].bottomLine)
        assertEquals("运行中 · 截图观察", model.announcement)
    }

    @Test fun modelBuilderCoversConfirmHandoffObservingAndAllTerminalStates() {
        // 1. 等你确认：参数块 + 倒计时胶囊 + 自动展开 + 贴边倒计时数字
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
        assertEquals(MetaTone.COUNTDOWN_PILL, confirmModel.rows.last().metaTone)
        assertEquals("剩余 42 秒", confirmModel.rows.last().meta)
        assertEquals(listOf("应用", "控件", "坐标"), confirmModel.confirmParams.map { it.key })
        assertEquals("812, 2216", confirmModel.confirmParams[2].value)

        // 2. 截图观察看图态：徽章「观察中」+ 扫光「正在看图…」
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
        assertEquals("前 7 步", observeModel.rows[0].label)
        assertTrue(observeModel.rows[1].showThumb)
        assertEquals("正在看图…", observeModel.rows.last().label)
        assertTrue(observeModel.rows.last().labelShimmer)

        // 3. 已中断：失败节点前丝线变为虚线，强制展开并展示赭色错误卡
        val failModel = OverlayStateModelBuilder.build(
            snapshot = TaskPanelSnapshot(
                runId = "run-1",
                phase = TaskPanelPhase.EXECUTING_TOOL,
                status = "截图观察失败",
                messages = emptyList(),
                stepCount = 14L,
                startedAtMs = 0L,
                steps = listOf(
                    TaskPanelStep("s1", TaskPanelStepKind.TOOL, "点击控件", toolName = "click_node", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 0L, durationMs = 600L, hasScreenshot = false),
                    TaskPanelStep("s2", TaskPanelStepKind.TOOL, "截图观察", toolName = "capture_screen", detail = "前台不是示例商城", status = TaskPanelStepStatus.FAILED, startedAtMs = 1000L, hasScreenshot = false),
                ),
                terminalState = TaskPanelTerminalState.FAILED,
                failureTitle = "前台切到了「电话」",
                failureDetail = "来电打断了操作，剩余步骤未执行，已完成的 13 步结果保留。回到相月可重试。",
                observingCapture = false,
            ),
            confirmation = null,
            finished = true,
            continuing = false,
            submitting = false,
            nowMs = 156_000L,
        )
        assertEquals(OverlayScene.FAILED, failModel.scene)
        assertTrue(failModel.requiresAutoExpand)
        assertEquals(KnotKind.FAIL, failModel.rows.last().knot)
        assertEquals(ThreadSegmentStyle.DASH, failModel.rows.last().topLine)
        assertEquals("前台切到了「电话」", failModel.failureTitle)

        // 4. 已完成：末尾带「本轮结束」结、苔色徽章与结扣、整条线退为丝线色
        val doneModel = OverlayStateModelBuilder.build(
            snapshot = TaskPanelSnapshot(
                runId = "run-1",
                phase = TaskPanelPhase.RESPONDING,
                status = "已完成",
                messages = listOf(TaskPanelMessage("t1", TaskPanelMessageKind.TEXT, "相月", "已加入购物车。")),
                stepCount = 16L,
                startedAtMs = 0L,
                steps = listOf(
                    TaskPanelStep("s1", TaskPanelStepKind.TOOL, "点击控件", toolName = "click_node", status = TaskPanelStepStatus.SUCCEEDED, startedAtMs = 0L, durationMs = 600L, hasScreenshot = false),
                ),
                terminalState = TaskPanelTerminalState.COMPLETED,
                observingCapture = false,
            ),
            confirmation = null,
            finished = true,
            continuing = false,
            submitting = false,
            nowMs = 168_000L,
        )
        assertEquals(OverlayScene.DONE, doneModel.scene)
        assertEquals(BadgeTone.READY, doneModel.badgeTone)
        assertEquals(KnotKind.END, doneModel.rows.last().knot)
        assertEquals(KnotKind.DONE_DOT, doneModel.pillKnot)
        assertEquals("继续追问…", doneModel.composerPlaceholder)
        assertEquals(ThreadSegmentStyle.THREAD, doneModel.rows.last().topLine)
    }
}
