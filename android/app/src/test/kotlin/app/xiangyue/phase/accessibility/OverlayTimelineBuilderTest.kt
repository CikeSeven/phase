package app.xiangyue.phase.accessibility

import app.xiangyue.phase.bridge.TaskPanelStep
import app.xiangyue.phase.bridge.TaskPanelStepKind
import app.xiangyue.phase.bridge.TaskPanelStepStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OverlayTimelineBuilderTest {

    @Test fun consecutiveInspectToolsClusterIntoOneRowWithRunningSubline() {
        val steps = listOf(
            thinking("think/a", durationMs = 900L),
            tool("t1", "list_apps", "查看应用", detail = "已安装应用"),
            tool("t2", "read_file", "读取文件", detail = "notes.md"),
            tool("t3", "read_file", "读取文件", detail = "todo.md", status = TaskPanelStepStatus.RUNNING, durationMs = null),
        )

        val running = build(OverlayScene.RUNNING, steps)
        val cluster = running.items.last() as StepItem
        assertEquals("cluster/t1", cluster.id)
        assertEquals("查阅", cluster.label)
        assertEquals("3 项", cluster.meta)
        assertEquals(KnotKind.RUN, cluster.knot)
        assertTrue(cluster.labelShimmer)
        assertEquals("读取文件 todo.md", cluster.subline)
        assertEquals(ThreadSegmentStyle.ACCENT, cluster.topLine)

        val settled = build(
            OverlayScene.RUNNING,
            steps.dropLast(1) + tool("t3", "read_file", "读取文件", detail = "todo.md") + thinking("think/b", status = TaskPanelStepStatus.RUNNING),
            processExpanded = true,
        )
        val doneCluster = settled.items.first { it.id == "cluster/t1" } as StepItem
        assertEquals(KnotKind.STACK, doneCluster.knot)
        assertFalse(doneCluster.labelShimmer)
        assertEquals("读 2 个文件，查看应用", doneCluster.subline)
    }

    @Test fun stitchRowTogglesFoldedPhasesInlineAndEndsWithCollapseRow() {
        val steps = listOf(
            thinking("think/a"),
            tool("t1", "open_app", "打开应用", startedAtMs = 2_000L, durationMs = 500L),
            tool("t2", "capture_screen", "截图观察", startedAtMs = 3_000L, durationMs = 500L),
            thinking("think/b"),
            tool("t3", "click_node", "点击控件", status = TaskPanelStepStatus.RUNNING, durationMs = null),
        )

        val folded = build(OverlayScene.RUNNING, steps)
        assertEquals(listOf("stitch", "head/think/b", "t3"), folded.items.map { it.id })
        assertTrue(folded.hasFoldedProcess)
        assertFalse((folded.items.first() as StitchSummaryItem).expanded)

        val expanded = build(OverlayScene.RUNNING, steps, processExpanded = true)
        assertEquals(
            listOf("stitch", "head/think/a", "t1", "t2", "collapse", "head/think/b", "t3"),
            expanded.items.map { it.id },
        )
        assertTrue((expanded.items.first() as StitchSummaryItem).expanded)
        // 收起行不画结，只让丝线穿过。
        val collapse = expanded.items[4]
        assertEquals(ThreadSegmentStyle.THREAD, collapse.topLine)
        assertEquals(ThreadSegmentStyle.THREAD, collapse.bottomLine)
        // 针脚条按出现顺序给出稳定键与 80 + i·28ms 的错峰延迟，运行中以当前位收尾。
        val stitches = (folded.items.first() as StitchSummaryItem).stitches
        assertEquals(listOf("stitch/think/a", "stitch/t1", "stitch/t2", "cur"), stitches.map { it.key })
        assertEquals(listOf(80L, 108L, 136L, 0L), stitches.map { it.delayMs })
    }

    @Test fun shortTrailingTextStaysAsNarrationWhileLongTextBecomesAnswer() {
        val base = listOf(
            thinking("think/a"),
            tool("t1", "open_app", "打开应用"),
        )
        val narrating = build(
            OverlayScene.RUNNING,
            base + thinking("think/b") + text("text/b", "接着搜索保温杯。", status = TaskPanelStepStatus.RUNNING),
        )
        val head = narrating.items.last() as PhaseHeadItem
        assertEquals("接着搜索保温杯。", head.narration)
        assertTrue(head.narrationStreaming)
        assertEquals(KnotKind.THINK_LIVE, head.knot)
        assertFalse(narrating.items.any { it is AnswerItem })

        val answering = build(
            OverlayScene.RUNNING,
            base + text("text/b", "## 结果\n- 月白 500ml 评分最高", status = TaskPanelStepStatus.RUNNING),
        )
        val answer = answering.items.last() as AnswerItem
        assertTrue(answer.streaming)
        assertFalse(answer.ended)
        assertTrue(answering.answerStreaming)
        // 回答出现后过程全部收进针脚行。
        assertEquals(listOf("stitch", "answer"), answering.items.map { it.id })
        assertEquals("正在回复", answering.currentLabel)
    }

    @Test fun handoffShowsUserKnotAndKeepsPhaseOpen() {
        val steps = listOf(
            thinking("think/a"),
            tool("t1", "open_app", "打开应用"),
            TaskPanelStep(
                id = "wait/1",
                kind = TaskPanelStepKind.WAITING_USER,
                label = "等你操作",
                detail = "请完成登录",
                status = TaskPanelStepStatus.RUNNING,
                startedAtMs = 5_000L,
                hasScreenshot = false,
            ),
        )
        val timeline = build(OverlayScene.HANDOFF, steps, continuing = false)
        val waiting = timeline.items.last() as StepItem
        assertEquals(KnotKind.USER, waiting.knot)
        assertTrue(waiting.labelBold)
        assertEquals("请完成登录", waiting.detail)
        assertEquals("", waiting.meta)
        assertEquals(ThreadSegmentStyle.ACCENT, waiting.topLine)

        val resuming = build(OverlayScene.HANDOFF, steps, continuing = true)
        assertEquals("正在交还控制", (resuming.items.last() as StepItem).label)
    }

    @Test fun stoppedRunWithoutWorkStaysExpandedAndWithoutSummary() {
        val steps = listOf(
            thinking("think/a"),
            tool("t1", "click_node", "点击控件", status = TaskPanelStepStatus.CANCELLED, durationMs = null),
        )
        val timeline = build(OverlayScene.STOPPED, steps)
        assertEquals(listOf("head/think/a", "t1"), timeline.items.map { it.id })
        val cancelled = timeline.items.last() as StepItem
        assertEquals(KnotKind.TOOL_MUTED, cancelled.knot)
        assertEquals("已取消", cancelled.meta)
        assertEquals(ThreadSegmentStyle.NONE, cancelled.bottomLine)

        val stoppedAfterWork = build(
            OverlayScene.STOPPED,
            listOf(thinking("think/a"), tool("t1", "open_app", "打开应用"), tool("t2", "click_node", "点击控件")),
        )
        val stitch = stoppedAfterWork.items.single() as StitchSummaryItem
        assertEquals("已停止", stitch.title)
        assertNull(stitch.summary)
    }

    @Test fun pureAnswerWithoutToolsHasNoStitchRowAndEndsWithKnot() {
        val done = build(
            OverlayScene.DONE,
            listOf(thinking("think/a", durationMs = 2_400L), text("text/a", "今天杭州多云，18°C。")),
        )
        assertEquals(listOf("head/think/a", "answer"), done.items.map { it.id })
        assertFalse(done.hasFoldedProcess)
        assertEquals("已思考 2 秒", (done.items.first() as PhaseHeadItem).thinkingLabel)
        val answer = done.items.last() as AnswerItem
        assertTrue(answer.ended)
        assertEquals(ThreadSegmentStyle.THREAD, answer.topLine)

        // 只有回答没有其他节点时不画结束结，避免孤零零的一颗结。
        val bare = build(OverlayScene.DONE, listOf(text("text/a", "好的。")))
        assertFalse((bare.items.single() as AnswerItem).ended)
    }

    @Test fun failureNoteReflectsRecoveryAfterFailedCommand() {
        val (summary, note) = OverlayTimelineText.turnSummary(
            listOf(
                tool("c1", "shell", "执行命令", status = TaskPanelStepStatus.FAILED, durationMs = null),
                tool("c2", "shell", "执行命令"),
                tool("e1", "edit_file", "编辑文件"),
            ),
        )
        assertEquals("2 条命令 · 改 1 个文件", summary)
        assertEquals("1 次命令失败，已恢复", note)
    }

    @Test fun parseOverlayThinkingSliceAnchorsHeadingsAndIgnoresInlineBold() {
        val plain = parseOverlayThinkingSlice("需要修改 **LiveThinkingView** 逻辑\n第二行")
        assertNull(plain.heading)
        assertEquals("需要修改 **LiveThinkingView** 逻辑\n第二行", plain.body)
        assertEquals(0, plain.sectionIndex)

        val multi = parseOverlayThinkingSlice(
            "**检查界面：**\n旧实现只有三行。\n\n### **步进滚动**\n\n改用四行与静止停留。",
        )
        assertEquals("步进滚动", multi.heading)
        assertEquals("改用四行与静止停留。", multi.body)
        assertEquals(2, multi.sectionIndex)

        val pending = parseOverlayThinkingSlice("**尚未换行的标题**")
        assertNull(pending.heading)
    }

    @Test fun overlayThinkingHoldDurationScalesBetween1500And2500Ms() {
        assertEquals(1500L, computeOverlayThinkingHoldMs(""))
        val shortHold = computeOverlayThinkingHoldMs("先核对参数。")
        val mediumHold = computeOverlayThinkingHoldMs("第一行检查当前状态\n第二行确认滚动步进逻辑\n第三行补充边界验证")
        val denseHold = computeOverlayThinkingHoldMs("非常完整的五段式推演内容，包含多条边界条件与架构权衡说明。\n".repeat(6))

        assertTrue(shortHold in 1500L..1700L)
        assertTrue(mediumHold in 1750L..2350L)
        assertEquals(2500L, denseHold)
        assertTrue(shortHold <= mediumHold && mediumHold <= denseHold)
    }

    private fun build(
        scene: OverlayScene,
        steps: List<TaskPanelStep>,
        processExpanded: Boolean = false,
        continuing: Boolean = false,
    ) = OverlayTimelineBuilder.build(
        OverlayTimelineBuilder.Input(
            scene = scene,
            steps = steps,
            reasoningByPartId = emptyMap(),
            totalStepCount = steps.count { it.kind == TaskPanelStepKind.TOOL || it.kind == TaskPanelStepKind.WAITING_USER },
            startedAtMs = 1_000L,
            endMs = 20_000L,
            nowMs = 20_000L,
            countdownSec = null,
            continuing = continuing,
            processExpanded = processExpanded,
        ),
    )

    private fun thinking(
        id: String,
        durationMs: Long? = 1_000L,
        status: TaskPanelStepStatus = TaskPanelStepStatus.SUCCEEDED,
    ) = TaskPanelStep(
        id = id,
        kind = TaskPanelStepKind.THINKING,
        label = "已思考",
        status = status,
        startedAtMs = 1_000L,
        durationMs = if (status == TaskPanelStepStatus.RUNNING) null else durationMs,
        hasScreenshot = false,
    )

    private fun tool(
        id: String,
        toolName: String,
        label: String,
        detail: String? = null,
        status: TaskPanelStepStatus = TaskPanelStepStatus.SUCCEEDED,
        startedAtMs: Long = 2_000L,
        durationMs: Long? = 400L,
    ) = TaskPanelStep(
        id = id,
        kind = TaskPanelStepKind.TOOL,
        label = label,
        toolName = toolName,
        detail = detail,
        status = status,
        startedAtMs = startedAtMs,
        durationMs = durationMs,
        hasScreenshot = toolName == "capture_screen",
    )

    private fun text(id: String, body: String, status: TaskPanelStepStatus = TaskPanelStepStatus.SUCCEEDED) = TaskPanelStep(
        id = id,
        kind = TaskPanelStepKind.TEXT,
        label = "相月",
        detail = body,
        status = status,
        startedAtMs = 0L,
        hasScreenshot = false,
    )
}
