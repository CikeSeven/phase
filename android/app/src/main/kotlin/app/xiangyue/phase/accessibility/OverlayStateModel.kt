package app.xiangyue.phase.accessibility

import app.xiangyue.phase.bridge.*
import java.util.Locale

/** 设计稿定义的 8 种线卡状态（七大基础状态 + 截图观察看图态）。 */
enum class OverlayScene {
    THINKING,
    OBSERVING,
    RUNNING,
    CONFIRM,
    HANDOFF,
    DONE,
    STOPPED,
    FAILED,
}

/** 本轮仍在进行（含等你确认 / 等你操作的暂停态）。 */
val OverlayScene.isActive: Boolean
    get() = this == OverlayScene.THINKING || this == OverlayScene.OBSERVING || this == OverlayScene.RUNNING ||
        this == OverlayScene.CONFIRM || this == OverlayScene.HANDOFF

enum class BadgeTone { ACCENT, INK, MUTED, READY, ERR }
enum class ThreadSegmentStyle { NONE, THREAD, ACCENT, DASH }
enum class MetaTone { INK2, ACCENT, ERR, COUNTDOWN_PILL }

enum class KnotKind {
    START,
    START_MUTED,
    THINK,
    THINK_LIVE,
    TOOL,
    TOOL_DONE,
    TOOL_MUTED,
    RUN,
    RING,
    USER,
    FAIL,
    END,
    DONE_DOT,

    /** 针脚汇总与查阅完成的双叠菱形结。 */
    STACK,

    /** 只画丝线不画结（收起过程行、最终回答侧线）。 */
    NONE,
}

data class ConfirmationParamRow(val key: String, val value: String)

data class OverlayCardModel(
    val scene: OverlayScene,
    val badgeText: String,
    val badgeTone: BadgeTone,
    val headerMeta: String,
    val targetAppName: String?,
    val targetPackageName: String?,
    val taskTitle: String?,
    val active: Boolean,
    val ended: Boolean,
    val timeline: OverlayTimeline,
    val showComposer: Boolean,
    val composerPlaceholder: String,
    val composerIsRunning: Boolean,
    val confirmSummary: String? = null,
    val confirmParams: List<ConfirmationParamRow> = emptyList(),
    val confirmCanApproveForRun: Boolean = false,
    val confirmCountdownSeconds: Long? = null,
    val handoffPrompt: String? = null,
    val failureTitle: String? = null,
    val failureDetail: String? = null,
    val pillKnot: KnotKind,
    val pillBreathe: Boolean,
    val pillLabel: String,
    val pillLabelShimmer: Boolean,
    val pillTone: BadgeTone,
    val pillMeta: String,
    val edgeTabCountdown: String? = null,
    val announcement: String,
) {
    val requiresAutoExpand: Boolean
        get() = scene == OverlayScene.CONFIRM || scene == OverlayScene.HANDOFF || scene == OverlayScene.FAILED
}

/**
 * 将跨平台快照、待确认项与实时时钟转换为悬浮线卡 / 结扣 / 小签模型。
 * 线卡正文的编排条目交给 [OverlayTimelineBuilder]；这里负责场景判定、补齐合成节点、
 * 顶栏状态与计时、确认参数以及结扣文案。
 */
object OverlayStateModelBuilder {
    fun build(
        snapshot: TaskPanelSnapshot?,
        confirmation: ExecutionConfirmation?,
        finished: Boolean,
        continuing: Boolean,
        submitting: Boolean,
        nowMs: Long,
        fallbackAppName: String? = null,
        fallbackPackageName: String? = null,
        processExpanded: Boolean = false,
        finishedAtMs: Long? = null,
    ): OverlayCardModel {
        val terminal = snapshot?.terminalState ?: TaskPanelTerminalState.RUNNING
        val waiting = !finished && (snapshot?.waitingToolCallId != null || snapshot?.phase == TaskPanelPhase.WAITING_USER)
        val scene = when {
            !finished && confirmation != null -> OverlayScene.CONFIRM
            waiting -> OverlayScene.HANDOFF
            finished -> when (terminal) {
                TaskPanelTerminalState.STOPPED -> OverlayScene.STOPPED
                TaskPanelTerminalState.FAILED -> OverlayScene.FAILED
                else -> OverlayScene.DONE
            }
            submitting -> OverlayScene.RUNNING
            snapshot?.observingCapture == true &&
                snapshot.phase in setOf(TaskPanelPhase.THINKING, TaskPanelPhase.WAITING_MODEL) -> OverlayScene.OBSERVING
            snapshot?.phase in setOf(TaskPanelPhase.THINKING, TaskPanelPhase.WAITING_MODEL) -> OverlayScene.THINKING
            else -> OverlayScene.RUNNING
        }
        val active = scene.isActive
        val responding = scene == OverlayScene.RUNNING && !submitting && snapshot?.phase == TaskPanelPhase.RESPONDING

        val stepCount = maxOf(
            snapshot?.stepCount?.toInt() ?: 0,
            snapshot?.steps?.count { it.kind == TaskPanelStepKind.TOOL || it.kind == TaskPanelStepKind.WAITING_USER } ?: 0,
        )
        val startedAtMs = snapshot?.startedAtMs ?: 0L
        // 收口后计时停在结束时刻，重绘（如编辑追问草稿）不会让「用时」继续增长。
        val endMs = if (finished) finishedAtMs ?: nowMs else nowMs
        val elapsedSec = computeElapsedSeconds(startedAtMs, endMs)
        val pausedSec = computeElapsedSeconds(snapshot?.pausedAtMs ?: 0L, nowMs)
        val countdownSec = confirmation?.takeIf { it.expiresAtMs > 0L }?.let {
            ((it.expiresAtMs - nowMs).coerceAtLeast(0L) + 999L) / 1000L
        }

        val (badgeText, badgeTone) = when (scene) {
            OverlayScene.THINKING -> "思考中" to BadgeTone.ACCENT
            OverlayScene.OBSERVING -> "观察中" to BadgeTone.ACCENT
            OverlayScene.RUNNING -> (if (responding) "回复中" else "运行中") to BadgeTone.ACCENT
            OverlayScene.CONFIRM -> "等你确认" to BadgeTone.ACCENT
            OverlayScene.HANDOFF -> "等你操作" to BadgeTone.INK
            OverlayScene.DONE -> "已完成" to BadgeTone.READY
            OverlayScene.STOPPED -> "已停止" to BadgeTone.MUTED
            OverlayScene.FAILED -> "已中断" to BadgeTone.ERR
        }

        // 与聊天页轮次抬头同一口径：运行中 `第 N 步 · M:SS`，收口后 `N 步 · 用时 X 秒`。
        val headerMeta = when {
            scene == OverlayScene.HANDOFF -> {
                val prefix = if (stepCount > 0) "$stepCount 步 · " else ""
                "${prefix}已暂停 ${OverlayTimelineText.clock(pausedSec)}"
            }
            active -> {
                val clock = OverlayTimelineText.clock(elapsedSec)
                if (stepCount > 0) "第 $stepCount 步 · $clock" else clock
            }
            else -> listOfNotNull(
                "$stepCount 步".takeIf { stepCount > 0 },
                "用时 ${OverlayTimelineText.duration(endMs - startedAtMs)}".takeIf { startedAtMs > 0L },
            ).joinToString(" · ")
        }

        val targetPackage = confirmation?.targetPackageName
            ?: snapshot?.targetPackageName
            ?: fallbackPackageName
        val targetAppName = snapshot?.targetAppName
            ?: fallbackAppName

        val reasoning = snapshot?.messages.orEmpty()
            .filter { it.kind == TaskPanelMessageKind.REASONING && it.text.isNotBlank() }
            .associate { it.id to it.text.trim() }
        val timeline = OverlayTimelineBuilder.build(
            OverlayTimelineBuilder.Input(
                scene = scene,
                steps = synthesizeSteps(scene, snapshot, confirmation, continuing, submitting, nowMs),
                reasoningByPartId = reasoning,
                totalStepCount = stepCount,
                startedAtMs = startedAtMs,
                endMs = endMs,
                nowMs = nowMs,
                countdownSec = countdownSec,
                continuing = continuing,
                processExpanded = processExpanded,
            ),
        )

        val confirmParams = if (scene == OverlayScene.CONFIRM && confirmation != null) {
            extractConfirmationParams(confirmation)
        } else {
            emptyList()
        }

        val pill = buildPill(
            scene = scene,
            timeline = timeline,
            responding = responding,
            stepCount = stepCount,
            elapsedSec = elapsedSec,
            countdownSec = countdownSec,
        )

        val currentStepLabel = timeline.currentLabel?.takeIf { it.isNotBlank() }
        val announcement = if (currentStepLabel != null && currentStepLabel != badgeText) {
            "$badgeText · $currentStepLabel"
        } else {
            badgeText
        }

        val failureTitle = snapshot?.failureTitle?.takeIf { it.isNotBlank() } ?: "任务已中断"
        val failureDetail = snapshot?.failureDetail?.takeIf { it.isNotBlank() }
            ?: "操作被中断，剩余步骤未执行${if (stepCount > 0) "，已完成的 $stepCount 步结果保留" else ""}。回到相月可重试。"

        return OverlayCardModel(
            scene = scene,
            badgeText = badgeText,
            badgeTone = badgeTone,
            headerMeta = headerMeta,
            targetAppName = targetAppName,
            targetPackageName = targetPackage,
            taskTitle = snapshot?.taskTitle?.takeIf { it.isNotBlank() },
            active = active,
            ended = !active,
            timeline = timeline,
            showComposer = scene in setOf(
                OverlayScene.THINKING,
                OverlayScene.OBSERVING,
                OverlayScene.RUNNING,
                OverlayScene.DONE,
                OverlayScene.STOPPED,
            ),
            composerPlaceholder = when (scene) {
                OverlayScene.DONE -> "继续追问…"
                OverlayScene.STOPPED -> "给相月新指令…"
                else -> "补充或改指令…"
            },
            composerIsRunning = active || submitting,
            confirmSummary = confirmation?.summary,
            confirmParams = confirmParams,
            confirmCanApproveForRun = confirmation?.applicationOperationsForRun == true,
            confirmCountdownSeconds = countdownSec,
            handoffPrompt = snapshot?.userPrompt?.takeIf { it.isNotBlank() }
                ?: "完成当前页面上的手动操作后，点「继续」交还相月。",
            failureTitle = failureTitle,
            failureDetail = failureDetail,
            pillKnot = pill.knot,
            pillBreathe = pill.breathe,
            pillLabel = pill.label,
            pillLabelShimmer = pill.shimmer,
            pillTone = pill.tone,
            pillMeta = pill.meta,
            edgeTabCountdown = if (scene == OverlayScene.CONFIRM && countdownSec != null) "$countdownSec" else null,
            announcement = announcement,
        )
    }

    /**
     * 快照尚未覆盖当前状态时补出唯一的活跃节点，保证线卡始终有线与结：
     * 等模型 / 看图时补「思考中」，组装工具参数时补「准备…」，待确认时把对应调用置为粗环态。
     */
    private fun synthesizeSteps(
        scene: OverlayScene,
        snapshot: TaskPanelSnapshot?,
        confirmation: ExecutionConfirmation?,
        continuing: Boolean,
        submitting: Boolean,
        nowMs: Long,
    ): List<TaskPanelStep> {
        val steps = (snapshot?.steps ?: emptyList()).toMutableList()
        val startedAt = snapshot?.startedAtMs?.takeIf { it > 0L } ?: nowMs
        fun synth(
            id: String,
            kind: TaskPanelStepKind,
            label: String,
            status: TaskPanelStepStatus,
            startedAtMs: Long,
            detail: String? = null,
        ) = TaskPanelStep(
            id = id,
            kind = kind,
            label = label,
            detail = detail,
            status = status,
            startedAtMs = startedAtMs,
            hasScreenshot = false,
        )

        if (steps.isEmpty()) {
            when (scene) {
                OverlayScene.RUNNING -> steps += synth(
                    "synth/run",
                    TaskPanelStepKind.TOOL,
                    if (submitting) "发送指令" else (snapshot?.status?.takeIf { it.isNotBlank() } ?: "正在处理"),
                    TaskPanelStepStatus.RUNNING,
                    startedAt,
                )
                OverlayScene.HANDOFF -> steps += synth(
                    "synth/handoff",
                    TaskPanelStepKind.WAITING_USER,
                    if (continuing) "正在交还控制" else "等你操作",
                    TaskPanelStepStatus.RUNNING,
                    snapshot?.pausedAtMs ?: nowMs,
                )
                OverlayScene.FAILED -> steps += synth(
                    "synth/fail",
                    TaskPanelStepKind.TOOL,
                    snapshot?.status?.takeIf { it.isNotBlank() } ?: "执行步骤",
                    TaskPanelStepStatus.FAILED,
                    nowMs,
                    detail = snapshot?.failureTitle ?: "执行中断",
                )
                else -> Unit
            }
        }

        if (scene == OverlayScene.CONFIRM && confirmation != null) {
            val expectedId = "tool/${confirmation.toolCallId}"
            val confirmStep = TaskPanelStep(
                id = expectedId,
                kind = TaskPanelStepKind.TOOL,
                label = toolLabelForName(confirmation.toolName),
                toolName = confirmation.toolName,
                detail = confirmation.targetNodeLabel ?: confirmation.targetLabel ?: confirmation.summary,
                status = TaskPanelStepStatus.AWAITING_CONFIRMATION,
                startedAtMs = nowMs,
                hasScreenshot = false,
            )
            val index = steps.indexOfLast { it.id == expectedId }
            if (index >= 0) steps[index] = confirmStep else steps += confirmStep
        }

        val last = steps.lastOrNull()
        val lastIsLiveThinking = last?.kind == TaskPanelStepKind.THINKING && last.status == TaskPanelStepStatus.RUNNING
        if ((scene == OverlayScene.THINKING || scene == OverlayScene.OBSERVING) && !lastIsLiveThinking) {
            val observing = scene == OverlayScene.OBSERVING
            steps += synth(
                if (observing) "synth/looking" else "synth/thinking",
                TaskPanelStepKind.THINKING,
                if (observing) "正在看图…" else "思考中…",
                TaskPanelStepStatus.RUNNING,
                if (steps.isEmpty()) startedAt else nowMs,
            )
        }

        // 模型正在组装工具参数（尚未执行）时补一个「准备…」活跃结，避免丝线停在上一步看似卡住。
        val preparing = scene == OverlayScene.RUNNING && !submitting && snapshot?.phase == TaskPanelPhase.PREPARING_TOOL
        val tail = steps.lastOrNull()
        val tailIsRunningAction = tail != null &&
            (tail.kind == TaskPanelStepKind.TOOL || tail.kind == TaskPanelStepKind.WAITING_USER) &&
            tail.status == TaskPanelStepStatus.RUNNING
        if (preparing && !tailIsRunningAction) {
            steps += synth(
                "synth/prepare",
                TaskPanelStepKind.TOOL,
                snapshot.status.takeIf { it.isNotBlank() } ?: "正在准备工具调用",
                TaskPanelStepStatus.RUNNING,
                0L,
            )
        }
        return steps
    }

    private fun buildPill(
        scene: OverlayScene,
        timeline: OverlayTimeline,
        responding: Boolean,
        stepCount: Int,
        elapsedSec: Long,
        countdownSec: Long?,
    ): PillSpec {
        val clock = OverlayTimelineText.clock(elapsedSec)
        val stepsMeta = if (stepCount > 0) "$stepCount 步" else ""
        return when (scene) {
            OverlayScene.THINKING -> PillSpec(KnotKind.THINK_LIVE, true, "思考中…", true, BadgeTone.INK, clock)
            OverlayScene.OBSERVING -> PillSpec(KnotKind.THINK_LIVE, true, "正在看图…", true, BadgeTone.INK, clock)
            OverlayScene.RUNNING -> if (responding) {
                PillSpec(KnotKind.THINK_LIVE, true, "正在回复…", true, BadgeTone.INK, clock)
            } else {
                val current = timeline.items.lastOrNull { it is StepItem } as? StepItem
                val action = current?.let {
                    if (it.detail.isNotBlank()) "${shortVerb(it.label)}${it.detail}" else it.label
                } ?: "运行中"
                PillSpec(KnotKind.RUN, true, action, false, BadgeTone.INK, clock)
            }
            OverlayScene.CONFIRM -> PillSpec(
                KnotKind.RING,
                true,
                "等你确认",
                false,
                BadgeTone.ACCENT,
                countdownSec?.let { "$it 秒" } ?: "",
            )
            OverlayScene.HANDOFF -> PillSpec(KnotKind.USER, false, "等你操作 · 点开继续", false, BadgeTone.INK, "")
            OverlayScene.DONE -> PillSpec(KnotKind.DONE_DOT, false, "已完成", false, BadgeTone.READY, stepsMeta)
            OverlayScene.STOPPED -> PillSpec(KnotKind.START_MUTED, false, "已停止", false, BadgeTone.MUTED, stepsMeta)
            OverlayScene.FAILED -> PillSpec(KnotKind.FAIL, false, "已中断", false, BadgeTone.ERR, "")
        }
    }

    private fun shortVerb(label: String): String = when (label) {
        "点击控件" -> "点击"
        "滚动界面" -> "滚动"
        "输入文本" -> "输入"
        else -> "$label "
    }

    private fun extractConfirmationParams(confirmation: ExecutionConfirmation): List<ConfirmationParamRow> {
        val rows = mutableListOf<ConfirmationParamRow>()
        val args = confirmation.arguments
        val pkg = confirmation.targetPackageName ?: (args["packageName"] as? String)
        if (!pkg.isNullOrBlank()) rows.add(ConfirmationParamRow("应用", pkg))

        val nodeLabel = confirmation.targetNodeLabel ?: confirmation.targetLabel?.takeIf { it != pkg }
        if (!nodeLabel.isNullOrBlank()) rows.add(ConfirmationParamRow("控件", nodeLabel))

        val pt = confirmation.targetPoint
        val bounds = confirmation.targetBounds
        val coordText = when {
            pt != null && pt.size >= 2 -> "${pt[0]}, ${pt[1]}"
            bounds != null && bounds.size == 4 -> "${(bounds[0] + bounds[2]) / 2}, ${(bounds[1] + bounds[3]) / 2}"
            else -> null
        }
        if (coordText != null) rows.add(ConfirmationParamRow("坐标", coordText))

        val textArg = (args["text"] as? String)?.trim()
        if (!textArg.isNullOrBlank()) rows.add(ConfirmationParamRow("文本", textArg.take(64)))

        val direction = args["direction"] as? String
        if (!direction.isNullOrBlank()) {
            rows.add(ConfirmationParamRow("方向", if (direction == "forward") "向下滚动" else "向上滚动"))
        }

        val cmd = (args["command"] as? String)?.trim()
        if (!cmd.isNullOrBlank()) rows.add(ConfirmationParamRow("命令", cmd.take(80)))

        if (rows.isEmpty()) {
            val actions = args["actions"] as? List<*>
            if (actions != null && actions.isNotEmpty()) {
                rows.add(ConfirmationParamRow("动作", "${actions.size} 步手势"))
            } else {
                rows.add(ConfirmationParamRow("工具", toolLabelForName(confirmation.toolName)))
            }
        }
        return rows.take(4)
    }

    fun toolLabelForName(toolName: String?): String = when (toolName) {
        "open_app" -> "打开应用"
        "inspect_ui" -> "读取界面控件"
        "click_node" -> "点击控件"
        "scroll" -> "滚动界面"
        "input_text" -> "输入文本"
        "capture_screen" -> "截图观察"
        "perform_gestures" -> "执行手势组合"
        "wait_for_user" -> "等你操作"
        "shell" -> "执行命令"
        "android_shell" -> "Android Shell"
        "list_apps" -> "获取应用列表"
        else -> toolName ?: "执行动作"
    }

    fun formatDuration(durationMs: Long?): String {
        if (durationMs == null || durationMs < 0L) return ""
        val sec = durationMs / 1000.0
        return String.format(Locale.US, "%.1f 秒", sec)
    }

    private fun computeElapsedSeconds(startedAtMs: Long, nowMs: Long): Long =
        if (startedAtMs > 0L) ((nowMs - startedAtMs).coerceAtLeast(0L) / 1000L) else 0L

    private data class PillSpec(
        val knot: KnotKind,
        val breathe: Boolean,
        val label: String,
        val shimmer: Boolean,
        val tone: BadgeTone,
        val meta: String,
    )
}
