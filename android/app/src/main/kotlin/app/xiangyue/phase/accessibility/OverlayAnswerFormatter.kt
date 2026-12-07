package app.xiangyue.phase.accessibility

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.text.Layout
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan

/**
 * 悬浮线卡最终回答的轻量 Markdown 排版（小窗内不引入完整渲染器）：
 * 标题加粗放大、`**粗体**`、行内代码与围栏代码等宽 + 代码底、链接只留文字，
 * 无序列表用 5dp 旋转 45° 实心菱形（ink2）作项目符号，与聊天页回答排版保持一致。
 */
object OverlayAnswerFormatter {
    private val heading = Regex("^#{1,6}\\s+(.*)$")
    private val bullet = Regex("^(\\s*)[-*+]\\s+(.*)$")
    private val inline = Regex("\\*\\*(.+?)\\*\\*|`([^`]+)`|\\[([^\\]]+)]\\([^)]*\\)")

    fun format(text: String, palette: QiaoyueOverlayPalette, density: Float): CharSequence {
        val out = SpannableStringBuilder()
        var inFence = false
        val lines = text.trim().lines()
        lines.forEachIndexed { index, raw ->
            if (raw.trimStart().startsWith("```")) {
                inFence = !inFence
                return@forEachIndexed
            }
            val lineStart = out.length
            when {
                inFence -> {
                    out.append(raw)
                    out.setSpan(TypefaceSpan("monospace"), lineStart, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(RelativeSizeSpan(12f / 14f), lineStart, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(BackgroundColorSpan(palette.code), lineStart, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                heading.matches(raw) -> {
                    appendInline(out, heading.find(raw)!!.groupValues[1], palette)
                    out.setSpan(StyleSpan(Typeface.BOLD), lineStart, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(RelativeSizeSpan(15f / 14f), lineStart, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                bullet.matches(raw) -> {
                    val match = bullet.find(raw)!!
                    val depth = (match.groupValues[1].length / 2).coerceAtMost(3)
                    appendInline(out, match.groupValues[2], palette)
                    out.setSpan(
                        DiamondBulletSpan(palette.ink2, density, depth),
                        lineStart,
                        out.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                }
                else -> appendInline(out, raw, palette)
            }
            if (index < lines.lastIndex) out.append('\n')
        }
        return out
    }

    private fun appendInline(out: SpannableStringBuilder, text: String, palette: QiaoyueOverlayPalette) {
        var cursor = 0
        for (match in inline.findAll(text)) {
            out.append(text, cursor, match.range.first)
            val start = out.length
            val (bold, code, link) = match.destructured
            when {
                bold.isNotEmpty() -> {
                    out.append(bold)
                    out.setSpan(StyleSpan(Typeface.BOLD), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                code.isNotEmpty() -> {
                    out.append(code)
                    out.setSpan(TypefaceSpan("monospace"), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(RelativeSizeSpan(13f / 14f), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(BackgroundColorSpan(palette.code), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(ForegroundColorSpan(palette.ink3), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                else -> out.append(link)
            }
            cursor = match.range.last + 1
        }
        out.append(text, cursor, text.length)
    }

    /** 5dp 旋转 45° 实心菱形项目符号，按缩进层级右移，折行后续行与正文起点对齐。 */
    private class DiamondBulletSpan(
        private val color: Int,
        private val density: Float,
        private val depth: Int,
    ) : LeadingMarginSpan {
        private val path = Path()

        override fun getLeadingMargin(first: Boolean): Int = ((14 + depth * 12) * density).toInt()

        override fun drawLeadingMargin(
            c: Canvas,
            p: Paint,
            x: Int,
            dir: Int,
            top: Int,
            baseline: Int,
            bottom: Int,
            text: CharSequence,
            start: Int,
            end: Int,
            first: Boolean,
            layout: Layout?,
        ) {
            if (!first) return
            // 5dp 正方形旋转 45° 后顶点距中心 5 / √2 ≈ 3.5dp。
            val half = 3.5f * density
            val cx = x + dir * (depth * 12 + 4) * density + half
            val fm = p.fontMetrics
            val cy = baseline + (fm.ascent + fm.descent) / 2f
            val savedStyle = p.style
            val savedColor = p.color
            p.style = Paint.Style.FILL
            p.color = color
            path.reset()
            path.moveTo(cx, cy - half)
            path.lineTo(cx + half, cy)
            path.lineTo(cx, cy + half)
            path.lineTo(cx - half, cy)
            path.close()
            c.drawPath(path, p)
            p.style = savedStyle
            p.color = savedColor
        }
    }
}
