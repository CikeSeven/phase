package app.xiangyue.phase.accessibility

import app.xiangyue.phase.bridge.TaskPanelStep
import app.xiangyue.phase.bridge.TaskPanelStepKind
import app.xiangyue.phase.bridge.TaskPanelStepStatus
import kotlin.math.max
import kotlin.math.roundToLong

/**
 * 悬浮线卡编排的工具分类与中文文案（与聊天页 `turn_choreography.dart` 的口径保持一致，
 * 摘要额外细分手机操作类别，便于小窗里一眼看清做了什么）。
 */
object OverlayTimelineText {
    /** 可聚为「查阅」行的轻量只读工具（与聊天页 `_inspectKindFor` 同集合）。 */
    private val inspectTools = setOf(
        "read_file", "list_files", "grep", "find", "system_info",
        "read_memory", "read_history", "read_skill", "task_list", "list_apps",
    )
    private val commandTools = setOf("shell", "android_shell", "root_device")
    private val substantiveTools = commandTools + setOf("edit_file", "write_file")

    fun isInspectTool(step: TaskPanelStep): Boolean =
        step.kind == TaskPanelStepKind.TOOL &&
            step.toolName in inspectTools &&
            (step.status == TaskPanelStepStatus.SUCCEEDED || step.status == TaskPanelStepStatus.RUNNING)

    /** 单个成功即可视为完成一个阶段的重量级工具（命令与文件改写）。 */
    fun isSubstantiveTool(toolName: String?): Boolean = toolName in substantiveTools

    fun stitchKindFor(step: TaskPanelStep): StitchKind {
        if (step.kind == TaskPanelStepKind.THINKING) return StitchKind.THINK
        when (step.status) {
            TaskPanelStepStatus.FAILED -> return StitchKind.FAIL
            TaskPanelStepStatus.REJECTED, TaskPanelStepStatus.CANCELLED -> return StitchKind.MUTE
            else -> Unit
        }
        if (step.kind == TaskPanelStepKind.WAITING_USER) return StitchKind.ACT
        return when (step.toolName) {
            "edit_file", "write_file", "write_memory" -> StitchKind.EDIT
            in inspectTools, "web_search", "web_fetch", "inspect_ui" -> StitchKind.READ
            else -> StitchKind.ACT
        }
    }

    /** 中文时长：`1 秒`、`42 秒`、`1 分 12 秒`（数字与单位间保留半角空格）。 */
    fun duration(ms: Long): String {
        val totalSeconds = max(1L, (ms / 1000.0).roundToLong())
        if (totalSeconds < 60) return "$totalSeconds 秒"
        val minutes = totalSeconds / 60
        val seconds = totalSeconds % 60
        return if (seconds == 0L) "$minutes 分" else "$minutes 分 $seconds 秒"
    }

    /** 运行中抬头时钟 `M:SS`。 */
    fun clock(seconds: Long): String {
        val clamped = seconds.coerceAtLeast(0L)
        return "${clamped / 60}:${(clamped % 60).toString().padStart(2, '0')}"
    }

    fun liveThinkingLabel(observing: Boolean, startedAtMs: Long, nowMs: Long): String {
        val base = if (observing) "正在看图…" else "思考中…"
        if (startedAtMs <= 0L) return base
        // 1s 节拍刷新，整数秒避免小数位逐秒跳变显得卡顿。
        return "$base ${((nowMs - startedAtMs).coerceAtLeast(0L)) / 1000L} 秒"
    }

    fun doneThinkingLabel(durationMs: Long?): String {
        if (durationMs == null) return "已思考"
        return "已思考 ${max(1L, (durationMs / 1000.0).roundToLong())} 秒"
    }

    /** 「查阅」聚合摘要（对标聊天页 `buildClusterSummary`）。 */
    fun clusterSummary(items: List<TaskPanelStep>): String {
        val done = items.filter { it.status != TaskPanelStepStatus.RUNNING }
        val source = done.ifEmpty { items }
        val parts = mutableListOf<String>()
        fun target(step: TaskPanelStep) = step.detail?.takeIf { it.isNotBlank() }

        val reads = source.filter { it.toolName == "read_file" }
        if (reads.size == 1) parts += target(reads.single())?.let { "读 $it" } ?: "读 1 个文件"
        if (reads.size > 1) parts += "读 ${reads.size} 个文件"
        source.filter { it.toolName == "list_files" }.forEach { parts += "列出 ${target(it) ?: "./"}" }
        val greps = source.filter { it.toolName == "grep" }
        if (greps.size == 1) parts += target(greps.single())?.let { "搜索 $it" } ?: "搜索内容"
        if (greps.size > 1) parts += "搜索 ${greps.size} 次"
        val finds = source.filter { it.toolName == "find" }
        if (finds.size == 1) parts += target(finds.single())?.let { "查找 $it" } ?: "查找文件"
        if (finds.size > 1) parts += "查找 ${finds.size} 次"
        val names = source.mapNotNull { it.toolName }.toSet()
        if ("system_info" in names) parts += "查看时区"
        if ("read_memory" in names) parts += "检索记忆"
        if ("read_history" in names) parts += "查阅历史"
        if ("read_skill" in names) parts += "读取 Skill"
        if ("task_list" in names) parts += "查看任务"
        if ("list_apps" in names) parts += "查看应用"
        return if (parts.isEmpty()) "…" else parts.joinToString("，")
    }

    /** 本轮结束后的针脚汇总文案与失败恢复提示（对标聊天页 `_summarizeTurn`）。 */
    fun turnSummary(steps: List<TaskPanelStep>): Pair<String, String?> {
        val counts = linkedMapOf<String, Int>()
        fun bump(key: String) { counts[key] = (counts[key] ?: 0) + 1 }
        var failedCommands = 0
        var failedOthers = 0
        var commandRecovered = false
        var anyRecovered = false

        for (step in steps) {
            if (step.kind == TaskPanelStepKind.WAITING_USER) {
                if (step.status == TaskPanelStepStatus.SUCCEEDED) bump("handoff")
                continue
            }
            if (step.kind != TaskPanelStepKind.TOOL) continue
            val isCommand = step.toolName in commandTools
            when (step.status) {
                TaskPanelStepStatus.FAILED -> {
                    if (isCommand) {
                        failedCommands++
                        bump("command")
                    } else {
                        failedOthers++
                    }
                    continue
                }
                TaskPanelStepStatus.SUCCEEDED -> Unit
                else -> continue
            }
            if (failedCommands > 0 && isCommand) commandRecovered = true
            if (failedCommands + failedOthers > 0) anyRecovered = true
            when (step.toolName) {
                "open_app" -> bump("open")
                "capture_screen" -> bump("capture")
                "inspect_ui" -> bump("inspect")
                "click_node" -> bump("click")
                "input_text" -> bump("input")
                "scroll" -> bump("scroll")
                "perform_gestures" -> bump("gesture")
                "shizuku_display", "root_display" -> bump("device")
                "read_file" -> bump("read")
                "grep", "find", "web_search" -> bump("search")
                in commandTools -> bump("command")
                "edit_file", "write_file" -> bump("edit")
                "web_fetch" -> bump("fetch")
                "http_request" -> bump("http")
                // 辅助探索不单独占摘要字数。
                "list_files", "system_info", "list_apps" -> Unit
                else -> bump("other")
            }
        }

        val order = listOf(
            "open" to { n: Int -> "打开 $n 个应用" },
            "capture" to { n: Int -> "截图 $n 次" },
            "inspect" to { n: Int -> "读界面 $n 次" },
            "click" to { n: Int -> "点击 $n 次" },
            "input" to { n: Int -> "输入 $n 次" },
            "scroll" to { n: Int -> "滚动 $n 次" },
            "gesture" to { n: Int -> "手势 $n 组" },
            "device" to { n: Int -> "$n 次设备操作" },
            "handoff" to { n: Int -> "手动操作 $n 次" },
            "read" to { n: Int -> "读 $n 个文件" },
            "search" to { n: Int -> "搜索 $n 次" },
            "command" to { n: Int -> "$n 条命令" },
            "edit" to { n: Int -> "改 $n 个文件" },
            "fetch" to { n: Int -> "抓取 $n 个网页" },
            "http" to { n: Int -> "$n 次请求" },
            "other" to { n: Int -> "$n 次工具调用" },
        )
        val summary = order.mapNotNull { (key, text) -> counts[key]?.let(text) }.joinToString(" · ")

        val totalFails = failedCommands + failedOthers
        val failureNote = when {
            totalFails == 0 -> null
            failedCommands > 0 && failedOthers == 0 && commandRecovered -> "$failedCommands 次命令失败，已恢复"
            anyRecovered -> "$totalFails 项执行失败，已继续处理"
            else -> "$totalFails 项执行失败"
        }
        return summary to failureNote
    }
}
