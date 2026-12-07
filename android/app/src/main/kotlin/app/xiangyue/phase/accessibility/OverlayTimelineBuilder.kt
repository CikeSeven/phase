package app.xiangyue.phase.accessibility

import app.xiangyue.phase.bridge.TaskPanelStep
import app.xiangyue.phase.bridge.TaskPanelStepKind
import app.xiangyue.phase.bridge.TaskPanelStepStatus

/**
 * 把有界步骤快照编译为悬浮线卡的编排条目（纯函数，不依赖 Android 视图）。
 *
 * 输入：已补齐合成节点的步骤序列（思考 / 正文 / 工具 / 等你操作，按实际发生顺序）。
 * 输出：针脚汇总、阶段段落、查阅聚合、最终回答与逐条丝线色调。
 *
 * 分段、收段与聚类规则与聊天页 `compileTurnChoreography` 一致：
 * - 「思考 + 旁白 + 工具」构成一个阶段；完成一个完整阶段或出现新旁白后再思考即开新段；
 * - 运行中只保留最后一个阶段展开，前置阶段收进针脚行；最终回答出现或本轮收口后全部收起；
 * - 含运行中 / 待确认步骤的阶段绝不收起；连续 2 条以上只读工具聚为「查阅」行。
 * 小窗差异：针脚行点按展开的历史阶段直接在正文区内联展开，并以「收起过程」行收尾；
 * 已中断时末段保持展开以露出失败结。
 */
object OverlayTimelineBuilder {
    data class Input(
        val scene: OverlayScene,
        val steps: List<TaskPanelStep>,
        /** 思考步骤对应的最近思考文本，键为去掉 `think/` 前缀的消息片段 ID。 */
        val reasoningByPartId: Map<String, String>,
        /** Dart 侧累计的操作步数；步骤列表被截断时以它补足针脚行计数。 */
        val totalStepCount: Int,
        val startedAtMs: Long,
        /** 计时终点：运行中为当前时刻，收口后为结束时刻，避免终态用时随重绘继续增长。 */
        val endMs: Long,
        val nowMs: Long,
        val countdownSec: Long?,
        val continuing: Boolean,
        val processExpanded: Boolean,
    )

    private const val NARRATION_MAX_CHARS = 100

    fun build(input: Input): OverlayTimeline {
        val streaming = input.scene.isActive
        val steps = input.steps
        val lastActionIdx = steps.indexOfLast { it.isAction }
        if (lastActionIdx < 0) return buildPureAnswer(input, streaming)

        val boundary = resolveProcessBoundary(steps, lastActionIdx + 1, streaming)
        val process = steps.subList(0, boundary)
        val answerText = steps.subList(boundary, steps.size)
            .filter { it.kind == TaskPanelStepKind.TEXT }
            .mapNotNull { it.detail?.trim()?.takeIf(String::isNotEmpty) }
            .joinToString("\n\n")
            .takeIf { it.isNotBlank() }
        val hasAnswer = answerText != null

        val ctx = Ctx(input, streaming)
        val drafts = draftSections(process, streaming && !hasAnswer)
        val sections = drafts.mapIndexed { index, draft ->
            compileSection(ctx, draft, index == drafts.lastIndex, drafts.size, hasAnswer)
        }

        val foldedStitches = mutableListOf<TimelineStitch>()
        for (section in sections.filter { it.folded && it.stitches.isNotEmpty() }) {
            if (foldedStitches.isNotEmpty()) {
                foldedStitches += TimelineStitch(StitchKind.GAP, "gap/${section.key}", 0L)
            }
            foldedStitches += section.stitches
        }
        // 步骤列表有界：被截掉的更早步骤视同已收起，只计入针脚行步数，不再逐针绘出。
        val hiddenSteps = (input.totalStepCount - steps.count { it.isAction }).coerceAtLeast(0)
        val hasStitchRow = foldedStitches.isNotEmpty() || hiddenSteps > 0
        if (streaming && hasStitchRow) {
            foldedStitches += TimelineStitch(StitchKind.CUR, "cur", 0L)
        }

        val nodes = mutableListOf<Node>()
        if (hasStitchRow) nodes += Node(stitchSummary(ctx, sections, foldedStitches))
        for (section in sections) {
            val visible = !section.folded || (hasStitchRow && input.processExpanded)
            if (visible) nodes += section.nodes
            if (section.folded && section === sections.lastOrNull { it.folded } &&
                hasStitchRow && input.processExpanded
            ) {
                nodes += Node(CollapseProcessItem("collapse"))
            }
        }
        if (answerText != null) {
            nodes += Node(AnswerItem("answer", answerText, streaming = streaming, ended = !streaming))
        }

        return OverlayTimeline(
            items = wireRails(nodes, input.scene),
            hasFoldedProcess = hasStitchRow,
            answerStreaming = streaming && hasAnswer,
        )
    }

    /** 零工具纯问答：只排思考行与回答，不生成「0 步」针脚行。 */
    private fun buildPureAnswer(input: Input, streaming: Boolean): OverlayTimeline {
        val ctx = Ctx(input, streaming)
        val nodes = input.steps
            .filter { it.kind == TaskPanelStepKind.THINKING }
            .map { headNode(ctx, "head/${it.id}", thinking = it, narration = null, narrationLive = false, compact = true) }
            .toMutableList()
        val answer = input.steps
            .filter { it.kind == TaskPanelStepKind.TEXT }
            .mapNotNull { it.detail?.trim()?.takeIf(String::isNotEmpty) }
            .joinToString("\n\n")
        if (answer.isNotBlank()) {
            nodes += Node(
                AnswerItem("answer", answer, streaming = streaming, ended = !streaming && nodes.isNotEmpty()),
            )
        }
        return OverlayTimeline(
            items = wireRails(nodes, input.scene),
            hasFoldedProcess = false,
            answerStreaming = streaming && answer.isNotBlank(),
        )
    }

    /**
     * 尾部正文的归属：收口后最后一个工具之后的正文全部归入最终回答；
     * 运行中单行、无 Markdown 结构且不超过 100 字的末尾正文更像过渡旁白，暂留在活动段抬头。
     */
    private fun resolveProcessBoundary(steps: List<TaskPanelStep>, tailStart: Int, streaming: Boolean): Int {
        if (tailStart >= steps.size) return steps.size
        if (!streaming) {
            var boundary = tailStart
            while (boundary < steps.size && steps[boundary].kind == TaskPanelStepKind.THINKING) boundary++
            return boundary
        }
        val tail = steps.subList(tailStart, steps.size)
        val firstText = tail.indexOfFirst { it.kind == TaskPanelStepKind.TEXT }
        if (firstText < 0) return steps.size
        val text = tail[firstText].detail.orEmpty().trim()
        if (looksLikeNarration(text) && firstText == tail.lastIndex) return steps.size
        return tailStart + firstText
    }

    private fun looksLikeNarration(text: String): Boolean {
        if (text.isEmpty() || text.length > NARRATION_MAX_CHARS || '\n' in text) return false
        return listOf("#", "- ", "* ", "```", "|").none { text.startsWith(it) }
    }

    private fun draftSections(items: List<TaskPanelStep>, narrationMayStream: Boolean): List<DraftSection> {
        val sections = mutableListOf<DraftSection>()
        var current: DraftSection? = null
        fun openNew() = DraftSection().also { sections += it; current = it }

        items.forEachIndexed { index, item ->
            when (item.kind) {
                TaskPanelStepKind.THINKING -> {
                    val cur = current
                    val followedByNarration = items.getOrNull(index + 1)?.kind == TaskPanelStepKind.TEXT
                    when {
                        cur == null -> openNew().thinking = item
                        followedByNarration ||
                            (!cur.lastToolFailed && cur.entries.isNotEmpty() && cur.hasSubstantiveWork) ->
                            openNew().thinking = item
                        // 失败后或同阶段内的补充思考：作为紧凑段内思考行留在当前段。
                        else -> cur.entries += item
                    }
                }
                TaskPanelStepKind.TEXT -> {
                    val cur = current
                    val target = if (cur == null || cur.entries.isNotEmpty() || cur.narration != null) openNew() else cur
                    target.narration = item
                    target.narrationLive = narrationMayStream && index == items.lastIndex
                }
                TaskPanelStepKind.TOOL, TaskPanelStepKind.WAITING_USER -> (current ?: openNew()).entries += item
            }
        }
        return sections
    }

    private fun compileSection(
        ctx: Ctx,
        draft: DraftSection,
        isLast: Boolean,
        sectionCount: Int,
        hasAnswer: Boolean,
    ): CompiledSection {
        val actions = draft.entries.filter { it.isAction }
        val hasActive = actions.any { it.isInFlight }
        val onlyStoppedWithoutWork = sectionCount == 1 && !hasAnswer &&
            (ctx.input.scene == OverlayScene.STOPPED || ctx.input.scene == OverlayScene.FAILED) &&
            actions.none {
                it.kind == TaskPanelStepKind.TOOL && it.status in setOf(
                    TaskPanelStepStatus.SUCCEEDED, TaskPanelStepStatus.FAILED, TaskPanelStepStatus.REJECTED,
                )
            }
        // 小窗差异：已中断时末段保持展开，失败结与下方中断说明之间以虚线相连，一眼看到断在哪一步。
        val keepFailurePoint = ctx.input.scene == OverlayScene.FAILED && isLast && !hasAnswer
        val folded = !hasActive && !onlyStoppedWithoutWork && !keepFailurePoint &&
            (!ctx.streaming || hasAnswer || !isLast)

        val key = (draft.thinking ?: draft.narration ?: draft.entries.first()).id
        val stitches = mutableListOf<TimelineStitch>()
        fun addStitch(step: TaskPanelStep) {
            stitches += TimelineStitch(
                OverlayTimelineText.stitchKindFor(step),
                "stitch/${step.id}",
                80L + stitches.size * 28L,
            )
        }
        draft.thinking?.takeIf { !ctx.isLiveThinking(it) }?.let(::addStitch)
        for (entry in draft.entries) {
            val settled = if (entry.kind == TaskPanelStepKind.THINKING) !ctx.isLiveThinking(entry) else !entry.isInFlight
            if (settled) addStitch(entry)
        }

        val nodes = mutableListOf<Node>()
        if (draft.thinking != null || !draft.narration?.detail.isNullOrBlank()) {
            nodes += headNode(ctx, "head/$key", draft.thinking, draft.narration, draft.narrationLive, compact = false)
        }
        nodes += rowNodes(ctx, draft.entries)

        val lastEnd = actions.mapNotNull { step ->
            step.durationMs?.takeIf { step.startedAtMs > 0L }?.let { step.startedAtMs + it }
        }.maxOrNull()
        return CompiledSection(key, folded, stitches, actions.size, nodes, lastEnd)
    }

    private fun rowNodes(ctx: Ctx, entries: List<TaskPanelStep>): List<Node> {
        val out = mutableListOf<Node>()
        val inspects = mutableListOf<TaskPanelStep>()
        fun flush() {
            when (inspects.size) {
                0 -> return
                1 -> out += stepNode(ctx, inspects.single())
                else -> out += clusterNode(ctx, inspects.toList())
            }
            inspects.clear()
        }
        for (entry in entries) {
            when {
                entry.kind == TaskPanelStepKind.THINKING -> {
                    flush()
                    out += headNode(ctx, "head/${entry.id}", entry, narration = null, narrationLive = false, compact = true)
                }
                OverlayTimelineText.isInspectTool(entry) -> inspects += entry
                else -> {
                    flush()
                    out += stepNode(ctx, entry)
                }
            }
        }
        flush()
        return out
    }

    private fun headNode(
        ctx: Ctx,
        id: String,
        thinking: TaskPanelStep?,
        narration: TaskPanelStep?,
        narrationLive: Boolean,
        compact: Boolean,
    ): Node {
        val live = thinking != null && ctx.isLiveThinking(thinking)
        val narrationText = narration?.detail?.trim()?.takeIf(String::isNotEmpty)
        val active = live || (narrationLive && narrationText != null)
        val label = thinking?.let {
            if (live) {
                OverlayTimelineText.liveThinkingLabel(ctx.input.scene == OverlayScene.OBSERVING, it.startedAtMs, ctx.input.nowMs)
            } else {
                OverlayTimelineText.doneThinkingLabel(it.durationMs)
            }
        }
        return Node(
            PhaseHeadItem(
                id = id,
                knot = if (active) KnotKind.THINK_LIVE else KnotKind.THINK,
                breathe = active,
                narration = narrationText,
                narrationStreaming = narrationLive && narrationText != null,
                thinkingLabel = label,
                thinkingLive = live,
                thinkingExcerpt = if (live) null else thinking?.detail?.takeIf(String::isNotBlank),
                liveReasoning = if (live) ctx.input.reasoningByPartId[thinking.id.removePrefix("think/")] else null,
                compact = compact,
            ),
            active = active,
        )
    }

    private fun stepNode(ctx: Ctx, step: TaskPanelStep): Node {
        val label = step.label.ifBlank { OverlayStateModelBuilder.toolLabelForName(step.toolName) }
        val detail = step.detail.orEmpty()
        val elapsed = OverlayStateModelBuilder.formatDuration(
            step.durationMs ?: step.startedAtMs.takeIf { it > 0L }?.let { (ctx.input.nowMs - it).coerceAtLeast(0L) },
        )
        if (step.kind == TaskPanelStepKind.WAITING_USER) {
            val waiting = step.status == TaskPanelStepStatus.RUNNING && ctx.input.scene == OverlayScene.HANDOFF
            return Node(
                StepItem(
                    id = step.id,
                    knot = if (waiting) KnotKind.USER else KnotKind.TOOL_DONE,
                    breathe = false,
                    label = if (waiting && ctx.input.continuing) "正在交还控制" else "等你操作",
                    labelBold = waiting,
                    detail = detail,
                    meta = if (waiting) "" else elapsed,
                ),
                // 交还给用户期间与等你确认同属活跃结：通向它的线段呈茜色，其下不再延线。
                active = waiting,
                confirming = waiting,
            )
        }
        val item = when (step.status) {
            TaskPanelStepStatus.AWAITING_CONFIRMATION -> StepItem(
                id = step.id, knot = KnotKind.RING, breathe = true, label = label, labelBold = true, detail = detail,
                meta = ctx.input.countdownSec?.let { "等你确认 · $it 秒" } ?: "等你确认",
                metaTone = MetaTone.COUNTDOWN_PILL,
            )
            TaskPanelStepStatus.RUNNING -> StepItem(
                id = step.id, knot = KnotKind.RUN, breathe = true, label = label, detail = detail,
                meta = elapsed, metaTone = MetaTone.ACCENT,
            )
            TaskPanelStepStatus.FAILED -> StepItem(
                id = step.id, knot = KnotKind.FAIL, breathe = false, label = label, detail = detail,
                meta = "已失败", metaTone = MetaTone.ERR,
            )
            TaskPanelStepStatus.REJECTED -> StepItem(
                id = step.id, knot = KnotKind.TOOL_MUTED, breathe = false, label = label, detail = detail,
                meta = "已拒绝",
            )
            TaskPanelStepStatus.CANCELLED -> StepItem(
                id = step.id, knot = KnotKind.TOOL_MUTED, breathe = false, label = label, detail = detail,
                meta = "已取消",
            )
            TaskPanelStepStatus.SUCCEEDED -> StepItem(
                id = step.id, knot = KnotKind.TOOL_DONE, breathe = false, label = label, detail = detail,
                meta = elapsed, showThumb = step.hasScreenshot, screenshotPath = step.screenshotPath,
            )
        }
        return Node(
            item,
            active = ctx.streaming && step.isInFlight,
            failed = step.status == TaskPanelStepStatus.FAILED,
            confirming = step.status == TaskPanelStepStatus.AWAITING_CONFIRMATION,
        )
    }

    private fun clusterNode(ctx: Ctx, items: List<TaskPanelStep>): Node {
        val current = items.lastOrNull { it.status == TaskPanelStepStatus.RUNNING }
        val running = current != null && ctx.streaming
        return Node(
            StepItem(
                id = "cluster/${items.first().id}",
                knot = if (running) KnotKind.RUN else KnotKind.STACK,
                breathe = running,
                label = "查阅",
                labelShimmer = running,
                meta = "${items.size} 项",
                subline = if (running) {
                    listOf(current.label, current.detail.orEmpty()).filter { it.isNotBlank() }.joinToString(" ")
                } else {
                    OverlayTimelineText.clusterSummary(items)
                },
            ),
            active = running,
        )
    }

    private fun stitchSummary(
        ctx: Ctx,
        sections: List<CompiledSection>,
        stitches: List<TimelineStitch>,
    ): StitchSummaryItem {
        val input = ctx.input
        val counted = sections.sumOf { it.stepCount }
        val totalSteps = maxOf(counted, input.totalStepCount)
        val unfoldedSteps = sections.filter { !it.folded }.sumOf { it.stepCount }
        val foldedSteps = maxOf(sections.filter { it.folded }.sumOf { it.stepCount }, totalSteps - unfoldedSteps)
        val foldedSectionCount = sections.count { it.folded && it.stitches.isNotEmpty() }
        val totalDurationMs = (input.endMs - input.startedAtMs).takeIf { input.startedAtMs > 0L && it >= 0L }
        val foldedDurationMs = sections.filter { it.folded }.mapNotNull { it.lastEndMs }.maxOrNull()
            ?.takeIf { input.startedAtMs > 0L && it >= input.startedAtMs }
            ?.let { it - input.startedAtMs }

        val foldedDurationText = foldedDurationMs?.let { " · ${OverlayTimelineText.duration(it)}" }.orEmpty()
        val title = when {
            ctx.streaming && foldedSectionCount > 0 -> "已完成 $foldedSectionCount 段"
            ctx.streaming -> "已完成 $foldedSteps 步"
            input.scene == OverlayScene.STOPPED -> "已停止"
            input.scene == OverlayScene.FAILED -> "已中断"
            totalDurationMs != null -> "工作了 ${OverlayTimelineText.duration(totalDurationMs)}"
            else -> "已完成 $totalSteps 步"
        }
        val meta = when {
            ctx.streaming && foldedSectionCount > 0 -> "· $foldedSteps 步$foldedDurationText"
            ctx.streaming -> foldedDurationText.removePrefix(" ")
            else -> "· $totalSteps 步"
        }
        val showSummary = !ctx.streaming && input.scene != OverlayScene.STOPPED
        val (summary, failureNote) = if (showSummary) OverlayTimelineText.turnSummary(input.steps) else ("" to null)
        return StitchSummaryItem(
            id = "stitch",
            title = title,
            meta = meta,
            stitches = stitches,
            summary = summary.takeIf { it.isNotBlank() },
            failureNote = failureNote,
            expanded = input.processExpanded,
        )
    }

    /**
     * 丝线着色（与聊天页 `_wireSectionRails` 同一口径）：
     * 通向活跃结的线段为茜色，其余为丝线；等你确认结之下与末结之下不画线；
     * 已中断且末结失败时向下延出虚线，引向下方的中断说明。
     */
    private fun wireRails(nodes: List<Node>, scene: OverlayScene): List<TimelineItem> =
        nodes.mapIndexed { index, node ->
            val top = if (index == 0) ThreadSegmentStyle.NONE else segmentInto(node)
            val bottom = when {
                index == nodes.lastIndex ->
                    if (node.failed && scene == OverlayScene.FAILED) ThreadSegmentStyle.DASH else ThreadSegmentStyle.NONE
                node.confirming -> ThreadSegmentStyle.NONE
                else -> segmentInto(nodes[index + 1])
            }
            node.item.withRails(top, bottom)
        }

    private fun segmentInto(node: Node) = if (node.active) ThreadSegmentStyle.ACCENT else ThreadSegmentStyle.THREAD

    private val TaskPanelStep.isAction: Boolean
        get() = kind == TaskPanelStepKind.TOOL || kind == TaskPanelStepKind.WAITING_USER

    private val TaskPanelStep.isInFlight: Boolean
        get() = isAction && (status == TaskPanelStepStatus.RUNNING || status == TaskPanelStepStatus.AWAITING_CONFIRMATION)

    private class Ctx(val input: Input, val streaming: Boolean) {
        fun isLiveThinking(step: TaskPanelStep) =
            streaming && step.kind == TaskPanelStepKind.THINKING && step.status == TaskPanelStepStatus.RUNNING
    }

    private class Node(
        val item: TimelineItem,
        val active: Boolean = false,
        val failed: Boolean = false,
        val confirming: Boolean = false,
    )

    private class DraftSection {
        var thinking: TaskPanelStep? = null
        var narration: TaskPanelStep? = null
        var narrationLive = false
        val entries = mutableListOf<TaskPanelStep>()

        val lastToolFailed: Boolean
            get() = entries.lastOrNull { it.kind == TaskPanelStepKind.TOOL }?.status in setOf(
                TaskPanelStepStatus.FAILED, TaskPanelStepStatus.REJECTED, TaskPanelStepStatus.CANCELLED,
            )

        /** 已完成一个完整阶段：成功执行过命令 / 文件改写，或成功完成 2 个及以上步骤。 */
        val hasSubstantiveWork: Boolean
            get() {
                val succeeded = entries.filter { it.isActionStep && it.status == TaskPanelStepStatus.SUCCEEDED }
                return succeeded.size >= 2 || succeeded.any { OverlayTimelineText.isSubstantiveTool(it.toolName) }
            }

        private val TaskPanelStep.isActionStep: Boolean
            get() = kind == TaskPanelStepKind.TOOL || kind == TaskPanelStepKind.WAITING_USER
    }

    private class CompiledSection(
        val key: String,
        val folded: Boolean,
        val stitches: List<TimelineStitch>,
        val stepCount: Int,
        val nodes: List<Node>,
        val lastEndMs: Long?,
    )
}
