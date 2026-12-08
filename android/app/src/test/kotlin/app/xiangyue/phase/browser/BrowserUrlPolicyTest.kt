package app.xiangyue.phase.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserUrlPolicyTest {
    @Test
    fun allowsHttpAndHttpsUrls() {
        val https = BrowserUrlPolicy.validateNavigationUrl("https://example.com/docs?q=1#top")
        assertTrue(https is BrowserUrlPolicy.ValidationResult.Allowed)
        assertEquals(
            "https://example.com/docs?q=1#top",
            (https as BrowserUrlPolicy.ValidationResult.Allowed).normalizedUrl,
        )

        val http = BrowserUrlPolicy.validateNavigationUrl("http://localhost:8080/health")
        assertTrue(http is BrowserUrlPolicy.ValidationResult.Allowed)
    }

    @Test
    fun rejectsNonHttpSchemesAndEmbeddedUserinfo() {
        for (bad in listOf(
            "file:///etc/hosts",
            "content://com.android.providers/item/1",
            "javascript:alert(1)",
            "data:text/html,<h1>x</h1>",
            "intent://scan/#Intent;end",
            "about:blank",
        )) {
            val res = BrowserUrlPolicy.validateNavigationUrl(bad)
            assertTrue("expected reject for $bad", res is BrowserUrlPolicy.ValidationResult.Rejected)
            assertEquals(
                "unsupportedUrlScheme",
                (res as BrowserUrlPolicy.ValidationResult.Rejected).errorCode,
            )
        }

        val withAuth = BrowserUrlPolicy.validateNavigationUrl("https://user:secret@example.com/app")
        assertTrue(withAuth is BrowserUrlPolicy.ValidationResult.Rejected)
        assertEquals(
            "unsafeUrl",
            (withAuth as BrowserUrlPolicy.ValidationResult.Rejected).errorCode,
        )
    }

    @Test
    fun rejectsEmptyMalformedAndControlChars() {
        for (bad in listOf(null, "", "   ", "https://", "https://example.com/\u0000x", "https://exa mple.com")) {
            val res = BrowserUrlPolicy.validateNavigationUrl(bad)
            assertTrue("expected reject for $bad", res is BrowserUrlPolicy.ValidationResult.Rejected)
        }
    }

    @Test
    fun sanitizesUrlForDisplayWithoutQueryOrUserinfo() {
        assertEquals(
            "https://example.com/path/page",
            BrowserUrlPolicy.sanitizeUrlForDisplay("https://u:p@example.com/path/page?token=abc#sec"),
        )
        assertEquals(
            "http://example.com:8443/api",
            BrowserUrlPolicy.sanitizeUrlForDisplay("http://example.com:8443/api?k=v"),
        )
        assertEquals("", BrowserUrlPolicy.sanitizeUrlForDisplay("javascript:void(0)"))
    }

    @Test
    fun sanitizesSnapshotHrefAndRejectsUnsafeSchemes() {
        assertEquals(
            "https://example.com/item?id=42",
            BrowserUrlPolicy.sanitizeHrefForSnapshot("https://user:pass@example.com/item?id=42#top"),
        )
        assertNull(BrowserUrlPolicy.sanitizeHrefForSnapshot("javascript:alert(1)"))
        assertNull(BrowserUrlPolicy.sanitizeHrefForSnapshot("file:///sdcard/a.txt"))
    }

    @Test
    fun computesBoundedScreenshotDimensions() {
        assertEquals(1080 to 1568, BrowserUrlPolicy.computeScreenshotDimensions(1080, 1568))
        val (w, h) = BrowserUrlPolicy.computeScreenshotDimensions(1080, 2160, maxSide = 1568)
        assertEquals(784, w)
        assertEquals(1568, h)

        val (landscapeW, landscapeH) = BrowserUrlPolicy.computeScreenshotDimensions(3000, 1500, maxSide = 1568)
        assertEquals(1568, landscapeW)
        assertEquals(784, landscapeH)
    }

    @Test
    fun normalizesMobileAndDesktopUserAgents() {
        val raw = "Mozilla/5.0 (Linux; Android 15; Pixel 9; wv) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Version/4.0 Chrome/133.0.6943.49 Mobile Safari/537.36"
        val mobile = BrowserUrlPolicy.normalizeMobileUserAgent(raw)
        assertTrue(!mobile.contains("; wv"))
        assertTrue(mobile.contains("Chrome/133.0.6943.49"))

        val desktop = BrowserUrlPolicy.toDesktopUserAgent(raw)
        assertTrue(desktop.contains("X11; Linux x86_64"))
        assertTrue(desktop.contains("Chrome/133.0.6943.49"))
        assertTrue(!desktop.contains("Mobile"))
    }
}
