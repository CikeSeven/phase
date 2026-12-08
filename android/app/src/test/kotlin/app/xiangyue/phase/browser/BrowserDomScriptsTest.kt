package app.xiangyue.phase.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserDomScriptsTest {
    @Test
    fun parsesValidSnapshotJsonIncludingElementsAndMetrics() {
        val raw = """
            {
              "url": "https://example.com/search?q=phase",
              "title": "示例搜索页",
              "text": "欢迎来到示例页\n第二段正文",
              "textTruncated": true,
              "elements": [
                {
                  "ref": "e1",
                  "tag": "input",
                  "role": "searchbox",
                  "name": "搜索关键词",
                  "value": "phase",
                  "href": null,
                  "inputType": "search",
                  "disabled": false
                },
                {
                  "ref": "e2",
                  "tag": "a",
                  "role": "link",
                  "name": "查看文档",
                  "value": null,
                  "href": "https://user:pw@example.com/docs?lang=zh#intro",
                  "inputType": null,
                  "disabled": false
                },
                {
                  "ref": "e3",
                  "tag": "a",
                  "role": "link",
                  "name": "危险脚本链接",
                  "href": "javascript:alert(1)",
                  "disabled": true
                }
              ],
              "elementsTruncated": true,
              "totalElements": 12,
              "scrollY": 240,
              "scrollHeight": 3200,
              "viewportWidth": 412,
              "viewportHeight": 820
            }
        """.trimIndent()

        val result = BrowserDomScripts.parseSnapshotJson(
            raw = raw,
            tabId = "tab_1",
            fallbackUrl = "https://fallback.test",
            fallbackTitle = "fallback",
            canGoBack = true,
            canGoForward = false,
        )

        assertTrue(result is BrowserDomScripts.ParseResult.Success)
        val snap = (result as BrowserDomScripts.ParseResult.Success).snapshot
        assertEquals("tab_1", snap.tabId)
        assertEquals("https://example.com/search?q=phase", snap.url)
        assertEquals("示例搜索页", snap.title)
        assertEquals("欢迎来到示例页\n第二段正文", snap.text)
        assertTrue(snap.textTruncated)
        assertEquals(3, snap.elements.size)
        assertTrue(snap.elementsTruncated)
        assertEquals(12L, snap.totalElements)
        assertEquals(240L, snap.scrollY)
        assertEquals(3200L, snap.scrollHeight)
        assertEquals(412L, snap.viewportWidth)
        assertEquals(820L, snap.viewportHeight)
        assertTrue(snap.canGoBack)
        assertFalse(snap.canGoForward)

        assertEquals("e1", snap.elements[0].ref)
        assertEquals("phase", snap.elements[0].value)
        assertEquals("search", snap.elements[0].inputType)

        // userinfo 与 fragment 在快照链接中被剔除，javascript: 链接被置空
        assertEquals("https://example.com/docs?lang=zh", snap.elements[1].href)
        assertNull(snap.elements[2].href)
        assertTrue(snap.elements[2].disabled)
    }

    @Test
    fun unwrapsDoubleEncodedEvaluateJavascriptOutput() {
        val inner = """{"url":"https://example.com","title":"Double","text":"Hello \u4e2d\u6587","textTruncated":false,"elements":[],"elementsTruncated":false,"totalElements":0,"scrollY":0,"scrollHeight":800,"viewportWidth":412,"viewportHeight":820}"""
        val escaped = "\"" + inner.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
        val result = BrowserDomScripts.parseSnapshotJson(
            raw = escaped,
            tabId = "tab_2",
            fallbackUrl = "",
            fallbackTitle = "",
            canGoBack = false,
            canGoForward = false,
        )
        assertTrue(result is BrowserDomScripts.ParseResult.Success)
        val snap = (result as BrowserDomScripts.ParseResult.Success).snapshot
        assertEquals("Double", snap.title)
        assertEquals("Hello 中文", snap.text)
    }

    @Test
    fun returnsFailureForNullMalformedOrJsError() {
        for (bad in listOf(null, "", "null", "{broken", "[]")) {
            val res = BrowserDomScripts.parseSnapshotJson(
                raw = bad,
                tabId = "tab_1",
                fallbackUrl = "",
                fallbackTitle = "",
                canGoBack = false,
                canGoForward = false,
            )
            assertTrue("expected failure for $bad", res is BrowserDomScripts.ParseResult.Failure)
        }

        val jsErr = BrowserDomScripts.parseSnapshotJson(
            raw = """{"__error":"SecurityError: blocked"}""",
            tabId = "tab_1",
            fallbackUrl = "",
            fallbackTitle = "",
            canGoBack = false,
            canGoForward = false,
        )
        assertTrue(jsErr is BrowserDomScripts.ParseResult.Failure)
        assertTrue((jsErr as BrowserDomScripts.ParseResult.Failure).message.contains("SecurityError"))
    }

    @Test
    fun snapshotScriptClampsLimits() {
        val scriptLow = BrowserDomScripts.buildSnapshotScript(maxChars = 10, maxElements = 1)
        assertTrue(scriptLow.contains("var maxChars = ${BrowserDomScripts.MIN_MAX_CHARS};"))
        assertTrue(scriptLow.contains("var maxElements = ${BrowserDomScripts.MIN_MAX_ELEMENTS};"))

        val scriptHigh = BrowserDomScripts.buildSnapshotScript(maxChars = 999999, maxElements = 999)
        assertTrue(scriptHigh.contains("var maxChars = ${BrowserDomScripts.MAX_MAX_CHARS};"))
        assertTrue(scriptHigh.contains("var maxElements = ${BrowserDomScripts.MAX_MAX_ELEMENTS};"))
    }
}
