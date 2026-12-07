package app.xiangyue.phase.accessibility

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ArgbEvaluator
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.*
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager

/**
 * 截图观察「收卷」与「端详」全屏不可触摸覆层（严格对齐设计稿「截图观察 · 效果」）：
 * - 1. 让位（0ms）：截图前调用 hideImmediate() 同一帧移除，不入镜；
 * - 3. 收卷：截好后一根茜色丝线（24dp haloAlpha + 2dp accent）480ms 自上而下扫过，
 *      同时四角 28×28dp 圆角取景框（3dp 线宽、14dp 圆角、距边 12dp）以回弹弹簧 420ms 从 scale 1.3 → 1.0 弹出；
 * - 4. 端详：取景框颜色平滑从 accent 退为 thread 留在四角，直到下一步动作让位或看图结束淡出。
 * - 减少动态效果：跳过扫线与缩放，直接静态显示四角 thread 取景框。
 */
class CaptureObservationOverlay(
    private val context: Context,
    private val windowType: Int = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
) {
    private val manager = context.getSystemService(WindowManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var view: ShutterView? = null
    private var sweepAnimator: ValueAnimator? = null
    private var cornerBounceAnimator: ValueAnimator? = null
    private var colorFadeAnimator: ValueAnimator? = null
    private var exitAnimator: ValueAnimator? = null
    private var deferredFadeRunnable: Runnable? = null
    private var playingShutter = false
    private var pendingFadeAfterShutter = false
    private var fadingOut = false

    val isHoldingFrame: Boolean
        get() = view != null && !fadingOut

    val isPlayingShutter: Boolean
        get() = playingShutter

    /** 进入看图态后取消任何延迟退场计划，使四角取景框稳定停留。 */
    fun cancelPendingFade() {
        pendingFadeAfterShutter = false
        deferredFadeRunnable?.let(handler::removeCallbacks)
        deferredFadeRunnable = null
    }

    fun playShutterAndHold(dark: Boolean) {
        hideImmediate()
        val palette = QiaoyueOverlayPalette.of(dark)
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)
        val shutter = ShutterView(context).apply {
            setPalette(palette)
            updateInsets(querySafeInsets())
        }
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
        manager.addView(shutter, layout)
        view = shutter
        fadingOut = false
        pendingFadeAfterShutter = false

        if (reduced) {
            playingShutter = false
            shutter.showSweep = false
            shutter.cornerScale = 1f
            shutter.cornerAlpha = 1f
            shutter.cornerColor = palette.thread
            shutter.invalidate()
            return
        }

        playingShutter = true
        shutter.showSweep = true
        shutter.sweepProgress = 0f
        shutter.cornerScale = 1.3f
        shutter.cornerAlpha = 0f
        shutter.cornerColor = palette.accent

        // 1. 480ms 茜色丝线自上而下扫卷（播放期间绝不被瞬态 snapshot 刷新掐断）
        sweepAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.SWEEP_DURATION_MS
            interpolator = OverlaySpring.sweepInterpolator()
            addUpdateListener {
                shutter.sweepProgress = it.animatedValue as Float
                shutter.invalidate()
            }
            addListener(object : AnimatorListenerAdapter() {
                private var cancelled = false
                override fun onAnimationCancel(animation: Animator) { cancelled = true }
                override fun onAnimationEnd(animation: Animator) {
                    if (cancelled || view !== shutter) return
                    playingShutter = false
                    shutter.showSweep = false
                    shutter.invalidate()
                    if (pendingFadeAfterShutter) {
                        pendingFadeAfterShutter = false
                        val fadeTask = Runnable { startFadeOutNow() }
                        deferredFadeRunnable = fadeTask
                        handler.postDelayed(fadeTask, 220L)
                        return
                    }
                    // 扫线完成后，取景框由茜色平滑退为丝线色留在四角
                    val eval = ArgbEvaluator()
                    colorFadeAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
                        duration = 300L
                        addUpdateListener { anim ->
                            val frac = anim.animatedValue as Float
                            shutter.cornerColor = eval.evaluate(frac, palette.accent, palette.thread) as Int
                            shutter.invalidate()
                        }
                        start()
                    }
                }
            })
            start()
        }

        // 2. 420ms 四角取景框回弹弹簧弹出（1.3 → 1.0）
        cornerBounceAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.VIEWFINDER_BOUNCE_MS
            interpolator = OverlaySpring.BOUNCE
            addUpdateListener {
                val spring = it.animatedValue as Float
                shutter.cornerScale = 1.3f - 0.3f * spring
                shutter.cornerAlpha = (it.animatedFraction * 2.5f).coerceIn(0f, 1f)
                shutter.invalidate()
            }
            start()
        }
    }

    /** 看图结束（进入常规操作或终态）时温和淡出四角取景框；若扫光仍在进行则等扫完再淡出。 */
    fun fadeOutAndClear() {
        if (view == null || fadingOut) return
        if (playingShutter) {
            pendingFadeAfterShutter = true
            return
        }
        startFadeOutNow()
    }

    private fun startFadeOutNow() {
        val shutter = view ?: return
        if (fadingOut) return
        deferredFadeRunnable?.let(handler::removeCallbacks)
        deferredFadeRunnable = null
        if (!QiaoyueOverlayDrawables.animatorsEnabled(context)) {
            hideImmediate()
            return
        }
        fadingOut = true
        playingShutter = false
        pendingFadeAfterShutter = false
        sweepAnimator?.cancel(); sweepAnimator = null
        cornerBounceAnimator?.cancel(); cornerBounceAnimator = null
        colorFadeAnimator?.cancel(); colorFadeAnimator = null
        exitAnimator?.cancel()
        shutter.showSweep = false
        val startAlpha = shutter.cornerAlpha
        exitAnimator = ValueAnimator.ofFloat(startAlpha, 0f).apply {
            duration = OverlaySpring.CLOSE_DURATION_MS
            interpolator = OverlaySpring.CRITICAL
            addUpdateListener {
                shutter.cornerAlpha = (it.animatedValue as Float).coerceIn(0f, 1f)
                shutter.invalidate()
            }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    if (exitAnimator === animation) hideImmediate()
                }
            })
            start()
        }
    }

    /** 截图前同一帧同步移除，绝不残留于截图画面中。 */
    fun hideImmediate() {
        playingShutter = false
        pendingFadeAfterShutter = false
        fadingOut = false
        deferredFadeRunnable?.let(handler::removeCallbacks)
        deferredFadeRunnable = null
        sweepAnimator?.cancel(); sweepAnimator = null
        cornerBounceAnimator?.cancel(); cornerBounceAnimator = null
        colorFadeAnimator?.cancel(); colorFadeAnimator = null
        exitAnimator?.cancel(); exitAnimator = null
        view?.let { v ->
            try {
                manager.removeViewImmediate(v)
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
                try { manager.removeView(v) } catch (_: Exception) {}
            }
        }
        view = null
    }

    private fun querySafeInsets(): Rect {
        if (Build.VERSION.SDK_INT >= 30) {
            val metrics = manager.currentWindowMetrics
            val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            return Rect(insets.left, insets.top, insets.right, insets.bottom)
        }
        return Rect(0, 0, 0, 0)
    }

    private class ShutterView(context: Context) : View(context) {
        private val density = context.resources.displayMetrics.density
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val cornerPath = Path()
        private var palette = QiaoyueOverlayPalette.LIGHT
        private val insets = Rect()

        var showSweep = false
        var sweepProgress = 0f
        var cornerScale = 1f
        var cornerAlpha = 1f
        var cornerColor = QiaoyueOverlayPalette.LIGHT.accent

        init {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        fun setPalette(p: QiaoyueOverlayPalette) {
            palette = p
        }

        fun updateInsets(rect: Rect) {
            insets.set(rect)
        }

        override fun onDraw(canvas: Canvas) {
            val w = width.toFloat()
            val h = height.toFloat()
            if (w <= 0f || h <= 0f) return

            // 茜色扫线（24dp haloAlpha 尾迹 + 2dp accent 亮线）
            if (showSweep) {
                val trailH = dp(24f)
                val lineH = dp(2f)
                val totalH = trailH + lineH
                val topY = -totalH + (h + totalH) * sweepProgress

                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.FILL
                paint.color = palette.haloAlpha
                canvas.drawRect(0f, topY, w, topY + trailH, paint)

                paint.color = palette.accent
                canvas.drawRect(0f, topY + trailH, w, topY + totalH, paint)
            }

            // 四角 28×28dp 圆角 L 形取景框（线宽 3dp、圆角 14dp、距安全边缘 12dp）
            if (cornerAlpha > 0.01f) {
                val margin = dp(12f)
                val left = insets.left + margin
                val top = insets.top + margin
                val right = w - insets.right - margin
                val bottom = h - insets.bottom - margin
                val arm = dp(28f)
                val radius = dp(14f)
                val stroke = dp(3f)

                paint.reset()
                paint.isAntiAlias = true
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = stroke
                paint.strokeCap = Paint.Cap.ROUND
                paint.strokeJoin = Paint.Join.ROUND
                paint.color = cornerColor
                paint.alpha = (cornerAlpha.coerceIn(0f, 1f) * 255).toInt()

                // 左上角
                drawCorner(canvas, left, top, cornerScale) {
                    cornerPath.reset()
                    cornerPath.moveTo(left, top + arm)
                    cornerPath.lineTo(left, top + radius)
                    cornerPath.quadTo(left, top, left + radius, top)
                    cornerPath.lineTo(left + arm, top)
                    canvas.drawPath(cornerPath, paint)
                }
                // 右上角
                drawCorner(canvas, right, top, cornerScale) {
                    cornerPath.reset()
                    cornerPath.moveTo(right - arm, top)
                    cornerPath.lineTo(right - radius, top)
                    cornerPath.quadTo(right, top, right, top + radius)
                    cornerPath.lineTo(right, top + arm)
                    canvas.drawPath(cornerPath, paint)
                }
                // 左下角
                drawCorner(canvas, left, bottom, cornerScale) {
                    cornerPath.reset()
                    cornerPath.moveTo(left, bottom - arm)
                    cornerPath.lineTo(left, bottom - radius)
                    cornerPath.quadTo(left, bottom, left + radius, bottom)
                    cornerPath.lineTo(left + arm, bottom)
                    canvas.drawPath(cornerPath, paint)
                }
                // 右下角
                drawCorner(canvas, right, bottom, cornerScale) {
                    cornerPath.reset()
                    cornerPath.moveTo(right - arm, bottom)
                    cornerPath.lineTo(right - radius, bottom)
                    cornerPath.quadTo(right, bottom, right, bottom - radius)
                    cornerPath.lineTo(right, bottom - arm)
                    canvas.drawPath(cornerPath, paint)
                }
            }
        }

        private inline fun drawCorner(canvas: Canvas, pivotX: Float, pivotY: Float, scale: Float, draw: () -> Unit) {
            canvas.save()
            canvas.scale(scale, scale, pivotX, pivotY)
            draw()
            canvas.restore()
        }

        private fun dp(value: Float): Float = value * density
    }
}
