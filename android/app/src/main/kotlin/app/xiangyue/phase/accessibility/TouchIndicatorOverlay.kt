package app.xiangyue.phase.accessibility

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.*
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

data class SwipeIndicatorSegment(val x1: Float, val y1: Float, val x2: Float, val y2: Float)

/**
 * 不可触摸全屏落点提示覆层（严格对齐设计稿「落点提示 · 不可触摸，截图前隐藏」）：
 * 1. 单击/长按：48dp 茜晕外圈扩散一次（scale 0.45 → 1.5, alpha 1 → 0）+ 10dp 茜色中心点，600ms 后淡出；
 * 2. 手势组：按执行顺序编号（22dp 茜圆 + 等宽白/深字序号 + 5dp 外晕 + 丝线虚线串联）；
 * 3. 滑动：10dp 茜晕底层轨 + 2dp 茜色轨 + 方向箭头 + 5dp 起点实心点；
 * 4. 等你确认：2dp 茜色虚线框出目标控件 + 「将点击 / 将操作」胶囊，批准前不触碰。
 */
class TouchIndicatorOverlay(
    private val context: Context,
    private val windowType: Int = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
) {
    private val manager = context.getSystemService(WindowManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var canvasView: IndicatorCanvasView? = null
    private var fadeAnimator: ValueAnimator? = null
    private var clearRunnable: Runnable? = null

    fun showTap(x: Float, y: Float, dark: Boolean) {
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)
        val view = ensureAttached(dark)
        cancelPending()
        view.setMode(IndicatorMode.Tap(x, y), reduced)
        if (reduced) {
            scheduleClear(360L)
        } else {
            runProgress(OverlaySpring.TAP_PING_DURATION_MS, autoClear = true) { progress ->
                view.setProgress(progress)
            }
        }
    }

    fun showSwipe(x1: Float, y1: Float, x2: Float, y2: Float, dark: Boolean) {
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)
        val view = ensureAttached(dark)
        cancelPending()
        view.setMode(IndicatorMode.Swipe(SwipeIndicatorSegment(x1, y1, x2, y2)), reduced)
        if (reduced) {
            scheduleClear(420L)
        } else {
            runProgress(650L, autoClear = true) { progress ->
                view.setProgress(progress)
            }
        }
    }

    fun showGestureBatch(
        points: List<Pair<Float, Float>>,
        swipes: List<SwipeIndicatorSegment>,
        dark: Boolean,
        autoDismissMs: Long = 0L,
    ) {
        if (points.isEmpty() && swipes.isEmpty()) return
        if (points.size == 1 && swipes.isEmpty()) {
            showTap(points[0].first, points[0].second, dark)
            return
        }
        if (points.isEmpty() && swipes.size == 1) {
            val s = swipes[0]
            showSwipe(s.x1, s.y1, s.x2, s.y2, dark)
            return
        }
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)
        val view = ensureAttached(dark)
        cancelPending()
        view.setMode(IndicatorMode.GestureBatch(points, swipes), reduced)
        view.setProgress(1f)
        if (autoDismissMs > 0L) scheduleClear(autoDismissMs)
    }

    fun showConfirmTarget(
        bounds: OverlayRect?,
        point: Pair<Float, Float>?,
        badgeLabel: String,
        dark: Boolean,
    ) {
        if (bounds == null && point == null) {
            hideImmediate()
            return
        }
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)
        val view = ensureAttached(dark)
        cancelPending()
        view.setMode(IndicatorMode.ConfirmTarget(bounds, point, badgeLabel), reduced)
        view.setProgress(1f)
    }

    /** 截图或结束前同一帧立即同步移除，避免任何残影进入画面。 */
    fun hideImmediate() {
        cancelPending()
        canvasView?.let { v ->
            try {
                manager.removeViewImmediate(v)
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
                try { manager.removeView(v) } catch (_: Exception) {}
            }
        }
        canvasView = null
    }

    private fun ensureAttached(dark: Boolean): IndicatorCanvasView {
        val existing = canvasView
        val palette = QiaoyueOverlayPalette.of(dark)
        if (existing != null && existing.isAttachedToWindow) {
            existing.setPalette(palette)
            return existing
        }
        hideImmediate()
        val view = IndicatorCanvasView(context).apply { setPalette(palette) }
        val layout = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            windowType,
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            OverlayHost.resolveNonTouchableAlpha(context, windowType)?.let { alpha = it }
            if (Build.VERSION.SDK_INT >= 28) {
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
            if (Build.VERSION.SDK_INT >= 30) setFitInsetsTypes(0)
        }
        manager.addView(view, layout)
        canvasView = view
        return view
    }

    private fun runProgress(durationMs: Long, autoClear: Boolean, onUpdate: (Float) -> Unit) {
        fadeAnimator?.cancel()
        fadeAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = durationMs
            interpolator = OverlaySpring.sweepInterpolator()
            addUpdateListener { onUpdate(it.animatedValue as Float) }
            if (autoClear) {
                addListener(object : AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: Animator) {
                        if (fadeAnimator === animation) hideImmediate()
                    }
                })
            }
            start()
        }
    }

    private fun scheduleClear(delayMs: Long) {
        clearRunnable?.let(handler::removeCallbacks)
        clearRunnable = Runnable { hideImmediate() }.also { handler.postDelayed(it, delayMs) }
    }

    private fun cancelPending() {
        fadeAnimator?.cancel()
        fadeAnimator = null
        clearRunnable?.let(handler::removeCallbacks)
        clearRunnable = null
    }

    private sealed interface IndicatorMode {
        data class Tap(val x: Float, val y: Float) : IndicatorMode
        data class Swipe(val segment: SwipeIndicatorSegment) : IndicatorMode
        data class GestureBatch(
            val points: List<Pair<Float, Float>>,
            val swipes: List<SwipeIndicatorSegment>,
        ) : IndicatorMode
        data class ConfirmTarget(
            val bounds: OverlayRect?,
            val point: Pair<Float, Float>?,
            val badgeLabel: String,
        ) : IndicatorMode
    }

    private class IndicatorCanvasView(context: Context) : View(context) {
        private val density = context.resources.displayMetrics.density
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            typeface = QiaoyueOverlayTypography.monoSemibold()
        }
        private val badgeTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.LEFT
            typeface = QiaoyueOverlayTypography.sansSemibold()
        }
        private val dashThreadEffect = DashPathEffect(floatArrayOf(dp(4f), dp(4f)), 0f)
        private val dashConfirmEffect = DashPathEffect(floatArrayOf(dp(6f), dp(4f)), 0f)
        private val path = Path()
        private val rectF = RectF()
        private var palette = QiaoyueOverlayPalette.LIGHT
        private var mode: IndicatorMode? = null
        private var progress = 1f
        private var reducedMotion = false

        init {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        fun setPalette(p: QiaoyueOverlayPalette) {
            palette = p
            invalidate()
        }

        fun setMode(m: IndicatorMode, reduced: Boolean) {
            mode = m
            reducedMotion = reduced
            progress = if (reduced) 1f else 0f
            invalidate()
        }

        fun setProgress(value: Float) {
            progress = value.coerceIn(0f, 1f)
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            val active = mode ?: return
            when (active) {
                is IndicatorMode.Tap -> drawTap(canvas, active)
                is IndicatorMode.Swipe -> drawSwipe(canvas, active.segment, progress)
                is IndicatorMode.GestureBatch -> drawBatch(canvas, active)
                is IndicatorMode.ConfirmTarget -> drawConfirm(canvas, active)
            }
        }

        private fun drawTap(canvas: Canvas, tap: IndicatorMode.Tap) {
            val p = if (reducedMotion) 0.35f else progress
            val ringRadius = dp(24f) * (0.45f + 1.05f * p)
            val ringAlpha = ((1f - p).coerceIn(0f, 1f) * 255).toInt()
            val dotAlpha = (if (p > 0.72f) ((1f - (p - 0.72f) / 0.28f).coerceIn(0f, 1f)) else 1f)

            // 扩散外圈
            if (ringAlpha > 0) {
                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.FILL
                paint.color = withAlphaScale(palette.haloAlpha, (1f - p).coerceIn(0f, 1f))
                canvas.drawCircle(tap.x, tap.y, ringRadius, paint)

                paint.style = Paint.Style.STROKE
                paint.strokeWidth = dp(2f)
                paint.color = palette.accent
                paint.alpha = ringAlpha
                canvas.drawCircle(tap.x, tap.y, ringRadius - dp(1f), paint)
            }

            // 中心 10dp 茜色实心圆 + 4dp 茜晕
            paint.reset()
            paint.isAntiAlias = true
            paint.style = Paint.Style.FILL
            paint.color = withAlphaScale(palette.haloAlpha, dotAlpha)
            canvas.drawCircle(tap.x, tap.y, dp(9f), paint)

            paint.color = palette.accent
            paint.alpha = (dotAlpha * 255).toInt()
            canvas.drawCircle(tap.x, tap.y, dp(5f), paint)
        }

        private fun drawSwipe(canvas: Canvas, seg: SwipeIndicatorSegment, p: Float) {
            val grow = if (reducedMotion) 1f else (p / 0.55f).coerceIn(0f, 1f)
            val fade = if (reducedMotion) 1f else if (p > 0.68f) ((1f - (p - 0.68f) / 0.32f).coerceIn(0f, 1f)) else 1f
            val curX = seg.x1 + (seg.x2 - seg.x1) * grow
            val curY = seg.y1 + (seg.y2 - seg.y1) * grow

            // 底层 10dp halo 宽轨
            paint.reset()
            paint.isAntiAlias = true
            paint.style = Paint.Style.STROKE
            paint.strokeCap = Paint.Cap.ROUND
            paint.strokeWidth = dp(10f)
            paint.color = palette.halo
            paint.alpha = (fade * 255).toInt()
            canvas.drawLine(seg.x1, seg.y1, curX, curY, paint)

            // 上层 2dp 茜色主轨
            paint.strokeWidth = dp(2f)
            paint.color = palette.accent
            paint.alpha = (fade * 255).toInt()
            canvas.drawLine(seg.x1, seg.y1, curX, curY, paint)

            // 方向箭头
            if (grow > 0.15f) {
                val angle = atan2((seg.y2 - seg.y1).toDouble(), (seg.x2 - seg.x1).toDouble())
                val wing = dp(12f)
                val spread = Math.toRadians(36.0)
                val lx = (curX - wing * cos(angle - spread)).toFloat()
                val ly = (curY - wing * sin(angle - spread)).toFloat()
                val rx = (curX - wing * cos(angle + spread)).toFloat()
                val ry = (curY - wing * sin(angle + spread)).toFloat()
                paint.strokeJoin = Paint.Join.ROUND
                path.reset()
                path.moveTo(lx, ly)
                path.lineTo(curX, curY)
                path.lineTo(rx, ry)
                canvas.drawPath(path, paint)
            }

            // 起点 5dp 实心圆
            paint.style = Paint.Style.FILL
            paint.color = palette.accent
            paint.alpha = (fade * 255).toInt()
            canvas.drawCircle(seg.x1, seg.y1, dp(5f), paint)
        }

        private fun drawBatch(canvas: Canvas, batch: IndicatorMode.GestureBatch) {
            // 滑动轨迹先绘于底层
            batch.swipes.forEach { drawSwipe(canvas, it, 0.55f) }

            // 点间丝线虚线连接
            if (batch.points.size >= 2) {
                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = dp(2f)
                paint.color = palette.thread
                paint.pathEffect = dashThreadEffect
                path.reset()
                path.moveTo(batch.points[0].first, batch.points[0].second)
                for (i in 1 until batch.points.size) {
                    val prev = batch.points[i - 1]
                    val curr = batch.points[i]
                    val midX = (prev.first + curr.first) / 2f
                    val midY = (prev.second + curr.second) / 2f
                    path.quadTo(prev.first, prev.second, midX, midY)
                }
                val last = batch.points.last()
                path.lineTo(last.first, last.second)
                canvas.drawPath(path, paint)
            }

            // 编号圆点（22dp 茜圆 + 5dp haloAlpha 晕 + 12sp Mono 序号）
            textPaint.textSize = dp(12f)
            textPaint.color = palette.onAccent
            val fm = textPaint.fontMetrics
            val textOffset = -(fm.ascent + fm.descent) / 2f
            batch.points.forEachIndexed { index, (x, y) ->
                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.FILL
                paint.color = palette.haloAlpha
                canvas.drawCircle(x, y, dp(16f), paint)

                paint.color = palette.accent
                canvas.drawCircle(x, y, dp(11f), paint)

                canvas.drawText("${index + 1}", x, y + textOffset, textPaint)
            }
        }

        private fun drawConfirm(canvas: Canvas, target: IndicatorMode.ConfirmTarget) {
            val anchorRect: RectF
            if (target.bounds != null) {
                val pad = dp(5f)
                anchorRect = RectF(
                    target.bounds.left - pad,
                    target.bounds.top - pad,
                    target.bounds.right + pad,
                    target.bounds.bottom + pad,
                )
                val radius = min(anchorRect.height() / 2f, dp(26f))
                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = dp(2f)
                paint.color = palette.accent
                paint.pathEffect = dashConfirmEffect
                canvas.drawRoundRect(anchorRect, radius, radius, paint)
            } else {
                val pt = target.point ?: return
                val r = dp(24f)
                anchorRect = RectF(pt.first - r, pt.second - r, pt.first + r, pt.second + r)
                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.FILL
                paint.color = palette.haloAlpha
                canvas.drawCircle(pt.first, pt.second, r, paint)

                paint.style = Paint.Style.STROKE
                paint.strokeWidth = dp(2f)
                paint.color = palette.accent
                paint.pathEffect = dashConfirmEffect
                canvas.drawCircle(pt.first, pt.second, r, paint)

                paint.pathEffect = null
                paint.style = Paint.Style.FILL
                paint.color = palette.accent
                canvas.drawCircle(pt.first, pt.second, dp(5f), paint)
            }

            // 「将点击」胶囊标签（高 22dp，圆角 8dp，padding 0 8dp，halo 底，accent w600）
            badgeTextPaint.textSize = dp(12f)
            badgeTextPaint.color = palette.accent
            val labelW = badgeTextPaint.measureText(target.badgeLabel)
            val badgeW = labelW + dp(16f)
            val badgeH = dp(22f)
            val gap = dp(8f)
            val badgeLeft = (anchorRect.left + dp(12f)).coerceIn(dp(8f), (width - badgeW - dp(8f)).coerceAtLeast(dp(8f)))
            val preferTop = anchorRect.top - gap - badgeH
            val badgeTop = if (preferTop >= dp(36f)) preferTop else (anchorRect.bottom + gap).coerceAtMost((height - badgeH - dp(8f)).coerceAtLeast(dp(8f)))

            rectF.set(badgeLeft, badgeTop, badgeLeft + badgeW, badgeTop + badgeH)
            paint.reset()
            paint.isAntiAlias = true
            paint.style = Paint.Style.FILL
            paint.color = palette.halo
            canvas.drawRoundRect(rectF, dp(8f), dp(8f), paint)

            val fm = badgeTextPaint.fontMetrics
            val baseline = rectF.centerY() - (fm.ascent + fm.descent) / 2f
            canvas.drawText(target.badgeLabel, rectF.left + dp(8f), baseline, badgeTextPaint)
        }

        private fun withAlphaScale(argb: Int, scale: Float): Int {
            val a = (Color.alpha(argb) * scale.coerceIn(0f, 1f)).toInt()
            return Color.argb(a, Color.red(argb), Color.green(argb), Color.blue(argb))
        }

        private fun dp(value: Float): Float = value * density
    }
}
