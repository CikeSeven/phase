package app.xiangyue.phase.browser

import app.xiangyue.phase.bridge.browser.BrowserScrollDirection
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserInteractionScriptsTest {
    @Test
    fun encodesJsStringLiteralSafely() {
        val encoded = BrowserInteractionScripts.jsStringLiteral("a\"b\\c\nd\u2028e\t")
        assertEquals("\"a\\\"b\\\\c\\nd\\u2028e\\t\"", encoded)
    }

    @Test
    fun parsesClickAnchorAndViewportCoordinates() {
        val raw = """
            {
              "ok": true,
              "cx": 206,
              "cy": 410,
              "vw": 412,
              "vh": 820,
              "normX": 0.5,
              "normY": 0.5,
              "normRectX": 0.25,
              "normRectY": 0.45,
              "normRectW": 0.5,
              "normRectH": 0.1,
              "targetName": "提交搜索"
            }
        """.trimIndent()

        val res = BrowserInteractionScripts.parseActionJson(raw, "clickFailed")
        assertTrue(res is BrowserInteractionScripts.ActionParseResult.Success)
        val ok = res as BrowserInteractionScripts.ActionParseResult.Success
        assertEquals(206.0, ok.cx!!, 0.01)
        assertEquals(410.0, ok.cy!!, 0.01)
        assertEquals(412.0, ok.vw!!, 0.01)
        assertEquals(820.0, ok.vh!!, 0.01)
        val anchor = ok.anchor
        assertNotNull(anchor)
        assertEquals(0.5, anchor!!.normX!!, 0.01)
        assertEquals(0.5, anchor.normY!!, 0.01)
        assertEquals("提交搜索", anchor.targetName)
        assertFalse(anchor.isPassword)
    }

    @Test
    fun parsesPasswordTypeAnchorWithoutEchoingSecret() {
        val raw = """
            {
              "ok": true,
              "normX": 0.4,
              "normY": 0.3,
              "normRectX": 0.1,
              "normRectY": 0.27,
              "normRectW": 0.8,
              "normRectH": 0.06,
              "targetName": "密码",
              "isPassword": true
            }
        """.trimIndent()

        val res = BrowserInteractionScripts.parseActionJson(raw, "typeFailed")
        assertTrue(res is BrowserInteractionScripts.ActionParseResult.Success)
        val ok = res as BrowserInteractionScripts.ActionParseResult.Success
        val anchor = ok.anchor
        assertNotNull(anchor)
        assertTrue(anchor!!.isPassword)
        assertEquals("密码", anchor.targetName)
    }

    @Test
    fun parsesSelectAndScrollResults() {
        val selectRaw = """
            {
              "ok": true,
              "normX": 0.6,
              "normY": 0.2,
              "selectedValue": "zh-CN",
              "selectedLabel": "简体中文"
            }
        """.trimIndent()
        val sel = BrowserInteractionScripts.parseActionJson(selectRaw, "selectFailed")
        assertTrue(sel is BrowserInteractionScripts.ActionParseResult.Success)
        sel as BrowserInteractionScripts.ActionParseResult.Success
        assertEquals("zh-CN", sel.selectedValue)
        assertEquals("简体中文", sel.selectedLabel)

        val scrollRaw = """
            {
              "ok": true,
              "scrollY": 656,
              "scrollHeight": 2400,
              "viewportHeight": 820,
              "movedPx": 656,
              "atTop": false,
              "atBottom": false,
              "normX": 0.84,
              "normY": 0.72,
              "normEndX": 0.84,
              "normEndY": 0.26
            }
        """.trimIndent()
        val scr = BrowserInteractionScripts.parseActionJson(scrollRaw, "scrollFailed")
        assertTrue(scr is BrowserInteractionScripts.ActionParseResult.Success)
        scr as BrowserInteractionScripts.ActionParseResult.Success
        assertEquals(656L, scr.scrollY)
        assertEquals(2400L, scr.scrollHeight)
        assertEquals(820L, scr.viewportHeight)
        assertEquals(656L, scr.movedPx)
        assertEquals(false, scr.atTop)
        assertEquals(false, scr.atBottom)
        assertEquals(0.26, scr.anchor!!.normEndY!!, 0.01)
    }

    @Test
    fun parsesWaitProbeAndErrorCodes() {
        val matched = BrowserInteractionScripts.parseActionJson(
            """{"ok":true,"matched":true,"matchedCondition":"text"}""",
            "waitFailed",
        ) as BrowserInteractionScripts.ActionParseResult.Success
        assertTrue(matched.matched)
        assertEquals("text", matched.matchedCondition)
        assertNull(matched.anchor)

        val err = BrowserInteractionScripts.parseActionJson(
            """{"__errorCode":"elementNotFound","__error":"未找到引用元素 e99"}""",
            "clickFailed",
        )
        assertTrue(err is BrowserInteractionScripts.ActionParseResult.Failure)
        err as BrowserInteractionScripts.ActionParseResult.Failure
        assertEquals("elementNotFound", err.errorCode)
        assertTrue(err.message.contains("e99"))

        val invalid = BrowserInteractionScripts.parseActionJson("null", "clickFailed")
        assertTrue(invalid is BrowserInteractionScripts.ActionParseResult.Failure)
        assertEquals("clickFailed", (invalid as BrowserInteractionScripts.ActionParseResult.Failure).errorCode)
    }

    @Test
    fun buildsExpectedViaXInspiredScripts() {
        val typeScript = BrowserInteractionScripts.buildTypeScript(
            ref = "e2",
            text = "hello \"world\"",
            clear = true,
            submit = true,
        )
        assertTrue(typeScript.contains("Object.getOwnPropertyDescriptor(proto, 'value')"))
        assertTrue(typeScript.contains("new Event('input', { bubbles: true })"))
        assertTrue(typeScript.contains("form.requestSubmit"))

        val scrollScript = BrowserInteractionScripts.buildScrollScript(
            direction = BrowserScrollDirection.DOWN,
            deltaY = null,
            ref = null,
        )
        assertTrue(scrollScript.contains("viewH * 0.8"))

        val desktopScript = BrowserInteractionScripts.buildDesktopViewportScript(1280)
        assertTrue(desktopScript.contains("data-phase-width"))
        assertTrue(desktopScript.contains("1280"))

        val snapshotScript = BrowserDomScripts.buildSnapshotScript(12000, 60)
        assertTrue(snapshotScript.contains("getElementsByTagName('iframe')"))

        val evalScript = BrowserInteractionScripts.buildEvalScript("document.title", maxChars = 1000)
        assertTrue(evalScript.contains("new Function"))
        assertTrue(evalScript.contains("var limit = 1000;"))

        val uploadScript = BrowserInteractionScripts.buildUploadScript(
            ref = "e5",
            fileName = "demo.txt",
            mimeType = "text/plain",
            base64Content = "aGVsbG8=",
        )
        assertTrue(uploadScript.contains("new DataTransfer()"))
        assertTrue(uploadScript.contains("notFileInput"))
    }

    @Test
    fun parsesEvalAndUploadResults() {
        val evalRes = BrowserInteractionScripts.parseActionJson(
            """{"ok":true,"evalValue":"{\"total\":3}","evalValueType":"object","evalTruncated":true}""",
            "evalFailed",
        ) as BrowserInteractionScripts.ActionParseResult.Success
        assertEquals("{\"total\":3}", evalRes.evalValue)
        assertEquals("object", evalRes.evalValueType)
        assertEquals(true, evalRes.evalTruncated)

        val uploadRes = BrowserInteractionScripts.parseActionJson(
            """{"ok":true,"normX":0.5,"normY":0.4,"targetName":"选择附件","uploadedFileName":"report.pdf","uploadedBytes":2048}""",
            "uploadFailed",
        ) as BrowserInteractionScripts.ActionParseResult.Success
        assertEquals("report.pdf", uploadRes.uploadedFileName)
        assertEquals(2048L, uploadRes.uploadedBytes)
        assertEquals("选择附件", uploadRes.anchor?.targetName)
    }
}
