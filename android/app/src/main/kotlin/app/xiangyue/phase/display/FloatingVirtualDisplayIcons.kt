package app.xiangyue.phase.display

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.View
import android.view.animation.LinearInterpolator
import app.xiangyue.phase.accessibility.OverlaySpring
import kotlin.math.PI
import kotlin.math.sin

/** 悬浮虚拟屏窗口内置矢量图标类型（对齐 Lucide 2dp 线宽风格，严禁使用 Emoji 替代）。 */
internal enum class FloatingDisplayIconKind {
    RETURN_WORKBENCH,
    MINIMIZE,
    EXPAND,
    CLOSE,
    BACK,
    HOME,
    RESIZE_PRESET,
    CORNER_GRIP,
}

/** 轻量自绘矢量图标控件：单次 Canvas 路径绘制，无位图内存占用。 */
internal class FloatingDisplayIconView(
    context: Context,
    private val kind: FloatingDisplayIconKind,
    iconColor: Int,
) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = iconColor
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        strokeWidth = 1.8f * density
    }
    private val path = Path()
    private val rect = RectF()

    fun setIconColor(color: Int) {
        if (strokePaint.color == color) return
        strokePaint.color = color
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return
        val size = minOf(w, h) * 0.50f
        val cx = w * 0.5f
        val cy = h * 0.5f
        val r = size * 0.5f
        path.reset()

        when (kind) {
            FloatingDisplayIconKind.RETURN_WORKBENCH -> {
                // 对齐 Lucide panelRight：圆角方框 + 右侧栏分割线
                rect.set(cx - r, cy - r * 0.85f, cx + r, cy + r * 0.85f)
                canvas.drawRoundRect(rect, 2.2f * density, 2.2f * density, strokePaint)
                val splitX = cx + r * 0.34f
                canvas.drawLine(splitX, rect.top, splitX, rect.bottom, strokePaint)
            }
            FloatingDisplayIconKind.MINIMIZE -> {
                canvas.drawLine(cx - r * 0.82f, cy, cx + r * 0.82f, cy, strokePaint)
            }
            FloatingDisplayIconKind.EXPAND -> {
                // 向下/展开双斜角图标
                path.moveTo(cx - r * 0.7f, cy - r * 0.25f)
                path.lineTo(cx, cy + r * 0.45f)
                path.lineTo(cx + r * 0.7f, cy - r * 0.25f)
                canvas.drawPath(path, strokePaint)
            }
            FloatingDisplayIconKind.CLOSE -> {
                val d = r * 0.72f
                canvas.drawLine(cx - d, cy - d, cx + d, cy + d, strokePaint)
                canvas.drawLine(cx + d, cy - d, cx - d, cy + d, strokePaint)
            }
            FloatingDisplayIconKind.BACK -> {
                path.moveTo(cx + r * 0.3f, cy - r * 0.72f)
                path.lineTo(cx - r * 0.42f, cy)
                path.lineTo(cx + r * 0.3f, cy + r * 0.72f)
                canvas.drawPath(path, strokePaint)
            }
            FloatingDisplayIconKind.HOME -> {
                canvas.drawCircle(cx, cy, r * 0.68f, strokePaint)
            }
            FloatingDisplayIconKind.RESIZE_PRESET -> {
                // 对角双向扩展箭头
                val d = r * 0.78f
                path.moveTo(cx + d * 0.25f, cy - d)
                path.lineTo(cx + d, cy - d)
                path.lineTo(cx + d, cy - d * 0.25f)
                path.moveTo(cx + d, cy - d)
                path.lineTo(cx + d * 0.2f, cy - d * 0.2f)
                path.moveTo(cx - d * 0.25f, cy + d)
                path.lineTo(cx - d, cy + d)
                path.lineTo(cx - d, cy + d * 0.25f)
                path.moveTo(cx - d, cy + d)
                path.lineTo(cx - d * 0.2f, cy + d * 0.2f)
                canvas.drawPath(path, strokePaint)
            }
            FloatingDisplayIconKind.CORNER_GRIP -> {
                // 右下角两条极细 45° 缩放握线
                strokePaint.strokeWidth = 1.5f * density
                val right = w - 4f * density
                val bottom = h - 4f * density
                canvas.drawLine(right - 8f * density, bottom, right, bottom - 8f * density, strokePaint)
                canvas.drawLine(right - 4f * density, bottom, right, bottom - 4f * density, strokePaint)
            }
        }
    }
}

/** 巧月状态指示圆点：相月操作中以茜色呼吸晕脉动，实时就绪态为静态苔色圆点（零动画能耗）。 */
internal class FloatingStatusDotView(context: Context) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val dotPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var breathing = false
    private var phase = 0f
    private var animator: ValueAnimator? = null

    fun configure(dotColor: Int, haloColor: Int, breathe: Boolean, animationsEnabled: Boolean) {
        dotPaint.color = dotColor
        haloPaint.color = haloColor
        val shouldBreathe = breathe && animationsEnabled
        if (breathing != shouldBreathe) {
            breathing = shouldBreathe
            if (shouldBreathe) startBreathing() else stopBreathing()
        }
        invalidate()
    }

    private fun startBreathing() {
        if (animator != null) return
        animator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.BREATHE_CYCLE_MS
            repeatCount = ValueAnimator.INFINITE
            interpolator = LinearInterpolator()
            addUpdateListener {
                phase = it.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    private fun stopBreathing() {
        animator?.cancel()
        animator = null
        phase = 0f
    }

    override fun onDetachedFromWindow() {
        stopBreathing()
        super.onDetachedFromWindow()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val cx = width * 0.5f
        val cy = height * 0.5f
        val baseRadius = 3.2f * density
        if (breathing) {
            val pulse = (0.5f - 0.5f * sin(phase * 2.0 * PI + PI * 0.5)).toFloat()
            val haloRadius = baseRadius + (2.0f + pulse * 2.4f) * density
            canvas.drawCircle(cx, cy, haloRadius, haloPaint)
        }
        canvas.drawCircle(cx, cy, baseRadius, dotPaint)
    }
}
