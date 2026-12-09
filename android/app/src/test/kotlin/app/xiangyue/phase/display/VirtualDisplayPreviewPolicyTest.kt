package app.xiangyue.phase.display

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VirtualDisplayPreviewPolicyTest {

    @Test
    fun surfaceTarget_returnsNoneWhenNoActiveDisplay() {
        val target = VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
            hasActiveDisplay = false,
            appForeground = true,
            workbenchVisible = true,
            floatingVisible = true,
            floatingExpanded = true,
        )
        assertEquals(PreviewSurfaceTarget.NONE, target)
    }

    @Test
    fun surfaceTarget_usesWorkbenchOnlyWhenForegroundAndVisible() {
        assertEquals(
            PreviewSurfaceTarget.WORKBENCH,
            VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
                hasActiveDisplay = true,
                appForeground = true,
                workbenchVisible = true,
                floatingVisible = false,
                floatingExpanded = false,
            ),
        )
        // 切后台但未开悬浮窗必须停止推流。
        assertEquals(
            PreviewSurfaceTarget.NONE,
            VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
                hasActiveDisplay = true,
                appForeground = false,
                workbenchVisible = true,
                floatingVisible = false,
                floatingExpanded = false,
            ),
        )
        // 工作台收起必须停止推流。
        assertEquals(
            PreviewSurfaceTarget.NONE,
            VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
                hasActiveDisplay = true,
                appForeground = true,
                workbenchVisible = false,
                floatingVisible = false,
                floatingExpanded = false,
            ),
        )
    }

    @Test
    fun surfaceTarget_floatingExpandedStreamsInBackgroundAndMinimizedStops() {
        assertEquals(
            PreviewSurfaceTarget.FLOATING,
            VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
                hasActiveDisplay = true,
                appForeground = false,
                workbenchVisible = false,
                floatingVisible = true,
                floatingExpanded = true,
            ),
        )
        // 悬浮窗折叠为结扣或贴边小签时零功耗停流。
        assertEquals(
            PreviewSurfaceTarget.NONE,
            VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
                hasActiveDisplay = true,
                appForeground = true,
                workbenchVisible = true,
                floatingVisible = true,
                floatingExpanded = false,
            ),
        )
    }

    @Test
    fun mapViewportToDisplay_scalesAndClampsBounds() {
        val center = VirtualDisplayPreviewPolicy.mapViewportToDisplay(
            localX = 180f,
            localY = 320f,
            viewWidth = 360f,
            viewHeight = 640f,
            displayWidth = 720,
            displayHeight = 1280,
        )
        assertEquals(359.5f, center.x, 0.01f)
        assertEquals(639.5f, center.y, 0.01f)

        val clampedLow = VirtualDisplayPreviewPolicy.mapViewportToDisplay(
            localX = -40f,
            localY = -10f,
            viewWidth = 360f,
            viewHeight = 640f,
        )
        assertEquals(0f, clampedLow.x, 0.001f)
        assertEquals(0f, clampedLow.y, 0.001f)

        val clampedHigh = VirtualDisplayPreviewPolicy.mapViewportToDisplay(
            localX = 999f,
            localY = 999f,
            viewWidth = 360f,
            viewHeight = 640f,
        )
        assertEquals(719f, clampedHigh.x, 0.001f)
        assertEquals(1279f, clampedHigh.y, 0.001f)

        val zeroView = VirtualDisplayPreviewPolicy.mapViewportToDisplay(
            localX = 10f,
            localY = 10f,
            viewWidth = 0f,
            viewHeight = 0f,
        )
        assertEquals(0f, zeroView.x, 0.001f)
        assertEquals(0f, zeroView.y, 0.001f)
    }

    @Test
    fun resolveFloatingBounds_preservesAspectRatioWithinSafeArea() {
        val bounds = VirtualDisplayPreviewPolicy.resolveFloatingBounds(
            screenWidth = 1080,
            screenHeight = 2400,
            safeLeft = 0,
            safeTop = 100,
            safeRight = 0,
            safeBottom = 120,
            desiredViewportWidth = 600,
            minViewportWidth = 300,
            chromeHeight = 140,
            displayWidth = 720,
            displayHeight = 1280,
            margin = 20,
        )
        val expectedAspect = 1280f / 720f
        val actualAspect = bounds.viewportHeight.toFloat() / bounds.viewportWidth.toFloat()
        assertEquals(expectedAspect, actualAspect, 0.02f)
        assertTrue(bounds.x >= 20)
        assertTrue(bounds.y >= 120)
        assertTrue(bounds.x + bounds.width <= 1080 - 20)
        assertTrue(bounds.y + bounds.height <= 2400 - 140)
    }

    @Test
    fun resolveEdgeDockSide_detectsLeftRightAndNeutral() {
        assertEquals(-1, VirtualDisplayPreviewPolicy.resolveEdgeDockSide(-50, 300, 1080, 36))
        assertEquals(1, VirtualDisplayPreviewPolicy.resolveEdgeDockSide(830, 300, 1080, 36))
        assertNull(VirtualDisplayPreviewPolicy.resolveEdgeDockSide(400, 300, 1080, 36))
    }

    @Test
    fun touchMoveThrottle_dispatchesImmediateEndpointsAndThrottlesMove() {
        val throttle = TouchMoveThrottle(minMoveIntervalMs = 8L)
        assertTrue(throttle.shouldDispatch(TouchMoveThrottle.ACTION_DOWN, 100L))
        assertTrue(throttle.shouldDispatch(TouchMoveThrottle.ACTION_MOVE, 102L))
        assertFalse(throttle.shouldDispatch(TouchMoveThrottle.ACTION_MOVE, 105L))
        assertTrue(throttle.shouldDispatch(TouchMoveThrottle.ACTION_MOVE, 110L))
        assertTrue(throttle.shouldDispatch(TouchMoveThrottle.ACTION_UP, 111L))
        assertTrue(throttle.shouldDispatch(TouchMoveThrottle.ACTION_CANCEL, 112L))
    }

    @Test
    fun sanitizeInteractiveOwnerId_stripsUnsafeCharactersAndBoundsLength() {
        assertEquals("vdisp_conv_123", VirtualDisplayPreviewController.sanitizeInteractiveOwnerId("conv:123"))
        assertEquals("vdisp_default", VirtualDisplayPreviewController.sanitizeInteractiveOwnerId("///"))
        val veryLong = "a".repeat(120)
        val sanitized = VirtualDisplayPreviewController.sanitizeInteractiveOwnerId(veryLong)
        assertTrue(sanitized.startsWith("vdisp_"))
        assertTrue(sanitized.length <= 78)
    }
}
