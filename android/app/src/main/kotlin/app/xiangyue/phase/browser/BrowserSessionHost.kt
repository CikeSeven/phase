package app.xiangyue.phase.browser

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.WebViewDatabase
import android.widget.FrameLayout
import app.xiangyue.phase.bridge.browser.BrowserActionAnchor
import app.xiangyue.phase.bridge.browser.BrowserClearDataRequest
import app.xiangyue.phase.bridge.browser.BrowserClickRequest
import app.xiangyue.phase.bridge.browser.BrowserCloseRequest
import app.xiangyue.phase.bridge.browser.BrowserConsoleEntry
import app.xiangyue.phase.bridge.browser.BrowserConsoleLevel
import app.xiangyue.phase.bridge.browser.BrowserConsoleRequest
import app.xiangyue.phase.bridge.browser.BrowserCreateTabRequest
import app.xiangyue.phase.bridge.browser.BrowserDownloadEvent
import app.xiangyue.phase.bridge.browser.BrowserDownloadRequest
import app.xiangyue.phase.bridge.browser.BrowserEvalRequest
import app.xiangyue.phase.bridge.browser.BrowserFlutterApi
import app.xiangyue.phase.bridge.browser.BrowserHostApi
import app.xiangyue.phase.bridge.browser.BrowserNavigateRequest
import app.xiangyue.phase.bridge.browser.BrowserNavigationDirection
import app.xiangyue.phase.bridge.browser.BrowserResult
import app.xiangyue.phase.bridge.browser.BrowserScreenshotRequest
import app.xiangyue.phase.bridge.browser.BrowserScrollRequest
import app.xiangyue.phase.bridge.browser.BrowserSelectRequest
import app.xiangyue.phase.bridge.browser.BrowserSnapshotRequest
import app.xiangyue.phase.bridge.browser.BrowserTabActionRequest
import app.xiangyue.phase.bridge.browser.BrowserTabInfo
import app.xiangyue.phase.bridge.browser.BrowserTypeRequest
import app.xiangyue.phase.bridge.browser.BrowserUploadRequest
import app.xiangyue.phase.bridge.browser.BrowserWaitRequest
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume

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
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val owners = LinkedHashMap<String, OwnerSession>()
    private val pendingContainers = LinkedHashMap<Pair<String, String>, WeakReference<FrameLayout>>()
    private val nextTabSeq = AtomicInteger(1)
    private var hostActivity: WeakReference<Activity>? = null
    private var pendingFileChooser: ValueCallback<Array<Uri>>? = null

    fun attachActivity(activity: Activity) {
        hostActivity = WeakReference(activity)
    }

    fun detachActivity(activity: Activity) {
        if (hostActivity?.get() === activity) {
            hostActivity = null
            cancelPendingFileChooser()
        }
    }

    /** 处理前台 WebView `<input type="file">` 拉起的系统文件选择器结果。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_FILE_CHOOSER) return false
        val callback = pendingFileChooser
        pendingFileChooser = null
        if (callback == null) return true
        val uris = extractChooserUris(resultCode, data)
        callback.onReceiveValue(uris)
        return true
    }

    private fun cancelPendingFileChooser() {
        val pending = pendingFileChooser ?: return
        pendingFileChooser = null
        runCatching { pending.onReceiveValue(null) }
    }

    private fun extractChooserUris(resultCode: Int, data: Intent?): Array<Uri>? {
        if (resultCode != Activity.RESULT_OK || data == null) return null
        val clip = data.clipData
        if (clip != null && clip.itemCount > 0) {
            val collected = ArrayList<Uri>(clip.itemCount)
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let(collected::add)
            }
            if (collected.isNotEmpty()) return collected.toTypedArray()
        }
        val single = data.data
        if (single != null) return arrayOf(single)
        return WebChromeClient.FileChooserParams.parseResult(resultCode, data)
    }

    private class OwnerSession(val ownerId: String) {
        val tabs = LinkedHashMap<String, BrowserTab>()
        var activeTabId: String? = null
        var activeOperation: PendingOperation? = null
    }

    private class PendingOperation(
        val deferred: CompletableDeferred<BrowserResult>,
        val onCancel: () -> Unit,
    ) {
        private val scheduledRunnables = mutableListOf<Runnable>()
        var completed: Boolean = false
            private set

        fun postDelayed(handler: Handler, delayMs: Long, action: () -> Unit): Runnable {
            lateinit var r: Runnable
            r = Runnable {
                scheduledRunnables.remove(r)
                if (!completed) {
                    action()
                }
            }
            scheduledRunnables.add(r)
            handler.postDelayed(r, delayMs)
            return r
        }

        fun removeRunnable(handler: Handler, runnable: Runnable?) {
            if (runnable == null) return
            scheduledRunnables.remove(runnable)
            handler.removeCallbacks(runnable)
        }

        fun complete(result: BrowserResult, handler: Handler) {
            if (completed) return
            completed = true
            for (r in scheduledRunnables) {
                handler.removeCallbacks(r)
            }
            scheduledRunnables.clear()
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
        var lastProgressNotifiedPct: Int = -1
        var lastProgressNotifiedMs: Long = 0L
        var pendingNavigation: PendingNavigation? = null
        var watchNavigation: PendingNavigationWatch? = null
        var attachedContainer: WeakReference<FrameLayout>? = null
        val consoleLogs = ArrayDeque<BrowserConsoleEntry>()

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
        val fromInteraction: Boolean = false,
        var anchor: BrowserActionAnchor? = null,
    ) {
        var finishedOnce: Boolean = false
    }

    private class PendingNavigationWatch(
        val operation: PendingOperation,
        var anchor: BrowserActionAnchor? = null,
        var settleRunnable: Runnable? = null,
    )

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
            okResult(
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
            okResult(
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
            okResult(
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
            okResult(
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
            op.postDelayed(mainHandler, timeoutMs) {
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
            op.postDelayed(mainHandler, timeoutMs) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("timeout", "读取页面快照超时"),
                    mainHandler,
                )
            }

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
                        is BrowserDomScripts.ParseResult.Success -> okResult(
                            tab = tab.toInfo(session.activeTabId),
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
                // JPEG 无透明通道，绘制前先铺白底避免透明页面背景变黑。
                canvas.drawColor(Color.WHITE)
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
                    writeBoundedJpeg(bitmap)
                } finally {
                    bitmap.recycle()
                }
            }

            if (encoded == null) {
                return@withContext errorResult("screenshotFailed", "保存网页截图失败")
            }

            okResult(
                tab = tabInfo,
                screenshotPath = encoded.file.absolutePath,
                screenshotWidth = encoded.width.toLong(),
                screenshotHeight = encoded.height.toLong(),
            )
        }

    override suspend fun click(request: BrowserClickRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            val ref = request.ref?.trim()?.takeIf { it.isNotEmpty() }
            val hasPoint = request.x != null && request.y != null
            if (ref == null && !hasPoint) {
                return@withContext errorResult("invalidArguments", "click 需要提供元素引用 ref 或页面坐标 (x, y)")
            }

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val urlBefore = tab.webView.url ?: tab.currentUrl
            val deferred = CompletableDeferred<BrowserResult>()
            lateinit var op: PendingOperation
            op = PendingOperation(
                deferred = deferred,
                onCancel = {
                    if (tab.watchNavigation?.operation === op) tab.watchNavigation = null
                    if (tab.pendingNavigation?.operation === op) {
                        tab.pendingNavigation = null
                        tab.loading = false
                        tab.webView.stopLoading()
                        notifyTabUpdated(session, tab)
                    }
                },
            )
            session.activeOperation = op

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 45_000L)
            op.postDelayed(mainHandler, timeoutMs) {
                if (tab.watchNavigation?.operation === op) tab.watchNavigation = null
                if (tab.pendingNavigation?.operation === op) {
                    tab.pendingNavigation = null
                    tab.loading = false
                    tab.progress = 0.0
                    tab.webView.stopLoading()
                    notifyTabUpdated(session, tab)
                }
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(errorResult("timeout", "页面点击操作超时"), mainHandler)
            }

            val useNativeTouch =
                tab.webView.isAttachedToWindow && tab.webView.width > 0 && tab.webView.height > 0

            if (useNativeTouch) {
                val locateScript = if (ref != null) {
                    BrowserInteractionScripts.buildLocateForClickScript(ref)
                } else {
                    BrowserInteractionScripts.buildLocatePointScript(request.x!!, request.y!!)
                }
                try {
                    tab.webView.evaluateJavascript(locateScript) { raw ->
                        if (op.completed) return@evaluateJavascript
                        when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "clickFailed")) {
                            is BrowserInteractionScripts.ActionParseResult.Failure -> {
                                if (session.activeOperation === op) session.activeOperation = null
                                op.complete(errorResult(parsed.errorCode, parsed.message), mainHandler)
                            }
                            is BrowserInteractionScripts.ActionParseResult.Success -> {
                                val vw = (parsed.vw ?: 1.0).coerceAtLeast(1.0)
                                val vh = (parsed.vh ?: 1.0).coerceAtLeast(1.0)
                                val cx = parsed.cx ?: (vw / 2.0)
                                val cy = parsed.cy ?: (vh / 2.0)
                                val watch = PendingNavigationWatch(op, parsed.anchor)
                                tab.watchNavigation = watch
                                // 等待 scrollIntoView 渲染提交后再派发原生触摸，确保坐标对齐合成帧。
                                op.postDelayed(mainHandler, SCROLL_SETTLE_DELAY_MS) {
                                    val w = tab.webView.width.coerceAtLeast(2)
                                    val h = tab.webView.height.coerceAtLeast(2)
                                    val viewX = ((cx / vw) * w).toFloat().coerceIn(1f, (w - 1).toFloat())
                                    val viewY = ((cy / vh) * h).toFloat().coerceIn(1f, (h - 1).toFloat())
                                    val downTime = SystemClock.uptimeMillis()
                                    val down = MotionEvent.obtain(
                                        downTime,
                                        downTime,
                                        MotionEvent.ACTION_DOWN,
                                        viewX,
                                        viewY,
                                        0,
                                    )
                                    try {
                                        tab.webView.dispatchTouchEvent(down)
                                    } finally {
                                        down.recycle()
                                    }
                                    op.postDelayed(mainHandler, TOUCH_HOLD_DELAY_MS) {
                                        val upTime = SystemClock.uptimeMillis()
                                        val up = MotionEvent.obtain(
                                            downTime,
                                            upTime,
                                            MotionEvent.ACTION_UP,
                                            viewX,
                                            viewY,
                                            0,
                                        )
                                        try {
                                            tab.webView.dispatchTouchEvent(up)
                                        } finally {
                                            up.recycle()
                                        }
                                        scheduleInteractionSettle(session, tab, op, watch, urlBefore)
                                    }
                                }
                            }
                        }
                    }
                } catch (e: Throwable) {
                    if (session.activeOperation === op) session.activeOperation = null
                    op.complete(
                        errorResult("clickFailed", "执行点击脚本失败：${e.message ?: "未知错误"}"),
                        mainHandler,
                    )
                }
            } else {
                val watch = PendingNavigationWatch(op)
                tab.watchNavigation = watch
                val domScript = BrowserInteractionScripts.buildDomClickScript(ref, request.x, request.y)
                try {
                    tab.webView.evaluateJavascript(domScript) { raw ->
                        if (op.completed) return@evaluateJavascript
                        when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "clickFailed")) {
                            is BrowserInteractionScripts.ActionParseResult.Failure -> {
                                if (tab.watchNavigation === watch) tab.watchNavigation = null
                                if (tab.pendingNavigation?.operation === op) tab.pendingNavigation = null
                                if (session.activeOperation === op) session.activeOperation = null
                                op.complete(errorResult(parsed.errorCode, parsed.message), mainHandler)
                            }
                            is BrowserInteractionScripts.ActionParseResult.Success -> {
                                watch.anchor = parsed.anchor
                                tab.pendingNavigation?.takeIf { it.operation === op }?.let {
                                    it.anchor = parsed.anchor
                                }
                                scheduleInteractionSettle(session, tab, op, watch, urlBefore)
                            }
                        }
                    }
                } catch (e: Throwable) {
                    if (tab.watchNavigation === watch) tab.watchNavigation = null
                    if (session.activeOperation === op) session.activeOperation = null
                    op.complete(
                        errorResult("clickFailed", "执行 DOM 点击失败：${e.message ?: "未知错误"}"),
                        mainHandler,
                    )
                }
            }

            deferred.await()
        }

    override suspend fun type(request: BrowserTypeRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            val ref = request.ref.trim()
            if (ref.isEmpty()) {
                return@withContext errorResult("invalidArguments", "type 需要提供目标输入框引用 ref")
            }

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val urlBefore = tab.webView.url ?: tab.currentUrl
            val deferred = CompletableDeferred<BrowserResult>()
            lateinit var op: PendingOperation
            op = PendingOperation(
                deferred = deferred,
                onCancel = {
                    if (tab.watchNavigation?.operation === op) tab.watchNavigation = null
                    if (tab.pendingNavigation?.operation === op) {
                        tab.pendingNavigation = null
                        tab.loading = false
                        tab.webView.stopLoading()
                        notifyTabUpdated(session, tab)
                    }
                },
            )
            session.activeOperation = op

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 45_000L)
            op.postDelayed(mainHandler, timeoutMs) {
                if (tab.watchNavigation?.operation === op) tab.watchNavigation = null
                if (tab.pendingNavigation?.operation === op) {
                    tab.pendingNavigation = null
                    tab.loading = false
                    tab.progress = 0.0
                    tab.webView.stopLoading()
                    notifyTabUpdated(session, tab)
                }
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(errorResult("timeout", "页面输入操作超时"), mainHandler)
            }

            val watch = if (request.submit) {
                PendingNavigationWatch(op).also { tab.watchNavigation = it }
            } else {
                null
            }
            val script = BrowserInteractionScripts.buildTypeScript(
                ref = ref,
                text = request.text,
                clear = request.clear,
                submit = request.submit,
            )
            try {
                tab.webView.evaluateJavascript(script) { raw ->
                    if (op.completed) return@evaluateJavascript
                    when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "typeFailed")) {
                        is BrowserInteractionScripts.ActionParseResult.Failure -> {
                            if (watch != null && tab.watchNavigation === watch) tab.watchNavigation = null
                            if (tab.pendingNavigation?.operation === op) tab.pendingNavigation = null
                            if (session.activeOperation === op) session.activeOperation = null
                            op.complete(errorResult(parsed.errorCode, parsed.message), mainHandler)
                        }
                        is BrowserInteractionScripts.ActionParseResult.Success -> {
                            if (watch != null) {
                                watch.anchor = parsed.anchor
                                tab.pendingNavigation?.takeIf { it.operation === op }?.let {
                                    it.anchor = parsed.anchor
                                }
                                scheduleInteractionSettle(session, tab, op, watch, urlBefore)
                            } else {
                                op.postDelayed(mainHandler, TYPE_SETTLE_DELAY_MS) {
                                    if (session.activeOperation === op) session.activeOperation = null
                                    op.complete(
                                        okResult(
                                            tab = tab.toInfo(session.activeTabId),
                                            navigated = false,
                                            anchor = parsed.anchor,
                                        ),
                                        mainHandler,
                                    )
                                }
                            }
                        }
                    }
                }
            } catch (e: Throwable) {
                if (watch != null && tab.watchNavigation === watch) tab.watchNavigation = null
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("typeFailed", "执行输入脚本失败：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun select(request: BrowserSelectRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            val ref = request.ref.trim()
            if (ref.isEmpty() || (request.value == null && request.label == null)) {
                return@withContext errorResult("invalidArguments", "select 需要提供 ref 以及 value 或 label")
            }

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(deferred = deferred, onCancel = {})
            session.activeOperation = op
            op.postDelayed(mainHandler, DEFAULT_SCRIPT_TIMEOUT_MS) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(errorResult("timeout", "选择下拉框选项超时"), mainHandler)
            }

            val script = BrowserInteractionScripts.buildSelectScript(
                ref = ref,
                value = request.value,
                label = request.label,
            )
            try {
                tab.webView.evaluateJavascript(script) { raw ->
                    if (op.completed) return@evaluateJavascript
                    if (session.activeOperation === op) session.activeOperation = null
                    val result = when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "selectFailed")) {
                        is BrowserInteractionScripts.ActionParseResult.Failure ->
                            errorResult(parsed.errorCode, parsed.message)
                        is BrowserInteractionScripts.ActionParseResult.Success -> okResult(
                            tab = tab.toInfo(session.activeTabId),
                            anchor = parsed.anchor,
                            selectedValue = parsed.selectedValue,
                            selectedLabel = parsed.selectedLabel,
                        )
                    }
                    op.complete(result, mainHandler)
                }
            } catch (e: Throwable) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("selectFailed", "执行下拉选择失败：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun scroll(request: BrowserScrollRequest): BrowserResult =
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
            val op = PendingOperation(deferred = deferred, onCancel = {})
            session.activeOperation = op
            op.postDelayed(mainHandler, DEFAULT_SCRIPT_TIMEOUT_MS) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(errorResult("timeout", "滚动页面超时"), mainHandler)
            }

            val script = BrowserInteractionScripts.buildScrollScript(
                direction = request.direction,
                deltaY = request.deltaY?.toInt(),
                ref = request.ref?.trim()?.takeIf { it.isNotEmpty() },
            )
            try {
                tab.webView.evaluateJavascript(script) { raw ->
                    if (op.completed) return@evaluateJavascript
                    if (session.activeOperation === op) session.activeOperation = null
                    val result = when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "scrollFailed")) {
                        is BrowserInteractionScripts.ActionParseResult.Failure ->
                            errorResult(parsed.errorCode, parsed.message)
                        is BrowserInteractionScripts.ActionParseResult.Success -> okResult(
                            tab = tab.toInfo(session.activeTabId),
                            anchor = parsed.anchor,
                            scrollY = parsed.scrollY,
                            scrollHeight = parsed.scrollHeight,
                            viewportHeight = parsed.viewportHeight,
                            movedPx = parsed.movedPx,
                            atTop = parsed.atTop,
                            atBottom = parsed.atBottom,
                        )
                    }
                    op.complete(result, mainHandler)
                }
            } catch (e: Throwable) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("scrollFailed", "执行滚动失败：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun wait(request: BrowserWaitRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            val waitText = request.text?.takeIf { it.isNotBlank() }
            val waitSelector = request.selector?.takeIf { it.isNotBlank() }
            val waitMs = request.ms
            if (waitText == null && waitSelector == null && waitMs == null) {
                return@withContext errorResult("invalidArguments", "wait 至少需要指定 ms、text 或 selector 之一")
            }

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val startMs = SystemClock.uptimeMillis()
            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(deferred = deferred, onCancel = {})
            session.activeOperation = op

            if (waitText == null && waitSelector == null) {
                val boundedMs = (waitMs ?: 500L).coerceIn(50L, 30_000L)
                op.postDelayed(mainHandler, boundedMs) {
                    if (session.activeOperation === op) session.activeOperation = null
                    op.complete(
                        okResult(
                            tab = tab.toInfo(session.activeTabId),
                            matchedCondition = "ms",
                            waitedMs = (SystemClock.uptimeMillis() - startMs).coerceAtLeast(0L),
                        ),
                        mainHandler,
                    )
                }
                return@withContext deferred.await()
            }

            val timeoutMs = request.timeoutMs.coerceIn(1_000L, 30_000L)
            op.postDelayed(mainHandler, timeoutMs) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("waitTimeout", "等待目标内容出现超时（${timeoutMs / 1000} 秒）"),
                    mainHandler,
                )
            }

            val probeScript = BrowserInteractionScripts.buildWaitProbeScript(
                text = waitText,
                selector = waitSelector,
            )
            fun poll() {
                if (op.completed) return
                try {
                    tab.webView.evaluateJavascript(probeScript) { raw ->
                        if (op.completed) return@evaluateJavascript
                        when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "waitFailed")) {
                            is BrowserInteractionScripts.ActionParseResult.Failure -> {
                                if (session.activeOperation === op) session.activeOperation = null
                                op.complete(errorResult(parsed.errorCode, parsed.message), mainHandler)
                            }
                            is BrowserInteractionScripts.ActionParseResult.Success -> {
                                if (parsed.matched) {
                                    if (session.activeOperation === op) session.activeOperation = null
                                    op.complete(
                                        okResult(
                                            tab = tab.toInfo(session.activeTabId),
                                            matchedCondition = parsed.matchedCondition,
                                            waitedMs = (SystemClock.uptimeMillis() - startMs).coerceAtLeast(0L),
                                        ),
                                        mainHandler,
                                    )
                                } else {
                                    op.postDelayed(mainHandler, WAIT_POLL_INTERVAL_MS) { poll() }
                                }
                            }
                        }
                    }
                } catch (e: Throwable) {
                    if (session.activeOperation === op) session.activeOperation = null
                    op.complete(
                        errorResult("waitFailed", "页面条件探测失败：${e.message ?: "未知错误"}"),
                        mainHandler,
                    )
                }
            }
            poll()

            deferred.await()
        }

    override suspend fun console(request: BrowserConsoleRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            tab.touch()
            val filtered = when (request.level) {
                BrowserConsoleLevel.ALL -> tab.consoleLogs.toList()
                BrowserConsoleLevel.WARN -> tab.consoleLogs.filter { it.level == "warn" || it.level == "error" }
                BrowserConsoleLevel.ERROR -> tab.consoleLogs.filter { it.level == "error" }
            }
            val limit = request.limit.toInt().coerceIn(1, MAX_CONSOLE_ENTRIES)
            val slice = if (filtered.size > limit) filtered.takeLast(limit) else filtered
            okResult(
                tab = tab.toInfo(session.activeTabId),
                consoleEntries = slice,
                totalConsoleEntries = filtered.size.toLong(),
            )
        }

    override suspend fun eval(request: BrowserEvalRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            val scriptBody = request.script.trim()
            if (scriptBody.isEmpty()) {
                return@withContext errorResult("invalidArguments", "eval 需要提供非空 script 脚本")
            }

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(deferred = deferred, onCancel = {})
            session.activeOperation = op

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 30_000L)
            op.postDelayed(mainHandler, timeoutMs) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(errorResult("timeout", "网页脚本执行超时"), mainHandler)
            }

            val wrapped = BrowserInteractionScripts.buildEvalScript(
                script = scriptBody,
                maxChars = request.maxChars.toInt(),
            )
            try {
                tab.webView.evaluateJavascript(wrapped) { raw ->
                    if (op.completed) return@evaluateJavascript
                    if (session.activeOperation === op) session.activeOperation = null
                    val result = when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "evalFailed")) {
                        is BrowserInteractionScripts.ActionParseResult.Failure ->
                            errorResult(parsed.errorCode, parsed.message)
                        is BrowserInteractionScripts.ActionParseResult.Success -> okResult(
                            tab = tab.toInfo(session.activeTabId),
                            evalValue = parsed.evalValue,
                            evalValueType = parsed.evalValueType,
                            evalTruncated = parsed.evalTruncated,
                        )
                    }
                    op.complete(result, mainHandler)
                }
            } catch (e: Throwable) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("evalFailed", "网页脚本执行失败：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun download(request: BrowserDownloadRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            if (ownerId.isEmpty()) {
                return@withContext errorResult("invalidArguments", "缺少会话标识")
            }
            val cleanUrl = when (val check = BrowserUrlPolicy.validateNavigationUrl(request.url)) {
                is BrowserUrlPolicy.ValidationResult.Rejected ->
                    return@withContext errorResult(check.errorCode, check.message)
                is BrowserUrlPolicy.ValidationResult.Allowed -> check.normalizedUrl
            }

            val session = owners.getOrPut(ownerId) { OwnerSession(ownerId) }
            val tab = resolveTabLocked(session, request.tabId)
            val userAgent = tab?.webView?.settings?.userAgentString?.takeIf { it.isNotBlank() }
                ?: BrowserUrlPolicy.normalizeMobileUserAgent(WebSettings.getDefaultUserAgent(context))
            val referer = tab?.webView?.url ?: tab?.currentUrl
            tab?.touch()

            cancelPendingLocked(session, "已开始新的浏览器操作")
            val cancelled = AtomicBoolean(false)
            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(
                deferred = deferred,
                onCancel = { cancelled.set(true) },
            )
            session.activeOperation = op

            val timeoutMs = request.timeoutMs.coerceIn(3_000L, 60_000L).toInt()
            ioScope.launch {
                val res = BrowserDownloadHelper.downloadToTempFile(
                    url = cleanUrl,
                    cacheDir = context.cacheDir,
                    userAgent = userAgent,
                    cookieProvider = { target ->
                        runCatching { CookieManager.getInstance().getCookie(target) }.getOrNull()
                    },
                    referer = referer,
                    suggestedFileName = request.suggestedFileName,
                    timeoutMs = timeoutMs,
                    isCancelled = { cancelled.get() || op.completed },
                )
                mainHandler.post {
                    if (op.completed) return@post
                    if (session.activeOperation === op) session.activeOperation = null
                    val liveTab = tab?.takeIf { session.tabs[it.tabId] === it }
                    val tabInfo = liveTab?.toInfo(session.activeTabId)
                    val out = when (res) {
                        is BrowserDownloadHelper.DownloadResult.Failure ->
                            errorResult(res.errorCode, res.message)
                        is BrowserDownloadHelper.DownloadResult.Success -> okResult(
                            tab = tabInfo,
                            downloadTempPath = res.tempFile.absolutePath,
                            downloadFileName = res.fileName,
                            downloadMimeType = res.mimeType,
                            downloadBytes = res.sizeBytes,
                            downloadSha256 = res.sha256,
                        )
                    }
                    op.complete(out, mainHandler)
                }
            }

            deferred.await()
        }

    override suspend fun upload(request: BrowserUploadRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[request.ownerId.trim()]
                ?: return@withContext errorResult("noActiveTab", "尚未打开浏览器标签，请先使用 navigate 打开网页")
            val tab = resolveTabLocked(session, request.tabId)
                ?: return@withContext errorResult("tabNotFound", "未找到指定的浏览器标签")

            val ref = request.ref.trim()
            if (ref.isEmpty()) {
                return@withContext errorResult("invalidArguments", "upload 需要提供文件控件引用 ref")
            }

            cancelPendingLocked(session, "已开始新的浏览器操作")
            session.activeTabId = tab.tabId
            tab.touch()
            layoutWebView(tab.webView)

            val encoded = withContext(Dispatchers.IO) {
                val file = File(request.filePath)
                if (!file.exists() || !file.isFile) {
                    return@withContext null to errorResult("fileNotFound", "待上传的本地文件不存在")
                }
                val size = file.length()
                if (size > BrowserDownloadHelper.MAX_UPLOAD_BYTES) {
                    val maxMb = BrowserDownloadHelper.MAX_UPLOAD_BYTES / (1024L * 1024L)
                    return@withContext null to errorResult(
                        "uploadTooLarge",
                        "单次网页上传文件不能超过 $maxMb MiB",
                    )
                }
                try {
                    val bytes = file.readBytes()
                    Base64.encodeToString(bytes, Base64.NO_WRAP) to null
                } catch (e: Throwable) {
                    null to errorResult("uploadFailed", "读取待上传文件失败：${e.message ?: "未知错误"}")
                }
            }
            val base64 = encoded.first ?: return@withContext encoded.second!!

            val currentSession = owners[request.ownerId.trim()]
            if (currentSession !== session || session.tabs[tab.tabId] !== tab) {
                return@withContext errorResult("tabNotFound", "上传准备期间浏览器标签已关闭")
            }
            cancelPendingLocked(session, "已开始新的浏览器操作")

            val deferred = CompletableDeferred<BrowserResult>()
            val op = PendingOperation(deferred = deferred, onCancel = {})
            session.activeOperation = op
            op.postDelayed(mainHandler, DEFAULT_SCRIPT_TIMEOUT_MS) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(errorResult("timeout", "注入网页上传文件超时"), mainHandler)
            }

            val script = BrowserInteractionScripts.buildUploadScript(
                ref = ref,
                fileName = request.fileName.trim().ifEmpty { "upload.bin" },
                mimeType = request.mimeType.trim().ifEmpty { "application/octet-stream" },
                base64Content = base64,
            )
            try {
                tab.webView.evaluateJavascript(script) { raw ->
                    if (op.completed) return@evaluateJavascript
                    if (session.activeOperation === op) session.activeOperation = null
                    val result = when (val parsed = BrowserInteractionScripts.parseActionJson(raw, "uploadFailed")) {
                        is BrowserInteractionScripts.ActionParseResult.Failure ->
                            errorResult(parsed.errorCode, parsed.message)
                        is BrowserInteractionScripts.ActionParseResult.Success -> okResult(
                            tab = tab.toInfo(session.activeTabId),
                            anchor = parsed.anchor,
                            uploadedFileName = parsed.uploadedFileName,
                            uploadedBytes = parsed.uploadedBytes,
                        )
                    }
                    op.complete(result, mainHandler)
                }
            } catch (e: Throwable) {
                if (session.activeOperation === op) session.activeOperation = null
                op.complete(
                    errorResult("uploadFailed", "网页上传脚本执行失败：${e.message ?: "未知错误"}"),
                    mainHandler,
                )
            }

            deferred.await()
        }

    override suspend fun clearData(request: BrowserClearDataRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            try {
                if (request.clearCache) {
                    val allTabs = owners.values.flatMap { it.tabs.values }
                    if (allTabs.isEmpty()) {
                        // 参考 ViaX ClearDataController：无活动标签时通过短暂实例清理内核缓存。
                        runCatching {
                            val temp = WebView(context.applicationContext)
                            temp.clearCache(true)
                            temp.clearSslPreferences()
                            temp.destroy()
                        }
                    } else {
                        for (tab in allTabs) {
                            runCatching {
                                tab.webView.clearCache(true)
                                tab.webView.clearSslPreferences()
                            }
                        }
                    }
                    withContext(Dispatchers.IO) {
                        clearScreenshotCache()
                        BrowserDownloadHelper.clearDownloadCache(context.cacheDir)
                    }
                }
                if (request.clearStorage) {
                    runCatching { WebStorage.getInstance().deleteAllData() }
                }
                if (request.clearCookies) {
                    runCatching {
                        @Suppress("DEPRECATION")
                        WebViewDatabase.getInstance(context.applicationContext).apply {
                            clearFormData()
                            clearHttpAuthUsernamePassword()
                        }
                    }
                    suspendCancellableCoroutine<Unit> { cont ->
                        runCatching {
                            val cm = CookieManager.getInstance()
                            cm.removeAllCookies {
                                runCatching { cm.flush() }
                                if (cont.isActive) cont.resume(Unit)
                            }
                        }.onFailure {
                            if (cont.isActive) cont.resume(Unit)
                        }
                    }
                }
                okResult()
            } catch (e: Throwable) {
                errorResult("clearDataFailed", "清理浏览数据失败：${e.message ?: "未知错误"}")
            }
        }

    /**
     * 点击或表单提交后观察是否触发主文档导航：
     * - 若已由 `onPageStarted` 升级为 `pendingNavigation`，则交由 `onPageFinished` 统一收口；
     * - 否则等待短暂沉降窗口，顺便检测 SPA 前端路由是否已切换 URL。
     */
    private fun scheduleInteractionSettle(
        session: OwnerSession,
        tab: BrowserTab,
        op: PendingOperation,
        watch: PendingNavigationWatch,
        urlBefore: String,
    ) {
        if (op.completed) return
        if (tab.pendingNavigation?.operation === op) {
            return
        }
        if (tab.watchNavigation !== watch) {
            return
        }
        watch.settleRunnable = op.postDelayed(mainHandler, INTERACTION_SETTLE_DELAY_MS) {
            if (tab.pendingNavigation?.operation === op) return@postDelayed
            if (tab.watchNavigation === watch) {
                tab.watchNavigation = null
            }
            if (session.activeOperation === op) session.activeOperation = null
            val urlAfter = tab.webView.url ?: tab.currentUrl
            val spaNavigated = urlAfter.isNotBlank() && urlAfter != urlBefore
            op.complete(
                okResult(
                    tab = tab.toInfo(session.activeTabId),
                    navigated = spaNavigated,
                    anchor = watch.anchor,
                ),
                mainHandler,
            )
        }
    }

    override suspend fun listTabs(ownerId: String): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val session = owners[ownerId.trim()]
            val tabs = session?.tabs?.values?.map { it.toInfo(session.activeTabId) } ?: emptyList()
            val active = session?.activeTabId?.let { session.tabs[it]?.toInfo(session.activeTabId) }
            okResult(
                tab = active,
                tabs = tabs,
            )
        }

    override suspend fun close(request: BrowserCloseRequest): BrowserResult =
        withContext(Dispatchers.Main.immediate) {
            val ownerId = request.ownerId.trim()
            val session = owners[ownerId]
                ?: return@withContext okResult(closedCount = 0L)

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
                    return@withContext okResult(closedCount = 0L)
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
            okResult(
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
                if (tab.pendingNavigation != null || tab.watchNavigation != null) continue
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
        // 参考 ViaX NativeWebViewDefaults：保证焦点、手势缩放与 UTF-8 默认编码。
        webView.isFocusable = true
        webView.isFocusableInTouchMode = true
        webView.isScrollbarFadingEnabled = true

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
        settings.setSupportZoom(true)
        settings.builtInZoomControls = true
        settings.displayZoomControls = false
        settings.defaultTextEncodingName = "UTF-8"
        settings.minimumFontSize = 1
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
                val pct = newProgress.coerceIn(0, 100)
                tab.progress = pct / 100.0
                tab.loading = pct < 100
                if (pct == tab.lastProgressNotifiedPct) return
                val now = System.currentTimeMillis()
                val shouldNotify = pct == 0 ||
                    pct == 100 ||
                    now - tab.lastProgressNotifiedMs >= 50L ||
                    kotlin.math.abs(pct - tab.lastProgressNotifiedPct) >= 5
                if (!shouldNotify) return
                tab.lastProgressNotifiedPct = pct
                tab.lastProgressNotifiedMs = now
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

            override fun onConsoleMessage(consoleMessage: ConsoleMessage?): Boolean {
                if (consoleMessage != null) {
                    recordConsoleMessage(tab, consoleMessage)
                }
                return true
            }

            override fun onShowFileChooser(
                webView: WebView?,
                filePathCallback: ValueCallback<Array<Uri>>?,
                fileChooserParams: FileChooserParams?,
            ): Boolean {
                if (filePathCallback == null) return false
                // 参考 ViaX BrowserPageBinder：保证单次回调交付，并在启动新选择器前释放旧回调。
                cancelPendingFileChooser()
                val activity = hostActivity?.get()
                if (activity == null || activity.isFinishing || activity.isDestroyed) {
                    filePathCallback.onReceiveValue(null)
                    return true
                }
                val delivered = AtomicBoolean(false)
                val safeCallback = ValueCallback<Array<Uri>> { uris ->
                    if (delivered.compareAndSet(false, true)) {
                        filePathCallback.onReceiveValue(uris)
                    }
                }
                val intent = runCatching {
                    val base = fileChooserParams?.createIntent() ?: Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    if (fileChooserParams?.mode == FileChooserParams.MODE_OPEN_MULTIPLE) {
                        base.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    }
                    base.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    base
                }.getOrElse {
                    Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                }
                pendingFileChooser = safeCallback
                return try {
                    activity.startActivityForResult(intent, REQUEST_CODE_FILE_CHOOSER)
                    true
                } catch (_: Throwable) {
                    pendingFileChooser = null
                    safeCallback.onReceiveValue(null)
                    true
                }
            }
        }

        tab.webView.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            handlePassiveDownload(tab, url, userAgent, contentDisposition, mimeType)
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
                // 新文档开始加载时重置本页控制台环形缓冲。
                tab.consoleLogs.clear()
                tab.watchNavigation?.let { watch ->
                    tab.watchNavigation = null
                    watch.operation.removeRunnable(mainHandler, watch.settleRunnable)
                    watch.settleRunnable = null
                    if (!watch.operation.completed) {
                        tab.pendingNavigation = PendingNavigation(
                            operation = watch.operation,
                            fromInteraction = true,
                            anchor = watch.anchor,
                        )
                    }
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
                if (tab.desktopMode) {
                    view?.evaluateJavascript(BrowserInteractionScripts.buildDesktopViewportScript(), null)
                }
                tab.loading = false
                tab.progress = 1.0
                flushCookiesQuietly()
                owners[tab.ownerId]?.let { notifyTabUpdated(it, tab) }

                val pending = tab.pendingNavigation ?: return
                if (pending.finishedOnce) return
                pending.finishedOnce = true
                // 给单页应用短暂水合时间，避免刚触发 onPageFinished 时 DOM 仍为空壳。
                pending.operation.postDelayed(mainHandler, PAGE_SETTLE_DELAY_MS) {
                    if (tab.pendingNavigation !== pending) return@postDelayed
                    tab.pendingNavigation = null
                    val session = owners[tab.ownerId]
                    if (session?.activeOperation === pending.operation) {
                        session.activeOperation = null
                    }
                    pending.operation.complete(
                        okResult(
                            tab = tab.toInfo(session?.activeTabId),
                            navigated = if (pending.fromInteraction) true else null,
                            anchor = pending.anchor,
                        ),
                        mainHandler,
                    )
                }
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

    private fun handlePassiveDownload(
        tab: BrowserTab,
        url: String?,
        userAgent: String?,
        contentDisposition: String?,
        mimeType: String?,
    ) {
        val rawUrl = url?.trim().orEmpty()
        val safeDisplayUrl = BrowserUrlPolicy.sanitizeUrlForDisplay(rawUrl)
        when (val check = BrowserUrlPolicy.validateNavigationUrl(rawUrl)) {
            is BrowserUrlPolicy.ValidationResult.Rejected -> {
                notifyDownloadFinished(
                    tab.ownerId,
                    BrowserDownloadEvent(
                        ok = false,
                        url = safeDisplayUrl,
                        fileName = "",
                        sizeBytes = 0L,
                        errorMessage = check.message,
                    ),
                )
                return
            }
            is BrowserUrlPolicy.ValidationResult.Allowed -> {
                val effectiveUa = userAgent?.takeIf { it.isNotBlank() }
                    ?: tab.webView.settings.userAgentString
                    ?: tab.mobileUserAgent
                val referer = tab.webView.url ?: tab.currentUrl
                ioScope.launch {
                    val result = BrowserDownloadHelper.downloadToTempFile(
                        url = check.normalizedUrl,
                        cacheDir = context.cacheDir,
                        userAgent = effectiveUa,
                        cookieProvider = { target ->
                            runCatching { CookieManager.getInstance().getCookie(target) }.getOrNull()
                        },
                        referer = referer,
                        hintedContentDisposition = contentDisposition,
                        hintedMimeType = mimeType,
                    )
                    val event = when (result) {
                        is BrowserDownloadHelper.DownloadResult.Success -> BrowserDownloadEvent(
                            ok = true,
                            url = safeDisplayUrl,
                            tempFilePath = result.tempFile.absolutePath,
                            fileName = result.fileName,
                            mimeType = result.mimeType,
                            sizeBytes = result.sizeBytes,
                            sha256 = result.sha256,
                        )
                        is BrowserDownloadHelper.DownloadResult.Failure -> BrowserDownloadEvent(
                            ok = false,
                            url = safeDisplayUrl,
                            fileName = "",
                            sizeBytes = 0L,
                            errorMessage = result.message,
                        )
                    }
                    notifyDownloadFinished(tab.ownerId, event)
                }
            }
        }
    }

    private fun notifyDownloadFinished(ownerId: String, event: BrowserDownloadEvent) {
        val api = flutterApi ?: return
        notifyScope.launch {
            runCatching { api.onDownloadFinished(ownerId, event) }
        }
    }

    private fun clearScreenshotCache() {
        val dir = File(context.cacheDir, SCREENSHOT_CACHE_DIR)
        if (!dir.exists()) return
        dir.listFiles()?.forEach { file ->
            if (file.isFile) file.delete()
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

    private fun recordConsoleMessage(tab: BrowserTab, consoleMessage: ConsoleMessage) {
        val rawMessage = consoleMessage.message()?.trim().orEmpty()
        if (rawMessage.isEmpty()) return
        val level = when (consoleMessage.messageLevel()) {
            ConsoleMessage.MessageLevel.ERROR -> "error"
            ConsoleMessage.MessageLevel.WARNING -> "warn"
            ConsoleMessage.MessageLevel.DEBUG -> "debug"
            ConsoleMessage.MessageLevel.TIP -> "info"
            ConsoleMessage.MessageLevel.LOG, null -> "log"
        }
        val clippedMessage = if (rawMessage.length > MAX_CONSOLE_MESSAGE_CHARS) {
            rawMessage.substring(0, MAX_CONSOLE_MESSAGE_CHARS) + "…"
        } else {
            rawMessage
        }
        val safeSource = BrowserUrlPolicy.sanitizeUrlForDisplay(consoleMessage.sourceId())
            .takeIf { it.isNotEmpty() }
        val line = consoleMessage.lineNumber().takeIf { it > 0 }?.toLong()
        if (tab.consoleLogs.size >= MAX_CONSOLE_ENTRIES) {
            tab.consoleLogs.removeFirst()
        }
        tab.consoleLogs.addLast(
            BrowserConsoleEntry(
                level = level,
                message = clippedMessage,
                source = safeSource,
                lineNumber = line,
                timestampMs = System.currentTimeMillis(),
            ),
        )
    }

    private fun destroyTabLocked(tab: BrowserTab) {
        tab.pendingNavigation = null
        tab.watchNavigation = null
        tab.consoleLogs.clear()
        pendingContainers.remove(tab.ownerId to tab.tabId)
        tab.attachedContainer = null
        try {
            (tab.webView.parent as? ViewGroup)?.removeView(tab.webView)
            tab.contextWrapper.baseContext = context.applicationContext
            tab.webView.stopLoading()
            // 参考 ViaX NativeWebViewDisposal：销毁前禁用 JS 并清理历史，避免残余回调触发。
            tab.webView.settings.javaScriptEnabled = false
            tab.webView.clearHistory()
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

    private data class SavedScreenshot(val file: File, val width: Int, val height: Int)

    private fun writeBoundedJpeg(source: Bitmap): SavedScreenshot? {
        val dir = File(context.cacheDir, SCREENSHOT_CACHE_DIR).apply { mkdirs() }
        pruneOldScreenshots(dir)

        var current = source
        var ownsCurrent = false
        try {
            var bytes = encodeJpeg(current)
            if (bytes.size > MAX_SCREENSHOT_BYTES) {
                val scaledW = (current.width * 0.75f).toInt().coerceAtLeast(1)
                val scaledH = (current.height * 0.75f).toInt().coerceAtLeast(1)
                val resized = Bitmap.createScaledBitmap(current, scaledW, scaledH, true)
                if (resized !== current) {
                    current = resized
                    ownsCurrent = true
                }
                bytes = encodeJpeg(current)
            }
            if (bytes.size > MAX_SCREENSHOT_BYTES) {
                return null
            }
            val out = File(dir, "shot_${UUID.randomUUID()}.jpg")
            out.writeBytes(bytes)
            return SavedScreenshot(out, current.width, current.height)
        } catch (_: Throwable) {
            return null
        } finally {
            if (ownsCurrent && !current.isRecycled) {
                current.recycle()
            }
        }
    }

    private fun encodeJpeg(bitmap: Bitmap): ByteArray {
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 85, stream)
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

    private fun okResult(
        tab: BrowserTabInfo? = null,
        tabs: List<BrowserTabInfo> = emptyList(),
        snapshot: app.xiangyue.phase.bridge.browser.BrowserSnapshot? = null,
        screenshotPath: String? = null,
        screenshotWidth: Long? = null,
        screenshotHeight: Long? = null,
        closedCount: Long? = null,
        navigated: Boolean? = null,
        anchor: BrowserActionAnchor? = null,
        selectedValue: String? = null,
        selectedLabel: String? = null,
        scrollY: Long? = null,
        scrollHeight: Long? = null,
        viewportHeight: Long? = null,
        movedPx: Long? = null,
        atTop: Boolean? = null,
        atBottom: Boolean? = null,
        matchedCondition: String? = null,
        waitedMs: Long? = null,
        consoleEntries: List<BrowserConsoleEntry> = emptyList(),
        totalConsoleEntries: Long? = null,
        evalValue: String? = null,
        evalValueType: String? = null,
        evalTruncated: Boolean? = null,
        downloadTempPath: String? = null,
        downloadFileName: String? = null,
        downloadMimeType: String? = null,
        downloadBytes: Long? = null,
        downloadSha256: String? = null,
        uploadedFileName: String? = null,
        uploadedBytes: Long? = null,
    ): BrowserResult = BrowserResult(
        ok = true,
        tab = tab,
        tabs = tabs,
        snapshot = snapshot,
        screenshotPath = screenshotPath,
        screenshotWidth = screenshotWidth,
        screenshotHeight = screenshotHeight,
        closedCount = closedCount,
        navigated = navigated,
        anchor = anchor,
        selectedValue = selectedValue,
        selectedLabel = selectedLabel,
        scrollY = scrollY,
        scrollHeight = scrollHeight,
        viewportHeight = viewportHeight,
        movedPx = movedPx,
        atTop = atTop,
        atBottom = atBottom,
        matchedCondition = matchedCondition,
        waitedMs = waitedMs,
        consoleEntries = consoleEntries,
        totalConsoleEntries = totalConsoleEntries,
        evalValue = evalValue,
        evalValueType = evalValueType,
        evalTruncated = evalTruncated,
        downloadTempPath = downloadTempPath,
        downloadFileName = downloadFileName,
        downloadMimeType = downloadMimeType,
        downloadBytes = downloadBytes,
        downloadSha256 = downloadSha256,
        uploadedFileName = uploadedFileName,
        uploadedBytes = uploadedBytes,
    )

    private fun errorResult(errorCode: String, message: String): BrowserResult = BrowserResult(
        ok = false,
        tabs = emptyList(),
        consoleEntries = emptyList(),
        errorCode = errorCode,
        errorMessage = message,
    )

    companion object {
        private const val REQUEST_CODE_FILE_CHOOSER = 4107
        private const val MAX_TABS_PER_OWNER = 8
        private const val MAX_GLOBAL_TABS = 16
        private const val VIEWPORT_WIDTH_DP = 412
        private const val VIEWPORT_HEIGHT_DP = 820
        private const val PAGE_SETTLE_DELAY_MS = 250L
        private const val SCROLL_SETTLE_DELAY_MS = 50L
        private const val TOUCH_HOLD_DELAY_MS = 35L
        private const val INTERACTION_SETTLE_DELAY_MS = 280L
        private const val TYPE_SETTLE_DELAY_MS = 200L
        private const val DEFAULT_SCRIPT_TIMEOUT_MS = 10_000L
        private const val WAIT_POLL_INTERVAL_MS = 200L
        private const val MAX_CONSOLE_ENTRIES = 100
        private const val MAX_CONSOLE_MESSAGE_CHARS = 500
        private const val MAX_SCREENSHOT_BYTES = 4 * 1024 * 1024
        private const val SCREENSHOT_CACHE_DIR = "browser_screenshots"
        private const val SCREENSHOT_TTL_MS = 30 * 60 * 1000L
    }
}
