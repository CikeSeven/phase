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
}

data class OverlayStepRow(
    val id: String,
    val knot: KnotKind,
    val breathe: Boolean,
    val topLine: ThreadSegmentStyle,
    val bottomLine: ThreadSegmentStyle,
    val label: String,
    val labelMuted: Boolean = false,
    val labelBold: Boolean = false,
    val labelShimmer: Boolean = false,
    val detail: String = "",
    val meta: String = "",
    val metaTone: MetaTone = MetaTone.INK2,
    val showThumb: Boolean = false,
    val screenshotPath: String? = null,
)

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
    val rows: List<OverlayStepRow>,
    val liveText: String?,
    val liveMuted: Boolean,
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
 * 将跨平台快照、待确认项与实时时钟转换为严格对齐设计稿的线卡/结扣/小签模型。
 */
object OverlayStateModelBuilder {
    private const val MAX_VISIBLE_ROWS = 5

    fun build(
        snapshot: TaskPanelSnapshot?,
        confirmation: ExecutionConfirmation?,
        finished: Boolean,
        continuing: Boolean,
        submitting: Boolean,
        nowMs: Long,
        fallbackAppName: String? = null,
        fallbackPackageName: String? = null,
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

        val active = scene in setOf(
            OverlayScene.THINKING,
            OverlayScene.OBSERVING,
            OverlayScene.RUNNING,
            OverlayScene.CONFIRM,
            OverlayScene.HANDOFF,
        )
        val ended = !active

        val stepCount = maxOf(snapshot?.stepCount?.toInt() ?: 0, snapshot?.steps?.size ?: 0)
        val elapsedSec = computeElapsedSeconds(snapshot?.startedAtMs ?: 0L, nowMs)
        val pausedSec = computeElapsedSeconds(snapshot?.pausedAtMs ?: 0L, nowMs)
        val countdownSec = confirmation?.takeIf { it.expiresAtMs > 0L }?.let {
            ((it.expiresAtMs - nowMs).coerceAtLeast(0L) + 999L) / 1000L
        }

        val (badgeText, badgeTone) = when (scene) {
            OverlayScene.THINKING -> "思考中" to BadgeTone.ACCENT
            OverlayScene.OBSERVING -> "观察中" to BadgeTone.ACCENT
            OverlayScene.RUNNING -> "运行中" to BadgeTone.ACCENT
            OverlayScene.CONFIRM -> "等你确认" to BadgeTone.ACCENT
            OverlayScene.HANDOFF -> "等你操作" to BadgeTone.INK
            OverlayScene.DONE -> "已完成" to BadgeTone.READY
            OverlayScene.STOPPED -> "已停止" to BadgeTone.MUTED
            OverlayScene.FAILED -> "已中断" to BadgeTone.ERR
        }

        val headerMeta = when (scene) {
            OverlayScene.HANDOFF -> {
                val prefix = if (stepCount > 0) "$stepCount 步 · " else ""
                "${prefix}已暂停 ${formatClock(pausedSec)}"
            }
            else -> {
                val clock = formatClock(elapsedSec)
                if (stepCount > 0) "$stepCount 步 · $clock" else clock
            }
        }

        val targetPackage = confirmation?.targetPackageName
            ?: snapshot?.targetPackageName
            ?: fallbackPackageName
        val targetAppName = snapshot?.targetAppName
            ?: fallbackAppName

        val rows = buildRows(
            scene = scene,
            snapshot = snapshot,
            confirmation = confirmation,
            stepCount = stepCount,
            countdownSec = countdownSec,
            continuing = continuing,
            submitting = submitting,
            nowMs = nowMs,
        )

        val live = resolveLiveText(scene, snapshot, stepCount)
        val confirmParams = if (scene == OverlayScene.CONFIRM && confirmation != null) {
            extractConfirmationParams(confirmation)
        } else {
            emptyList()
        }

        val (pillKnot, pillBreathe, pillLabel, pillShimmer, pillTone, pillMeta) = buildPill(
            scene = scene,
            rows = rows,
            stepCount = stepCount,
            elapsedSec = elapsedSec,
            countdownSec = countdownSec,
        )

        val currentStepLabel = rows.lastOrNull()?.label?.takeIf { it.isNotBlank() }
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
            ended = ended,
            rows = rows,
            liveText = live.first,
            liveMuted = live.second,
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
            pillKnot = pillKnot,
            pillBreathe = pillBreathe,
            pillLabel = pillLabel,
            pillLabelShimmer = pillShimmer,
            pillTone = pillTone,
            pillMeta = pillMeta,
            edgeTabCountdown = if (scene == OverlayScene.CONFIRM && countdownSec != null) "$countdownSec" else null,
            announcement = announcement,
        )
    }

    private fun buildRows(
        scene: OverlayScene,
        snapshot: TaskPanelSnapshot?,
        confirmation: ExecutionConfirmation?,
        stepCount: Int,
        countdownSec: Long?,
        continuing: Boolean,
        submitting: Boolean,
        nowMs: Long,
    ): List<OverlayStepRow> {
        val originalStepCount = snapshot?.steps?.size ?: 0
        val rawSteps = (snapshot?.steps ?: emptyList()).toMutableList()

        // 当快照尚未包含结构化步骤时，根据状态补出当下唯一的活跃/终态节点，确保线卡始终有线与结。
        if (rawSteps.isEmpty()) {
            when (scene) {
                OverlayScene.THINKING -> rawSteps.add(
                    TaskPanelStep(
                        id = "synth/think",
                        kind = TaskPanelStepKind.THINKING,
                        label = "思考中…",
                        status = TaskPanelStepStatus.RUNNING,
                        startedAtMs = snapshot?.startedAtMs ?: nowMs,
                        hasScreenshot = false,
                    ),
                )
                OverlayScene.OBSERVING -> rawSteps.add(
                    TaskPanelStep(
                        id = "synth/observe",
                        kind = TaskPanelStepKind.THINKING,
                        label = "正在看图…",
                        status = TaskPanelStepStatus.RUNNING,
                        startedAtMs = snapshot?.startedAtMs ?: nowMs,
                        hasScreenshot = false,
                    ),
                )
                OverlayScene.RUNNING -> rawSteps.add(
                    TaskPanelStep(
                        id = "synth/run",
                        kind = TaskPanelStepKind.TOOL,
                        label = if (submitting) "发送指令" else (snapshot?.status?.takeIf { it.isNotBlank() } ?: "正在处理"),
                        status = TaskPanelStepStatus.RUNNING,
                        startedAtMs = snapshot?.startedAtMs ?: nowMs,
                        hasScreenshot = false,
                    ),
                )
                OverlayScene.HANDOFF -> rawSteps.add(
                    TaskPanelStep(
                        id = "synth/handoff",
                        kind = TaskPanelStepKind.WAITING_USER,
                        label = if (continuing) "正在交还控制" else "等你操作",
                        status = TaskPanelStepStatus.RUNNING,
                        startedAtMs = snapshot?.pausedAtMs ?: nowMs,
                        hasScreenshot = false,
                    ),
                )
                OverlayScene.CONFIRM -> if (confirmation != null) {
                    rawSteps.add(
                        TaskPanelStep(
                            id = "tool/${confirmation.toolCallId}",
                            kind = TaskPanelStepKind.TOOL,
                            label = toolLabelForName(confirmation.toolName),
                            toolName = confirmation.toolName,
                            detail = confirmation.targetNodeLabel ?: confirmation.targetLabel ?: confirmation.summary,
                            status = TaskPanelStepStatus.AWAITING_CONFIRMATION,
                            startedAtMs = nowMs,
                            hasScreenshot = false,
                        ),
                    )
                }
                OverlayScene.FAILED -> rawSteps.add(
                    TaskPanelStep(
                        id = "synth/fail",
                        kind = TaskPanelStepKind.TOOL,
                        label = snapshot?.status?.takeIf { it.isNotBlank() } ?: "执行步骤",
                        detail = snapshot?.failureTitle ?: "执行中断",
                        status = TaskPanelStepStatus.FAILED,
                        startedAtMs = nowMs,
                        hasScreenshot = false,
                    ),
                )
                else -> {}
            }
        }

        // 若正在等你确认且列表末尾还不是该待确认调用，确保它在末尾呈粗环态。
        if (scene == OverlayScene.CONFIRM && confirmation != null) {
            val expectedId = "tool/${confirmation.toolCallId}"
            val idx = rawSteps.indexOfLast { it.id == expectedId }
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
            if (idx >= 0) rawSteps[idx] = confirmStep else rawSteps.add(confirmStep)
        }

        // 正在观察中（看图）且末尾是已完成的截图观察，自动衔接「正在看图…」活跃思考节点。
        if (scene == OverlayScene.OBSERVING) {
            val last = rawSteps.lastOrNull()
            if (last == null || last.kind != TaskPanelStepKind.THINKING || last.status != TaskPanelStepStatus.RUNNING) {
                rawSteps.add(
                    TaskPanelStep(
                        id = "synth/looking",
                        kind = TaskPanelStepKind.THINKING,
                        label = "正在看图…",
                        status = TaskPanelStepStatus.RUNNING,
                        startedAtMs = snapshot?.startedAtMs ?: nowMs,
                        hasScreenshot = false,
                    ),
                )
            }
        }

        // 正在等待模型思考且末尾没有进行中的思考节点，补出「思考中…」节点。
        if (scene == OverlayScene.THINKING) {
            val last = rawSteps.lastOrNull()
            if (last == null || last.kind != TaskPanelStepKind.THINKING || last.status != TaskPanelStepStatus.RUNNING) {
                rawSteps.add(
                    TaskPanelStep(
                        id = "synth/thinking",
                        kind = TaskPanelStepKind.THINKING,
                        label = "思考中…",
                        status = TaskPanelStepStatus.RUNNING,
                        startedAtMs = nowMs,
                        hasScreenshot = false,
                    ),
                )
            }
        }

        // 最多展示 5 行：已完成态末尾留 1 行给「本轮结束」，因此前置步骤最多占 4 行。
        val appendEndRow = scene == OverlayScene.DONE
        val maxStepSlots = if (appendEndRow) MAX_VISIBLE_ROWS - 1 else MAX_VISIBLE_ROWS
        val hiddenCountFromOverflow = (stepCount - originalStepCount).coerceAtLeast(0)
        val needFold = rawSteps.size > maxStepSlots || hiddenCountFromOverflow > 0

        val foldedCount: Int
        val foldedSummary: String
        val visibleSteps: List<TaskPanelStep>
        if (needFold) {
            val keepCount = (maxStepSlots - 1).coerceAtLeast(1)
            val cut = (rawSteps.size - keepCount).coerceAtLeast(0)
            val hidden = rawSteps.take(cut)
            foldedCount = hiddenCountFromOverflow + hidden.size
            foldedSummary = summarizeFoldedSteps(hidden)
            visibleSteps = rawSteps.drop(cut)
        } else {
            foldedCount = 0
            foldedSummary = ""
            visibleSteps = rawSteps
        }

        val isTerminal = scene in setOf(OverlayScene.DONE, OverlayScene.STOPPED, OverlayScene.FAILED)
        val isInterrupted = scene in setOf(OverlayScene.STOPPED, OverlayScene.FAILED)
        val activeRun = !isTerminal

        val draft = mutableListOf<DraftRow>()
        if (foldedCount > 0) {
            draft.add(
                DraftRow(
                    id = "fold/start",
                    knot = if (isInterrupted) KnotKind.START_MUTED else KnotKind.START,
                    breathe = false,
                    label = "前 $foldedCount 步",
                    labelMuted = true,
                    detail = foldedSummary,
                ),
            )
        }

        for (step in visibleSteps) {
            draft.add(mapStepToDraft(step, scene, activeRun, countdownSec, continuing, nowMs))
        }

        if (appendEndRow) {
            draft.add(
                DraftRow(
                    id = "terminal/end",
                    knot = KnotKind.END,
                    breathe = false,
                    label = "本轮结束",
                    labelMuted = true,
                ),
            )
        }

        // 计算每行的上下丝线段色彩（与 DESIGN.md §4 与设计稿完全一致）。
        val failIndex = draft.indexOfLast { it.knot == KnotKind.FAIL }
        val activeLastIndex = if (
            scene in setOf(OverlayScene.THINKING, OverlayScene.OBSERVING, OverlayScene.RUNNING, OverlayScene.CONFIRM)
        ) {
            draft.lastIndex
        } else {
            -1
        }

        return draft.mapIndexed { index, item ->
            val topLine = if (index == 0) {
                ThreadSegmentStyle.NONE
            } else {
                segmentBetween(index - 1, index, failIndex, activeLastIndex)
            }
            val bottomLine = if (index == draft.lastIndex) {
                ThreadSegmentStyle.NONE
            } else {
                segmentBetween(index, index + 1, failIndex, activeLastIndex)
            }
            OverlayStepRow(
                id = item.id,
                knot = item.knot,
                breathe = item.breathe,
                topLine = topLine,
                bottomLine = bottomLine,
                label = item.label,
                labelMuted = item.labelMuted,
                labelBold = item.labelBold,
                labelShimmer = item.labelShimmer,
                detail = item.detail,
                meta = item.meta,
                metaTone = item.metaTone,
                showThumb = item.showThumb,
                screenshotPath = item.screenshotPath,
            )
        }
    }

    private fun segmentBetween(
        upper: Int,
        lower: Int,
        failIndex: Int,
        activeLastIndex: Int,
    ): ThreadSegmentStyle = when {
        failIndex in 0..lower && lower >= failIndex -> ThreadSegmentStyle.DASH
        activeLastIndex >= 0 && lower == activeLastIndex -> ThreadSegmentStyle.ACCENT
        else -> ThreadSegmentStyle.THREAD
    }

    private fun mapStepToDraft(
        step: TaskPanelStep,
        scene: OverlayScene,
        activeRun: Boolean,
        countdownSec: Long?,
        continuing: Boolean,
        nowMs: Long,
    ): DraftRow {
        val elapsedSecText = formatDuration(step.durationMs ?: (if (step.startedAtMs > 0) (nowMs - step.startedAtMs).coerceAtLeast(0L) else null))
        return when (step.kind) {
            TaskPanelStepKind.THINKING -> {
                val isRunning = step.status == TaskPanelStepStatus.RUNNING && activeRun
                DraftRow(
                    id = step.id,
                    knot = if (isRunning) KnotKind.THINK_LIVE else KnotKind.THINK,
                    breathe = isRunning,
                    label = if (isRunning) {
                        if (scene == OverlayScene.OBSERVING) "正在看图…" else "思考中…"
                    } else {
                        "已思考"
                    },
                    labelShimmer = isRunning,
                    detail = if (isRunning) "" else (step.detail ?: ""),
                    meta = elapsedSecText,
                    metaTone = if (isRunning) MetaTone.ACCENT else MetaTone.INK2,
                )
            }
            TaskPanelStepKind.WAITING_USER -> {
                val isWaiting = step.status == TaskPanelStepStatus.RUNNING && scene == OverlayScene.HANDOFF
                DraftRow(
                    id = step.id,
                    knot = if (isWaiting) KnotKind.USER else if (activeRun) KnotKind.TOOL else KnotKind.TOOL_DONE,
                    breathe = false,
                    label = if (isWaiting && continuing) "正在交还控制" else "等你操作",
                    labelBold = isWaiting,
                    detail = step.detail ?: "",
                    meta = if (isWaiting) "" else elapsedSecText,
                )
            }
            TaskPanelStepKind.TOOL -> when (step.status) {
                TaskPanelStepStatus.AWAITING_CONFIRMATION -> DraftRow(
                    id = step.id,
                    knot = KnotKind.RING,
                    breathe = true,
                    label = step.label.ifBlank { toolLabelForName(step.toolName) },
                    labelBold = true,
                    detail = step.detail ?: "",
                    meta = countdownSec?.let { "剩余 $it 秒" } ?: "等你确认",
                    metaTone = MetaTone.COUNTDOWN_PILL,
                )
                TaskPanelStepStatus.RUNNING -> DraftRow(
                    id = step.id,
                    knot = KnotKind.RUN,
                    breathe = true,
                    label = step.label.ifBlank { toolLabelForName(step.toolName) },
                    detail = step.detail ?: "",
                    meta = elapsedSecText,
                    metaTone = MetaTone.ACCENT,
                )
                TaskPanelStepStatus.FAILED -> DraftRow(
                    id = step.id,
                    knot = KnotKind.FAIL,
                    breathe = false,
                    label = step.label.ifBlank { toolLabelForName(step.toolName) },
                    detail = step.detail ?: "",
                    meta = "已失败",
                    metaTone = MetaTone.ERR,
                )
                TaskPanelStepStatus.REJECTED -> DraftRow(
                    id = step.id,
                    knot = KnotKind.TOOL_MUTED,
                    breathe = false,
                    label = step.label.ifBlank { toolLabelForName(step.toolName) },
                    detail = step.detail ?: "",
                    meta = "已拒绝",
                )
                TaskPanelStepStatus.CANCELLED -> DraftRow(
                    id = step.id,
                    knot = KnotKind.TOOL_MUTED,
                    breathe = false,
                    label = step.label.ifBlank { toolLabelForName(step.toolName) },
                    detail = step.detail ?: "",
                    meta = "已取消",
                )
                TaskPanelStepStatus.SUCCEEDED -> DraftRow(
                    id = step.id,
                    knot = if (activeRun) KnotKind.TOOL else KnotKind.TOOL_DONE,
                    breathe = false,
                    label = step.label.ifBlank { toolLabelForName(step.toolName) },
                    detail = step.detail ?: "",
                    meta = elapsedSecText,
                    showThumb = step.hasScreenshot,
                    screenshotPath = step.screenshotPath,
                )
            }
        }
    }

    private fun resolveLiveText(
        scene: OverlayScene,
        snapshot: TaskPanelSnapshot?,
        stepCount: Int,
    ): Pair<String?, Boolean> {
        if (scene in setOf(OverlayScene.CONFIRM, OverlayScene.HANDOFF, OverlayScene.FAILED)) {
            return null to false
        }
        val messages = snapshot?.messages.orEmpty()
        val latestText = messages.lastOrNull { it.kind == TaskPanelMessageKind.TEXT && it.text.isNotBlank() }?.text?.trim()
        val latestReasoning = messages.lastOrNull { it.kind == TaskPanelMessageKind.REASONING && it.text.isNotBlank() }?.text?.trim()
        return when (scene) {
            OverlayScene.THINKING, OverlayScene.OBSERVING -> (latestReasoning ?: latestText) to true
            OverlayScene.RUNNING -> (latestText ?: latestReasoning) to (latestText == null)
            OverlayScene.DONE -> (latestText ?: "本轮操作已完成。") to false
            OverlayScene.STOPPED -> {
                val summary = if (stepCount > 0) {
                    "已停止。前 $stepCount 步的结果保留在会话里，可以换个说法继续。"
                } else {
                    "已停止。可以换个说法继续。"
                }
                summary to true
            }
            else -> null to false
        }
    }

    private fun buildPill(
        scene: OverlayScene,
        rows: List<OverlayStepRow>,
        stepCount: Int,
        elapsedSec: Long,
        countdownSec: Long?,
    ): PillSpec {
        val clock = formatClock(elapsedSec)
        val last = rows.lastOrNull()
        return when (scene) {
            OverlayScene.THINKING -> PillSpec(
                knot = KnotKind.THINK_LIVE,
                breathe = true,
                label = "思考中…",
                shimmer = true,
                tone = BadgeTone.INK,
                meta = clock,
            )
            OverlayScene.OBSERVING -> PillSpec(
                knot = KnotKind.THINK_LIVE,
                breathe = true,
                label = "正在看图…",
                shimmer = true,
                tone = BadgeTone.INK,
                meta = clock,
            )
            OverlayScene.RUNNING -> {
                val actionText = if (last != null) {
                    if (last.detail.isNotBlank()) "${shortVerb(last.label)}${last.detail}" else last.label
                } else {
                    "运行中"
                }
                PillSpec(
                    knot = KnotKind.RUN,
                    breathe = true,
                    label = actionText,
                    shimmer = false,
                    tone = BadgeTone.INK,
                    meta = clock,
                )
            }
            OverlayScene.CONFIRM -> PillSpec(
                knot = KnotKind.RING,
                breathe = true,
                label = "等你确认",
                shimmer = false,
                tone = BadgeTone.ACCENT,
                meta = countdownSec?.let { "$it 秒" } ?: "",
            )
            OverlayScene.HANDOFF -> PillSpec(
                knot = KnotKind.USER,
                breathe = false,
                label = "等你操作 · 点开继续",
                shimmer = false,
                tone = BadgeTone.INK,
                meta = "",
            )
            OverlayScene.DONE -> PillSpec(
                knot = KnotKind.DONE_DOT,
                breathe = false,
                label = "已完成",
                shimmer = false,
                tone = BadgeTone.READY,
                meta = if (stepCount > 0) "$stepCount 步" else "",
            )
            OverlayScene.STOPPED -> PillSpec(
                knot = KnotKind.START_MUTED,
                breathe = false,
                label = "已停止",
                shimmer = false,
                tone = BadgeTone.MUTED,
                meta = if (stepCount > 0) "$stepCount 步" else "",
            )
            OverlayScene.FAILED -> PillSpec(
                knot = KnotKind.FAIL,
                breathe = false,
                label = "已中断",
                shimmer = false,
                tone = BadgeTone.ERR,
                meta = "",
            )
        }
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

    private fun summarizeFoldedSteps(hidden: List<TaskPanelStep>): String {
        val labels = hidden.mapNotNull { step ->
            when (step.kind) {
                TaskPanelStepKind.THINKING -> null
                TaskPanelStepKind.WAITING_USER -> "手动操作"
                TaskPanelStepKind.TOOL -> when (step.toolName) {
                    "open_app" -> "打开应用"
                    "capture_screen" -> "截图"
                    "click_node" -> "点击"
                    "input_text" -> "输入"
                    "scroll" -> "滚动"
                    "perform_gestures" -> "手势"
                    "inspect_ui" -> "读界面"
                    else -> step.label.takeIf { it.isNotBlank() }
                }
            }
        }.distinct().take(3)
        return labels.joinToString(" · ")
    }

    private fun shortVerb(label: String): String = when (label) {
        "点击控件" -> "点击"
        "滚动界面" -> "滚动"
        "输入文本" -> "输入"
        else -> "$label "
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

    fun formatClock(seconds: Long): String {
        val clamped = seconds.coerceAtLeast(0L)
        val m = clamped / 60
        val s = clamped % 60
        return String.format(Locale.US, "%02d:%02d", m, s)
    }

    fun formatDuration(durationMs: Long?): String {
        if (durationMs == null || durationMs < 0L) return ""
        val sec = durationMs / 1000.0
        return String.format(Locale.US, "%.1f 秒", sec)
    }

    private fun computeElapsedSeconds(startedAtMs: Long, nowMs: Long): Long =
        if (startedAtMs > 0L) ((nowMs - startedAtMs).coerceAtLeast(0L) / 1000L) else 0L

    private data class DraftRow(
        val id: String,
        val knot: KnotKind,
        val breathe: Boolean,
        val label: String,
        val labelMuted: Boolean = false,
        val labelBold: Boolean = false,
        val labelShimmer: Boolean = false,
        val detail: String = "",
        val meta: String = "",
        val metaTone: MetaTone = MetaTone.INK2,
        val showThumb: Boolean = false,
        val screenshotPath: String? = null,
    )

    private data class PillSpec(
        val knot: KnotKind,
        val breathe: Boolean,
        val label: String,
        val shimmer: Boolean,
        val tone: BadgeTone,
        val meta: String,
    )
}
