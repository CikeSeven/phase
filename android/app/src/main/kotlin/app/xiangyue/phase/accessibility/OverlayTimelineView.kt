package app.xiangyue.phase.accessibility

import android.animation.ValueAnimator
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 线卡正文区的编排渲染器：把 [OverlayTimeline] 条目映射为原生行视图。
 *
 * - 行视图按条目 ID 复用并原位重排，流式刷新（约 160ms 一次）不重建视图；
 * - 首次进入本轮（或截图隐身后重建）只记录已见 ID，不重放入场；之后新出现的行
 *   以 340ms 轻抬淡入，结以 420ms 回弹弹出、丝线 190ms 生长；
 * - 丝线轨道与装饰一律排除在读屏之外，文字行保留可读语义。
 */
class OverlayTimelineView(
    context: Context,
    private val onToggleProcess: () -> Unit,
) : LinearLayout(context) {
    private val density = context.resources.displayMetrics.density
    private val holders = HashMap<String, Holder>()
    private var palette = QiaoyueOverlayPalette.LIGHT
    private var reducedMotion = false

    init {
        orientation = VERTICAL
    }

    fun render(
        timeline: OverlayTimeline,
        palette: QiaoyueOverlayPalette,
        reducedMotion: Boolean,
        latestThumbnail: Bitmap?,
        seen: MutableSet<String>,
    ) {
        this.palette = palette
        this.reducedMotion = reducedMotion
        val firstPass = seen.isEmpty()
        val wanted = timeline.items.mapTo(HashSet()) { it.id }
        holders.keys.filter { it !in wanted }.forEach { id -> holders.remove(id)?.let { removeView(it.root) } }

        val lastThumbId = timeline.items.lastOrNull { it is StepItem && it.showThumb }?.id
        timeline.items.forEachIndexed { index, item ->
            var holder = holders[item.id]
            if (holder == null || !holder.accepts(item)) {
                holder?.let { removeView(it.root) }
                holder = createHolder(item)
                holders[item.id] = holder
            }
            if (getChildAt(index) !== holder.root) {
                (holder.root.parent as? ViewGroup)?.removeView(holder.root)
                addView(holder.root, index, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            }
            val isNew = seen.add(item.id) && !firstPass
            holder.bind(
                item = item,
                animateIn = isNew && !reducedMotion,
                thumbnail = if (item.id == lastThumbId) latestThumbnail else null,
                seen = seen,
                allowStitchAnimation = !firstPass,
            )
            if (isNew && !reducedMotion) playEntrance(holder.root)
        }
    }

    private fun playEntrance(view: View) {
        val lift = 6 * density
        view.alpha = 0f
        view.translationY = lift
        ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.EXPAND_DURATION_MS
            addUpdateListener {
                val t = it.animatedFraction
                view.translationY = lift * (1f - OverlaySpring.STANDARD_EXPAND.evaluate(t))
                view.alpha = (t * 1.8f).coerceIn(0f, 1f)
            }
            start()
        }
    }

    private fun createHolder(item: TimelineItem): Holder = when (item) {
        is StitchSummaryItem -> StitchHolder()
        is PhaseHeadItem -> HeadHolder()
        is StepItem -> StepHolder()
        is CollapseProcessItem -> CollapseHolder()
        is AnswerItem -> AnswerHolder()
    }

    private abstract inner class Holder(val root: LinearLayout) {
        val rail = ThreadRailView(context)
        private var pressablePalette: QiaoyueOverlayPalette? = null

        /** 仅在主题切换时重建按压底，避免流式刷新重置正在进行的按压反馈。 */
        fun bindPressable() {
            if (pressablePalette == palette) return
            pressablePalette = palette
            root.background = QiaoyueOverlayDrawables.pressableRounded(Color.TRANSPARENT, palette.pressOverlay, dp(10).toFloat())
        }

        init {
            root.orientation = HORIZONTAL
            root.addView(rail, LayoutParams(dp(24), LayoutParams.MATCH_PARENT))
        }

        abstract fun accepts(item: TimelineItem): Boolean

        abstract fun bind(
            item: TimelineItem,
            animateIn: Boolean,
            thumbnail: Bitmap?,
            seen: MutableSet<String>,
            allowStitchAnimation: Boolean,
        )

        fun bindRail(item: TimelineItem, knot: KnotKind, breathe: Boolean, animateIn: Boolean, anchor: KnotAnchor) {
            rail.bind(
                palette = palette,
                knot = knot,
                topLine = item.topLine,
                bottomLine = item.bottomLine,
                breathe = breathe,
                reducedMotion = reducedMotion,
                animateIn = animateIn,
                rowId = item.id,
                anchor = anchor,
            )
        }
    }

    /** 针脚汇总行：双叠菱形结 + `已完成 N 段 · M 步` + 旋转箭头 + 针脚条 + 收口摘要。 */
    private inner class StitchHolder : Holder(LinearLayout(context)) {
        private val title = text(13f, QiaoyueOverlayTypography.sansMedium()).apply { singleLineEllipsized() }
        private val meta = text(13f, QiaoyueOverlayTypography.sansRegular()).apply {
            singleLineEllipsized()
            fontFeatureSettings = "tnum"
        }
        private val chevron = chevronIcon()
        private val bar = StitchBarView(context)
        private val summary = text(12f, QiaoyueOverlayTypography.sansRegular()).apply { applyLineHeight(this, dp(18)) }
        private val failure = text(12f, QiaoyueOverlayTypography.sansRegular()).apply { applyLineHeight(this, dp(18)) }
        private var expanded: Boolean? = null

        init {
            root.isClickable = true
            root.isFocusable = true
            root.setOnClickListener { onToggleProcess() }
            val column = LinearLayout(context).apply {
                orientation = VERTICAL
                setPadding(0, 0, dp(4), dp(6))
            }
            val top = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(36)
                addView(title, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                addView(meta, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(8) })
                addView(chevron, LayoutParams(dp(16), dp(16)).apply { marginStart = dp(8) })
            }
            column.addView(top, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            column.addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            column.addView(summary, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { topMargin = dp(6) })
            column.addView(failure, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            root.addView(column, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }

        override fun accepts(item: TimelineItem) = item is StitchSummaryItem

        override fun bind(item: TimelineItem, animateIn: Boolean, thumbnail: Bitmap?, seen: MutableSet<String>, allowStitchAnimation: Boolean) {
            item as StitchSummaryItem
            bindRail(item, KnotKind.STACK, breathe = false, animateIn = animateIn, anchor = KnotAnchor.Top(18f))
            bindPressable()
            title.text = item.title
            title.setTextColor(palette.ink)
            meta.text = item.meta
            meta.setTextColor(palette.ink2)
            chevron.imageTintList = ColorStateList.valueOf(palette.ink2)
            rotateChevron(chevron, if (item.expanded) 180f else 0f, animate = expanded != null && expanded != item.expanded)
            expanded = item.expanded
            bar.bind(palette, item.stitches, reducedMotion, seen, allowStitchAnimation)
            summary.bindOptional(item.summary, palette.ink2)
            failure.bindOptional(item.failureNote, palette.ink2)
            root.contentDescription = "${item.title} ${item.meta}，${if (item.expanded) "收起过程" else "展开过程"}"
        }
    }

    /** 阶段抬头 / 段内思考：旁白正文、思考状态与进行中的 5 行实时预览窗（结束排空后停留 1.5s~2.5s 关闭）。 */
    private inner class HeadHolder : Holder(LinearLayout(context)) {
        private val narration = text(14f, QiaoyueOverlayTypography.sansRegular()).apply {
            applyLineHeight(this, dp(21))
            maxLines = 4
            ellipsize = android.text.TextUtils.TruncateAt.END
            setPadding(0, dp(8), 0, dp(6))
        }
        private val thinkRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        private val thinkLabel = ShimmerTextView(context).apply {
            typeface = QiaoyueOverlayTypography.sansMedium()
            singleLineEllipsized()
        }
        private val excerpt = text(12f, QiaoyueOverlayTypography.sansRegular()).apply { singleLineEllipsized() }
        private val live = LiveThinkingView(context)
        private var lastLiveItemId: String? = null
        private var wasLive = false
        private var holdingFinish = false
        private val holdCloseRunnable = Runnable {
            holdingFinish = false
            if (reducedMotion) {
                live.reset()
                live.visibility = GONE
            } else {
                live.animate().cancel()
                live.animate()
                    .alpha(0f)
                    .setDuration(240L)
                    .withEndAction {
                        live.alpha = 1f
                        live.reset()
                        live.visibility = GONE
                    }
                    .start()
            }
        }

        init {
            val column = LinearLayout(context).apply { orientation = VERTICAL }
            thinkRow.addView(thinkLabel, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            thinkRow.addView(excerpt, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(8) })
            column.addView(narration, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            column.addView(thinkRow, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            column.addView(live, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(6) })
            root.addView(column, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            live.addOnAttachStateChangeListener(object : OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: View) = Unit
                override fun onViewDetachedFromWindow(v: View) {
                    live.removeCallbacks(holdCloseRunnable)
                    live.animate().cancel()
                    holdingFinish = false
                }
            })
        }

        override fun accepts(item: TimelineItem) = item is PhaseHeadItem

        override fun bind(item: TimelineItem, animateIn: Boolean, thumbnail: Bitmap?, seen: MutableSet<String>, allowStitchAnimation: Boolean) {
            item as PhaseHeadItem
            val hasNarration = item.narration != null
            val anchor = if (!hasNarration && item.compact) KnotAnchor.Top(14f) else KnotAnchor.Top(18f)
            bindRail(item, item.knot, item.breathe, animateIn, anchor)

            narration.bindOptional(item.narration, palette.ink3)

            if (item.thinkingLabel == null) {
                thinkRow.visibility = GONE
            } else {
                thinkRow.visibility = VISIBLE
                thinkRow.minimumHeight = dp(
                    when {
                        hasNarration -> 24
                        item.compact -> 28
                        else -> 36
                    },
                )
                thinkLabel.textSize = if (hasNarration || item.compact) 12f else 13f
                thinkLabel.text = item.thinkingLabel
                if (item.thinkingLive) {
                    // 思考中按聊天页口径做茜色扫光（茜 → 扫光高光 → 茜）。
                    thinkLabel.setShimmer(true, palette.accent, palette.shimmerHighlight, reducedMotion)
                } else {
                    thinkLabel.setShimmer(false, palette.ink2, palette.ink2, reducedMotion)
                }
                excerpt.bindOptional(item.thinkingExcerpt, palette.ink2)
            }

            val reasoning = item.liveReasoning
            val sameItem = lastLiveItemId == item.id
            if (item.thinkingLive && !reasoning.isNullOrBlank()) {
                live.removeCallbacks(holdCloseRunnable)
                live.animate().cancel()
                live.alpha = 1f
                holdingFinish = false
                wasLive = true
                lastLiveItemId = item.id
                live.visibility = VISIBLE
                live.bind(reasoning, palette.ink3, palette.ink2, reducedMotion)
            } else if (sameItem && wasLive && !item.thinkingLive) {
                wasLive = false
                holdingFinish = true
                live.removeCallbacks(holdCloseRunnable)
                live.animate().cancel()
                live.alpha = 1f
                live.visibility = VISIBLE
                live.finishAndDrain(reasoning, palette.ink3, palette.ink2, reducedMotion) { tail ->
                    if (holdingFinish && lastLiveItemId == item.id) {
                        live.removeCallbacks(holdCloseRunnable)
                        live.postDelayed(holdCloseRunnable, computeOverlayThinkingHoldMs(tail))
                    }
                }
            } else if (sameItem && holdingFinish && !item.thinkingLive) {
                // 保持结束后停留展示直至定时关闭。
            } else {
                live.removeCallbacks(holdCloseRunnable)
                live.animate().cancel()
                live.alpha = 1f
                holdingFinish = false
                wasLive = false
                lastLiveItemId = item.id
                live.reset()
                live.visibility = GONE
            }
        }
    }

    /** 工具 / 等你操作 / 查阅聚合单行：名称 + 摘要 + 缩略图 + 右侧等宽状态，聚合行下附一行摘要。 */
    private inner class StepHolder : Holder(LinearLayout(context)) {
        private val label = ShimmerTextView(context).apply {
            textSize = 13f
            singleLineEllipsized()
            maxWidth = dp(168)
        }
        private val thumb = MiniScreenshotView(context)
        private val detail = text(13f, QiaoyueOverlayTypography.sansRegular()).apply { singleLineEllipsized() }
        private val meta = text(12f, QiaoyueOverlayTypography.monoRegular()).apply {
            fontFeatureSettings = "tnum"
            maxLines = 1
        }
        private val subline = text(12f, QiaoyueOverlayTypography.sansRegular()).apply {
            applyLineHeight(this, dp(18))
            maxLines = 2
            ellipsize = android.text.TextUtils.TruncateAt.END
            setPadding(0, 0, 0, dp(6))
        }

        init {
            val column = LinearLayout(context).apply { orientation = VERTICAL }
            val line = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(36)
                addView(label, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                addView(thumb, LayoutParams(dp(16), dp(28)).apply { marginStart = dp(8) })
                addView(detail, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(8); marginEnd = dp(8) })
                addView(meta, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            }
            column.addView(line, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            column.addView(subline, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            root.addView(column, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }

        override fun accepts(item: TimelineItem) = item is StepItem

        override fun bind(item: TimelineItem, animateIn: Boolean, thumbnail: Bitmap?, seen: MutableSet<String>, allowStitchAnimation: Boolean) {
            item as StepItem
            bindRail(item, item.knot, item.breathe, animateIn, KnotAnchor.Top(18f))

            label.text = item.label
            label.typeface = if (item.labelBold) QiaoyueOverlayTypography.sansSemibold() else QiaoyueOverlayTypography.sansMedium()
            if (item.labelShimmer) {
                label.setShimmer(true, palette.accent, palette.shimmerHighlight, reducedMotion)
            } else {
                val color = if (item.labelMuted) palette.ink2 else palette.ink
                label.setShimmer(false, color, color, reducedMotion)
            }

            if (item.showThumb) {
                thumb.visibility = VISIBLE
                thumb.bind(palette, thumbnail)
            } else {
                thumb.visibility = GONE
            }

            // 摘要始终占弹性位，保证右侧等宽计时 / 状态紧贴右缘。
            detail.text = item.detail
            detail.setTextColor(palette.ink2)

            bindMeta(item)
            subline.bindOptional(item.subline, if (item.breathe) palette.ink3 else palette.ink2)
        }

        private fun bindMeta(item: StepItem) {
            if (item.meta.isBlank()) {
                meta.visibility = GONE
                return
            }
            meta.visibility = VISIBLE
            meta.text = item.meta
            meta.background = null
            meta.setPadding(0, 0, 0, 0)
            when (item.metaTone) {
                MetaTone.INK2 -> {
                    meta.typeface = QiaoyueOverlayTypography.monoRegular()
                    meta.setTextColor(palette.ink2)
                }
                MetaTone.ACCENT -> {
                    meta.typeface = QiaoyueOverlayTypography.monoSemibold()
                    meta.setTextColor(palette.accent)
                }
                MetaTone.ERR -> {
                    meta.typeface = QiaoyueOverlayTypography.monoSemibold()
                    meta.setTextColor(palette.err)
                }
                MetaTone.COUNTDOWN_PILL -> {
                    meta.typeface = QiaoyueOverlayTypography.monoSemibold()
                    meta.setTextColor(palette.accent)
                    meta.background = QiaoyueOverlayDrawables.rounded(palette.halo, dp(8).toFloat())
                    meta.setPadding(dp(8), dp(2), dp(8), dp(2))
                }
            }
        }
    }

    /** 展开历史过程后的「收起过程」行。 */
    private inner class CollapseHolder : Holder(LinearLayout(context)) {
        private val label = text(13f, QiaoyueOverlayTypography.sansMedium()).apply { text = "收起过程" }
        private val chevron = chevronIcon().apply { rotation = 180f }

        init {
            root.isClickable = true
            root.isFocusable = true
            root.setOnClickListener { onToggleProcess() }
            val row = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(36)
                addView(label, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                addView(chevron, LayoutParams(dp(16), dp(16)).apply { marginStart = dp(6) })
            }
            root.addView(row, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }

        override fun accepts(item: TimelineItem) = item is CollapseProcessItem

        override fun bind(item: TimelineItem, animateIn: Boolean, thumbnail: Bitmap?, seen: MutableSet<String>, allowStitchAnimation: Boolean) {
            bindRail(item, KnotKind.NONE, breathe = false, animateIn = false, anchor = KnotAnchor.CENTER)
            bindPressable()
            label.setTextColor(palette.ink2)
            chevron.imageTintList = ColorStateList.valueOf(palette.ink2)
        }
    }

    /** 最终回答：轻量 Markdown 排版正文，丝线沿左侧延续，本轮收口后在末尾落结束结。 */
    private inner class AnswerHolder : Holder(LinearLayout(context)) {
        private val body = text(14f, QiaoyueOverlayTypography.sansRegular()).apply {
            applyLineHeight(this, dp(22))
        }
        private var formattedSource: String? = null
        private var formattedPalette: QiaoyueOverlayPalette? = null

        init {
            root.addView(body, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }

        override fun accepts(item: TimelineItem) = item is AnswerItem

        override fun bind(item: TimelineItem, animateIn: Boolean, thumbnail: Bitmap?, seen: MutableSet<String>, allowStitchAnimation: Boolean) {
            item as AnswerItem
            bindRail(
                item,
                knot = if (item.ended) KnotKind.END else KnotKind.NONE,
                breathe = false,
                animateIn = false,
                anchor = KnotAnchor.Bottom(if (item.ended) 8f else 0f),
            )
            body.setPadding(0, dp(6), dp(2), dp(if (item.ended) 22 else 8))
            body.setTextColor(palette.ink)
            if (item.text != formattedSource || palette != formattedPalette) {
                body.text = OverlayAnswerFormatter.format(item.text, palette, density)
                formattedSource = item.text
                formattedPalette = palette
            }
        }
    }

    private fun text(size: Float, face: android.graphics.Typeface) = TextView(context).apply {
        textSize = size
        typeface = face
        includeFontPadding = false
    }

    private fun chevronIcon() = ImageView(context).apply {
        setImageResource(app.xiangyue.phase.R.drawable.ic_task_collapse)
        scaleType = ImageView.ScaleType.FIT_CENTER
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun rotateChevron(view: ImageView, target: Float, animate: Boolean) {
        view.animate().cancel()
        if (!animate || reducedMotion) {
            view.rotation = target
            return
        }
        view.animate()
            .rotation(target)
            .setDuration(OverlaySpring.SEGMENT_SNAP_DURATION_MS)
            .setInterpolator(OverlaySpring.CRITICAL)
            .start()
    }

    private fun TextView.bindOptional(value: String?, color: Int) {
        if (value.isNullOrBlank()) {
            visibility = GONE
        } else {
            visibility = VISIBLE
            if (text?.toString() != value) text = value
            setTextColor(color)
        }
    }

    private fun dp(value: Int): Int = (value * density).toInt()
}
