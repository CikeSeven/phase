package app.xiangyue.phase.execution

import app.xiangyue.phase.bridge.LiveIslandConfirmation
import app.xiangyue.phase.bridge.LiveIslandPhase
import app.xiangyue.phase.bridge.LiveIslandRunSnapshot
import app.xiangyue.phase.bridge.LiveIslandSegmentKind
import kotlin.math.max

internal enum class LiveIslandMarker {
    DIAMOND,
    CONFIRM_POINT,
    DONE_CHECK,
}

internal enum class LiveIslandActionKind {
    STOP,
    NEXT,
    OPEN,
    APPROVE,
    REJECT,
    DETAIL,
    TAKEOVER,
    VIEW,
}

internal data class LiveIslandActionSpec(
    val kind: LiveIslandActionKind,
    val label: String,
    val runId: String,
    val conversationId: String,
    val toolCallId: String? = null,
    val authRequired: Boolean = false,
)

internal data class LiveIslandRenderModel(
    val primaryRunId: String,
    val primaryConversationId: String,
    val primaryToolCallId: String?,
    val phase: LiveIslandPhase,
    val chipText: String,
    val subText: String,
    val contentTitle: String,
    val contentText: String,
    val publicText: String,
    val segments: List<LiveIslandSegmentKind>,
    val marker: LiveIslandMarker,
    val actions: List<LiveIslandActionSpec>,
    val shouldAlertOnce: Boolean,
    val isSpotlightTerminal: Boolean,
)

internal data class LiveIslandCompletedHandoff(
    val runId: String,
    val conversationId: String,
    val title: String,
    val body: String,
)

internal data class LiveIslandDecision(
    val render: LiveIslandRenderModel?,
    val nextTimerDelayMs: Long?,
    val handoffCompleted: List<LiveIslandCompletedHandoff> = emptyList(),
)

/**
 * 纯决策状态机：管理灵动岛（Android 16+ Live Updates）的准入、多会话合并、
 * 确认排队、实时上岛、4 秒完成态停留与划掉抑制。
 *
 * 职责边界：
 * - 输入：开关态、前后台切换、会话运行快照、用户切项/划掉/打开会话事件与时钟值。
 * - 输出：单一 [LiveIslandRenderModel]（或 null 表示不升格）、下一次定时回调延迟与待转交通知列表。
 * - 副作用：无系统 API 调用，完全支持 JVM 确定性单元测试。
 *
 * 为什么前台生成期间也保持活跃渲染：
 * Android 16+ / HyperOS 在用户开始上滑 Home 条时就会检查该包是否已有活跃岛，早于 Activity `onPause()`
 * 数百毫秒；仅在退后台后再发通知会导致上滑窗口无法直接缩入灵动岛而显得割裂。前台期间通过静默渠道保持
 * 活跃（且不触发确认弹窗提醒），空闲时不挂任何通知，从而既保证上滑原生入岛动画，又确保非生成态绝不上岛。
 */
internal class LiveIslandStateMachine {
    private data class QueuedConfirmation(
        val runId: String,
        val confirmation: LiveIslandConfirmation,
    )

    private data class CompletedSpotlight(
        val runId: String,
        val conversationId: String,
        val title: String,
        val primaryText: String,
        val secondaryText: String?,
        val durationMs: Long,
        val segments: List<LiveIslandSegmentKind>,
        val expiresAtMs: Long?,
    )

    private var enabled = true
    private var isForeground = true

    private val activeRuns = LinkedHashMap<String, LiveIslandRunSnapshot>()
    private val confirmationQueue = mutableListOf<QueuedConfirmation>()
    private val dismissedRunIds = mutableSetOf<String>()
    private val alertedConfirmationIds = mutableSetOf<String>()
    private val seenCompletedRunIds = mutableSetOf<String>()

    private var pinnedRunId: String? = null
    private var manualPinned = false
    private var completedSpotlight: CompletedSpotlight? = null

    fun isEnabled(): Boolean = enabled

    fun hasActiveSpotlight(): Boolean = completedSpotlight != null

    fun hasSpotlightOrSeenCompleted(runId: String): Boolean =
        completedSpotlight?.runId == runId || runId in seenCompletedRunIds

    fun latestSnapshot(runId: String): LiveIslandRunSnapshot? = activeRuns[runId]

    fun setEnabled(value: Boolean, nowMs: Long): LiveIslandDecision {
        enabled = value
        if (!value) {
            completedSpotlight?.let { seenCompletedRunIds.add(it.runId) }
            completedSpotlight = null
            return LiveIslandDecision(render = null, nextTimerDelayMs = null)
        }
        return evaluate(nowMs)
    }

    fun setForeground(foreground: Boolean, nowMs: Long): LiveIslandDecision {
        if (isForeground == foreground) return evaluate(nowMs)
        isForeground = foreground
        if (foreground) {
            // 回到相月前台时用户直接看到对话，立即收起完成态且不补发后台完成提醒。
            completedSpotlight?.let { seenCompletedRunIds.add(it.runId) }
            completedSpotlight = null
        }
        return evaluate(nowMs)
    }

    fun upsertRun(snapshot: LiveIslandRunSnapshot, nowMs: Long): LiveIslandDecision {
        val runId = snapshot.runId
        when (snapshot.phase) {
            LiveIslandPhase.COMPLETED -> {
                val prior = activeRuns.remove(runId)
                confirmationQueue.removeAll { it.runId == runId }
                if (pinnedRunId == runId) {
                    pinnedRunId = null
                    manualPinned = false
                }
                val dismissed = dismissedRunIds.remove(runId)
                if (isForeground) {
                    seenCompletedRunIds.add(runId)
                    return evaluate(nowMs)
                }
                val canSpotlight = enabled && !dismissed && prior != null
                if (!canSpotlight) {
                    val handoff = if (seenCompletedRunIds.add(runId)) {
                        listOf(
                            LiveIslandCompletedHandoff(
                                runId = runId,
                                conversationId = snapshot.conversationId,
                                title = normalizedTitle(snapshot.title),
                                body = snapshot.primaryText.trim(),
                            ),
                        )
                    } else {
                        emptyList()
                    }
                    return evaluate(nowMs, extraHandoffs = handoff)
                }
                // 已上岛展示完成态时，不再重复弹出常规完成横幅通知。
                // 单会话完成态常驻在岛上直到用户点击查看、回到前台或划掉；
                // 若仍有其他运行中的会话，完成态展示 4 秒后把岛交还给剩余任务。
                completedSpotlight?.let { seenCompletedRunIds.add(it.runId) }
                val effectiveStartedAt = if (snapshot.startedAtMs > 0L) snapshot.startedAtMs else prior.startedAtMs
                val duration = snapshot.durationMs
                    ?: max(0L, nowMs - effectiveStartedAt).takeIf { effectiveStartedAt > 0L }
                    ?: 0L
                val secondary = snapshot.secondaryText?.trim()?.takeIf { it.isNotEmpty() }
                    ?: prior.secondaryText?.trim()?.takeIf { it.isNotEmpty() }
                val hasRemainingRuns = eligibleActiveRuns().isNotEmpty()
                completedSpotlight = CompletedSpotlight(
                    runId = runId,
                    conversationId = snapshot.conversationId,
                    title = normalizedTitle(snapshot.title),
                    primaryText = snapshot.primaryText.trim().ifEmpty { COMPLETED_FALLBACK_TEXT },
                    secondaryText = secondary,
                    durationMs = duration,
                    segments = snapshot.segments.ifEmpty { prior.segments },
                    expiresAtMs = if (hasRemainingRuns) nowMs + COMPLETED_HOLD_MS else null,
                )
                return evaluate(nowMs)
            }

            LiveIslandPhase.FAILED -> {
                // 中断会话立刻撤出岛，不再常驻；改由常规失败提醒承接。
                activeRuns.remove(runId)
                confirmationQueue.removeAll { it.runId == runId }
                dismissedRunIds.remove(runId)
                if (pinnedRunId == runId) {
                    pinnedRunId = null
                    manualPinned = false
                }
                return evaluate(nowMs)
            }

            LiveIslandPhase.THINKING,
            LiveIslandPhase.EXECUTING_TOOL,
            LiveIslandPhase.AWAITING_CONFIRMATION,
            LiveIslandPhase.OPERATING_DEVICE,
            -> {
                // 新活跃会话开始或继续推进时，收起此前常驻的旧完成态，把岛位让给当前任务。
                if (completedSpotlight != null && completedSpotlight?.expiresAtMs == null) {
                    seenCompletedRunIds.add(completedSpotlight!!.runId)
                    completedSpotlight = null
                }
                activeRuns[runId] = snapshot
                val confirm = snapshot.confirmation
                if (snapshot.phase == LiveIslandPhase.AWAITING_CONFIRMATION && confirm != null) {
                    val idx = confirmationQueue.indexOfFirst {
                        it.runId == runId && it.confirmation.toolCallId == confirm.toolCallId
                    }
                    if (idx >= 0) {
                        confirmationQueue[idx] = QueuedConfirmation(runId, confirm)
                    } else {
                        confirmationQueue.removeAll { it.runId == runId }
                        confirmationQueue.add(QueuedConfirmation(runId, confirm))
                    }
                } else {
                    confirmationQueue.removeAll { it.runId == runId }
                }
                return evaluate(nowMs)
            }
        }
    }

    /**
     * 结束运行槽位（例如 [ExecutionCoordinator.endRun]）。
     * 若刚刚进入 4 秒完成态停留，保留 [completedSpotlight]；用户主动停止则传 [stoppedByUser] = true 一并清除。
     */
    fun removeRun(runId: String, nowMs: Long, stoppedByUser: Boolean = false): LiveIslandDecision {
        activeRuns.remove(runId)
        confirmationQueue.removeAll { it.runId == runId }
        dismissedRunIds.remove(runId)
        if (pinnedRunId == runId) {
            pinnedRunId = null
            manualPinned = false
        }
        if (stoppedByUser && completedSpotlight?.runId == runId) {
            seenCompletedRunIds.add(runId)
            completedSpotlight = null
        }
        return evaluate(nowMs)
    }

    fun cycleNext(nowMs: Long): LiveIslandDecision {
        val eligible = eligibleActiveRuns()
        if (eligible.size < 2 || eligibleConfirmations().isNotEmpty()) {
            return evaluate(nowMs)
        }
        val currentPrimary = selectActivePrimary(eligible)?.runId
        val idx = eligible.indexOfFirst { it.runId == currentPrimary }
        val next = eligible[(idx + 1) % eligible.size]
        pinnedRunId = next.runId
        manualPinned = true
        return evaluate(nowMs)
    }

    /** 用户通过系统划掉实时动态：本回合内的所有活跃会话不再重新请求升格。 */
    fun onUserDismissed(nowMs: Long): LiveIslandDecision {
        dismissedRunIds.addAll(activeRuns.keys)
        completedSpotlight?.let { seenCompletedRunIds.add(it.runId) }
        completedSpotlight = null
        return LiveIslandDecision(render = null, nextTimerDelayMs = null)
    }

    fun clearConversation(conversationId: String, nowMs: Long): LiveIslandDecision {
        val trimmed = conversationId.trim()
        if (trimmed.isNotEmpty() && completedSpotlight?.conversationId == trimmed) {
            seenCompletedRunIds.add(completedSpotlight!!.runId)
            completedSpotlight = null
        }
        return evaluate(nowMs)
    }

    fun onTimerTick(nowMs: Long): LiveIslandDecision = evaluate(nowMs)

    fun evaluate(
        nowMs: Long,
        extraHandoffs: List<LiveIslandCompletedHandoff> = emptyList(),
    ): LiveIslandDecision {
        val handoffs = extraHandoffs.toMutableList()
        val spotlight = completedSpotlight
        val expiresAt = spotlight?.expiresAtMs
        if (spotlight != null && expiresAt != null && nowMs >= expiresAt) {
            completedSpotlight = null
            seenCompletedRunIds.add(spotlight.runId)
        }

        if (!enabled) {
            return LiveIslandDecision(render = null, nextTimerDelayMs = null, handoffCompleted = handoffs)
        }

        val eligibleRuns = eligibleActiveRuns()
        val eligibleConfirms = eligibleConfirmations()
        val activeSpotlight = if (isForeground) null else completedSpotlight

        if (eligibleRuns.isEmpty() && activeSpotlight == null) {
            return LiveIslandDecision(render = null, nextTimerDelayMs = null, handoffCompleted = handoffs)
        }

        val nextDelay = activeSpotlight?.expiresAtMs?.let { max(1L, it - nowMs) }

        if (eligibleConfirms.isNotEmpty()) {
            return LiveIslandDecision(
                render = buildConfirmationModel(eligibleConfirms, eligibleRuns, nowMs),
                nextTimerDelayMs = nextDelay,
                handoffCompleted = handoffs,
            )
        }

        if (activeSpotlight != null) {
            return LiveIslandDecision(
                render = buildCompletedModel(activeSpotlight, eligibleRuns),
                nextTimerDelayMs = nextDelay,
                handoffCompleted = handoffs,
            )
        }

        val primary = selectActivePrimary(eligibleRuns)
            ?: return LiveIslandDecision(render = null, nextTimerDelayMs = null, handoffCompleted = handoffs)
        return LiveIslandDecision(
            render = buildActiveModel(primary, eligibleRuns),
            nextTimerDelayMs = null,
            handoffCompleted = handoffs,
        )
    }

    private fun eligibleActiveRuns(): List<LiveIslandRunSnapshot> =
        activeRuns.values.filter { it.runId !in dismissedRunIds }

    private fun eligibleConfirmations(): List<QueuedConfirmation> =
        confirmationQueue.filter { it.runId !in dismissedRunIds && activeRuns.containsKey(it.runId) }

    private fun selectActivePrimary(eligible: List<LiveIslandRunSnapshot>): LiveIslandRunSnapshot? {
        if (eligible.isEmpty()) return null
        val pinned = pinnedRunId?.let { id -> eligible.firstOrNull { it.runId == id } }
        if (manualPinned && pinned != null) {
            return pinned
        }
        val highestTier = eligible.maxOf { phasePriority(it.phase) }
        if (pinned != null && phasePriority(pinned.phase) == highestTier) {
            return pinned
        }
        val chosen = eligible.first { phasePriority(it.phase) == highestTier }
        pinnedRunId = chosen.runId
        manualPinned = false
        return chosen
    }

    private fun buildConfirmationModel(
        confirms: List<QueuedConfirmation>,
        eligibleRuns: List<LiveIslandRunSnapshot>,
        nowMs: Long,
    ): LiveIslandRenderModel {
        val head = confirms.first()
        val run = activeRuns[head.runId]!!
        val confirm = head.confirmation
        val totalConfirms = confirms.size
        val others = eligibleRuns.filter { it.runId != run.runId }

        val chipText = if (totalConfirms > 1) "${totalConfirms}项待确认" else "待确认"
        val subText = when {
            totalConfirms > 1 -> "1 / $totalConfirms"
            others.isNotEmpty() -> "等你确认 · 另 ${others.size} 项"
            else -> "等你确认"
        }
        val toolLabel = confirm.toolLabel.trim().ifEmpty { "需要确认" }
        val sessionTitle = normalizedTitle(run.title)
        val contentTitle = "$toolLabel · $sessionTitle"

        val line1 = confirm.summary.trim().ifEmpty { "等待你确认此操作" }
        val line2 = when {
            totalConfirms > 1 -> {
                val second = confirms[1]
                val secondRun = activeRuns[second.runId]
                val secondTitle = normalizedTitle(secondRun?.title ?: "")
                val secondSummary = second.confirmation.summary.trim()
                    .ifEmpty { second.confirmation.toolLabel.trim() }
                val remaining = if (second.confirmation.expiresAtMs > nowMs) {
                    val sec = max(1L, (second.confirmation.expiresAtMs - nowMs + 999L) / 1000L)
                    " · 剩余 ${sec} 秒"
                } else {
                    ""
                }
                "排第 2：$secondTitle · $secondSummary$remaining"
            }

            others.isNotEmpty() -> formatOtherRunsLine(others)
            else -> null
        }

        // 前台期间用户正看着应用内确认底板，不在通知栏弹窗打扰，也不消耗首次提醒机会。
        val shouldAlert = !isForeground && alertedConfirmationIds.add(confirm.toolCallId)
        val actions = listOf(
            LiveIslandActionSpec(
                kind = LiveIslandActionKind.REJECT,
                label = "拒绝",
                runId = run.runId,
                conversationId = run.conversationId,
                toolCallId = confirm.toolCallId,
            ),
            LiveIslandActionSpec(
                kind = LiveIslandActionKind.APPROVE,
                label = "允许一次",
                runId = run.runId,
                conversationId = run.conversationId,
                toolCallId = confirm.toolCallId,
                authRequired = true,
            ),
            LiveIslandActionSpec(
                kind = LiveIslandActionKind.DETAIL,
                label = "详情",
                runId = run.runId,
                conversationId = run.conversationId,
                toolCallId = confirm.toolCallId,
            ),
        )

        return LiveIslandRenderModel(
            primaryRunId = run.runId,
            primaryConversationId = run.conversationId,
            primaryToolCallId = confirm.toolCallId,
            phase = LiveIslandPhase.AWAITING_CONFIRMATION,
            chipText = chipText,
            subText = subText,
            contentTitle = contentTitle,
            contentText = joinLines(line1, line2),
            publicText = if (totalConfirms > 1) "相月 · 待确认" else "相月 · 等你确认",
            segments = run.segments,
            marker = LiveIslandMarker.CONFIRM_POINT,
            actions = actions,
            shouldAlertOnce = shouldAlert,
            isSpotlightTerminal = false,
        )
    }

    private fun buildCompletedModel(
        spotlight: CompletedSpotlight,
        remainingRuns: List<LiveIslandRunSnapshot>,
    ): LiveIslandRenderModel {
        val durationText = "用时 ${formatDuration(spotlight.durationMs)}"
        val subText = if (remainingRuns.isNotEmpty()) {
            "$durationText · 另 ${remainingRuns.size} 项"
        } else {
            durationText
        }
        val line2 = if (remainingRuns.isNotEmpty()) {
            formatOtherRunsLine(remainingRuns)
        } else {
            spotlight.secondaryText
        }
        return LiveIslandRenderModel(
            primaryRunId = spotlight.runId,
            primaryConversationId = spotlight.conversationId,
            primaryToolCallId = null,
            phase = LiveIslandPhase.COMPLETED,
            chipText = "完成",
            subText = subText,
            contentTitle = spotlight.title,
            contentText = joinLines(spotlight.primaryText, line2),
            publicText = "相月 · 已完成",
            segments = spotlight.segments,
            marker = LiveIslandMarker.DONE_CHECK,
            actions = listOf(
                LiveIslandActionSpec(
                    kind = LiveIslandActionKind.VIEW,
                    label = "查看",
                    runId = spotlight.runId,
                    conversationId = spotlight.conversationId,
                ),
            ),
            shouldAlertOnce = false,
            isSpotlightTerminal = true,
        )
    }

    private fun buildActiveModel(
        primary: LiveIslandRunSnapshot,
        eligibleRuns: List<LiveIslandRunSnapshot>,
    ): LiveIslandRenderModel {
        val others = eligibleRuns.filter { it.runId != primary.runId }
        val step = max(1, primary.stepCount.toInt())
        val chipText = when {
            eligibleRuns.size > 1 -> "${eligibleRuns.size}项运行"
            primary.phase == LiveIslandPhase.OPERATING_DEVICE -> "操作中"
            primary.phase == LiveIslandPhase.EXECUTING_TOOL -> "第${step}步"
            else -> "思考中"
        }
        val baseSub = when (primary.phase) {
            LiveIslandPhase.OPERATING_DEVICE,
            LiveIslandPhase.EXECUTING_TOOL,
            -> "第 $step 步"
            else -> "思考中"
        }
        val subText = if (others.isNotEmpty()) "$baseSub · 另 ${others.size} 项" else baseSub
        val line1 = primary.primaryText.trim().ifEmpty {
            when (primary.phase) {
                LiveIslandPhase.OPERATING_DEVICE -> "正在操作手机"
                LiveIslandPhase.EXECUTING_TOOL -> "正在执行步骤"
                else -> "正在思考"
            }
        }
        val line2 = if (others.isNotEmpty()) {
            formatOtherRunsLine(others)
        } else {
            primary.secondaryText?.trim()?.takeIf { it.isNotEmpty() }
        }
        val actions = if (primary.phase == LiveIslandPhase.OPERATING_DEVICE) {
            buildList {
                add(
                    LiveIslandActionSpec(
                        kind = LiveIslandActionKind.TAKEOVER,
                        label = "接管",
                        runId = primary.runId,
                        conversationId = primary.conversationId,
                    ),
                )
                if (others.isNotEmpty()) {
                    add(
                        LiveIslandActionSpec(
                            kind = LiveIslandActionKind.NEXT,
                            label = "下一项",
                            runId = primary.runId,
                            conversationId = primary.conversationId,
                        ),
                    )
                }
                add(
                    LiveIslandActionSpec(
                        kind = LiveIslandActionKind.STOP,
                        label = "停止",
                        runId = primary.runId,
                        conversationId = primary.conversationId,
                    ),
                )
            }
        } else {
            buildList {
                add(
                    LiveIslandActionSpec(
                        kind = LiveIslandActionKind.STOP,
                        label = "停止",
                        runId = primary.runId,
                        conversationId = primary.conversationId,
                    ),
                )
                if (others.isNotEmpty()) {
                    add(
                        LiveIslandActionSpec(
                            kind = LiveIslandActionKind.NEXT,
                            label = "下一项",
                            runId = primary.runId,
                            conversationId = primary.conversationId,
                        ),
                    )
                }
                add(
                    LiveIslandActionSpec(
                        kind = LiveIslandActionKind.OPEN,
                        label = "打开",
                        runId = primary.runId,
                        conversationId = primary.conversationId,
                    ),
                )
            }
        }
        val publicText = when {
            eligibleRuns.size > 1 -> "相月 · ${eligibleRuns.size} 项运行"
            primary.phase == LiveIslandPhase.OPERATING_DEVICE -> "相月 · 正在操作手机"
            primary.phase == LiveIslandPhase.EXECUTING_TOOL -> "相月 · 运行中 · 第 $step 步"
            else -> "相月 · 运行中"
        }
        return LiveIslandRenderModel(
            primaryRunId = primary.runId,
            primaryConversationId = primary.conversationId,
            primaryToolCallId = null,
            phase = primary.phase,
            chipText = chipText,
            subText = subText,
            contentTitle = normalizedTitle(primary.title),
            contentText = joinLines(line1, line2),
            publicText = publicText,
            segments = primary.segments,
            marker = LiveIslandMarker.DIAMOND,
            actions = actions,
            shouldAlertOnce = false,
            isSpotlightTerminal = false,
        )
    }

    private fun formatOtherRunsLine(others: List<LiveIslandRunSnapshot>): String {
        val entries = others.joinToString("，") { run ->
            val title = normalizedTitle(run.title)
            val status = when (run.phase) {
                LiveIslandPhase.AWAITING_CONFIRMATION -> "待确认"
                LiveIslandPhase.OPERATING_DEVICE,
                LiveIslandPhase.EXECUTING_TOOL,
                -> "第 ${max(1, run.stepCount.toInt())} 步"
                else -> "思考中"
            }
            "$title · $status"
        }
        return "另 ${others.size} 项：$entries"
    }

    companion object {
        const val COMPLETED_HOLD_MS = 4_000L
        const val COMPLETED_FALLBACK_TEXT = "已生成新内容"

        private fun phasePriority(phase: LiveIslandPhase): Int = when (phase) {
            LiveIslandPhase.AWAITING_CONFIRMATION -> 4
            LiveIslandPhase.OPERATING_DEVICE -> 3
            LiveIslandPhase.EXECUTING_TOOL -> 2
            LiveIslandPhase.THINKING -> 1
            LiveIslandPhase.COMPLETED,
            LiveIslandPhase.FAILED,
            -> 0
        }

        private fun normalizedTitle(raw: String): String =
            raw.trim().ifEmpty { MessageAlertDispatcher.DEFAULT_CONVERSATION_TITLE }

        private fun joinLines(line1: String, line2: String?): String =
            if (line2.isNullOrBlank()) line1 else "$line1\n$line2"

        internal fun formatDuration(durationMs: Long): String {
            val totalSeconds = max(1L, (durationMs + 500L) / 1000L)
            val hours = totalSeconds / 3600L
            val minutes = (totalSeconds % 3600L) / 60L
            val seconds = totalSeconds % 60L
            return when {
                hours > 0L -> "${hours} 小时 ${minutes} 分"
                minutes > 0L -> "${minutes} 分 ${seconds} 秒"
                else -> "${seconds} 秒"
            }
        }
    }
}
