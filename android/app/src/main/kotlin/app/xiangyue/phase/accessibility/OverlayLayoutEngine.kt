package app.xiangyue.phase.accessibility

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 悬浮窗的三种形态：展开线卡、收起结扣、贴边半隐小签。 */
enum class OverlayMode {
    CARD,
    PILL,
    EDGE_TAB,
}

/** 独立于 Android Rect 的整型像素矩形，便于纯 Kotlin 单元测试。 */
data class OverlayRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    val width: Int get() = (right - left).coerceAtLeast(0)
    val height: Int get() = (bottom - top).coerceAtLeast(0)
    val centerX: Int get() = (left + right) / 2
    val centerY: Int get() = (top + bottom) / 2

    fun inset(margin: Int): OverlayRect =
        OverlayRect(left - margin, top - margin, right + margin, bottom + margin)

    fun intersects(other: OverlayRect): Boolean =
        left < other.right && right > other.left && top < other.bottom && bottom > other.top
}

data class AvoidanceResult(
    val moved: Boolean,
    val targetMode: OverlayMode,
    val targetFrame: TaskPanelFrame,
)

/**
 * 悬浮窗停靠、拖边半隐、锚点展开/收起与落点自动避让的纯几何引擎。
 * - 线卡宽：min(320dp, screenWidth - 32dp)
 * - 贴边距：水平 8dp（贴边半隐小签紧贴屏幕 0px 边缘）
 * - 纵向记忆：按屏高比例记忆，默认 35%
 * - 拖过边缘 >= 24dp 触发贴边半隐小签
 */
class OverlayLayoutEngine {
    var dockRight: Boolean = true
        private set
    var verticalFraction: Float = 0.35f
        private set
    var preferredMode: OverlayMode = OverlayMode.CARD
        private set
    var activeMode: OverlayMode = OverlayMode.CARD
        private set

    fun reset() {
        dockRight = true
        verticalFraction = 0.35f
        preferredMode = OverlayMode.CARD
        activeMode = OverlayMode.CARD
    }

    /** 线卡宽度规则：320dp；屏宽不足时为屏宽 - 32dp。 */
    fun cardWidth(screenWidthPx: Int, safeAreaWidthPx: Int, dp320: Int, dp32: Int): Int {
        val byScreen = (screenWidthPx - dp32).coerceAtLeast(1)
        return min(dp320, min(byScreen, safeAreaWidthPx)).coerceAtLeast(1)
    }

    /** 进入等你确认、等你操作、已中断时自动展开为线卡；其他状态保持用户所选形态。 */
    fun syncModeForScene(forceExpand: Boolean): OverlayMode {
        activeMode = if (forceExpand) OverlayMode.CARD else preferredMode
        return activeMode
    }

    fun setUserMode(mode: OverlayMode) {
        preferredMode = mode
        activeMode = mode
    }

    /** 按当前停靠边和纵向比例计算安全区内的目标窗格。 */
    fun place(
        mode: OverlayMode,
        screenWidthPx: Int,
        safeArea: OverlayRect,
        width: Int,
        height: Int,
        edgeMarginPx: Int,
    ): TaskPanelFrame {
        val clampedW = width.coerceAtMost(safeArea.width).coerceAtLeast(1)
        val clampedH = height.coerceAtMost(safeArea.height).coerceAtLeast(1)
        val x = when (mode) {
            OverlayMode.EDGE_TAB -> if (dockRight) (screenWidthPx - clampedW).coerceAtLeast(0) else 0
            else -> if (dockRight) {
                (safeArea.right - edgeMarginPx - clampedW).coerceAtLeast(safeArea.left)
            } else {
                (safeArea.left + edgeMarginPx).coerceAtMost((safeArea.right - clampedW).coerceAtLeast(safeArea.left))
            }
        }
        val availableY = (safeArea.height - clampedH).coerceAtLeast(0)
        val y = safeArea.top + (availableY * verticalFraction).roundToInt().coerceIn(0, availableY)
        return TaskPanelFrame(x, y, clampedW, clampedH)
    }

    /**
     * 展开或收起时以当前窗格的吸附边与纵向中点为锚点长出/收敛，避免跳跃。
     */
    fun placeAnchored(
        targetMode: OverlayMode,
        anchorFrame: TaskPanelFrame,
        screenWidthPx: Int,
        safeArea: OverlayRect,
        targetWidth: Int,
        targetHeight: Int,
        edgeMarginPx: Int,
    ): TaskPanelFrame {
        val clampedW = targetWidth.coerceAtMost(safeArea.width).coerceAtLeast(1)
        val clampedH = targetHeight.coerceAtMost(safeArea.height).coerceAtLeast(1)
        val x = when (targetMode) {
            OverlayMode.EDGE_TAB -> if (dockRight) (screenWidthPx - clampedW).coerceAtLeast(0) else 0
            else -> if (dockRight) {
                (safeArea.right - edgeMarginPx - clampedW).coerceAtLeast(safeArea.left)
            } else {
                (safeArea.left + edgeMarginPx).coerceAtMost((safeArea.right - clampedW).coerceAtLeast(safeArea.left))
            }
        }
        val anchorCenterY = anchorFrame.y + anchorFrame.height / 2
        val desiredTop = anchorCenterY - clampedH / 2
        val minY = safeArea.top
        val maxY = (safeArea.bottom - clampedH).coerceAtLeast(minY)
        val y = desiredTop.coerceIn(minY, maxY)
        updateVerticalFraction(y, clampedH, safeArea)
        return TaskPanelFrame(x, y, clampedW, clampedH)
    }

    /**
     * 松手结算拖动：
     * - 吸附至更近的左/右边缘并记录纵向比例；
     * - 当处于结扣态且被拖过屏幕边缘 >= 24dp 时收成贴边半隐小签；
     * - 当处于小签态且被拖离边缘 >= 24dp 时弹回结扣。
     */
    fun settleDrag(
        currentMode: OverlayMode,
        dragX: Int,
        dragY: Int,
        width: Int,
        height: Int,
        screenWidthPx: Int,
        safeArea: OverlayRect,
        edgeThresholdPx: Int,
    ): OverlayMode {
        val centerX = dragX + width / 2
        dockRight = centerX >= screenWidthPx / 2
        updateVerticalFraction(dragY, height, safeArea)

        val nextMode = when (currentMode) {
            OverlayMode.PILL -> {
                val pastLeft = dragX <= -edgeThresholdPx
                val pastRight = dragX + width >= screenWidthPx + edgeThresholdPx
                if (pastLeft || pastRight) OverlayMode.EDGE_TAB else OverlayMode.PILL
            }
            OverlayMode.EDGE_TAB -> {
                val pulledInFromRight = dockRight && (screenWidthPx - (dragX + width) >= edgeThresholdPx)
                val pulledInFromLeft = !dockRight && (dragX >= edgeThresholdPx)
                if (pulledInFromRight || pulledInFromLeft) OverlayMode.PILL else OverlayMode.EDGE_TAB
            }
            OverlayMode.CARD -> OverlayMode.CARD
        }
        preferredMode = nextMode
        activeMode = nextMode
        return nextMode
    }

    /**
     * 落点自动避让：
     * 下一步落点落在悬浮窗范围内时，先把线卡移到另一半屏；两半都放不下时收成结扣。
     */
    fun resolveAvoidance(
        currentFrame: TaskPanelFrame,
        currentMode: OverlayMode,
        targetRegions: List<OverlayRect>,
        screenWidthPx: Int,
        safeArea: OverlayRect,
        pillWidth: Int,
        pillHeight: Int,
        edgeMarginPx: Int,
        bufferPx: Int,
    ): AvoidanceResult {
        if (targetRegions.isEmpty()) {
            return AvoidanceResult(false, currentMode, currentFrame)
        }
        val currentRect = currentFrame.toOverlayRect().inset(bufferPx)
        if (targetRegions.none { currentRect.intersects(it) }) {
            return AvoidanceResult(false, currentMode, currentFrame)
        }

        val inBottomHalf = currentFrame.y + currentFrame.height / 2 >= safeArea.centerY
        val oppositeY = if (inBottomHalf) {
            safeArea.top
        } else {
            (safeArea.bottom - currentFrame.height).coerceAtLeast(safeArea.top)
        }
        val sameSideOpposite = TaskPanelFrame(currentFrame.x, oppositeY, currentFrame.width, currentFrame.height)
        if (targetRegions.none { sameSideOpposite.toOverlayRect().inset(bufferPx).intersects(it) }) {
            updateVerticalFraction(sameSideOpposite.y, sameSideOpposite.height, safeArea)
            return AvoidanceResult(true, currentMode, sameSideOpposite)
        }

        // 尝试另一侧半屏（横屏或大屏左右侧让位）
        val otherX = if (dockRight) {
            safeArea.left + edgeMarginPx
        } else {
            (safeArea.right - edgeMarginPx - currentFrame.width).coerceAtLeast(safeArea.left)
        }
        val otherCandidates = listOf(
            TaskPanelFrame(otherX, oppositeY, currentFrame.width, currentFrame.height),
            TaskPanelFrame(otherX, currentFrame.y, currentFrame.width, currentFrame.height),
        )
        for (candidate in otherCandidates) {
            if (targetRegions.none { candidate.toOverlayRect().inset(bufferPx).intersects(it) }) {
                dockRight = candidate.x + candidate.width / 2 >= screenWidthPx / 2
                updateVerticalFraction(candidate.y, candidate.height, safeArea)
                return AvoidanceResult(true, currentMode, candidate)
            }
        }

        // 两半屏都放不下展开线卡：收成结扣并找不重叠的角落。
        if (currentMode == OverlayMode.CARD) {
            val rightX = (safeArea.right - edgeMarginPx - pillWidth).coerceAtLeast(safeArea.left)
            val leftX = safeArea.left + edgeMarginPx
            val topY = safeArea.top
            val bottomY = (safeArea.bottom - pillHeight).coerceAtLeast(safeArea.top)
            val pillCandidates = if (inBottomHalf) {
                listOf(
                    TaskPanelFrame(if (dockRight) rightX else leftX, topY, pillWidth, pillHeight),
                    TaskPanelFrame(if (dockRight) leftX else rightX, topY, pillWidth, pillHeight),
                    TaskPanelFrame(if (dockRight) rightX else leftX, bottomY, pillWidth, pillHeight),
                    TaskPanelFrame(if (dockRight) leftX else rightX, bottomY, pillWidth, pillHeight),
                )
            } else {
                listOf(
                    TaskPanelFrame(if (dockRight) rightX else leftX, bottomY, pillWidth, pillHeight),
                    TaskPanelFrame(if (dockRight) leftX else rightX, bottomY, pillWidth, pillHeight),
                    TaskPanelFrame(if (dockRight) rightX else leftX, topY, pillWidth, pillHeight),
                    TaskPanelFrame(if (dockRight) leftX else rightX, topY, pillWidth, pillHeight),
                )
            }
            val chosen = pillCandidates.firstOrNull { cand ->
                targetRegions.none { cand.toOverlayRect().inset(bufferPx / 2).intersects(it) }
            } ?: pillCandidates.first()
            activeMode = OverlayMode.PILL
            dockRight = chosen.x + chosen.width / 2 >= screenWidthPx / 2
            updateVerticalFraction(chosen.y, chosen.height, safeArea)
            return AvoidanceResult(true, OverlayMode.PILL, chosen)
        }

        // 已是结扣/小签且仍冲突时退到对侧顶部或底部
        updateVerticalFraction(sameSideOpposite.y, sameSideOpposite.height, safeArea)
        return AvoidanceResult(true, currentMode, sameSideOpposite)
    }

    private fun updateVerticalFraction(y: Int, height: Int, safeArea: OverlayRect) {
        val available = (safeArea.height - height).coerceAtLeast(0)
        verticalFraction = if (available > 0) {
            ((y - safeArea.top).toFloat() / available).coerceIn(0f, 1f)
        } else {
            0f
        }
    }

    companion object {
        fun TaskPanelFrame.toOverlayRect(): OverlayRect = OverlayRect(x, y, x + width, y + height)

        fun pointRegion(x: Int, y: Int, radiusPx: Int): OverlayRect =
            OverlayRect(x - radiusPx, y - radiusPx, x + radiusPx, y + radiusPx)

        fun segmentRegion(x1: Int, y1: Int, x2: Int, y2: Int, paddingPx: Int): OverlayRect =
            OverlayRect(
                min(x1, x2) - paddingPx,
                min(y1, y2) - paddingPx,
                max(x1, x2) + paddingPx,
                max(y1, y2) + paddingPx,
            )
    }
}
