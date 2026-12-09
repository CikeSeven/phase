package app.xiangyue.phase.display

import kotlin.math.roundToInt

/**
 * 虚拟屏实时预览零拷贝 Surface 的唯一消费目标。
 *
 * 任何时刻仅允许一个活跃消费端挂载到 `VirtualDisplay.surface`：
 * - [NONE]：切回服务端轻量保活 Surface，消费端零帧传输、零 GPU 合成开销；
 * - [WORKBENCH]：挂载 Flutter `SurfaceProducer` 纹理，直接在侧栏工作台零拷贝渲染；
 * - [FLOATING]：挂载系统悬浮窗原生 `TextureView` Surface，脱离 Flutter 独立硬件合成。
 */
enum class PreviewSurfaceTarget {
    NONE,
    WORKBENCH,
    FLOATING,
}

/** 悬浮虚拟屏窗口的三档默认宽度档位。 */
enum class FloatingDisplaySizePreset(val widthDp: Int) {
    COMPACT(184),
    MEDIUM(236),
    LARGE(296);

    fun next(): FloatingDisplaySizePreset = when (this) {
        COMPACT -> MEDIUM
        MEDIUM -> LARGE
        LARGE -> COMPACT
    }
}

data class MappedDisplayPoint(val x: Float, val y: Float)

data class FloatingWindowBounds(
    val x: Int,
    val y: Int,
    val width: Int,
    val height: Int,
    val viewportWidth: Int,
    val viewportHeight: Int,
)

/**
 * 虚拟屏实时预览的纯逻辑策略与几何运算（无 Android UI 强依赖，供 JVM 单测直接验证）。
 */
object VirtualDisplayPreviewPolicy {
    const val DEFAULT_DISPLAY_WIDTH = 720
    const val DEFAULT_DISPLAY_HEIGHT = 1280
    const val MOVE_THROTTLE_MS = 8L

    /** 严格仲裁当前唯一应绑定到 `VirtualDisplay` 的 Surface 消费端。 */
    fun resolveSurfaceTarget(
        hasActiveDisplay: Boolean,
        appForeground: Boolean,
        workbenchVisible: Boolean,
        floatingVisible: Boolean,
        floatingExpanded: Boolean,
    ): PreviewSurfaceTarget {
        if (!hasActiveDisplay) return PreviewSurfaceTarget.NONE
        if (floatingVisible) {
            // 悬浮窗最小化为结扣或贴边小签时同样停止推流，做到不可见即零功耗。
            return if (floatingExpanded) PreviewSurfaceTarget.FLOATING else PreviewSurfaceTarget.NONE
        }
        if (appForeground && workbenchVisible) {
            return PreviewSurfaceTarget.WORKBENCH
        }
        return PreviewSurfaceTarget.NONE
    }

    /** 将预览容器内的局部触点坐标精确映射为虚拟屏像素坐标并夹紧边界。 */
    fun mapViewportToDisplay(
        localX: Float,
        localY: Float,
        viewWidth: Float,
        viewHeight: Float,
        displayWidth: Int = DEFAULT_DISPLAY_WIDTH,
        displayHeight: Int = DEFAULT_DISPLAY_HEIGHT,
    ): MappedDisplayPoint {
        if (viewWidth <= 0f || viewHeight <= 0f || displayWidth <= 0 || displayHeight <= 0) {
            return MappedDisplayPoint(0f, 0f)
        }
        val normX = (localX / viewWidth).coerceIn(0f, 1f)
        val normY = (localY / viewHeight).coerceIn(0f, 1f)
        val maxX = (displayWidth - 1).coerceAtLeast(0).toFloat()
        val maxY = (displayHeight - 1).coerceAtLeast(0).toFloat()
        return MappedDisplayPoint(
            x = (normX * maxX).coerceIn(0f, maxX),
            y = (normY * maxY).coerceIn(0f, maxY),
        )
    }

    /** 计算悬浮虚拟屏窗口严格保持虚拟屏宽高比且不越出安全区的尺寸与坐标。 */
    fun resolveFloatingBounds(
        screenWidth: Int,
        screenHeight: Int,
        safeLeft: Int,
        safeTop: Int,
        safeRight: Int,
        safeBottom: Int,
        desiredViewportWidth: Int,
        minViewportWidth: Int,
        chromeHeight: Int,
        displayWidth: Int = DEFAULT_DISPLAY_WIDTH,
        displayHeight: Int = DEFAULT_DISPLAY_HEIGHT,
        currentX: Int? = null,
        currentY: Int? = null,
        margin: Int = 0,
    ): FloatingWindowBounds {
        val availWidth = (screenWidth - safeLeft - safeRight - margin * 2).coerceAtLeast(minViewportWidth)
        val availHeight = (screenHeight - safeTop - safeBottom - margin * 2).coerceAtLeast(chromeHeight + 120)
        val aspect = displayHeight.toFloat() / displayWidth.coerceAtLeast(1).toFloat()

        val maxByScreenW = (availWidth * 0.78f).roundToInt().coerceAtLeast(minViewportWidth)
        val maxViewportH = (availHeight * 0.76f).roundToInt().coerceAtLeast(160) - chromeHeight
        val maxByScreenH = (maxViewportH.coerceAtLeast(120) / aspect).roundToInt().coerceAtLeast(minViewportWidth)
        val maxViewportW = minOf(maxByScreenW, maxByScreenH, availWidth).coerceAtLeast(minViewportWidth)

        val viewportW = desiredViewportWidth.coerceIn(minViewportWidth, maxViewportW)
        val viewportH = (viewportW * aspect).roundToInt().coerceAtLeast(120)
        val totalW = viewportW
        val totalH = viewportH + chromeHeight

        val minX = safeLeft + margin
        val maxX = (screenWidth - safeRight - margin - totalW).coerceAtLeast(minX)
        val minY = safeTop + margin
        val maxY = (screenHeight - safeBottom - margin - totalH).coerceAtLeast(minY)

        val x = (currentX ?: maxX).coerceIn(minX, maxX)
        val y = (currentY ?: (minY + (maxY - minY) / 5)).coerceIn(minY, maxY)

        return FloatingWindowBounds(
            x = x,
            y = y,
            width = totalW,
            height = totalH,
            viewportWidth = viewportW,
            viewportHeight = viewportH,
        )
    }

    /** 判断拖动结束位置是否越过屏幕左右边缘阈值，触发自动贴边小签。 */
    fun resolveEdgeDockSide(
        windowX: Int,
        windowWidth: Int,
        screenWidth: Int,
        edgeThresholdPx: Int,
    ): Int? {
        if (windowX < -edgeThresholdPx) return -1
        if (windowX + windowWidth > screenWidth + edgeThresholdPx) return 1
        return null
    }
}

/**
 * 高频触控 MOVE 节流器：DOWN / UP / CANCEL 立即透传，连续 MOVE 按 [minMoveIntervalMs] 合并保底最新坐标。
 */
class TouchMoveThrottle(
    private val minMoveIntervalMs: Long = VirtualDisplayPreviewPolicy.MOVE_THROTTLE_MS,
) {
    private var lastMoveSentMs: Long = -1L

    fun shouldDispatch(action: Int, nowMs: Long): Boolean {
        if (action != ACTION_MOVE) {
            lastMoveSentMs = -1L
            return true
        }
        if (lastMoveSentMs < 0L || nowMs - lastMoveSentMs >= minMoveIntervalMs) {
            lastMoveSentMs = nowMs
            return true
        }
        return false
    }

    fun reset() {
        lastMoveSentMs = -1L
    }

    companion object {
        const val ACTION_DOWN = 0
        const val ACTION_UP = 1
        const val ACTION_MOVE = 2
        const val ACTION_CANCEL = 3
    }
}
