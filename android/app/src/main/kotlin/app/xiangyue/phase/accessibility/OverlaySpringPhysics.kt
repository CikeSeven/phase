package app.xiangyue.phase.accessibility

import android.animation.TimeInterpolator
import android.view.animation.PathInterpolator
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * 巧月四档物理弹簧解析解（严格对齐 DESIGN.md §7 与设计稿「规格与动效」）：
 * - 标准（Standard）: ζ = 0.70, ω = 28（stiffness = 784, damping = 39.2）— 展开/收起 340ms、避让 300ms
 * - 回弹（Bounce）:   ζ = 0.50, ω = 32（stiffness = 1024, damping = 32.0）— 拖动吸附 420ms、新节点 420ms、取景框 420ms
 * - 滑块（Snap）:     ζ = 0.80, ω = 30（stiffness = 900, damping = 48.0）— 分段选择器滑块 280ms
 * - 临界（Critical）: ζ = 1.00, ω = 34（stiffness = 1156, damping = 68.0）— 收敛/关闭 240–280ms
 *
 * 超调档位输出可能短暂大于 1.0，不得直接传给 View.alpha（透明度须夹紧在 [0, 1]）。
 */
class OverlaySpring(
    val dampingRatio: Double,
    val angularFrequency: Double,
    val durationMs: Long,
) : TimeInterpolator {
    private val durationSec = durationMs / 1000.0
    private val endValue = rawDisplacement(durationSec).let { if (it == 0.0) 1.0 else it }

    fun evaluate(fraction: Float): Float {
        if (fraction <= 0f) return 0f
        if (fraction >= 1f) return 1f
        val t = fraction.toDouble() * durationSec
        return (rawDisplacement(t) / endValue).toFloat()
    }

    override fun getInterpolation(input: Float): Float = evaluate(input)

    private fun rawDisplacement(t: Double): Double {
        val z = dampingRatio
        val w = angularFrequency
        return when {
            z < 1.0 - 1e-6 -> {
                val wd = w * sqrt(1.0 - z * z)
                val decay = exp(-z * w * t)
                1.0 - decay * (cos(wd * t) + (z * w / wd) * sin(wd * t))
            }
            z <= 1.0 + 1e-6 -> {
                val decay = exp(-w * t)
                1.0 - decay * (1.0 + w * t)
            }
            else -> {
                val root = sqrt(z * z - 1.0)
                val r1 = -w * (z - root)
                val r2 = -w * (z + root)
                val c1 = r2 / (r2 - r1)
                val c2 = -r1 / (r2 - r1)
                1.0 - (c1 * exp(r1 * t) + c2 * exp(r2 * t))
            }
        }
    }

    companion object {
        const val EXPAND_DURATION_MS = 340L
        const val AVOID_DURATION_MS = 300L
        const val SNAP_DOCK_DURATION_MS = 420L
        const val KNOT_POP_DURATION_MS = 420L
        const val VIEWFINDER_BOUNCE_MS = 420L
        const val SEGMENT_SNAP_DURATION_MS = 280L
        const val CLOSE_DURATION_MS = 240L
        const val LINE_GROW_DURATION_MS = 190L
        const val SWEEP_DURATION_MS = 480L
        const val TAP_PING_DURATION_MS = 600L
        const val BREATHE_CYCLE_MS = 1500L
        const val SHIMMER_CYCLE_MS = 1600L

        val STANDARD_EXPAND = OverlaySpring(0.70, 28.0, EXPAND_DURATION_MS)
        val STANDARD_AVOID = OverlaySpring(0.70, 28.0, AVOID_DURATION_MS)
        val BOUNCE = OverlaySpring(0.50, 32.0, SNAP_DOCK_DURATION_MS)
        val SNAP = OverlaySpring(0.80, 30.0, SEGMENT_SNAP_DURATION_MS)
        val CRITICAL = OverlaySpring(1.00, 34.0, CLOSE_DURATION_MS)

        fun lineOutInterpolator(): TimeInterpolator = PathInterpolator(0.2f, 0.9f, 0.25f, 1f)
        fun sweepInterpolator(): TimeInterpolator = PathInterpolator(0.2f, 0f, 0f, 1f)
    }
}
