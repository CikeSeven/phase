package app.xiangyue.phase.accessibility

import app.xiangyue.phase.bridge.TaskPanelPhase
import app.xiangyue.phase.bridge.TaskPanelSnapshot
import app.xiangyue.phase.bridge.TaskPanelStepStatus
import app.xiangyue.phase.bridge.TaskPanelTerminalState
import kotlin.math.roundToInt

/** Presentation only. A continuation identifies exactly one Dart tool call. */
class TaskPanelSession {
    var runId: String? = null
        private set
    var snapshot: TaskPanelSnapshot? = null
        private set
    var finished = false
        private set
    var continuing = false
        private set

    /** 本轮收口时刻：线卡终态「用时」以此为终点，不随之后的重绘继续增长。 */
    var finishedAtMs: Long? = null
        private set
    val waitingForUser get() = !finished && snapshot?.waitingToolCallId != null

    fun begin(id: String) {
        if (runId == id && !finished) return
        clear()
        runId = id
    }

    fun update(value: TaskPanelSnapshot) {
        if (runId != value.runId || finished) return
        if (snapshot?.waitingToolCallId != value.waitingToolCallId) continuing = false
        snapshot = value.copy(
            status = value.status.take(100),
            messages = value.messages.takeLast(6).map { it.copy(label = it.label.take(100), text = it.text.takeLast(481)) },
            userPrompt = value.userPrompt?.take(500),
            taskTitle = value.taskTitle?.take(120),
            // 与 Dart 侧 TaskActivity.maxSteps 一致：正文片段与思考、工具同列。
            steps = value.steps?.takeLast(MAX_STEPS),
            failureTitle = value.failureTitle?.take(100),
            failureDetail = value.failureDetail?.take(400),
        )
    }

    fun takeContinue(id: String, callId: String): Boolean {
        if (id != runId || !waitingForUser || continuing || snapshot?.waitingToolCallId != callId) return false
        continuing = true
        return true
    }

    /**
     * 结束本轮时按调用方指示决定是否保留终态摘要（已完成 / 已停止 / 已中断）：
     * - 应用在后台或正在悬浮窗追问时保留终态，供线卡呈现结果并支持继续追问；
     * - 应用已处于前台且无待提交追问时直接清空，避免后续切到其他应用时误弹旧任务悬浮窗。
     */
    fun finishOrClear(
        id: String,
        retainTerminal: Boolean,
        terminalState: TaskPanelTerminalState? = null,
        failureTitle: String? = null,
        failureDetail: String? = null,
    ): Boolean {
        if (id != runId) return false
        if (!retainTerminal) {
            clear()
            return true
        }
        finish(id, terminalState, failureTitle, failureDetail)
        return false
    }

    /** 结束本轮并保留有界终态摘要，直至用户关闭、回到相月前台或开启新设备任务时清空。 */
    fun finish(
        id: String,
        terminalState: TaskPanelTerminalState? = null,
        failureTitle: String? = null,
        failureDetail: String? = null,
    ) {
        if (id != runId) return
        finished = true
        finishedAtMs = System.currentTimeMillis()
        continuing = false
        val current = snapshot
        val resolvedTerminal = when {
            terminalState != null && terminalState != TaskPanelTerminalState.RUNNING -> terminalState
            current != null && current.terminalState != TaskPanelTerminalState.RUNNING -> current.terminalState
            else -> TaskPanelTerminalState.COMPLETED
        }
        snapshot = if (current != null) {
            val finalizedSteps = current.steps?.map { step ->
                if (step.status == TaskPanelStepStatus.RUNNING ||
                    step.status == TaskPanelStepStatus.AWAITING_CONFIRMATION
                ) {
                    step.copy(
                        status = when (resolvedTerminal) {
                            TaskPanelTerminalState.STOPPED -> TaskPanelStepStatus.CANCELLED
                            TaskPanelTerminalState.FAILED -> TaskPanelStepStatus.FAILED
                            else -> TaskPanelStepStatus.SUCCEEDED
                        },
                    )
                } else {
                    step
                }
            }
            current.copy(
                waitingToolCallId = null,
                pausedAtMs = null,
                observingCapture = false,
                steps = finalizedSteps,
                terminalState = resolvedTerminal,
                failureTitle = failureTitle ?: current.failureTitle,
                failureDetail = failureDetail ?: current.failureDetail,
            )
        } else {
            TaskPanelSnapshot(
                runId = id,
                phase = TaskPanelPhase.WAITING_MODEL,
                status = when (resolvedTerminal) {
                    TaskPanelTerminalState.STOPPED -> "已停止"
                    TaskPanelTerminalState.FAILED -> "已中断"
                    else -> "已完成"
                },
                messages = emptyList(),
                stepCount = 0L,
                startedAtMs = 0L,
                terminalState = resolvedTerminal,
                failureTitle = failureTitle,
                failureDetail = failureDetail,
                observingCapture = false,
            )
        }
    }

    fun dismiss(id: String): Boolean {
        if (runId != id || !finished) return false
        clear()
        return true
    }

    /** 清理已结束的终态面板（运行中任务不受影响），供回到相月前台时统一收口。 */
    fun dismissFinished(): Boolean {
        if (runId == null || !finished) return false
        clear()
        return true
    }

    fun clear() { runId = null; snapshot = null; finished = false; continuing = false; finishedAtMs = null }

    private companion object {
        const val MAX_STEPS = 80
    }
}

/** Normalized vertical position survives expansion, rotation and temporary hiding for capture. */
class TaskPanelPosition {
    var right = true
        private set
    private var fraction = 0.35f

    fun place(width: Int, height: Int, panelWidth: Int, panelHeight: Int): Pair<Int, Int> {
        val x = if (right) (width - panelWidth).coerceAtLeast(0) else 0
        return x to (height * fraction).roundToInt().coerceIn(0, (height - panelHeight).coerceAtLeast(0))
    }

    fun dock(x: Int, y: Int, width: Int, height: Int, panelWidth: Int, panelHeight: Int) {
        right = x + panelWidth / 2 >= width / 2
        if (height > 0) fraction = y.coerceIn(0, (height - panelHeight).coerceAtLeast(0)).toFloat() / height
    }
}

/** The actual touchable window, not a full-screen animation surface. */
data class TaskPanelFrame(val x: Int, val y: Int, val width: Int, val height: Int) {
    fun towards(target: TaskPanelFrame, progress: Float): TaskPanelFrame {
        val t = progress.coerceIn(0f, 1f)
        fun mix(a: Int, b: Int) = (a + (b - a) * t).roundToInt()
        return TaskPanelFrame(mix(x, target.x), mix(y, target.y), mix(width, target.width), mix(height, target.height))
    }
}
