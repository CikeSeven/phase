package app.xiangyue.phase.accessibility

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RectF
import android.os.Build
import android.os.SystemClock
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View
import android.view.animation.PathInterpolator
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * 针脚条：把已收起阶段的每一步画成一针（思考空心圆、查阅短线、操作 / 改写长线、失败赭线、取消虚线），
 * 段间留 4dp 空隙，运行中末尾挂一枚呼吸茜环。按行折返排布，新出现的针脚按 `80 + i × 28ms` 错峰
 * 以 360ms 回弹从左向右扫出；已见过的针脚（跨重绘、跨截图隐身后重建）不再重放。
 */
class StitchBarView(context: Context) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val dash = DashPathEffect(floatArrayOf(dp(3f), dp(2f)), 0f)
    private val rect = RectF()
    private var palette = QiaoyueOverlayPalette.LIGHT
    private var stitches: List<TimelineStitch> = emptyList()
    private var reducedMotion = false
    private val appearAt = HashMap<String, Long>()
    private val positions = ArrayList<Pair<Float, Int>>()

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** [allowAnimate] 为 false 时（本轮首次渲染或重建）只登记已见针脚，不重放出针。 */
    fun bind(
        palette: QiaoyueOverlayPalette,
        stitches: List<TimelineStitch>,
        reducedMotion: Boolean,
        seen: MutableSet<String>,
        allowAnimate: Boolean,
    ) {
        val now = SystemClock.uptimeMillis()
        for (stitch in stitches) {
            if (seen.add(stitch.key) && allowAnimate && !reducedMotion && stitch.kind != StitchKind.GAP) {
                appearAt[stitch.key] = now + stitch.delayMs
            }
        }
        val layoutChanged = stitches.size != this.stitches.size || stitches.map { it.kind } != this.stitches.map { it.kind }
        this.palette = palette
        this.stitches = stitches
        this.reducedMotion = reducedMotion
        if (reducedMotion) appearAt.clear()
        if (layoutChanged) requestLayout()
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(1)
        positions.clear()
        var x = 0f
        var row = 0
        for (stitch in stitches) {
            val w = markWidth(stitch.kind)
            if (x > 0f && x + w > width) {
                row++
                x = 0f
            }
            positions += x to row
            x += w + SPACING_DP * density
        }
        val rows = if (stitches.isEmpty()) 1 else row + 1
        val height = (rows * ROW_DP + (rows - 1) * RUN_SPACING_DP) * density
        setMeasuredDimension(width, max(height, MIN_HEIGHT_DP * density).roundToInt())
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        var stillAnimating = false
        var hasCur = false
        stitches.forEachIndexed { index, stitch ->
            val (x, row) = positions.getOrNull(index) ?: return@forEachIndexed
            if (stitch.kind == StitchKind.GAP) return@forEachIndexed
            val cy = (row * (ROW_DP + RUN_SPACING_DP) + ROW_DP / 2f) * density
            val start = appearAt[stitch.key]
            val t = if (start == null) 1f else ((now - start) / STITCH_IN_MS.toFloat()).coerceIn(0f, 1f)
            if (start != null) {
                if (t < 1f) stillAnimating = true else appearAt.remove(stitch.key)
            }
            if (t <= 0f) return@forEachIndexed
            val alpha = (t * 2.2f).coerceIn(0f, 1f)
            val grow = OverlaySpring.BOUNCE.evaluate(t)
            if (stitch.kind == StitchKind.CUR) {
                hasCur = true
                drawCur(canvas, x, cy, alpha, 0.2f + 0.8f * grow, now)
            } else {
                drawMark(canvas, stitch.kind, x, cy, alpha, grow.coerceIn(0f, 1.3f))
            }
        }
        if ((stillAnimating || (hasCur && !reducedMotion)) && isAttachedToWindow) postInvalidateOnAnimation()
    }

    private fun drawMark(canvas: Canvas, kind: StitchKind, x: Float, cy: Float, alpha: Float, scaleX: Float) {
        paint.reset()
        paint.isAntiAlias = true
        if (kind == StitchKind.THINK) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = dp(1.5f)
            paint.color = palette.stitchCircle
            paint.alpha = (alpha * 255).roundToInt()
            val r = dp(3f) - dp(0.75f)
            canvas.drawCircle(x + dp(3f), cy, r * scaleX.coerceAtMost(1f), paint)
            return
        }
        val (w, color) = when (kind) {
            StitchKind.READ -> 6f to palette.stitch
            StitchKind.ACT -> 12f to palette.ink2
            StitchKind.EDIT -> 12f to palette.ink
            StitchKind.FAIL -> 12f to palette.err
            else -> 12f to palette.dashed
        }
        paint.style = Paint.Style.FILL
        paint.color = color
        paint.alpha = (alpha * 255).roundToInt()
        if (kind == StitchKind.MUTE) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = dp(3f)
            paint.pathEffect = dash
            canvas.drawLine(x, cy, x + dp(w) * scaleX, cy, paint)
            return
        }
        rect.set(x, cy - dp(1.5f), x + dp(w) * scaleX, cy + dp(1.5f))
        canvas.drawRoundRect(rect, dp(2f), dp(2f), paint)
    }

    private fun drawCur(canvas: Canvas, x: Float, cy: Float, alpha: Float, scale: Float, now: Long) {
        val cx = x + dp(4f) + dp(5f)
        val radius = dp(5f) * scale
        val pulse = if (reducedMotion) 0.5f else {
            val cycle = (now % OverlaySpring.BREATHE_CYCLE_MS) / OverlaySpring.BREATHE_CYCLE_MS.toFloat()
            val tri = if (cycle < 0.5f) cycle * 2f else (1f - cycle) * 2f
            tri * tri * (3f - 2f * tri)
        }
        paint.reset()
        paint.isAntiAlias = true
        paint.style = Paint.Style.FILL
        paint.color = palette.halo
        paint.alpha = (alpha * 255).roundToInt()
        canvas.drawCircle(cx, cy, radius + dp(2f + 2f * pulse) * scale, paint)
        paint.color = palette.surface
        paint.alpha = (alpha * 255).roundToInt()
        canvas.drawCircle(cx, cy, radius, paint)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = dp(2.5f) * scale
        paint.color = palette.accent
        paint.alpha = (alpha * 255).roundToInt()
        canvas.drawCircle(cx, cy, radius - dp(1.25f) * scale, paint)
    }

    private fun markWidth(kind: StitchKind): Float = when (kind) {
        StitchKind.THINK, StitchKind.READ -> dp(6f)
        StitchKind.GAP -> dp(4f)
        StitchKind.CUR -> dp(14f)
        else -> dp(12f)
    }

    private fun dp(value: Float): Float = value * density

    private companion object {
        const val SPACING_DP = 3f
        const val RUN_SPACING_DP = 4f
        const val ROW_DP = 10f
        const val MIN_HEIGHT_DP = 12f
        const val STITCH_IN_MS = 360L
    }
}

internal data class OverlayThinkingSlice(
    val heading: String?,
    val body: String,
    val sectionIndex: Int,
)

private val markdownHeadingRegex = Regex("""^#{1,6}\s+(.+?)(?:\s+#+)?$""")
private val boldHeadingRegex = Regex("""^\*\*(?!\s)(.+?)(?<!\s)\*\*\s*[:：]?$""")
private val trailingColonRegex = Regex("""[:：]\s*$""")

private fun extractOverlayThinkingHeading(line: String): String? {
    val trimmed = line.trim()
    if (trimmed.isEmpty()) return null
    markdownHeadingRegex.matchEntire(trimmed)?.let { match ->
        var title = match.groupValues[1].trim()
        boldHeadingRegex.matchEntire(title)?.let { inner ->
            if (!inner.groupValues[1].contains("**")) {
                title = inner.groupValues[1].trim()
            }
        }
        title = title.replaceFirst(trailingColonRegex, "").trim()
        return title.takeIf { it.isNotEmpty() && it.length <= 80 }
    }
    boldHeadingRegex.matchEntire(trimmed)?.let { match ->
        val inner = match.groupValues[1].trim()
        if (inner.contains("**")) return null
        val title = inner.replaceFirst(trailingColonRegex, "").trim()
        return title.takeIf { it.isNotEmpty() && it.length <= 80 }
    }
    return null
}

internal fun parseOverlayThinkingSlice(raw: String): OverlayThinkingSlice {
    if (raw.isEmpty()) return OverlayThinkingSlice(null, "", 0)
    var lastHeading: String? = null
    var lastBodyStart = 0
    var headingCount = 0
    var lineStart = 0
    while (lineStart < raw.length) {
        val nl = raw.indexOf('\n', lineStart)
        if (nl < 0) break
        val heading = extractOverlayThinkingHeading(raw.substring(lineStart, nl))
        if (heading != null) {
            lastHeading = heading
            lastBodyStart = nl + 1
            headingCount++
        }
        lineStart = nl + 1
    }
    if (headingCount == 0) {
        return OverlayThinkingSlice(null, raw, 0)
    }
    val body = if (lastBodyStart < raw.length) raw.substring(lastBodyStart).trimStart() else ""
    return OverlayThinkingSlice(lastHeading, body, headingCount)
}

/** 根据思考结束时的末尾可见内容计算关闭前停留时长（严格落在 1500ms ~ 2500ms）。 */
internal fun computeOverlayThinkingHoldMs(content: String): Long {
    val trimmed = content.trim()
    if (trimmed.isEmpty()) return 1500L
    var weight = 0.0
    for (ch in trimmed) {
        weight += when {
            ch == '\n' -> 8.0
            ch.code <= 0x7F -> 0.5
            else -> 1.0
        }
    }
    val t = ((weight - 12.0) / (120.0 - 12.0)).coerceIn(0.0, 1.0)
    return (1500.0 + 1000.0 * t).roundToInt().toLong()
}

/**
 * 思考进行中的 5 行实时预览窗（封顶 100dp）：
 * 识别到小节标题时首行固定锚定标题（20dp）、下方 4 行（80dp）展示正文；无标题时 5 行全部用于正文。
 * 正文溢出后每次最多步进 `可视行数 - 1` 行以保留旧内容最后一行衔接阅读，并以柔和曲线平滑滑行；
 * 思考结束时先排空尾部堆积行，再回调上层按内容停留 1.5s~2.5s 后关闭。
 */
class LiveThinkingView(context: Context) : LinearLayout(context) {
    private val density = context.resources.displayMetrics.density
    private val linePx = (20 * density).roundToInt()
    private val subtleEdgePx = (5 * density).roundToInt()
    private val maxTotalPx = linePx * MAX_LINES
    private val stepInterpolator = PathInterpolator(0.18f, 0.88f, 0.24f, 1f)

    private val headingView = TextView(context).apply {
        textSize = 12f
        typeface = QiaoyueOverlayTypography.sansMedium()
        includeFontPadding = false
        applyLineHeight(this, linePx)
        singleLineEllipsized()
        visibility = GONE
    }

    private val textView = TextView(context).apply {
        textSize = 12f
        typeface = QiaoyueOverlayTypography.sansRegular()
        includeFontPadding = false
        applyLineHeight(this, linePx)
        ellipsize = null
    }

    private val bodyScroll = object : ScrollView(context) {
        var maxHeightPx: Int = maxTotalPx
        var minHeightPx: Int = 0
        var stepping: Boolean = false

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val mode = MeasureSpec.getMode(heightMeasureSpec)
            val size = MeasureSpec.getSize(heightMeasureSpec)
            val cap = if (mode == MeasureSpec.UNSPECIFIED) maxHeightPx else min(size, maxHeightPx)
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(cap, MeasureSpec.AT_MOST))
            if (measuredHeight < minHeightPx) {
                setMeasuredDimension(measuredWidth, min(minHeightPx, cap))
            }
        }

        override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
            super.onLayout(changed, l, t, r, b)
            onBodyLaidOut()
        }

        override fun getTopFadingEdgeStrength(): Float = if (stepping) super.getTopFadingEdgeStrength() else super.getTopFadingEdgeStrength() * 0.35f
        override fun getBottomFadingEdgeStrength(): Float = if (stepping) super.getBottomFadingEdgeStrength() * 0.7f else 0f
        override fun onInterceptTouchEvent(ev: MotionEvent?): Boolean = false
        override fun onTouchEvent(ev: MotionEvent?): Boolean = false
    }.apply {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isVerticalFadingEdgeEnabled = true
        setFadingEdgeLength(subtleEdgePx)
        addView(textView, LayoutParams(-1, -2))
    }

    private var reducedMotion = false
    private var hasLaidOut = false
    private var floorPx = 0
    private var lastSectionIndex = -1
    private var lastHeading: String? = null
    private var lastRawText: String? = null
    private var dwellScheduled = false
    private var stepAnimator: ValueAnimator? = null
    private var resetScrollOnNextLayout = false
    private var draining = false
    private var drainStepsDone = 0
    private var drainedLinesAfterStop = 0f
    private var onDrainSettled: ((String) -> Unit)? = null

    private val stepRunnable = Runnable {
        dwellScheduled = false
        performStep()
    }

    init {
        orientation = VERTICAL
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(headingView, LayoutParams(LayoutParams.MATCH_PARENT, linePx))
        addView(bodyScroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    fun reset() {
        cancelStep()
        headingView.animate().cancel()
        headingView.alpha = 1f
        headingView.text = ""
        headingView.visibility = GONE
        textView.animate().cancel()
        textView.alpha = 1f
        textView.translationY = 0f
        textView.text = ""
        floorPx = 0
        bodyScroll.minHeightPx = 0
        bodyScroll.maxHeightPx = maxTotalPx
        bodyScroll.stepping = false
        bodyScroll.setFadingEdgeLength(subtleEdgePx)
        bodyScroll.scrollTo(0, 0)
        lastSectionIndex = -1
        lastHeading = null
        lastRawText = null
        hasLaidOut = false
        resetScrollOnNextLayout = false
        draining = false
        drainStepsDone = 0
        drainedLinesAfterStop = 0f
        onDrainSettled = null
    }

    fun bind(text: String, headingColor: Int, bodyColor: Int, reducedMotion: Boolean) {
        this.reducedMotion = reducedMotion
        draining = false
        drainStepsDone = 0
        drainedLinesAfterStop = 0f
        onDrainSettled = null
        headingView.setTextColor(headingColor)
        textView.setTextColor(bodyColor)
        if (lastRawText == text) {
            if (reducedMotion) jumpToBottomImmediate()
            return
        }
        lastRawText = text
        val slice = parseOverlayThinkingSlice(text)
        val sectionChanged =
            lastSectionIndex >= 0 &&
                (slice.sectionIndex != lastSectionIndex || slice.heading != lastHeading)
        lastSectionIndex = slice.sectionIndex

        val hasHeading = slice.heading != null
        if (hasHeading) {
            headingView.visibility = VISIBLE
            if (slice.heading != lastHeading) {
                headingView.text = slice.heading
                if (!reducedMotion && lastHeading != null) {
                    headingView.animate().cancel()
                    headingView.alpha = 0f
                    headingView.animate().alpha(1f).setDuration(HEADING_FADE_MS).start()
                } else {
                    headingView.alpha = 1f
                }
            }
        } else {
            headingView.visibility = GONE
        }
        lastHeading = slice.heading

        val headingPx = if (hasHeading) linePx else 0
        bodyScroll.maxHeightPx = max(linePx, maxTotalPx - headingPx)
        bodyScroll.minHeightPx = max(0, floorPx - headingPx)

        if (sectionChanged) {
            cancelStep()
            resetScrollOnNextLayout = true
            if (!reducedMotion) {
                textView.animate().cancel()
                textView.alpha = 0f
                textView.translationY = linePx.toFloat()
                textView.animate()
                    .alpha(1f)
                    .translationY(0f)
                    .setDuration(SECTION_SWITCH_MS)
                    .setInterpolator(stepInterpolator)
                    .start()
            }
        }
        if (textView.text?.toString() != slice.body) {
            textView.text = slice.body
        }
        bodyScroll.requestLayout()
    }

    /** 思考结束时排空末尾尚未展示的堆积行，完成后回传末尾可见文本用于计算停留时长。 */
    fun finishAndDrain(finalText: String?, headingColor: Int, bodyColor: Int, reducedMotion: Boolean, onSettled: (String) -> Unit) {
        if (!finalText.isNullOrBlank() && finalText != lastRawText) {
            bind(finalText, headingColor, bodyColor, reducedMotion)
        } else {
            this.reducedMotion = reducedMotion
            headingView.setTextColor(headingColor)
            textView.setTextColor(bodyColor)
        }
        draining = true
        drainStepsDone = 0
        drainedLinesAfterStop = 0f
        onDrainSettled = onSettled
        if (dwellScheduled) {
            removeCallbacks(stepRunnable)
            dwellScheduled = false
        }
        if (reducedMotion) {
            jumpToBottomImmediate()
            notifyDrainSettled()
            return
        }
        post { scheduleStepIfNeeded() }
    }

    private fun onBodyLaidOut() {
        val totalHeight = (if (headingView.visibility == VISIBLE) linePx else 0) + bodyScroll.height
        val clampedTotal = totalHeight.coerceIn(0, maxTotalPx)
        if (clampedTotal > floorPx) {
            floorPx = clampedTotal
            val headingPx = if (headingView.visibility == VISIBLE) linePx else 0
            bodyScroll.minHeightPx = max(0, floorPx - headingPx)
        }

        if (resetScrollOnNextLayout) {
            resetScrollOnNextLayout = false
            bodyScroll.scrollTo(0, 0)
        }
        hasLaidOut = true
        if (reducedMotion) {
            jumpToBottomImmediate()
            if (draining) notifyDrainSettled()
            return
        }
        scheduleStepIfNeeded()
    }

    private fun maxScrollY(): Int {
        val child = bodyScroll.getChildAt(0) ?: return 0
        val viewport = bodyScroll.height - bodyScroll.paddingTop - bodyScroll.paddingBottom
        return max(0, child.height - viewport)
    }

    private fun jumpToBottomImmediate() {
        cancelStep()
        bodyScroll.scrollTo(0, maxScrollY())
    }

    private fun notifyDrainSettled() {
        val cb = onDrainSettled ?: return
        onDrainSettled = null
        draining = false
        val body = textView.text?.toString()?.trim().orEmpty()
        val hasScrolled = bodyScroll.scrollY > 1
        val viewport = bodyScroll.height - bodyScroll.paddingTop - bodyScroll.paddingBottom
        val visibleLines = max(1, (viewport.toFloat() / max(1, linePx)).roundToInt())
        val maxChars = when {
            !hasScrolled -> max(120, visibleLines * 36)
            drainedLinesAfterStop > 0.25f ->
                ((drainedLinesAfterStop + 0.5f).coerceIn(1.5f, max(2, visibleLines).toFloat()) * 32f).roundToInt()
            else -> 75
        }
        val tail = if (body.length <= maxChars) body else body.substring(body.length - maxChars)
        cb(tail.ifEmpty { lastHeading.orEmpty() })
    }

    private fun scheduleStepIfNeeded() {
        if (!isAttachedToWindow) return
        if (reducedMotion) {
            jumpToBottomImmediate()
            if (draining) notifyDrainSettled()
            return
        }
        if (stepAnimator?.isRunning == true) return
        val overflow = maxScrollY() - bodyScroll.scrollY
        if (draining) {
            if (overflow <= 1) {
                if (dwellScheduled) {
                    removeCallbacks(stepRunnable)
                    dwellScheduled = false
                }
                notifyDrainSettled()
                return
            }
            if (drainStepsDone == 0) {
                if (dwellScheduled) {
                    removeCallbacks(stepRunnable)
                    dwellScheduled = false
                }
                performStep()
            } else if (!dwellScheduled) {
                dwellScheduled = true
                postDelayed(stepRunnable, DRAIN_STEP_DWELL_MS)
            }
            return
        }
        if (overflow > 1) {
            if (!dwellScheduled) {
                val viewport = bodyScroll.height - bodyScroll.paddingTop - bodyScroll.paddingBottom
                val pageStepPx = max(linePx, viewport - linePx)
                val dwellMs = if (overflow > pageStepPx * 2) STEP_DWELL_CATCH_UP_MS else STEP_DWELL_MS
                dwellScheduled = true
                postDelayed(stepRunnable, dwellMs)
            }
        } else if (dwellScheduled) {
            removeCallbacks(stepRunnable)
            dwellScheduled = false
        }
    }

    private fun performStep() {
        if (!isAttachedToWindow || reducedMotion) return
        val maxExtent = maxScrollY()
        val startY = bodyScroll.scrollY
        val overflow = maxExtent - startY
        if (overflow <= 1) {
            if (draining) notifyDrainSettled()
            return
        }

        val viewport = bodyScroll.height - bodyScroll.paddingTop - bodyScroll.paddingBottom
        val visibleLines = if (viewport > 0) max(1, (viewport.toFloat() / max(1, linePx)).roundToInt()) else MAX_LINES
        val pageStepLines = max(1, visibleLines - 1)
        val pageStepPx = pageStepLines * linePx

        val forceFinalDrain = draining && drainStepsDone >= MAX_DRAIN_STEPS - 1
        val stepPx = if (forceFinalDrain || overflow <= pageStepPx + 1) {
            overflow
        } else {
            val currentRow = (startY.toFloat() / max(1, linePx)).roundToInt()
            val alignedTarget = (currentRow + pageStepLines) * linePx
            (alignedTarget - startY).coerceIn(linePx, overflow)
        }
        val target = (startY + stepPx).coerceIn(startY, maxExtent)
        val actualDelta = target - startY
        if (actualDelta <= 1) {
            if (draining) notifyDrainSettled()
            return
        }

        val linesMoved = actualDelta.toFloat() / max(1, linePx)
        if (draining) {
            drainStepsDone++
            drainedLinesAfterStop += linesMoved
        }
        val durationMs = (170f + linesMoved * 35f).roundToInt().toLong()
            .coerceIn(STEP_ANIM_MIN_MS, if (forceFinalDrain) 360L else STEP_ANIM_MAX_MS)

        stepAnimator?.cancel()
        setSteppingVisual(true)
        var cancelled = false
        stepAnimator = ValueAnimator.ofInt(startY, target).apply {
            duration = durationMs
            interpolator = stepInterpolator
            addUpdateListener { anim ->
                bodyScroll.scrollTo(0, anim.animatedValue as Int)
            }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationCancel(animation: Animator) {
                    cancelled = true
                }

                override fun onAnimationEnd(animation: Animator) {
                    if (stepAnimator === animation) stepAnimator = null
                    setSteppingVisual(false)
                    if (!cancelled) scheduleStepIfNeeded()
                }
            })
            start()
        }
    }

    private fun setSteppingVisual(active: Boolean) {
        bodyScroll.stepping = active
        bodyScroll.setFadingEdgeLength(if (active) linePx else subtleEdgePx)
        bodyScroll.invalidate()
    }

    private fun cancelStep() {
        if (dwellScheduled) {
            removeCallbacks(stepRunnable)
            dwellScheduled = false
        }
        stepAnimator?.cancel()
        stepAnimator = null
        setSteppingVisual(false)
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        cancelStep()
        headingView.animate().cancel()
        textView.animate().cancel()
        onDrainSettled = null
        draining = false
    }

    private companion object {
        const val MAX_LINES = 5
        const val MAX_DRAIN_STEPS = 3
        const val STEP_DWELL_MS = 720L
        const val STEP_DWELL_CATCH_UP_MS = 420L
        const val DRAIN_STEP_DWELL_MS = 450L
        const val STEP_ANIM_MIN_MS = 200L
        const val STEP_ANIM_MAX_MS = 320L
        const val SECTION_SWITCH_MS = 240L
        const val HEADING_FADE_MS = 160L
    }
}

/**
 * 线卡正文滚动区：高度封顶（小窗内正文区可滚动，顶栏与底部操作常驻），并在跟随态下
 * 按帧平滑贴底（等效 60Hz 下每帧 0.22 阻尼）。用户上滑即释放跟随，滑回底部后自动恢复。
 */
class OverlayBodyScrollView(context: Context) : ScrollView(context) {
    private val density = context.resources.displayMetrics.density
    private val follower = SmoothFollower(this, damping = 0.22f)
    private var userTouching = false
    private var hasLaidOut = false

    var maxHeightPx: Int = Int.MAX_VALUE
        set(value) {
            if (field == value) return
            field = value
            requestLayout()
        }

    var reducedMotion = false

    /** 跟随态：内容增长时自动贴底；展开历史过程时由外部关闭，以免刚展开的内容被滚走。 */
    var following = true
        private set

    init {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isVerticalFadingEdgeEnabled = true
        setFadingEdgeLength((12 * density).roundToInt())
    }

    fun setFollowing(value: Boolean) {
        following = value
        if (value) follower.followToBottom(animate = !reducedMotion)
        else follower.cancel()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val mode = MeasureSpec.getMode(heightMeasureSpec)
        val size = MeasureSpec.getSize(heightMeasureSpec)
        val cap = if (mode == MeasureSpec.UNSPECIFIED) maxHeightPx else min(size, maxHeightPx)
        super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(cap, MeasureSpec.AT_MOST))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        if (following) {
            // 首次布局直接落到底部，之后的增长再平滑跟随。
            follower.followToBottom(animate = hasLaidOut && !reducedMotion)
        }
        hasLaidOut = true
    }

    override fun onTouchEvent(ev: MotionEvent): Boolean {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                userTouching = true
                follower.cancel()
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                userTouching = false
                following = isAtBottom()
            }
        }
        return super.onTouchEvent(ev)
    }

    override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
        super.onScrollChanged(l, t, oldl, oldt)
        // 用户拖动或惯性滑动时按位置判定是否回到底部；程序跟随滚动不改变跟随态。
        if (!follower.driving) following = isAtBottom()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        follower.cancel()
    }

    private fun isAtBottom(): Boolean = scrollY >= follower.maxScroll() - (4 * density)
}

/** 以帧为单位的指数插值贴底滚动：`y += (target - y) × (1 − (1 − damping)^(dt / 16.7ms))`。 */
private class SmoothFollower(private val view: ScrollView, private val damping: Float) {
    private var lastFrameMs = 0L
    private var running = false

    /** 正在由程序驱动滚动（用于区分用户惯性滑动）。 */
    var driving = false
        private set

    private val frame = object : Runnable {
        override fun run() {
            if (!running || !view.isAttachedToWindow) {
                stop()
                return
            }
            val now = SystemClock.uptimeMillis()
            val dt = (now - lastFrameMs).coerceIn(1L, 64L)
            lastFrameMs = now
            val target = maxScroll()
            val y = view.scrollY.toFloat()
            val k = 1f - (1f - damping).pow(dt / 16.67f)
            val next = y + (target - y) * k
            driving = true
            if (abs(target - next) < 1f) {
                view.scrollTo(0, target)
                driving = false
                stop()
                return
            }
            view.scrollTo(0, next.roundToInt())
            driving = false
            view.postOnAnimation(this)
        }
    }

    fun maxScroll(): Int {
        val child = view.getChildAt(0) ?: return 0
        return max(0, child.height - (view.height - view.paddingTop - view.paddingBottom))
    }

    fun followToBottom(animate: Boolean) {
        if (!animate) {
            cancel()
            driving = true
            view.scrollTo(0, maxScroll())
            driving = false
            return
        }
        if (running) return
        running = true
        lastFrameMs = SystemClock.uptimeMillis()
        view.postOnAnimation(frame)
    }

    fun cancel() {
        if (!running) return
        view.removeCallbacks(frame)
        stop()
    }

    private fun stop() {
        running = false
        driving = false
    }
}

/** 统一设置行高：API 28 起直接设定，旧系统以额外行距近似。 */
fun applyLineHeight(view: TextView, lineHeightPx: Int) {
    if (Build.VERSION.SDK_INT >= 28) {
        view.lineHeight = lineHeightPx
    } else {
        val fontHeight = view.paint.getFontMetricsInt(null)
        view.setLineSpacing((lineHeightPx - fontHeight).coerceAtLeast(0).toFloat(), 1f)
    }
}

/** 单行省略文本的常用配置。 */
fun TextView.singleLineEllipsized() {
    maxLines = 1
    isSingleLine = true
    ellipsize = TextUtils.TruncateAt.END
}
