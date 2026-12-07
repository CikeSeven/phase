package app.xiangyue.phase.accessibility

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.provider.Settings
import android.animation.ValueAnimator
import kotlin.math.abs

/**
 * 巧月风格悬浮窗色彩与排版令牌（严格对齐 DESIGN.md §2–§3 与设计稿素绢/墨纸双主题）。
 * 表面统一实色 + 1dp 描边 + 阴影，不使用渐变、毛玻璃或按压缩放。
 */
data class QiaoyueOverlayPalette(
    val dark: Boolean,
    val bg: Int,
    val surface: Int,
    val track: Int,
    val code: Int,
    val ink: Int,
    val onInk: Int,
    val ink2: Int,
    val ink3: Int,
    val line: Int,
    val dashed: Int,
    val outline: Int,
    val thread: Int,
    val stitch: Int,
    val stitchCircle: Int,
    val shimmerHighlight: Int,
    val accent: Int,
    val onAccent: Int,
    val halo: Int,
    val haloAlpha: Int,
    val err: Int,
    val errBg: Int,
    val errBorder: Int,
    val ready: Int,
    val readyBg: Int,
    val dashKnot: Int,
    val shadow: Int,
    val disBg: Int,
    val disFg: Int,
) {
    val pressOverlay: Int
        get() = if (dark) Color.argb(36, 239, 232, 218) else Color.argb(24, 31, 35, 40)

    val accentPressOverlay: Int
        get() = if (dark) Color.argb(46, 42, 15, 20) else Color.argb(42, 255, 255, 255)

    val inkPressOverlay: Int
        get() = if (dark) Color.argb(40, 23, 20, 15) else Color.argb(40, 255, 252, 246)

    companion object {
        val LIGHT = QiaoyueOverlayPalette(
            dark = false,
            bg = 0xFFF6F1E7.toInt(),
            surface = 0xFFFFFCF6.toInt(),
            track = 0xFFEDE4D3.toInt(),
            code = 0xFFF3EDE1.toInt(),
            ink = 0xFF1F2328.toInt(),
            onInk = 0xFFFFFCF6.toInt(),
            ink2 = 0xFF5E5A52.toInt(),
            ink3 = 0xFF3F3B34.toInt(),
            line = 0xFFE3DACB.toInt(),
            dashed = 0xFFD8CDB9.toInt(),
            outline = 0xFFD3C8B4.toInt(),
            thread = 0xFFD9A2A9.toInt(),
            stitch = 0xFFD9A2A9.toInt(),
            stitchCircle = 0xFFC98F97.toInt(),
            shimmerHighlight = 0xFFEFA9B3.toInt(),
            accent = 0xFFB83A4B.toInt(),
            onAccent = 0xFFFFFFFF.toInt(),
            halo = 0xFFF3DCDF.toInt(),
            haloAlpha = 0x33B83A4B,
            err = 0xFF9C4F1E.toInt(),
            errBg = 0xFFF6E3D3.toInt(),
            errBorder = 0xFFE9C7AA.toInt(),
            ready = 0xFF2F5A2E.toInt(),
            readyBg = 0xFFE4EEDC.toInt(),
            dashKnot = 0xFFA89A82.toInt(),
            shadow = 0x1F1F2328,
            disBg = 0xFFECE4D5.toInt(),
            disFg = 0xFF8C8476.toInt(),
        )

        val DARK = QiaoyueOverlayPalette(
            dark = true,
            bg = 0xFF17140F.toInt(),
            surface = 0xFF211D17.toInt(),
            track = 0xFF2A251E.toInt(),
            code = 0xFF1D1A14.toInt(),
            ink = 0xFFEFE8DA.toInt(),
            onInk = 0xFF17140F.toInt(),
            ink2 = 0xFFB4AA98.toInt(),
            ink3 = 0xFFD9D1C2.toInt(),
            line = 0xFF3A3328.toInt(),
            dashed = 0xFF4A4236.toInt(),
            outline = 0xFF5A4C3B.toInt(),
            thread = 0xFF7A4D53.toInt(),
            stitch = 0xFF9A6A70.toInt(),
            stitchCircle = 0xFF9A6A70.toInt(),
            shimmerHighlight = 0xFFF6C2C9.toInt(),
            accent = 0xFFE0707E.toInt(),
            onAccent = 0xFF2A0F14.toInt(),
            halo = 0xFF3A2226.toInt(),
            haloAlpha = 0x47E0707E,
            err = 0xFFF0A877.toInt(),
            errBg = 0xFF2E2117.toInt(),
            errBorder = 0xFF5A3D27.toInt(),
            ready = 0xFFA9CF9B.toInt(),
            readyBg = 0xFF1F2A1D.toInt(),
            dashKnot = 0xFF8A7A63.toInt(),
            shadow = 0x59000000,
            disBg = 0xFF2A251E.toInt(),
            disFg = 0xFF8C8372.toInt(),
        )

        /** 第三方应用纯色圆角字块色板（沉稳低饱和，不仿绘第三方商标）。 */
        private val APP_BADGE_COLORS = intArrayOf(
            0xFF56708C.toInt(),
            0xFF5E6F64.toInt(),
            0xFF7A6352.toInt(),
            0xFF6C5D7B.toInt(),
            0xFF556E7A.toInt(),
            0xFF7C5E59.toInt(),
            0xFF5C6D58.toInt(),
            0xFF6D6354.toInt(),
        )

        fun of(dark: Boolean): QiaoyueOverlayPalette = if (dark) DARK else LIGHT

        fun appBadgeColor(packageName: String?): Int {
            if (packageName.isNullOrBlank()) return APP_BADGE_COLORS[0]
            return APP_BADGE_COLORS[abs(packageName.hashCode()) % APP_BADGE_COLORS.size]
        }

        fun appGlyph(appName: String?, packageName: String?): String {
            val trimmed = appName?.trim().orEmpty()
            if (trimmed.isNotEmpty()) {
                val firstCodePoint = trimmed.codePointAt(0)
                return String(Character.toChars(firstCodePoint)).uppercase()
            }
            val pkgSegment = packageName?.split('.')?.lastOrNull { it.isNotBlank() }
            if (!pkgSegment.isNullOrBlank()) {
                return pkgSegment.substring(0, 1).uppercase()
            }
            return "相"
        }
    }
}

object QiaoyueOverlayTypography {
    fun serifSemibold(): Typeface = weighted(Typeface.SERIF, 600, Typeface.BOLD)
    fun sansRegular(): Typeface = weighted(Typeface.SANS_SERIF, 400, Typeface.NORMAL)
    fun sansMedium(): Typeface = weighted(Typeface.SANS_SERIF, 500, Typeface.NORMAL)
    fun sansSemibold(): Typeface = weighted(Typeface.SANS_SERIF, 600, Typeface.BOLD)
    fun monoRegular(): Typeface = weighted(Typeface.MONOSPACE, 400, Typeface.NORMAL)
    fun monoSemibold(): Typeface = weighted(Typeface.MONOSPACE, 600, Typeface.BOLD)

    private fun weighted(base: Typeface, weight: Int, fallbackStyle: Int): Typeface =
        if (Build.VERSION.SDK_INT >= 28) Typeface.create(base, weight, false)
        else Typeface.create(base, fallbackStyle)
}

object QiaoyueOverlayDrawables {
    fun rounded(
        fillColor: Int,
        radiusPx: Float,
        strokeWidthPx: Int = 0,
        strokeColor: Int = Color.TRANSPARENT,
    ): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        setColor(fillColor)
        cornerRadius = radiusPx
        if (strokeWidthPx > 0) setStroke(strokeWidthPx, strokeColor)
    }

    fun roundedRadii(
        fillColor: Int,
        topLeft: Float,
        topRight: Float,
        bottomRight: Float,
        bottomLeft: Float,
        strokeWidthPx: Int = 0,
        strokeColor: Int = Color.TRANSPARENT,
    ): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        setColor(fillColor)
        cornerRadii = floatArrayOf(
            topLeft, topLeft,
            topRight, topRight,
            bottomRight, bottomRight,
            bottomLeft, bottomLeft,
        )
        if (strokeWidthPx > 0) setStroke(strokeWidthPx, strokeColor)
    }

    /** 按压反馈仅做颜色变化，不缩放。 */
    fun pressableRounded(
        fillColor: Int,
        rippleColor: Int,
        radiusPx: Float,
        strokeWidthPx: Int = 0,
        strokeColor: Int = Color.TRANSPARENT,
    ): Drawable {
        val content = rounded(fillColor, radiusPx, strokeWidthPx, strokeColor)
        val mask = rounded(Color.WHITE, radiusPx)
        return RippleDrawable(ColorStateList.valueOf(rippleColor), content, mask)
    }

    fun animatorsEnabled(context: Context): Boolean =
        if (Build.VERSION.SDK_INT >= 26) ValueAnimator.areAnimatorsEnabled()
        else Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f
}
