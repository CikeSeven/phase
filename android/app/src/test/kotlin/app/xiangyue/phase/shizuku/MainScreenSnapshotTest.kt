package app.xiangyue.phase.shizuku

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MainScreenSnapshotTest {
    @Test
    fun `matches requires exact bounds, viewId, className, text and description`() {
        val expected = CachedNodeSignature(
            id = "n0",
            bounds = listOf(10, 20, 300, 120),
            viewId = "com.example:id/search",
            className = "android.widget.EditText",
            text = "搜索",
            description = "搜索框",
            clickable = true,
            editable = true,
            scrollable = false,
        )
        assertTrue(
            MainScreenSnapshot.matches(
                expected = expected,
                bounds = listOf(10, 20, 300, 120),
                viewId = "com.example:id/search",
                className = "android.widget.EditText",
                text = "搜索",
                description = "搜索框",
            ),
        )
        assertFalse(
            MainScreenSnapshot.matches(
                expected = expected,
                bounds = listOf(10, 25, 300, 120),
                viewId = "com.example:id/search",
                className = "android.widget.EditText",
                text = "搜索",
                description = "搜索框",
            ),
        )
        assertFalse(
            MainScreenSnapshot.matches(
                expected = expected,
                bounds = listOf(10, 20, 300, 120),
                viewId = "com.example:id/search",
                className = "android.widget.EditText",
                text = "已修改",
                description = "搜索框",
            ),
        )
    }

    @Test
    fun `isManualSensitive blocks password, verification code and payment controls`() {
        assertTrue(
            MainScreenSnapshot.isManualSensitive(
                isPassword = true,
                isEditable = true,
                isClickable = true,
                text = "",
                hintText = null,
                contentDescription = null,
            ),
        )
        assertTrue(
            MainScreenSnapshot.isManualSensitive(
                isPassword = false,
                isEditable = true,
                isClickable = true,
                text = null,
                hintText = "请输入短信验证码",
                contentDescription = null,
            ),
        )
        assertTrue(
            MainScreenSnapshot.isManualSensitive(
                isPassword = false,
                isEditable = false,
                isClickable = true,
                text = "确认支付",
                hintText = null,
                contentDescription = null,
            ),
        )
        assertFalse(
            MainScreenSnapshot.isManualSensitive(
                isPassword = false,
                isEditable = true,
                isClickable = true,
                text = "你好",
                hintText = "搜索商品",
                contentDescription = null,
            ),
        )
    }

    @Test
    fun `resolveCropRect handles full-screen, split-screen, clamped and out-of-range bounds`() {
        assertArrayEquals(
            intArrayOf(0, 0, 1080, 2400),
            MainScreenCapture.resolveCropRect(1080, 2400, null, null, null, null),
        )
        assertArrayEquals(
            intArrayOf(0, 100, 1080, 1200),
            MainScreenCapture.resolveCropRect(1080, 2400, 0, 100, 1080, 1200),
        )
        assertArrayEquals(
            intArrayOf(0, 0, 1080, 2400),
            MainScreenCapture.resolveCropRect(1080, 2400, -50, 0, 1200, 2500),
        )
        assertArrayEquals(
            intArrayOf(0, 0, 1080, 2400),
            MainScreenCapture.resolveCropRect(1080, 2400, 2000, 2500, 2200, 2600),
        )
    }
}
