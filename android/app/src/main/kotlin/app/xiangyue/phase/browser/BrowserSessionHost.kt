package app.xiangyue.phase.browser

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import app.xiangyue.phase.bridge.browser.BrowserCloseRequest
import app.xiangyue.phase.bridge.browser.BrowserHostApi
import app.xiangyue.phase.bridge.browser.BrowserNavigateRequest
import app.xiangyue.phase.bridge.browser.BrowserNavigationDirection
import app.xiangyue.phase.bridge.browser.BrowserResult
import app.xiangyue.phase.bridge.browser.BrowserScreenshotRequest
import app.xiangyue.phase.bridge.browser.BrowserSnapshotRequest
import app.xiangyue.phase.bridge.browser.BrowserTabInfo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/**
 * 原生 Android WebView 离屏浏览器宿主。
 *
 * 职责边界：
 * - 全局共享 Cookie 与 WebStorage（跨会话保持登录态）；
 * - 标签页按 `ownerId`（会话 ID）隔离，避免并发会话互相覆盖当前页；
 * - 统一收口 URL 安全校验、SSL 拒绝、弹窗静音、渲染进程崩溃恢复、截图落盘与取消。
 */
class BrowserSessionHost(
    private val context: Context,
) : BrowserHostApi {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val owners = LinkedHashMap<String, OwnerSession>()
    private val nextTabSeq = AtomicInteger(1)

    private class OwnerSession(val ownerId: String) {
        val tabs = LinkedHashMap<String, BrowserTab>()
        var activeTabId: String? = null
        var activeOperation: PendingOperation? = null
    }

    private class PendingOperation(
        val deferred: CompletableDeferred<BrowserResult>,
        val onCancel: () -> Unit,
    ) {
        var timeoutRunnable: Runnable? = null
        var settleRunnable: Runnable? = null

        fun complete(result: BrowserResult, handler: Handler) {
            timeoutRunnable?.let(handler::removeCallbacks)
            settleRunnable?.let(handler::removeCallbacks)
            timeoutRunnable = null
            settleRunnable = null
            deferred.complete(result)
        }
    }

    private inner class BrowserTab(
        val ownerId: String,
        val tabId: String,
        val webView: WebView,
    ) {
        var currentUrl: String = ""
        var currentTitle: String = ""
        var loading: Boolean = false
        var lastUsedAtMs: Long = System.currentTimeMillis()
        var pendingNavigation: PendingNavigation? = null

        fun touch() {
            lastUsedAtMs = System.currentTimeMillis()
        }

        fun toInfo(activeTabId: String?): BrowserTabInfo = BrowserTabInfo(
            tabId = tabId,
            url = webView.url?.takeIf { it.isNotBlank() } ?: currentUrl,
            title = webView.title?.takeIf { it.isNotBlank() } ?: currentTitle,
            active = tabId == activeTabId,
            canGoBack = webView.canGoBack(),
            canGoForward = webView.canGoForward(),
            loading = loading,
        )
    }

    private class PendingNavigation(
        val operation: PendingOperation,
    ) {
        var finishedOnce: Boolean = false
    }

    override suspend fun navigate(request: BrowserNavigateRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            if (ownerId.isEmpty()) {
                return@withContext errorResult("invalidArguments", "缺少会话标识")
            }

            if (request.direction == BrowserNavigationDirection.URL) {
                when (val check = BrowserUrlPolicy.validateNavigationUrl(request.url)) {
                    is BrowserUrlPolicy.ValidationResult.Rejected ->
                        return@withContext errorResult(check.errorCode, check.message)
                    is BrowserUrlPolicy.ValidationResult.Allowed -> Unit
                }
            }

            val session = owners.getOrPut(ownerId) { OwnerSession(ownerId) }
            cancelPendingLocked(session, "已开始新的浏览器操作")

            val tab = when {
                request.direction == BrowserNavigationDirection.URL &&
                    (request.newTab || (request.tabId == null && session.activeTabId == null)) -> {
                    val created = createTabLocked(session)
                        ?: return@withContext errorResult(
                            "tooManyTabs",
                            "打开的浏览器标签数量已达上限，请先关闭不再使用的标签",
                        )
                    created
                }
                else -> {
                    resolveTabLocked(session, request.tabId)
                        ?: if (request.direction == BrowserNavigationDirection.URL && request.tabId == null) {
                            createTabLocked(session)
                                ?: return@withContext errorResult(
                                    "tooManyTabs",
                                    "打开的浏览器标签数量已达上限，请先关闭不再使用的标签",
                                )
                        } else {
                            return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
                        }
                }
            }

            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            when (request.direction) {
                BrowserNavigationDirection.BACK -> {
                    if (!tab.webView.canGoBack()) {
                        return@withContext errorResult("cannotGoBack", "当前页面没有可后退的历史记录")
                    }
                }
                BrowserNavigationDirection.FORWARD -> {
                    if (!tab.webView.canGoForward()) {
                        return@withContext errorResult("cannotGoForward", "当前页面没有可前进的历史记录")
                    }
                }
                BrowserNavigationDirection.RELOAD -> {
                    if (tab.webView.url.isNullOrBlank() && tab.currentUrl.isBlank()) {
                        return@withContext errorResult("tabEmpty", "当前标签尚未加载任何网页")
                    }
                }
                BrowserNavigationDirection.URL -> Unit
            }

            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(
                deferred = deferred,
                onCancel = {
                    tab.pendingNavigation = null
                    tab.loading = false
                    tab.webView.stopLoading()
                },
            )
            session.activeOperation = op
            tab.pendingNavigation = PendingNavigation(op)
            tab.loading = true

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 60_000L)
            val timeoutRunnable = Runnable {
                if (tab.pendingNavigation?.operation === op) {
                    tab.pendingNavigation = null
                    tab.loading = false
                    tab.webView.stopLoading()
                    if (session.activeOperation === op) session.activeOperation = null
                    op.complete(
                        errorResult("timeout", "网页加载超时（${timeoutMs / 1000} 秒）"),
                        mainHandler,
                    )
                }
            }
            op.timeoutRunnable = timeoutRunnable
            mainHandler.postDelayed(timeoutRunnable, timeoutMs)

            try {
                when (request.direction) {
                    BrowserNavigationDirection.URL -> {
                        val normalized = (
                            BrowserUrlPolicy.validateNavigationUrl(request.url)
                                as BrowserUrlPolicy.ValidationResult.Allowed
                            ).normalizedUrl
                        tab.webView.loadUrl(normalized)
                    }
                    BrowserNavigationDirection.BACK -> tab.webView.goBack()
                    BrowserNavigationDirection.FORWARD -> tab.webView.goForward()
                    BrowserNavigationDirection.RELOAD -> tab.webView.reload()
                }
            } catch (e: Throwable) {
                tab.pendingNavigation = null
                tab.loading = false
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("navigationFailed", "无法启动页面加载：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun snapshot(request: BrowserSnapshotRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(
                deferred = deferred,
                onCancel = {},
            )
            session.activeOperation = op

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 45_000L)
            val timeoutRunnable = Runnable {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("timeout", "读取页面快照超时"),
                    mainHandler,
                )
            }
            op.timeoutRunnable = timeoutRunnable
            mainHandler.postDelayed(timeoutRunnable, timeoutMs)

            val script = BrowserDomScripts.buildSnapshotScript(
                maxChars = request.maxChars.toInt(),
                maxElements = request.maxElements.toInt(),
            )
            try {
                tab.webView.evaluateJavascript(script) { raw ->
                    if (session.activeOperation === op) session.activeOperation = null
                    val parsed = BrowserDomScripts.parseSnapshotJson(
                        raw = raw,
                        tabId = tab.tabId,
                        fallbackUrl = tab.webView.url ?: tab.currentUrl,
                        fallbackTitle = tab.webView.title ?: tab.currentTitle,
                        canGoBack = tab.webView.canGoBack(),
                        canGoForward = tab.webView.canGoForward(),
                    )
                    val result = when (parsed) {
                        is BrowserDomScripts.ParseResult.Success -> BrowserResult(
                            ok = true,
                            tab = tab.toInfo(session.activeTabId),
                            tabs = emptyList(),
                            snapshot = parsed.snapshot,
                        )
                        is BrowserDomScripts.ParseResult.Failure ->
                            errorResult(parsed.errorCode, parsed.message)
                    }
                    op.complete(result, mainHandler)
                }
            } catch (e: Throwable) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("snapshotFailed", "页面快照执行失败：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun screenshot(request: BrowserScreenshotRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()

            val (viewW, viewH) = layoutWebView(tab.webView)
            val (targetW, targetH) = BrowserUrlPolicy.computeScreenshotDimensions(viewW, viewH)

            val bitmap = try {
                Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
            } catch (_: OutOfMemoryError) {
                return@withContext errorResult("screenshotFailed", "内存不足，无法生成网页截图")
            }

            try {
                val canvas = Canvas(bitmap)
                val scaleX = targetW.toFloat() / viewW.toFloat()
                val scaleY = targetH.toFloat() / viewH.toFloat()
                canvas.scale(scaleX, scaleY)
                tab.webView.draw(canvas)
            } catch (e: Throwable) {
                bitmap.recycle()
                return@withContext errorResult("screenshotFailed", "绘制网页画面失败：${e.message ?: "未知错误"}")
            }

            val tabInfo = tab.toInfo(session.activeTabId)
            val encoded = withContext(Dispatchers.IO) {
                try {
                    writeBoundedPng(bitmap)
                } finally {
                    bitmap.recycle()
                }
            }

            if (encoded == null) {
                return@withContext errorResult("screenshotFailed", "保存网页截图失败")
            }

            BrowserResult(
                ok = true,
                tab = tabInfo,
                tabs = emptyList(),
                screenshotPath = encoded.file.absolutePath,
                screenshotWidth = encoded.width.toLong(),
                screenshotHeight = encoded.height.toLong(),
            )
        }

    override suspend fun listTabs(ownerId: String): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[ownerId.trim()]
            val tabs = session?.tabs?.values?.map { it.toInfo(session.activeTabId) } ?: emptyList()
            val active = session?.activeTabId?.let { session.tabs[it]?.toInfo(session.activeTabId) }
            BrowserResult(
                ok = true,
                tab = active,
                tabs = tabs,
            )
        }

    override suspend fun close(request: BrowserCloseRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            val session = owners[ownerId]
                ?: return@withContext BrowserResult(ok = true, tabs = emptyList(), closedCount = 0L)

            cancelPendingLocked(session, "浏览器标签已关闭")
            var closed = 0L
            if (request.closeAll) {
                val toClose = session.tabs.values.toList()
                session.tabs.clear()
                session.activeTabId = null
                for (tab in toClose) {
                    destroyTabLocked(tab)
                    closed++
                }
                owners.remove(ownerId)
            } else {
                val targetId = request.tabId ?: session.activeTabId
                if (targetId == null) {
                    return@withContext BrowserResult(ok = true, tabs = emptyList(), closedCount = 0L)
                }
                val tab = session.tabs.remove(targetId)
                    ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
                destroyTabLocked(tab)
                closed = 1L
                if (session.activeTabId == targetId) {
                    session.activeTabId = session.tabs.keys.lastOrNull()
                }
                if (session.tabs.isEmpty()) {
                    owners.remove(ownerId)
                }
            }
            flushCookiesQuietly()
            val remaining = owners[ownerId]?.let { s ->
                s.tabs.values.map { it.toInfo(s.activeTabId) }
            } ?: emptyList()
            BrowserResult(
                ok = true,
                tab = remaining.firstOrNull { it.active },
                tabs = remaining,
                closedCount = closed,
            )
        }

    override fun cancel(ownerId: String) {
        val key = ownerId.trim()
        if (key.isEmpty()) return
        mainHandler.post {
            val session = owners[key] ?: return@post
            cancelPendingLocked(session, "操作已取消")
        }
    }

    override fun releaseOwner(ownerId: String) {
        val key = ownerId.trim()
        if (key.isEmpty()) return
        mainHandler.post {
            val session = owners.remove(key) ?: return@post
            cancelPendingLocked(session, "会话已释放")
            for (tab in session.tabs.values) {
                destroyTabLocked(tab)
            }
            session.tabs.clear()
            flushCookiesQuietly()
        }
    }

    private fun cancelPendingLocked(session: OwnerSession, message: String) {
        val active = session.activeOperation ?: return
        session.activeOperation = null
        active.onCancel()
        active.complete(errorResult("cancelled", message), mainHandler)
    }

    private fun resolveTabLocked(session: OwnerSession, requestedTabId: String?): BrowserTab? {
        val id = requestedTabId?.trim()?.takeIf { it.isNotEmpty() } ?: session.activeTabId
        return id?.let { session.tabs[it] }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun createTabLocked(session: OwnerSession): BrowserTab? {
        if (session.tabs.size >= MAX_TABS_PER_OWNER) {
            return null
        }
        val globalCount = owners.values.sumOf { it.tabs.size }
        if (globalCount >= MAX_GLOBAL_TABS && !evictOldestIdleTabLocked()) {
            return null
        }

        val tabId = "tab_${nextTabSeq.getAndIncrement()}"
        val webView = WebView(context.applicationContext)
        configureWebView(webView)
        val tab = BrowserTab(
            ownerId = session.ownerId,
            tabId = tabId,
            webView = webView,
        )
        attachClients(tab)
        layoutWebView(webView)
        webView.onResume()
        session.tabs[tabId] = tab
        session.activeTabId = tabId
        return tab
    }

    private fun evictOldestIdleTabLocked(): Boolean {
        var candidateOwner: OwnerSession? = null
        var candidateTab: BrowserTab? = null
        for (owner in owners.values) {
            if (owner.activeOperation != null) continue
            for (tab in owner.tabs.values) {
                if (tab.pendingNavigation != null) continue
                if (candidateTab == null || tab.lastUsedAtMs < candidateTab.lastUsedAtMs) {
                    candidateOwner = owner
                    candidateTab = tab
                }
            }
        }
        val owner = candidateOwner ?: return false
        val tab = candidateTab ?: return false
        owner.tabs.remove(tab.tabId)
        if (owner.activeTabId == tab.tabId) {
            owner.activeTabId = owner.tabs.keys.lastOrNull()
        }
        destroyTabLocked(tab)
        if (owner.tabs.isEmpty()) {
            owners.remove(owner.ownerId)
        }
        return true
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configureWebView(webView: WebView) {
        val settings = webView.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.setGeolocationEnabled(false)
        settings.javaScriptCanOpenWindowsAutomatically = false
        settings.setSupportMultipleWindows(false)
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.useWideViewPort = true
        settings.loadWithOverviewMode = true
        settings.builtInZoomControls = false
        settings.displayZoomControls = false
        settings.mediaPlaybackRequiresUserGesture = true

        // 全局共享 Cookie 与登录态，跨会话持久化。
        val cookies = CookieManager.getInstance()
        cookies.setAcceptCookie(true)
        cookies.setAcceptThirdPartyCookies(webView, true)
    }

    private fun attachClients(tab: BrowserTab) {
        tab.webView.webChromeClient = object : WebChromeClient() {
            override fun onReceivedTitle(view: WebView?, title: String?) {
                if (!title.isNullOrBlank()) {
                    tab.currentTitle = title.trim()
                }
            }

            override fun onJsAlert(
                view: WebView?,
                url: String?,
                message: String?,
                result: JsResult?,
            ): Boolean {
                result?.cancel()
                return true
            }

            override fun onJsConfirm(
                view: WebView?,
                url: String?,
                message: String?,
                result: JsResult?,
            ): Boolean {
                result?.cancel()
                return true
            }

            override fun onJsPrompt(
                view: WebView?,
                url: String?,
                message: String?,
                defaultValue: String?,
                result: JsPromptResult?,
            ): Boolean {
                result?.cancel()
                return true
            }

            override fun onJsBeforeUnload(
                view: WebView?,
                url: String?,
                message: String?,
                result: JsResult?,
            ): Boolean {
                result?.confirm()
                return true
            }

            override fun onGeolocationPermissionsShowPrompt(
                origin: String?,
                callback: GeolocationPermissions.Callback?,
            ) {
                callback?.invoke(origin, false, false)
            }

            override fun onPermissionRequest(request: PermissionRequest?) {
                request?.deny()
            }
        }

        tab.webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?,
            ): Boolean {
                val target = request?.url?.toString()
                return when (val check = BrowserUrlPolicy.validateNavigationUrl(target)) {
                    is BrowserUrlPolicy.ValidationResult.Allowed -> false
                    is BrowserUrlPolicy.ValidationResult.Rejected -> {
                        if (request?.isForMainFrame == true) {
                            failPendingNavigation(tab, check.errorCode, check.message)
                        }
                        true
                    }
                }
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                if (!url.isNullOrBlank()) {
                    tab.currentUrl = url
                }
                val title = view?.title
                if (!title.isNullOrBlank()) {
                    tab.currentTitle = title.trim()
                }
                tab.loading = false
                flushCookiesQuietly()

                val pending = tab.pendingNavigation ?: return
                if (pending.finishedOnce) return
                pending.finishedOnce = true
                // 给单页应用短暂水合时间，避免刚触发 onPageFinished 时 DOM 仍为空壳。
                val settle = Runnable {
                    if (tab.pendingNavigation !== pending) return@Runnable
                    tab.pendingNavigation = null
                    val session = owners[tab.ownerId]
                    if (session?.activeOperation === pending.operation) {
                        session.activeOperation = null
                    }
                    pending.operation.complete(
                        BrowserResult(
                            ok = true,
                            tab = tab.toInfo(session?.activeTabId),
                            tabs = emptyList(),
                        ),
                        mainHandler,
                    )
                }
                pending.operation.settleRunnable = settle
                mainHandler.postDelayed(settle, PAGE_SETTLE_DELAY_MS)
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?,
            ) {
                if (request?.isForMainFrame != true) return
                val desc = error?.description?.toString()?.takeIf { it.isNotBlank() }
                val message = if (desc != null) "网页加载失败：$desc" else "网页加载失败"
                failPendingNavigation(tab, "networkError", message)
            }

            override fun onReceivedSslError(
                view: WebView?,
                handler: SslErrorHandler?,
                error: SslError?,
            ) {
                handler?.cancel()
                failPendingNavigation(tab, "sslError", "网页安全证书校验失败，已阻止加载")
            }

            override fun onRenderProcessGone(
                view: WebView?,
                detail: RenderProcessGoneDetail?,
            ): Boolean {
                val session = owners[tab.ownerId]
                failPendingNavigation(tab, "renderProcessGone", "网页渲染进程意外退出，已关闭当前标签")
                if (session != null) {
                    session.tabs.remove(tab.tabId)
                    if (session.activeTabId == tab.tabId) {
                        session.activeTabId = session.tabs.keys.lastOrNull()
                    }
                    if (session.tabs.isEmpty()) {
                        owners.remove(tab.ownerId)
                    }
                }
                destroyTabLocked(tab)
                return true
            }
        }
    }

    private fun failPendingNavigation(tab: BrowserTab, errorCode: String, message: String) {
        val pending = tab.pendingNavigation ?: return
        tab.pendingNavigation = null
        tab.loading = false
        val session = owners[tab.ownerId]
        if (session?.activeOperation === pending.operation) {
            session.activeOperation = null
        }
        pending.operation.complete(errorResult(errorCode, message), mainHandler)
    }

    private fun layoutWebView(webView: WebView): Pair<Int, Int> {
        val density = context.resources.displayMetrics.density.coerceAtLeast(1f)
        val widthPx = (VIEWPORT_WIDTH_DP * density).toInt().coerceIn(360, 1080)
        val heightPx = (VIEWPORT_HEIGHT_DP * density).toInt().coerceIn(640, 1920)
        val widthSpec = View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(heightPx, View.MeasureSpec.EXACTLY)
        webView.measure(widthSpec, heightSpec)
        webView.layout(0, 0, widthPx, heightPx)
        return widthPx to heightPx
    }

    private fun destroyTabLocked(tab: BrowserTab) {
        tab.pendingNavigation = null
        try {
            tab.webView.stopLoading()
            tab.webView.onPause()
            tab.webView.webChromeClient = null
            tab.webView.webViewClient = WebViewClient()
            tab.webView.removeAllViews()
            tab.webView.destroy()
        } catch (_: Throwable) {
            // 释放阶段忽略已销毁视图异常。
        }
    }

    private fun flushCookiesQuietly() {
        try {
            CookieManager.getInstance().flush()
        } catch (_: Throwable) {
            // 某些无 WebView 进程环境不支持 flush 时静默跳过。
        }
    }

    private data class SavedPng(val file: File, val width: Int, val height: Int)

    private fun writeBoundedPng(source: Bitmap): SavedPng? {
        val dir = File(context.cacheDir, SCREENSHOT_CACHE_DIR).apply { mkdirs() }
        pruneOldScreenshots(dir)

        var current = source
        var ownsCurrent = false
        try {
            var bytes = encodePng(current)
            if (bytes.size > MAX_SCREENSHOT_BYTES) {
                val scaledW = (current.width * 0.75f).toInt().coerceAtLeast(1)
                val scaledH = (current.height * 0.75f).toInt().coerceAtLeast(1)
                val resized = Bitmap.createScaledBitmap(current, scaledW, scaledH, true)
                if (resized !== current) {
                    current = resized
                    ownsCurrent = true
                }
                bytes = encodePng(current)
            }
            if (bytes.size > MAX_SCREENSHOT_BYTES) {
                return null
            }
            val out = File(dir, "shot_${UUID.randomUUID()}.png")
            out.writeBytes(bytes)
            return SavedPng(out, current.width, current.height)
        } catch (_: Throwable) {
            return null
        } finally {
            if (ownsCurrent && !current.isRecycled) {
                current.recycle()
            }
        }
    }

    private fun encodePng(bitmap: Bitmap): ByteArray {
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        return stream.toByteArray()
    }

    private fun pruneOldScreenshots(dir: File) {
        val cutoff = System.currentTimeMillis() - SCREENSHOT_TTL_MS
        dir.listFiles()?.forEach { file ->
            if (file.isFile && file.lastModified() < cutoff) {
                file.delete()
            }
        }
    }

    private fun errorResult(errorCode: String, message: String): BrowserResult = BrowserResult(
        ok = false,
        tabs = emptyList(),
        errorCode = errorCode,
        errorMessage = message,
    )

    companion object {
        private const val MAX_TABS_PER_OWNER = 8
        private const val MAX_GLOBAL_TABS = 16
        private const val VIEWPORT_WIDTH_DP = 412
        private const val VIEWPORT_HEIGHT_DP = 820
        private const val PAGE_SETTLE_DELAY_MS = 250L
        private const val MAX_SCREENSHOT_BYTES = 4 * 1024 * 1024
        private const val SCREENSHOT_CACHE_DIR = "browser_screenshots"
        private const val SCREENSHOT_TTL_MS = 30 * 60 * 1000L
    }
}
