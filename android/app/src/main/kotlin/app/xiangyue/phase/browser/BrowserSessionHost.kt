package app.xiangyue.phase.browser

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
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
import android.widget.FrameLayout
import app.xiangyue.phase.bridge.browser.BrowserCloseRequest
import app.xiangyue.phase.bridge.browser.BrowserCreateTabRequest
import app.xiangyue.phase.bridge.browser.BrowserFlutterApi
import app.xiangyue.phase.bridge.browser.BrowserHostApi
import app.xiangyue.phase.bridge.browser.BrowserNavigateRequest
import app.xiangyue.phase.bridge.browser.BrowserNavigationDirection
import app.xiangyue.phase.bridge.browser.BrowserResult
import app.xiangyue.phase.bridge.browser.BrowserScreenshotRequest
import app.xiangyue.phase.bridge.browser.BrowserSnapshotRequest
import app.xiangyue.phase.bridge.browser.BrowserTabActionRequest
import app.xiangyue.phase.bridge.browser.BrowserTabInfo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/**
 * 原生 Android WebView 浏览器宿主（同时支撑离屏自动化与工作台前景 PlatformView 挂载）。
 *
 * 职责边界：
 * - 全局共享 Cookie 与 WebStorage（跨会话保持登录态）；
 * - 标签页按 `ownerId`（会话 ID）隔离，避免并发会话互相覆盖当前页；
 * - 前景挂载与收起卸载共用同一 WebView 实例，通过 [MutableContextWrapper] 动态切换
 *   Activity/Application 上下文以兼顾表单弹窗与零泄漏离屏保活；
 * - 统一收口 URL 安全校验、SSL 拒绝、弹窗静音、渲染进程崩溃恢复、实时进度广播与取消。
 */
class BrowserSessionHost(
    private val context: Context,
    private val flutterApi: BrowserFlutterApi? = null,
) : BrowserHostApi {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val notifyScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val owners = LinkedHashMap<String, OwnerSession>()
    private val pendingContainers = LinkedHashMap<Pair<String, String>, WeakReference<FrameLayout>>()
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
        val contextWrapper: MutableContextWrapper,
        val webView: WebView,
        val mobileUserAgent: String,
    ) {
        var currentUrl: String = ""
        var currentTitle: String = ""
        var loading: Boolean = false
        var progress: Double = 0.0
        var errorMessage: String? = null
        var desktopMode: Boolean = false
        var lastUsedAtMs: Long = System.currentTimeMillis()
        var pendingNavigation: PendingNavigation? = null
        var attachedContainer: WeakReference<FrameLayout>? = null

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
            progress = progress,
            errorMessage = errorMessage,
            desktopMode = desktopMode,
        )
    }

    private class PendingNavigation(
        val operation: PendingOperation,
    ) {
        var finishedOnce: Boolean = false
    }

    /**
     * 将指定标签的原生 WebView 挂载到工作台前景 PlatformView 容器。
     */
    fun attachTabToContainer(ownerId: String, tabId: String, container: FrameLayout) {
        val cleanOwner = ownerId.trim()
        val cleanTab = tabId.trim()
        if (cleanOwner.isEmpty()) return
        val runnable = Runnable {
            val session = owners[cleanOwner]
            val tab = if (session == null) {
                null
            } else if (cleanTab.isNotEmpty()) {
                session.tabs[cleanTab]
            } else {
                session.activeTabId?.let { session.tabs[it] }
            }
            if (tab == null) {
                if (cleanTab.isNotEmpty()) {
                    pendingContainers[cleanOwner to cleanTab] = WeakReference(container)
                }
                return@Runnable
            }
            pendingContainers.remove(cleanOwner to tab.tabId)
            attachWebViewLocked(tab, container)
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            runnable.run()
        } else {
            mainHandler.post(runnable)
        }
    }

    /**
     * 将原生 WebView 从工作台容器安全摘下并恢复离屏保活状态。
     */
    fun detachTabFromContainer(ownerId: String, tabId: String, container: FrameLayout) {
        val cleanOwner = ownerId.trim()
        val cleanTab = tabId.trim()
        if (cleanOwner.isEmpty()) return
        val runnable = Runnable {
            if (cleanTab.isNotEmpty()) {
                val pending = pendingContainers[cleanOwner to cleanTab]?.get()
                if (pending === container) {
                    pendingContainers.remove(cleanOwner to cleanTab)
                }
            }
            val session = owners[cleanOwner] ?: return@Runnable
            val tab = if (cleanTab.isNotEmpty()) {
                session.tabs[cleanTab]
            } else {
                session.tabs.values.firstOrNull { it.attachedContainer?.get() === container }
            } ?: return@Runnable
            if (tab.webView.parent === container) {
                container.removeView(tab.webView)
            }
            if (tab.attachedContainer?.get() === container) {
                tab.attachedContainer = null
            }
            // 摘下后切回 applicationContext，避免离屏 WebView 长期持有已销毁 Activity。
            tab.contextWrapper.baseContext = context.applicationContext
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            runnable.run()
        } else {
            mainHandler.post(runnable)
        }
    }

    private fun attachWebViewLocked(tab: BrowserTab, container: FrameLayout) {
        val previousParent = tab.webView.parent as? ViewGroup
        if (previousParent !== container) {
            previousParent?.removeView(tab.webView)
            container.removeAllViews()
            // 挂载至前景视图时切到宿主 Activity 上下文，确保表单下拉与输入法正常弹出。
            tab.contextWrapper.baseContext = container.context
            container.addView(
                tab.webView,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                ),
            )
        }
        tab.attachedContainer = WeakReference(container)
        tab.webView.onResume()
        tab.webView.requestLayout()
    }

    override suspend fun createTab(request: BrowserCreateTabRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            if (ownerId.isEmpty()) {
                return@withContext errorResult("invalidArguments", "缺少会话标识")
            }
            val rawUrl = request.initialUrl?.trim()?.takeIf { it.isNotEmpty() }
            val normalizedUrl = if (rawUrl != null) {
                when (val check = BrowserUrlPolicy.validateNavigationUrl(rawUrl)) {
                    is BrowserUrlPolicy.ValidationResult.Rejected ->
                        return@withContext errorResult(check.errorCode, check.message)
                    is BrowserUrlPolicy.ValidationResult.Allowed -> check.normalizedUrl
                }
            } else {
                null
            }

            val session = owners.getOrPut(ownerId) { OwnerSession(ownerId) }
            val tab = createTabLocked(session)
                ?: return@withContext errorResult(
                    "tooManyTabs",
                    "打开的浏览器标签数量已达上限，请先关闭不再使用的标签",
                )
            session.activeTabId = tab.tabId
            tab.touch()

            if (normalizedUrl != null) {
                tab.currentUrl = normalizedUrl
                tab.loading = true
                tab.progress = 0.08
                tab.errorMessage = null
                tab.webView.loadUrl(normalizedUrl)
            }

            notifyTabsChanged(session)
            BrowserResult(
                ok = true,
                tab = tab.toInfo(session.activeTabId),
                tabs = session.tabs.values.map { it.toInfo(session.activeTabId) },
            )
        }

    override suspend fun selectTab(request: BrowserTabActionRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            val session = owners[ownerId]
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
            session.activeTabId = tab.tabId
            tab.touch()
            notifyTabsChanged(session)
            BrowserResult(
                ok = true,
                tab = tab.toInfo(session.activeTabId),
                tabs = session.tabs.values.map { it.toInfo(session.activeTabId) },
            )
        }

    override suspend fun stopLoading(request: BrowserTabActionRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            val session = owners[ownerId]
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
            if (tab.pendingNavigation != null) {
                cancelPendingLocked(session, "已停止加载")
            } else {
                tab.webView.stopLoading()
                tab.loading = false
            }
            notifyTabUpdated(session, tab)
            BrowserResult(
                ok = true,
                tab = tab.toInfo(session.activeTabId),
                tabs = session.tabs.values.map { it.toInfo(session.activeTabId) },
            )
        }

    override suspend fun setDesktopMode(request: BrowserTabActionRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            val session = owners[ownerId]
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")
            val desktop = request.desktopMode == true
            tab.desktopMode = desktop
            tab.webView.settings.userAgentString = if (desktop) {
                BrowserUrlPolicy.toDesktopUserAgent(tab.mobileUserAgent)
            } else {
                tab.mobileUserAgent
            }
            tab.webView.settings.useWideViewPort = true
            tab.webView.settings.loadWithOverviewMode = true
            if (!tab.webView.url.isNullOrBlank() || tab.currentUrl.isNotBlank()) {
                tab.loading = true
                tab.progress = 0.08
                tab.errorMessage = null
                tab.webView.reload()
            }
            notifyTabUpdated(session, tab)
            BrowserResult(
                ok = true,
                tab = tab.toInfo(session.activeTabId),
                tabs = session.tabs.values.map { it.toInfo(session.activeTabId) },
            )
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

            var createdNewTab = false
            val tab = when {
                request.direction == BrowserNavigationDirection.URL &&
                    (request.newTab || (request.tabId == null && session.activeTabId == null)) -> {
                    val created = createTabLocked(session)
                        ?: return@withContext errorResult(
                            "tooManyTabs",
                            "打开的浏览器标签数量已达上限，请先关闭不再使用的标签",
                        )
                    createdNewTab = true
                    created
                }
                else -> {
                    resolveTabLocked(session, request.tabId)
                        ?: if (request.direction == BrowserNavigationDirection.URL && request.tabId == null) {
                            val created = createTabLocked(session)
                                ?: return@withContext errorResult(
                                    "tooManyTabs",
                                    "打开的浏览器标签数量已达上限，请先关闭不再使用的标签",
                                )
                            createdNewTab = true
                            created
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
                    notifyTabUpdated(session, tab)
                },
            )
            session.activeOperation = op
            tab.pendingNavigation = PendingNavigation(op)
            tab.loading = true
            tab.progress = 0.08
            tab.errorMessage = null

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 60_000L)
            val timeoutRunnable = Runnable {
                if (tab.pendingNavigation?.operation === op) {
                    tab.pendingNavigation = null
                    tab.loading = false
                    tab.progress = 0.0
                    tab.errorMessage = "网页加载超时（${timeoutMs / 1000} 秒）"
                    tab.webView.stopLoading()
                    if (session.activeOperation === op) session.activeOperation = null
                    notifyTabUpdated(session, tab)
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
                        tab.currentUrl = normalized
                        tab.webView.loadUrl(normalized)
                    }
                    BrowserNavigationDirection.BACK -> tab.webView.goBack()
                    BrowserNavigationDirection.FORWARD -> tab.webView.goForward()
                    BrowserNavigationDirection.RELOAD -> tab.webView.reload()
                }
                if (createdNewTab) {
                    notifyTabsChanged(session)
                } else {
                    notifyTabUpdated(session, tab)
                }
            } catch (e: Throwable) {
                tab.pendingNavigation = null
                tab.loading = false
                tab.progress = 0.0
                tab.errorMessage = "无法启动页面加载：${e.message ?: "未知错误"}"
                if (session.activeOperation === op) session.activeOperation = null
                notifyTabUpdated(session, tab)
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
            val remainingOwner = owners[ownerId]
            val remaining = remainingOwner?.let { s ->
                s.tabs.values.map { it.toInfo(s.activeTabId) }
            } ?: emptyList()
            notifyTabsChangedRaw(ownerId, remaining, remainingOwner?.activeTabId)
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
            notifyTabsChangedRaw(key, emptyList(), null)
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
        val contextWrapper = MutableContextWrapper(context.applicationContext)
        val webView = WebView(contextWrapper)
        val mobileUa = configureWebView(webView)
        val tab = BrowserTab(
            ownerId = session.ownerId,
            tabId = tabId,
            contextWrapper = contextWrapper,
            webView = webView,
            mobileUserAgent = mobileUa,
        )
        attachClients(tab)
        layoutWebView(webView)
        webView.onResume()
        session.tabs[tabId] = tab
        session.activeTabId = tabId

        val pendingContainer = pendingContainers.remove(session.ownerId to tabId)?.get()
        if (pendingContainer != null) {
            attachWebViewLocked(tab, pendingContainer)
        }
        return tab
    }

    private fun evictOldestIdleTabLocked(): Boolean {
        var candidateOwner: OwnerSession? = null
        var candidateTab: BrowserTab? = null
        for (owner in owners.values) {
            if (owner.activeOperation != null) continue
            for (tab in owner.tabs.values) {
                if (tab.pendingNavigation != null) continue
                if (tab.attachedContainer?.get() != null) continue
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
        notifyTabsChangedRaw(
            owner.ownerId,
            owner.tabs.values.map { it.toInfo(owner.activeTabId) },
            owner.activeTabId,
        )
        return true
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configureWebView(webView: WebView): String {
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

        val normalizedUa = BrowserUrlPolicy.normalizeMobileUserAgent(settings.userAgentString.orEmpty())
        if (normalizedUa.isNotEmpty()) {
            settings.userAgentString = normalizedUa
        }

        // 全局共享 Cookie 与登录态，跨会话持久化。
        val cookies = CookieManager.getInstance()
        cookies.setAcceptCookie(true)
        cookies.setAcceptThirdPartyCookies(webView, true)
        return normalizedUa
    }

    private fun attachClients(tab: BrowserTab) {
        tab.webView.webChromeClient = object : WebChromeClient() {
            override fun onReceivedTitle(view: WebView?, title: String?) {
                if (!title.isNullOrBlank()) {
                    tab.currentTitle = title.trim()
                    owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }
                }
            }

            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                tab.progress = (newProgress.coerceIn(0, 100)) / 100.0
                tab.loading = newProgress < 100
                owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }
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

            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                if (!url.isNullOrBlank()) {
                    tab.currentUrl = url
                }
                tab.loading = true
                tab.progress = tab.progress.coerceAtLeast(0.08)
                tab.errorMessage = null
                owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }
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
                tab.progress = 1.0
                flushCookiesQuietly()
                owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }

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
                tab.errorMessage = message
                tab.loading = false
                tab.progress = 0.0
                owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }
                failPendingNavigation(tab, "networkError", message)
            }

            override fun onReceivedSslError(
                view: WebView?,
                handler: SslErrorHandler?,
                error: SslError?,
            ) {
                handler?.cancel()
                val message = "网页安全证书校验失败，已阻止加载"
                tab.errorMessage = message
                tab.loading = false
                tab.progress = 0.0
                owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }
                failPendingNavigation(tab, "sslError", message)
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
                    notifyTabsChangedRaw(
                        tab.ownerId,
                        session.tabs.values.map { it.toInfo(session.activeTabId) },
                        session.activeTabId,
                    )
                }
                destroyTabLocked(tab)
                return true
            }
        }
    }

    private fun notifyTabsChanged(session: OwnerSession) {
        notifyTabsChangedRaw(
            session.ownerId,
            session.tabs.values.map { it.toInfo(session.activeTabId) },
            session.activeTabId,
        )
    }

    private fun notifyTabsChangedRaw(
        ownerId: String,
        tabs: List<BrowserTabInfo>,
        activeTabId: String?,
    ) {
        val api = flutterApi ?: return
        notifyScope.launch {
            runCatching { api.onTabsChanged(ownerId, tabs, activeTabId) }
        }
    }

    private fun notifyTabUpdated(session: OwnerSession, tab: BrowserTab) {
        val api = flutterApi ?: return
        val info = tab.toInfo(session.activeTabId)
        notifyScope.launch {
            runCatching { api.onTabUpdated(session.ownerId, info) }
        }
    }

    private fun failPendingNavigation(tab: BrowserTab, errorCode: String, message: String) {
        val pending = tab.pendingNavigation ?: return
        tab.pendingNavigation = null
        tab.loading = false
        tab.errorMessage = message
        val session = owners[tab.ownerId]
        if (session?.activeOperation === pending.operation) {
            session.activeOperation = null
        }
        pending.operation.complete(errorResult(errorCode, message), mainHandler)
    }

    private fun layoutWebView(webView: WebView): Pair<Int, Int> {
        // 已挂载到前景 PlatformView 且完成布局时沿用真实视口尺寸，不打断前景排版。
        if (webView.parent != null && webView.width > 0 && webView.height > 0) {
            return webView.width to webView.height
        }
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
        pendingContainers.remove(tab.ownerId to tab.tabId)
        tab.attachedContainer = null
        try {
            (tab.webView.parent as? ViewGroup)?.removeView(tab.webView)
            tab.contextWrapper.baseContext = context.applicationContext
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
