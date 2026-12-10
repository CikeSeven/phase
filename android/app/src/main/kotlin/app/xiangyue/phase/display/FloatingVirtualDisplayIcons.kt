package app.xiangyue.phase.display

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.View
import android.view.animation.LinearInterpolator
import app.xiangyue.phase.accessibility.OverlaySpring
import kotlin.math.PI
import kotlin.math.sin

/** 悬浮虚拟屏窗口内置图标类型：与 Flutter 侧同源的巧月丝线图标（严禁使用 Emoji 替代）。 */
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

/**
 * 一枚丝线图标的预编译指令（24 网格）：描线、结、填充三组，编码同 Flutter 侧
 * `QiaoyuePathOp`（0 moveTo · 1 lineTo · 2 cubicTo · 3 close）。常量由
 * `tool/generate_icons.dart` 生成到 `QiaoyueNativeIcons.g.kt`。
 */
internal class QiaoyueNativeIcon(
    stroke: FloatArray,
    knot: FloatArray,
    fill: FloatArray,
) {
    val strokePath: Path = decode(stroke)
    val knotPath: Path = decode(knot)
    val fillPath: Path = decode(fill)

    private companion object {
        fun decode(commands: FloatArray): Path {
            val path = Path()
            var i = 0
            while (i < commands.size) {
                when (commands[i].toInt()) {
                    0 -> { path.moveTo(commands[i + 1], commands[i + 2]); i += 3 }
                    1 -> { path.lineTo(commands[i + 1], commands[i + 2]); i += 3 }
                    2 -> {
                        path.cubicTo(
                            commands[i + 1], commands[i + 2],
                            commands[i + 3], commands[i + 4],
                            commands[i + 5], commands[i + 6],
                        )
                        i += 7
                    }
                    3 -> { path.close(); i += 1 }
                    else -> error("未知图标指令 ${commands[i]}")
                }
            }
            return path
        }
    }
}

/**
 * 轻量自绘图标控件：按 24 网格缩放绘制巧月丝线图标，无位图内存占用。
 * 线宽同 Flutter 侧规则：网格单位 1.5，图标边长 16dp 及以下补到 1.75；结与线同色。
 */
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
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = iconColor
        style = Paint.Style.FILL
    }

    private val icon: QiaoyueNativeIcon? = when (kind) {
        FloatingDisplayIconKind.RETURN_WORKBENCH -> QiaoyueNativeIcons.workbench
        FloatingDisplayIconKind.MINIMIZE -> QiaoyueNativeIcons.exitFullscreen
        FloatingDisplayIconKind.EXPAND -> QiaoyueNativeIcons.chevronDown
        FloatingDisplayIconKind.CLOSE -> QiaoyueNativeIcons.close
        FloatingDisplayIconKind.BACK -> QiaoyueNativeIcons.back
        FloatingDisplayIconKind.HOME -> QiaoyueNativeIcons.home
        FloatingDisplayIconKind.RESIZE_PRESET -> QiaoyueNativeIcons.fullscreen
        FloatingDisplayIconKind.CORNER_GRIP -> null
    }

    fun setIconColor(color: Int) {
        if (strokePaint.color == color) return
        strokePaint.color = color
        fillPaint.color = color
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return
        val glyph = icon
        if (glyph == null) {
            drawCornerGrip(canvas, w, h)
            return
        }
        // 图标占控件短边的一半，居中；路径在 24 网格内，整体缩放后线宽也按网格单位给。
        val size = minOf(w, h) * 0.5f
        val scale = size / GRID
        strokePaint.strokeWidth = if (size <= 16f * density) 1.75f else 1.5f
        canvas.save()
        canvas.translate((w - size) * 0.5f, (h - size) * 0.5f)
        canvas.scale(scale, scale)
        canvas.drawPath(glyph.strokePath, strokePaint)
        canvas.drawPath(glyph.fillPath, fillPaint)
        canvas.drawPath(glyph.knotPath, fillPaint)
        canvas.restore()
    }

    /** 右下角两条 45° 缩放握线：拖拽把手而非功能图标，保持极细。 */
    private fun drawCornerGrip(canvas: Canvas, w: Float, h: Float) {
        strokePaint.strokeWidth = 1.5f * density
        val right = w - 4f * density
        val bottom = h - 4f * density
        canvas.drawLine(right - 8f * density, bottom, right, bottom - 8f * density, strokePaint)
        canvas.drawLine(right - 4f * density, bottom, right, bottom - 4f * density, strokePaint)
    }

    private companion object {
        const val GRID = 24f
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
