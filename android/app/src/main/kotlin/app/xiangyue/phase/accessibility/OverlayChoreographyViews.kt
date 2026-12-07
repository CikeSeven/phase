package app.xiangyue.phase.accessibility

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

/**
 * 思考进行中的 3 行实时预览窗（60dp，顶缘 20dp 渐隐）：新思考到达时按帧指数插值平滑上滚
 * （等效 60Hz 下每帧 0.14 阻尼），始终露出最新三行；不响应触摸，减少动态效果时直接跳到底。
 */
class LiveThinkingView(context: Context) : ScrollView(context) {
    private val density = context.resources.displayMetrics.density
    private val textView = TextView(context).apply {
        textSize = 12f
        typeface = QiaoyueOverlayTypography.sansRegular()
        includeFontPadding = false
        applyLineHeight(this, (20 * density).roundToInt())
        ellipsize = null
    }
    private val follower = SmoothFollower(this, damping = 0.14f)
    private var reducedMotion = false
    private var pendingFollow = false
    private var hasLaidOut = false

    init {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isVerticalFadingEdgeEnabled = true
        setFadingEdgeLength((20 * density).roundToInt())
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(textView, LayoutParams(-1, -2))
    }

    fun bind(text: String, color: Int, reducedMotion: Boolean) {
        this.reducedMotion = reducedMotion
        textView.setTextColor(color)
        if (textView.text?.toString() != text) {
            textView.text = text
            pendingFollow = true
        }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        if (pendingFollow || !hasLaidOut) {
            pendingFollow = false
            follower.followToBottom(animate = hasLaidOut && !reducedMotion)
        }
        hasLaidOut = true
    }

    override fun getBottomFadingEdgeStrength(): Float = 0f
    override fun onInterceptTouchEvent(ev: MotionEvent?): Boolean = false
    override fun onTouchEvent(ev: MotionEvent?): Boolean = false

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        follower.cancel()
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
