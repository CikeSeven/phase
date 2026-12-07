package app.xiangyue.phase.accessibility

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.*
import android.view.Gravity
import android.view.View
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.min

/**
 * 24dp 丝线轨道与巧月结的高精度 Canvas 绘制视图：
 * - 丝线中心 x = 11dp，线宽 2dp；节点中心默认取视图垂直中点，多行内容可用 [KnotAnchor] 钉在首行或底部；
 * - 支持 1.5s halo 呼吸晕（1dp ↔ 5dp）；
 * - 支持新节点 420ms 回弹弹簧弹出 + 190ms 丝线生长。
 */
class ThreadRailView(context: Context) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val dashEffect = DashPathEffect(floatArrayOf(dp(4f), dp(4f)), 0f)
    private val linePath = Path()
    private val rectF = RectF()

    private var palette = QiaoyueOverlayPalette.LIGHT
    private var knot = KnotKind.RUN
    private var topLine = ThreadSegmentStyle.NONE
    private var bottomLine = ThreadSegmentStyle.NONE
    private var breathe = false
    private var reducedMotion = false
    private var anchor: KnotAnchor = KnotAnchor.CENTER

    private var breatheProgress = 0f
    private var knotScale = 1f
    private var lineProgress = 1f

    private var breatheAnimator: ValueAnimator? = null
    private var popAnimator: ValueAnimator? = null
    private var lineAnimator: ValueAnimator? = null
    private var boundRowId: String? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    fun bind(
        palette: QiaoyueOverlayPalette,
        knot: KnotKind,
        topLine: ThreadSegmentStyle,
        bottomLine: ThreadSegmentStyle,
        breathe: Boolean,
        reducedMotion: Boolean,
        animateIn: Boolean = false,
        rowId: String? = null,
        anchor: KnotAnchor = KnotAnchor.CENTER,
    ) {
        val rowChanged = rowId != null && rowId != boundRowId
        val changed = this.palette != palette ||
            this.knot != knot ||
            this.topLine != topLine ||
            this.bottomLine != bottomLine ||
            this.breathe != breathe ||
            this.reducedMotion != reducedMotion ||
            this.anchor != anchor ||
            rowChanged

        this.palette = palette
        this.knot = knot
        this.topLine = topLine
        this.bottomLine = bottomLine
        this.breathe = breathe
        this.reducedMotion = reducedMotion
        this.anchor = anchor
        if (rowId != null) boundRowId = rowId

        updateBreatheAnimation()
        if (animateIn && !reducedMotion) {
            playPopIn()
        } else if (reducedMotion || rowChanged) {
            // 仅在切换了行身份或关闭动态效果时复位；同一行常规计时刷新不打断正在播放的弹出与丝线生长动画。
            popAnimator?.cancel()
            lineAnimator?.cancel()
            knotScale = 1f
            lineProgress = 1f
        }
        if (changed || animateIn) invalidate()
    }

    private fun playPopIn() {
        popAnimator?.cancel()
        lineAnimator?.cancel()
        knotScale = 0.25f
        lineProgress = 0f
        popAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.KNOT_POP_DURATION_MS
            interpolator = OverlaySpring.BOUNCE
            addUpdateListener {
                knotScale = 0.25f + 0.75f * (it.animatedValue as Float)
                invalidate()
            }
            start()
        }
        lineAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.LINE_GROW_DURATION_MS
            interpolator = OverlaySpring.lineOutInterpolator()
            addUpdateListener {
                lineProgress = (it.animatedValue as Float).coerceIn(0f, 1f)
                invalidate()
            }
            start()
        }
    }

    private fun updateBreatheAnimation() {
        if (!breathe || reducedMotion) {
            breatheAnimator?.cancel()
            breatheAnimator = null
            breatheProgress = if (breathe) 0.5f else 0f
            return
        }
        if (breatheAnimator?.isRunning == true) return
        breatheAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.BREATHE_CYCLE_MS / 2
            repeatCount = ValueAnimator.INFINITE
            repeatMode = ValueAnimator.REVERSE
            addUpdateListener {
                breatheProgress = it.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        breatheAnimator?.cancel(); breatheAnimator = null
        popAnimator?.cancel(); popAnimator = null
        lineAnimator?.cancel(); lineAnimator = null
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = resolveSize(dp(24f).toInt(), widthMeasureSpec)
        // 高度由所在行决定（编排行以 MATCH_PARENT 撑满），自身不抬高紧凑行。
        val h = resolveSize(0, heightMeasureSpec)
        setMeasuredDimension(w, h)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val cx = dp(11f)
        val cy = when (val anchor = anchor) {
            KnotAnchor.CENTER -> height / 2f
            is KnotAnchor.Top -> dp(anchor.yDp).coerceAtMost(height.toFloat())
            is KnotAnchor.Bottom -> (height - dp(anchor.yDp)).coerceAtLeast(0f)
        }

        if (topLine != ThreadSegmentStyle.NONE) {
            drawSegment(canvas, cx, 0f, cy * lineProgress, topLine)
        }
        if (bottomLine != ThreadSegmentStyle.NONE) {
            val endY = cy + (height - cy) * lineProgress
            drawSegment(canvas, cx, cy, endY, bottomLine)
        }

        canvas.save()
        canvas.scale(knotScale, knotScale, cx, cy)
        drawKnot(canvas, cx, cy)
        canvas.restore()
    }

    private fun drawSegment(canvas: Canvas, cx: Float, y1: Float, y2: Float, style: ThreadSegmentStyle) {
        paint.reset()
        paint.isAntiAlias = true
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = dp(2f)
        when (style) {
            ThreadSegmentStyle.THREAD -> paint.color = palette.thread
            ThreadSegmentStyle.ACCENT -> paint.color = palette.accent
            ThreadSegmentStyle.DASH -> {
                paint.color = palette.dashKnot
                paint.pathEffect = dashEffect
            }
            ThreadSegmentStyle.NONE -> return
        }
        linePath.reset()
        linePath.moveTo(cx, y1)
        linePath.lineTo(cx, y2)
        canvas.drawPath(linePath, paint)
    }

    private fun drawKnot(canvas: Canvas, cx: Float, cy: Float) {
        val haloSpread = if (breathe) dp(1f + 4f * breatheProgress) else 0f
        when (knot) {
            KnotKind.START -> drawCircleKnot(canvas, cx, cy, dp(5f), palette.accent, 0f, 0, 0f)
            KnotKind.START_MUTED -> drawCircleKnot(canvas, cx, cy, dp(5f), palette.thread, 0f, 0, 0f)
            KnotKind.END -> drawCircleKnot(canvas, cx, cy, dp(4f), palette.thread, 0f, 0, 0f)
            KnotKind.DONE_DOT -> drawCircleKnot(canvas, cx, cy, dp(5f), palette.ready, 0f, 0, 0f)
            KnotKind.THINK -> drawCircleKnot(canvas, cx, cy, dp(4f), palette.surface, dp(2f), palette.thread, 0f)
            KnotKind.THINK_LIVE -> drawCircleKnot(canvas, cx, cy, dp(5f), palette.surface, dp(2f), palette.accent, haloSpread)
            KnotKind.RING -> drawCircleKnot(canvas, cx, cy, dp(7f), palette.surface, dp(3f), palette.accent, haloSpread)
            KnotKind.USER -> drawCircleKnot(canvas, cx, cy, dp(7f), palette.surface, dp(3f), palette.ink, 0f)
            KnotKind.TOOL -> drawDiamondKnot(canvas, cx, cy, dp(8f), dp(2f), palette.accent, 0f, 0, 0f)
            KnotKind.TOOL_DONE -> drawDiamondKnot(canvas, cx, cy, dp(8f), dp(2f), palette.thread, 0f, 0, 0f)
            KnotKind.TOOL_MUTED -> drawDiamondKnot(canvas, cx, cy, dp(8f), dp(2f), palette.surface, dp(2f), palette.thread, 0f)
            KnotKind.RUN -> drawDiamondKnot(canvas, cx, cy, dp(12f), dp(3f), palette.accent, 0f, 0, haloSpread)
            KnotKind.FAIL -> drawFailKnot(canvas, cx, cy)
            KnotKind.STACK -> drawStackKnot(canvas, cx, cy)
            KnotKind.NONE -> Unit
        }
    }

    /** 针脚汇总 / 查阅完成的双叠菱形结：上下两枚 8dp 菱形，下方一枚带 2dp 表面色隔边。 */
    private fun drawStackKnot(canvas: Canvas, cx: Float, cy: Float) {
        val upper = cy - dp(4f)
        val lower = cy + dp(3f)
        drawDiamondKnot(canvas, cx, upper, dp(8f), dp(2f), palette.thread, 0f, 0, 0f)
        drawDiamondKnot(canvas, cx, lower, dp(12f), dp(3f), palette.surface, 0f, 0, 0f)
        drawDiamondKnot(canvas, cx, lower, dp(8f), dp(2f), palette.thread, 0f, 0, 0f)
    }

    private fun drawCircleKnot(
        canvas: Canvas,
        cx: Float,
        cy: Float,
        outerRadius: Float,
        fillColor: Int,
        strokeWidth: Float,
        strokeColor: Int,
        haloSpread: Float,
    ) {
        if (haloSpread > 0f) {
            paint.reset()
            paint.isAntiAlias = true
            paint.style = Paint.Style.FILL
            paint.color = palette.halo
            canvas.drawCircle(cx, cy, outerRadius + haloSpread, paint)
        }
        paint.reset()
        paint.isAntiAlias = true
        paint.style = Paint.Style.FILL
        paint.color = fillColor
        canvas.drawCircle(cx, cy, outerRadius, paint)
        if (strokeWidth > 0f) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = strokeWidth
            paint.color = strokeColor
            canvas.drawCircle(cx, cy, outerRadius - strokeWidth / 2f, paint)
        }
    }

    private fun drawDiamondKnot(
        canvas: Canvas,
        cx: Float,
        cy: Float,
        size: Float,
        cornerRadius: Float,
        fillColor: Int,
        strokeWidth: Float,
        strokeColor: Int,
        haloSpread: Float,
    ) {
        canvas.save()
        canvas.rotate(45f, cx, cy)
        val half = size / 2f
        if (haloSpread > 0f) {
            paint.reset()
            paint.isAntiAlias = true
            paint.style = Paint.Style.FILL
            paint.color = palette.halo
            rectF.set(cx - half - haloSpread, cy - half - haloSpread, cx + half + haloSpread, cy + half + haloSpread)
            canvas.drawRoundRect(rectF, cornerRadius + haloSpread * 0.6f, cornerRadius + haloSpread * 0.6f, paint)
        }
        paint.reset()
        paint.isAntiAlias = true
        paint.style = Paint.Style.FILL
        paint.color = fillColor
        rectF.set(cx - half, cy - half, cx + half, cy + half)
        canvas.drawRoundRect(rectF, cornerRadius, cornerRadius, paint)
        if (strokeWidth > 0f) {
            val inset = strokeWidth / 2f
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = strokeWidth
            paint.color = strokeColor
            rectF.set(cx - half + inset, cy - half + inset, cx + half - inset, cy + half - inset)
            canvas.drawRoundRect(rectF, (cornerRadius - inset).coerceAtLeast(0.5f), (cornerRadius - inset).coerceAtLeast(0.5f), paint)
        }
        canvas.restore()
    }

    private fun drawFailKnot(canvas: Canvas, cx: Float, cy: Float) {
        val radius = dp(7f)
        val stroke = dp(1.5f)
        paint.reset()
        paint.isAntiAlias = true
        paint.style = Paint.Style.FILL
        paint.color = palette.surface
        canvas.drawCircle(cx, cy, radius, paint)

        paint.style = Paint.Style.STROKE
        paint.strokeWidth = stroke
        paint.strokeCap = Paint.Cap.ROUND
        paint.color = palette.err
        canvas.drawCircle(cx, cy, radius - stroke / 2f, paint)

        val arm = dp(2.2f)
        canvas.drawLine(cx - arm, cy - arm, cx + arm, cy + arm, paint)
        canvas.drawLine(cx + arm, cy - arm, cx - arm, cy + arm, paint)
    }

    private fun dp(value: Float): Float = value * density
}

/** 结在轨道内的纵向定位：单行居中、多行钉在首行中线，或在正文底部收尾。 */
sealed class KnotAnchor {
    object CENTER : KnotAnchor()
    data class Top(val yDp: Float) : KnotAnchor()
    data class Bottom(val yDp: Float) : KnotAnchor()
}

/**
 * 思考中 / 正在看图 / 查阅中 的 1.6s 线性扫光文字视图；减少动态效果时退回静态底色。
 */
class ShimmerTextView(context: Context) : TextView(context) {
    private var shimmerEnabled = false
    private var reducedMotion = false
    private var baseColor = QiaoyueOverlayPalette.LIGHT.ink2
    private var highlightColor = QiaoyueOverlayPalette.LIGHT.ink
    private var shaderMatrix = Matrix()
    private var shader: LinearGradient? = null
    private var animator: ValueAnimator? = null
    private var phase = 0f

    fun setShimmer(enabled: Boolean, baseColor: Int, highlightColor: Int, reducedMotion: Boolean) {
        this.shimmerEnabled = enabled
        this.baseColor = baseColor
        this.highlightColor = highlightColor
        this.reducedMotion = reducedMotion
        if (!enabled || reducedMotion) {
            animator?.cancel()
            animator = null
            paint.shader = null
            setTextColor(baseColor)
            invalidate()
            return
        }
        setTextColor(baseColor)
        rebuildShader()
        if (animator?.isRunning != true) {
            animator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = OverlaySpring.SHIMMER_CYCLE_MS
                repeatCount = ValueAnimator.INFINITE
                interpolator = LinearInterpolator()
                addUpdateListener {
                    phase = it.animatedValue as Float
                    invalidate()
                }
                start()
            }
        }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (shimmerEnabled && !reducedMotion) rebuildShader()
    }

    private fun rebuildShader() {
        val w = width.coerceAtLeast(1).toFloat()
        shader = LinearGradient(
            -w * 0.5f, 0f, w * 1.5f, 0f,
            intArrayOf(baseColor, baseColor, highlightColor, baseColor, baseColor),
            floatArrayOf(0f, 0.36f, 0.50f, 0.64f, 1f),
            Shader.TileMode.CLAMP,
        )
    }

    override fun onDraw(canvas: Canvas) {
        if (shimmerEnabled && !reducedMotion) {
            val activeShader = shader ?: run { rebuildShader(); shader }
            if (activeShader != null) {
                val w = width.coerceAtLeast(1).toFloat()
                val dx = w * (1.2f - 2.4f * phase)
                shaderMatrix.setTranslate(dx, 0f)
                activeShader.setLocalMatrix(shaderMatrix)
                paint.shader = activeShader
            }
        } else {
            paint.shader = null
        }
        super.onDraw(canvas)
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        animator?.cancel()
        animator = null
    }
}

/** 1dp 水平虚线分隔视图（标题行底边与参数块行间）。 */
class DashedDividerView(context: Context) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1f * density
        pathEffect = DashPathEffect(floatArrayOf(4f * density, 3f * density), 0f)
    }
    private val path = Path()

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    fun setColor(color: Int) {
        paint.color = color
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = (1f * density).toInt().coerceAtLeast(1)
        setMeasuredDimension(getDefaultSize(suggestedMinimumWidth, widthMeasureSpec), h)
    }

    override fun onDraw(canvas: Canvas) {
        val y = height / 2f
        path.reset()
        path.moveTo(0f, y)
        path.lineTo(width.toFloat(), y)
        canvas.drawPath(path, paint)
    }
}

/**
 * 16 × 28dp 迷你截图缩略图（圆角 4dp + 1dp outline 描边），
 * 有真实截屏位图时等比裁切显示，无位图时呈现简约线框手机占位。
 */
class MiniScreenshotView(context: Context) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val clipPath = Path()
    private val rectF = RectF()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var palette = QiaoyueOverlayPalette.LIGHT
    private var bitmap: Bitmap? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    fun bind(palette: QiaoyueOverlayPalette, thumbnail: Bitmap?) {
        this.palette = palette
        this.bitmap = thumbnail
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension((16f * density).toInt(), (28f * density).toInt())
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        val r = 4f * density
        val stroke = 1f * density

        rectF.set(0f, 0f, w, h)
        clipPath.reset()
        clipPath.addRoundRect(rectF, r, r, Path.Direction.CW)

        canvas.save()
        canvas.clipPath(clipPath)
        val bmp = bitmap?.takeIf { !it.isRecycled }
        if (bmp != null) {
            val scale = maxOf(w / bmp.width, h / bmp.height)
            val dw = bmp.width * scale
            val dh = bmp.height * scale
            val left = (w - dw) / 2f
            val top = (h - dh) / 2f
            rectF.set(left, top, left + dw, top + dh)
            paint.reset()
            paint.isAntiAlias = true
            paint.isFilterBitmap = true
            canvas.drawBitmap(bmp, null, rectF, paint)
        } else {
            paint.reset()
            paint.isAntiAlias = true
            paint.style = Paint.Style.FILL
            paint.color = if (palette.dark) 0xFF2E2A24.toInt() else Color.WHITE
            canvas.drawRect(0f, 0f, w, h, paint)

            val padH = 2f * density
            val padTop = 3f * density
            val barH = 3f * density
            paint.color = if (palette.dark) 0xFF4A453D.toInt() else 0xFFC9CED6.toInt()
            rectF.set(padH, padTop, w - padH, padTop + barH)
            canvas.drawRoundRect(rectF, 1f * density, 1f * density, paint)

            paint.color = if (palette.dark) 0xFF3A352D.toInt() else 0xFFE1E5EA.toInt()
            rectF.set(padH, padTop + barH + 2f * density, w - padH, h - padTop)
            canvas.drawRoundRect(rectF, 1f * density, 1f * density, paint)
        }
        canvas.restore()

        paint.reset()
        paint.isAntiAlias = true
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = stroke
        paint.color = palette.outline
        rectF.set(stroke / 2f, stroke / 2f, w - stroke / 2f, h - stroke / 2f)
        canvas.drawRoundRect(rectF, r, r, paint)
    }
}

/**
 * 确认卡片「仅本次 / 本轮均允许」两档分段选择器：
 * 高 40dp，内边距 3dp，轨道圆角 12dp，滑块圆角 9dp，滑块沿巧月滑块弹簧（ζ=0.80, ω=30, 280ms）移动。
 */
class SegmentedScopeView(
    context: Context,
    private val onSelect: (approveForRun: Boolean) -> Unit,
) : FrameLayout(context) {
    private val density = context.resources.displayMetrics.density
    private val thumb = View(context)
    private val onceLabel = TextView(context)
    private val runLabel = TextView(context)
    private var palette = QiaoyueOverlayPalette.LIGHT
    private var approveForRun = false
    private var reducedMotion = false
    private var thumbFraction = 0f
    private var animator: ValueAnimator? = null

    init {
        val pad = dp(3)
        setPadding(pad, pad, pad, pad)
        clipChildren = false
        clipToPadding = false
        contentDescription = "授权范围"

        thumb.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        thumb.elevation = dp(1).toFloat()
        addView(thumb, LayoutParams(0, LayoutParams.MATCH_PARENT))

        val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
        configureOption(onceLabel, "仅本次") { setSelectedScope(false, animate = true, notify = true) }
        configureOption(runLabel, "本轮均允许") { setSelectedScope(true, animate = true, notify = true) }
        row.addView(onceLabel, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        row.addView(runLabel, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        addView(row, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    private fun configureOption(view: TextView, label: String, onClick: () -> Unit) {
        view.text = label
        view.textSize = 13f
        view.typeface = QiaoyueOverlayTypography.sansMedium()
        view.gravity = Gravity.CENTER
        view.isClickable = true
        view.isFocusable = true
        view.setOnClickListener { onClick() }
    }

    fun applyTheme(palette: QiaoyueOverlayPalette, reducedMotion: Boolean) {
        this.palette = palette
        this.reducedMotion = reducedMotion
        background = QiaoyueOverlayDrawables.rounded(palette.track, dp(12).toFloat())
        thumb.background = QiaoyueOverlayDrawables.rounded(palette.surface, dp(9).toFloat())
        updateTextColors()
    }

    fun setSelectedScope(forRun: Boolean, animate: Boolean, notify: Boolean = false) {
        val changed = approveForRun != forRun
        approveForRun = forRun
        onceLabel.isSelected = !forRun
        runLabel.isSelected = forRun
        updateTextColors()

        val target = if (forRun) 1f else 0f
        animator?.cancel()
        if (!animate || reducedMotion || width <= 0) {
            thumbFraction = target
            positionThumb()
        } else {
            val start = thumbFraction
            animator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = OverlaySpring.SEGMENT_SNAP_DURATION_MS
                interpolator = OverlaySpring.SNAP
                addUpdateListener {
                    thumbFraction = start + (target - start) * (it.animatedValue as Float)
                    positionThumb()
                }
                start()
            }
        }
        if (changed && notify) onSelect(forRun)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        val innerWidth = (width - paddingLeft - paddingRight).coerceAtLeast(0)
        val halfWidth = innerWidth / 2
        if (thumb.layoutParams.width != halfWidth) {
            thumb.layoutParams = (thumb.layoutParams as LayoutParams).apply { width = halfWidth }
            thumb.measure(
                MeasureSpec.makeMeasureSpec(halfWidth, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec((height - paddingTop - paddingBottom).coerceAtLeast(0), MeasureSpec.EXACTLY),
            )
            thumb.layout(paddingLeft, paddingTop, paddingLeft + halfWidth, height - paddingBottom)
        }
        positionThumb()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val hSpec = MeasureSpec.makeMeasureSpec(dp(40), MeasureSpec.EXACTLY)
        super.onMeasure(widthMeasureSpec, hSpec)
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        animator?.cancel()
        animator = null
    }

    private fun positionThumb() {
        val innerWidth = (width - paddingLeft - paddingRight).coerceAtLeast(0)
        val halfWidth = innerWidth / 2f
        thumb.translationX = min(innerWidth - halfWidth, halfWidth * thumbFraction)
    }

    private fun updateTextColors() {
        onceLabel.setTextColor(if (!approveForRun) palette.ink else palette.ink2)
        runLabel.setTextColor(if (approveForRun) palette.ink else palette.ink2)
    }

    private fun dp(value: Int): Int = (value * density).toInt()
}
