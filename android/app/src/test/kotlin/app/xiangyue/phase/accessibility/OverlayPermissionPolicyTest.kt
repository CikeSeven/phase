package app.xiangyue.phase.accessibility

import android.os.Build
import android.view.WindowManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OverlayPermissionPolicyTest {

    @Test
    fun resolveWindowModePrioritizesAccessibilityOverApplicationOverlay() {
        assertEquals(
            OverlayWindowMode.ACCESSIBILITY,
            OverlayPermissionPolicy.resolveWindowMode(
                accessibilityConnected = true,
                canDrawOverlays = true,
            ),
        )
        assertEquals(
            OverlayWindowMode.ACCESSIBILITY,
            OverlayPermissionPolicy.resolveWindowMode(
                accessibilityConnected = true,
                canDrawOverlays = false,
            ),
        )
        assertEquals(
            OverlayWindowMode.APPLICATION_OVERLAY,
            OverlayPermissionPolicy.resolveWindowMode(
                accessibilityConnected = false,
                canDrawOverlays = true,
            ),
        )
        assertEquals(
            OverlayWindowMode.NONE,
            OverlayPermissionPolicy.resolveWindowMode(
                accessibilityConnected = false,
                canDrawOverlays = false,
            ),
        )
    }

    @Test
    fun shouldAttemptPrivilegedGrantOnlyWhenOverlayMissingAndPrivilegedReady() {
        assertTrue(
            OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = false,
                canDrawOverlays = false,
                rootAvailable = true,
                shizukuAvailable = false,
            ),
        )
        assertTrue(
            OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = false,
                canDrawOverlays = false,
                rootAvailable = false,
                shizukuAvailable = true,
            ),
        )
        assertFalse(
            OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = true,
                canDrawOverlays = false,
                rootAvailable = true,
                shizukuAvailable = true,
            ),
        )
        assertFalse(
            OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = false,
                canDrawOverlays = true,
                rootAvailable = true,
                shizukuAvailable = true,
            ),
        )
        assertFalse(
            OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = false,
                canDrawOverlays = false,
                rootAvailable = false,
                shizukuAvailable = false,
            ),
        )
    }

    @Test
    fun appOpsGrantCommandsIncludePrimaryAndCmdFallbackWithUserId() {
        val withUser = OverlayPermissionPolicy.appOpsGrantCommands("app.xiangyue.phase", userId = 10)
        assertEquals(
            listOf(
                listOf("appops", "set", "--user", "10", "app.xiangyue.phase", "SYSTEM_ALERT_WINDOW", "allow"),
                listOf("cmd", "appops", "set", "--user", "10", "app.xiangyue.phase", "SYSTEM_ALERT_WINDOW", "allow"),
            ),
            withUser,
        )

        val withoutUser = OverlayPermissionPolicy.appOpsGrantCommands("app.xiangyue.phase", userId = null)
        assertEquals(
            listOf(
                listOf("appops", "set", "app.xiangyue.phase", "SYSTEM_ALERT_WINDOW", "allow"),
                listOf("cmd", "appops", "set", "app.xiangyue.phase", "SYSTEM_ALERT_WINDOW", "allow"),
            ),
            withoutUser,
        )
    }

    @Test
    fun applicationOverlayWindowTypeMatchesSdkThreshold() {
        assertEquals(
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            OverlayPermissionPolicy.applicationOverlayWindowType(Build.VERSION_CODES.O),
        )
        @Suppress("DEPRECATION")
        assertEquals(
            WindowManager.LayoutParams.TYPE_PHONE,
            OverlayPermissionPolicy.applicationOverlayWindowType(Build.VERSION_CODES.N_MR1),
        )
    }

    @Test
    fun untrustedTouchOverlayAlphaAppliesOnlyToAndroid12PlusApplicationOverlay() {
        assertNull(
            OverlayPermissionPolicy.untrustedTouchOverlayAlpha(
                windowType = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                sdkInt = Build.VERSION_CODES.S,
                maxObscuringOpacity = 0.8f,
            ),
        )
        assertNull(
            OverlayPermissionPolicy.untrustedTouchOverlayAlpha(
                windowType = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                sdkInt = Build.VERSION_CODES.R,
                maxObscuringOpacity = 0.8f,
            ),
        )
        assertEquals(
            0.75f,
            OverlayPermissionPolicy.untrustedTouchOverlayAlpha(
                windowType = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                sdkInt = Build.VERSION_CODES.S,
                maxObscuringOpacity = 0.75f,
            )!!,
            0.001f,
        )
        assertEquals(
            0.8f,
            OverlayPermissionPolicy.untrustedTouchOverlayAlpha(
                windowType = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                sdkInt = Build.VERSION_CODES.S,
                maxObscuringOpacity = 1.0f,
            )!!,
            0.001f,
        )
        assertEquals(
            0.1f,
            OverlayPermissionPolicy.untrustedTouchOverlayAlpha(
                windowType = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                sdkInt = Build.VERSION_CODES.S,
                maxObscuringOpacity = 0.0f,
            )!!,
            0.001f,
        )
    }

    @Test
    fun bringToFrontCommandsIncludeDisplayZeroOnApi26PlusAndPlainFallback() {
        val modern = OverlayPermissionPolicy.bringToFrontCommands(
            packageName = "app.xiangyue.phase",
            activityName = "app.xiangyue.phase.MainActivity",
            sdkInt = Build.VERSION_CODES.O,
        )
        assertEquals(2, modern.size)
        assertTrue(modern[0].contains("--display"))
        assertTrue(modern[0].contains("app.xiangyue.phase/app.xiangyue.phase.MainActivity"))
        assertFalse(modern[1].contains("--display"))

        val legacy = OverlayPermissionPolicy.bringToFrontCommands(
            packageName = "app.xiangyue.phase",
            activityName = "app.xiangyue.phase.MainActivity",
            sdkInt = Build.VERSION_CODES.N_MR1,
        )
        assertEquals(1, legacy.size)
        assertFalse(legacy[0].contains("--display"))
    }
}
