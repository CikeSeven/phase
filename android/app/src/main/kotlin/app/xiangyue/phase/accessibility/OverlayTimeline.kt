package app.xiangyue.phase.accessibility

/**
 * 悬浮线卡正文区的编排条目（对齐聊天页七段式编排，按小窗压缩为五类条目）：
 * 针脚汇总行 → 展开的历史阶段与「收起过程」→ 当前阶段（抬头 + 步骤）→ 最终回答。
 * 条目只承载展示语义与丝线色调，由 [OverlayTimelineBuilder] 纯函数生成，便于单元测试。
 */

/** 针脚条单针语义（与聊天页 `StitchKind` 一一对应）。 */
enum class StitchKind { THINK, READ, ACT, EDIT, FAIL, MUTE, GAP, CUR }

/** 针脚条上的一针；[key] 跨刷新稳定，用于只给新出现的针脚播放 `80 + i × 28ms` 错峰出针。 */
data class TimelineStitch(val kind: StitchKind, val key: String, val delayMs: Long)

sealed class TimelineItem {
    abstract val id: String
    abstract val topLine: ThreadSegmentStyle
    abstract val bottomLine: ThreadSegmentStyle

    /** 读屏与结扣复用的当前动作文案；纯装饰条目返回 null。 */
    open val spokenLabel: String? get() = null

    abstract fun withRails(top: ThreadSegmentStyle, bottom: ThreadSegmentStyle): TimelineItem
}

/** 针脚汇总行：折叠阶段的总览，点按展开或收起全部已折叠阶段。 */
data class StitchSummaryItem(
    override val id: String,
    val title: String,
    val meta: String,
    val stitches: List<TimelineStitch>,
    val summary: String?,
    val failureNote: String?,
    val expanded: Boolean,
    override val topLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
    override val bottomLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
) : TimelineItem() {
    override fun withRails(top: ThreadSegmentStyle, bottom: ThreadSegmentStyle) =
        copy(topLine = top, bottomLine = bottom)
}

/**
 * 阶段抬头（旁白 + 思考）或段内紧凑思考行（[compact]）。
 * 思考进行中时 [liveReasoning] 携带最近的思考文本，供 3 行实时预览窗平滑上滚。
 */
data class PhaseHeadItem(
    override val id: String,
    val knot: KnotKind,
    val breathe: Boolean,
    val narration: String?,
    val narrationStreaming: Boolean,
    val thinkingLabel: String?,
    val thinkingLive: Boolean,
    val thinkingExcerpt: String?,
    val liveReasoning: String?,
    val compact: Boolean,
    override val topLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
    override val bottomLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
) : TimelineItem() {
    // 读屏播报去掉逐秒计时，避免实时区域每秒重复播报。
    override val spokenLabel: String?
        get() = narration?.takeIf { it.isNotBlank() } ?: thinkingLabel?.replace(SECONDS_SUFFIX, "")

    override fun withRails(top: ThreadSegmentStyle, bottom: ThreadSegmentStyle) =
        copy(topLine = top, bottomLine = bottom)
}

/** 工具、等你操作或「查阅」聚合的单行步骤；[subline] 为聚合摘要或运行中的当前项。 */
data class StepItem(
    override val id: String,
    val knot: KnotKind,
    val breathe: Boolean,
    val label: String,
    val detail: String = "",
    val meta: String = "",
    val metaTone: MetaTone = MetaTone.INK2,
    val labelShimmer: Boolean = false,
    val labelMuted: Boolean = false,
    val labelBold: Boolean = false,
    val subline: String? = null,
    val showThumb: Boolean = false,
    val screenshotPath: String? = null,
    override val topLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
    override val bottomLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
) : TimelineItem() {
    override val spokenLabel: String get() = label

    override fun withRails(top: ThreadSegmentStyle, bottom: ThreadSegmentStyle) =
        copy(topLine = top, bottomLine = bottom)
}

/** 展开历史过程后底部的「收起过程」按钮行（只延续丝线，不画结）。 */
data class CollapseProcessItem(
    override val id: String,
    override val topLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
    override val bottomLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
) : TimelineItem() {
    override fun withRails(top: ThreadSegmentStyle, bottom: ThreadSegmentStyle) =
        copy(topLine = top, bottomLine = bottom)
}

/** 最终回答正文：延续丝线，本轮收口后在末尾落 8dp 结束结。 */
data class AnswerItem(
    override val id: String,
    val text: String,
    val streaming: Boolean,
    val ended: Boolean,
    override val topLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
    override val bottomLine: ThreadSegmentStyle = ThreadSegmentStyle.NONE,
) : TimelineItem() {
    override val spokenLabel: String? get() = if (streaming) "正在回复" else null

    override fun withRails(top: ThreadSegmentStyle, bottom: ThreadSegmentStyle) =
        copy(topLine = top, bottomLine = bottom)
}

data class OverlayTimeline(
    val items: List<TimelineItem>,
    /** 存在可收进针脚行的历史阶段（决定针脚行是否可点按展开）。 */
    val hasFoldedProcess: Boolean,
    val answerStreaming: Boolean,
) {
    /** 当前最值得播报的动作：优先最后一个活跃条目，其次最后一个有文案的条目。 */
    val currentLabel: String?
        get() = items.lastOrNull { it.spokenLabel != null }?.spokenLabel

    companion object {
        val EMPTY = OverlayTimeline(emptyList(), hasFoldedProcess = false, answerStreaming = false)
    }
}

private val SECONDS_SUFFIX = Regex("\\s*\\d+ 秒$")
