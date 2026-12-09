package app.xiangyue.phase.display

import android.content.BroadcastReceiver
import android.content.ComponentCallbacks
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.SystemClock
import android.view.Display
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.WindowManager
import app.xiangyue.phase.accessibility.OverlayPermissionManager
import app.xiangyue.phase.accessibility.OverlayPermissionPolicy
import app.xiangyue.phase.accessibility.OverlayWindowMode
import app.xiangyue.phase.accessibility.PhaseAccessibilityService
import app.xiangyue.phase.applications.ApplicationCatalog
import app.xiangyue.phase.bridge.display.VirtualDisplayActionCue
import app.xiangyue.phase.bridge.display.VirtualDisplayFlutterApi
import app.xiangyue.phase.bridge.display.VirtualDisplayHostApi
import app.xiangyue.phase.bridge.display.VirtualDisplayPreviewMode
import app.xiangyue.phase.bridge.display.VirtualDisplayPreviewState
import app.xiangyue.phase.bridge.display.VirtualDisplayReply
import app.xiangyue.phase.shizuku.ActiveVirtualDisplayInfo
import app.xiangyue.phase.shizuku.ShizukuDeviceHost
import app.xiangyue.phase.shizuku.ShizukuDeviceService
import app.xiangyue.phase.shizuku.VirtualDisplayActionEvent
import io.flutter.view.TextureRegistry
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * 虚拟屏实时预览总控：统一管理侧栏工作台零拷贝 `SurfaceProducer` 纹理、原生悬浮虚拟屏窗口与异步触控直通。
 *
 * 职责边界：
 * - 输入：Flutter [VirtualDisplayHostApi] 指令、`ShizukuDeviceHost`（Root/Shizuku）虚拟屏生命周期与动作事件、
 *   以及 `MainActivity` 前后台切换与系统锁屏广播；
 * - 输出：经 [VirtualDisplayFlutterApi] 向 Dart 推送状态快照、操作坐标 Cue 与「回到工作台」指令；
 * - 副作用：按唯一所有权状态机切换 `VirtualDisplay.surface`，管理原生系统悬浮窗与异步输入派发线程。
 */
class VirtualDisplayPreviewController(
    private val context: Context,
    private val textures: TextureRegistry,
    private val shizuku: ShizukuDeviceHost,
    private val rootDisplay: ShizukuDeviceHost,
    private val applications: ApplicationCatalog,
    private val overlayPermissions: OverlayPermissionManager,
    private val flutter: VirtualDisplayFlutterApi,
    private val openPhaseApp: () -> Unit,
) : VirtualDisplayHostApi {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val surfaceMutex = Mutex()
    private val inputExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "phase-vdisp-input").apply { isDaemon = true }
    }
    private val activeTouchDownUptimeMs = AtomicLong(0L)
    private val actionStepCounter = AtomicInteger(0)
    private val appLabelCache = mutableMapOf<String, String>()

    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var surfaceProducerReady: Boolean = false

    private var floatingOverlay: FloatingVirtualDisplayOverlay? = null
    private var floatingWindowContext: Context? = null
    private var floatingWindowMode: OverlayWindowMode = OverlayWindowMode.NONE
    private var screenOffRegistered = false

    private var appResumed: Boolean = false
    private var workbenchVisible: Boolean = false
    private var darkTheme: Boolean = false
    private var activeInfo: ActiveVirtualDisplayInfo? = null
    private var lastPublishedState: VirtualDisplayPreviewState? = null

    private var attachedHost: ShizukuDeviceHost? = null
    private var attachedOwnerId: String? = null
    private var attachedSurface: Surface? = null

    private val configCallbacks = object : ComponentCallbacks {
        override fun onConfigurationChanged(newConfig: Configuration) {
            floatingOverlay?.onConfigurationChanged()
        }

        @Deprecated("Deprecated in Java")
        override fun onLowMemory() {}
    }

    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            scope.launch {
                // 锁屏立即隐藏悬浮窗并切断 Surface 推流，保证安全与零能耗。
                dismissFloatingInternal()
                reconcileSurface()
                publishState()
            }
        }
    }

    init {
        val onHostDisplayChanged: (ActiveVirtualDisplayInfo?) -> Unit = {
            scope.launch { handleActiveDisplayChanged() }
        }
        val onHostStatusChanged: () -> Unit = {
            scope.launch {
                handleActiveDisplayChanged()
                publishState(force = true)
            }
        }
        val onHostAction: (VirtualDisplayActionEvent) -> Unit = { event ->
            scope.launch { forwardActionCue(event) }
        }

        rootDisplay.addVirtualDisplayListener(onHostDisplayChanged)
        shizuku.addVirtualDisplayListener(onHostDisplayChanged)
        rootDisplay.addStatusListener(onHostStatusChanged)
        shizuku.addStatusListener(onHostStatusChanged)
        rootDisplay.addVirtualDisplayActionListener(onHostAction)
        shizuku.addVirtualDisplayActionListener(onHostAction)
    }

    fun setActivityResumed(resumed: Boolean) {
        if (appResumed == resumed) return
        appResumed = resumed
        scope.launch {
            reconcileSurface()
            publishState()
        }
    }

    private fun preferredHost(): ShizukuDeviceHost? = when {
        rootDisplay.available() -> rootDisplay
        shizuku.available() -> shizuku
        else -> null
    }

    private fun hostFor(info: ActiveVirtualDisplayInfo?): ShizukuDeviceHost? = when (info?.backend) {
        "root" -> rootDisplay
        "shizuku" -> shizuku
        else -> null
    }

    private fun resolveActiveInfo(): ActiveVirtualDisplayInfo? {
        val rootInfo = rootDisplay.currentActiveVirtualDisplay()
        val shizukuInfo = shizuku.currentActiveVirtualDisplay()
        // 若存在 Agent 正在操控的虚拟屏，优先作为预览焦点。
        return listOfNotNull(rootInfo, shizukuInfo)
            .sortedByDescending { it.agentControlled }
            .firstOrNull()
    }

    private suspend fun handleActiveDisplayChanged() {
        val next = resolveActiveInfo()
        val prev = activeInfo
        activeInfo = next
        if (next == null) {
            actionStepCounter.set(0)
            if (floatingOverlay?.isVisible == true) {
                dismissFloatingInternal()
            }
            reconcileSurface()
            releaseSurfaceProducer()
            publishState(force = true)
            return
        }
        if (prev?.ownerId != next.ownerId) {
            actionStepCounter.set(0)
        }
        val label = resolveAppLabel(next.packageName)
        floatingOverlay?.takeIf { it.isVisible }?.updateMetadata(
            title = label ?: "虚拟屏",
            displayWidth = next.width,
            displayHeight = next.height,
            agentControlled = next.agentControlled,
        )
        if (workbenchVisible && appResumed && floatingOverlay?.isVisible != true) {
            ensureSurfaceProducer(next.width, next.height)
        }
        reconcileSurface()
        publishState(force = true)
    }

    private suspend fun resolveAppLabel(packageName: String?): String? {
        if (packageName.isNullOrBlank()) return null
        appLabelCache[packageName]?.let { return it }
        val resolved = withContext(Dispatchers.IO) {
            runCatching { applications.get(packageName)?.label }.getOrNull()
        }?.takeIf { it.isNotBlank() }
        if (resolved != null) appLabelCache[packageName] = resolved
        return resolved
    }

    private fun ensureSurfaceProducer(width: Int, height: Int): TextureRegistry.SurfaceProducer {
        val existing = surfaceProducer
        if (existing != null) {
            if (existing.width != width || existing.height != height) {
                existing.setSize(width, height)
            }
            return existing
        }
        val created = textures.createSurfaceProducer(TextureRegistry.SurfaceLifecycle.resetInBackground)
        created.setSize(width, height)
        surfaceProducerReady = true
        created.setCallback(
            object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    scope.launch {
                        surfaceProducerReady = true
                        reconcileSurface()
                        publishState()
                    }
                }

                override fun onSurfaceCleanup() {
                    scope.launch {
                        surfaceProducerReady = false
                        // 必须先通知特权端切回保活 Surface，避免 SurfaceFlinger 向已清理的 BufferQueue 写帧。
                        reconcileSurface()
                    }
                }
            },
        )
        surfaceProducer = created
        return created
    }

    private fun releaseSurfaceProducer() {
        val producer = surfaceProducer ?: return
        surfaceProducer = null
        surfaceProducerReady = false
        runCatching { producer.setCallback(null) }
        runCatching { producer.release() }
    }

    private suspend fun reconcileSurface() = surfaceMutex.withLock {
        val info = activeInfo
        val target = VirtualDisplayPreviewPolicy.resolveSurfaceTarget(
            hasActiveDisplay = info != null,
            appForeground = appResumed,
            workbenchVisible = workbenchVisible,
            floatingVisible = floatingOverlay?.isVisible == true,
            floatingExpanded = floatingOverlay?.isExpanded == true,
        )
        val desiredHost = if (target == PreviewSurfaceTarget.NONE) null else hostFor(info)
        val desiredOwnerId = if (target == PreviewSurfaceTarget.NONE) null else info?.ownerId
        val desiredSurface: Surface? = when (target) {
            PreviewSurfaceTarget.NONE -> null
            PreviewSurfaceTarget.WORKBENCH -> {
                if (info != null) {
                    val producer = ensureSurfaceProducer(info.width, info.height)
                    if (surfaceProducerReady) producer.surface.takeIf { it.isValid } else null
                } else {
                    null
                }
            }
            PreviewSurfaceTarget.FLOATING -> floatingOverlay?.currentSurface
        }

        if (attachedHost === desiredHost &&
            attachedOwnerId == desiredOwnerId &&
            attachedSurface === desiredSurface
        ) {
            return@withLock
        }

        // 先安全解绑旧归属（不同 owner 或切向 NONE），确保旧虚拟屏立刻停帧进入零能耗状态。
        val prevHost = attachedHost
        val prevOwner = attachedOwnerId
        if (prevHost != null && prevOwner != null &&
            (prevHost !== desiredHost || prevOwner != desiredOwnerId || desiredSurface == null)
        ) {
            prevHost.attachPreviewSurface(prevOwner, null)
            attachedHost = null
            attachedOwnerId = null
            attachedSurface = null
        }

        if (desiredHost != null && desiredOwnerId != null && desiredSurface != null && desiredSurface.isValid) {
            val attached = desiredHost.attachPreviewSurface(desiredOwnerId, desiredSurface)
            if (attached) {
                attachedHost = desiredHost
                attachedOwnerId = desiredOwnerId
                attachedSurface = desiredSurface
            } else {
                attachedHost = null
                attachedOwnerId = null
                attachedSurface = null
            }
        }
    }

    private fun currentMode(): VirtualDisplayPreviewMode {
        val overlay = floatingOverlay
        if (overlay != null && overlay.isVisible) {
            return if (overlay.isExpanded) {
                VirtualDisplayPreviewMode.FLOATING
            } else {
                VirtualDisplayPreviewMode.FLOATING_MINIMIZED
            }
        }
        if (workbenchVisible && activeInfo != null) {
            return VirtualDisplayPreviewMode.WORKBENCH
        }
        return VirtualDisplayPreviewMode.HIDDEN
    }

    private fun buildState(errorMessage: String? = null): VirtualDisplayPreviewState {
        val info = activeInfo
        val available = rootDisplay.available() || shizuku.available()
        val floatingSupported = PhaseAccessibilityService.instance != null ||
            overlayPermissions.canDrawOverlays() ||
            available
        val mode = currentMode()
        val textureId = if (info != null && mode == VirtualDisplayPreviewMode.WORKBENCH) {
            surfaceProducer?.id()
        } else {
            null
        }
        return VirtualDisplayPreviewState(
            active = info != null,
            available = available,
            agentControlled = info?.agentControlled == true,
            floatingSupported = floatingSupported,
            ownerId = info?.ownerId,
            backend = info?.backend ?: preferredHost()?.let { if (it === rootDisplay) "root" else "shizuku" },
            displayId = info?.displayId?.toLong(),
            packageName = info?.packageName,
            appName = info?.packageName?.let { appLabelCache[it] },
            width = (info?.width ?: ShizukuDeviceService.WIDTH).toLong(),
            height = (info?.height ?: ShizukuDeviceService.HEIGHT).toLong(),
            textureId = textureId,
            mode = mode,
            errorMessage = errorMessage,
        )
    }

    private fun publishState(force: Boolean = false, errorMessage: String? = null) {
        val next = buildState(errorMessage)
        if (!force && next == lastPublishedState) return
        lastPublishedState = next
        scope.launch {
            runCatching { flutter.onStateChanged(next) }
        }
    }

    private fun forwardActionCue(event: VirtualDisplayActionEvent) {
        val info = activeInfo ?: return
        if (info.ownerId != event.ownerId) return
        val w = info.width.coerceAtLeast(1).toDouble()
        val h = info.height.coerceAtLeast(1).toDouble()
        val step = actionStepCounter.incrementAndGet().toLong()
        val cue = VirtualDisplayActionCue(
            ownerId = event.ownerId,
            action = event.action,
            normX = event.x?.let { (it.toDouble() / w).coerceIn(0.0, 1.0) },
            normY = event.y?.let { (it.toDouble() / h).coerceIn(0.0, 1.0) },
            normEndX = event.endX?.let { (it.toDouble() / w).coerceIn(0.0, 1.0) },
            normEndY = event.endY?.let { (it.toDouble() / h).coerceIn(0.0, 1.0) },
            textPreview = event.textPreview,
            stepNumber = step,
        )
        scope.launch {
            runCatching { flutter.onActionCue(cue) }
        }
    }

    override fun getState(): VirtualDisplayPreviewState = buildState()

    override suspend fun setWorkbenchVisible(visible: Boolean, darkTheme: Boolean): VirtualDisplayReply {
        this.darkTheme = darkTheme
        floatingOverlay?.updateTheme(darkTheme)
        workbenchVisible = visible
        val info = activeInfo
        if (visible && info != null && floatingOverlay?.isVisible != true) {
            ensureSurfaceProducer(info.width, info.height)
        }
        reconcileSurface()
        val state = buildState()
        publishState(force = true)
        return VirtualDisplayReply(ok = true, state = state)
    }

    override suspend fun enterFloating(darkTheme: Boolean): VirtualDisplayReply {
        this.darkTheme = darkTheme
        val info = activeInfo
            ?: return VirtualDisplayReply(
                ok = false,
                errorCode = "displayMissing",
                message = "当前没有活跃虚拟屏，请先在工作台启动应用",
                state = buildState(),
            )
        val windowMode = ensureFloatingWindowPermission()
        if (windowMode == OverlayWindowMode.NONE) {
            return VirtualDisplayReply(
                ok = false,
                errorCode = "overlayPermissionRequired",
                message = "需要悬浮窗权限才能转为悬浮虚拟屏窗口",
                state = buildState(),
            )
        }
        val overlay = ensureFloatingOverlay(windowMode)
        val label = resolveAppLabel(info.packageName) ?: "虚拟屏"
        val shown = overlay.show(
            title = label,
            displayWidth = info.width,
            displayHeight = info.height,
            agentControlled = info.agentControlled,
            darkTheme = darkTheme,
        )
        if (!shown) {
            return VirtualDisplayReply(
                ok = false,
                errorCode = "floatingAttachFailed",
                message = "无法创建悬浮虚拟屏窗口，请检查系统悬浮窗权限",
                state = buildState(),
            )
        }
        // 工作台切向悬浮窗后立即暂停工作台端纹理消费，等待 TextureView Surface 就绪即无缝切换。
        workbenchVisible = false
        reconcileSurface()
        val state = buildState()
        publishState(force = true)
        return VirtualDisplayReply(ok = true, state = state)
    }

    override suspend fun exitFloating(returnToWorkbench: Boolean): VirtualDisplayReply {
        dismissFloatingInternal()
        if (returnToWorkbench) {
            workbenchVisible = true
            activeInfo?.let { ensureSurfaceProducer(it.width, it.height) }
        }
        reconcileSurface()
        val state = buildState()
        publishState(force = true)
        return VirtualDisplayReply(ok = true, state = state)
    }

    override suspend fun launchApp(ownerId: String, packageName: String): VirtualDisplayReply {
        val host = preferredHost()
            ?: return VirtualDisplayReply(
                ok = false,
                errorCode = "permissionRequired",
                message = "请先在「执行与权限」中启用 Root 或 Shizuku",
                state = buildState(),
            )
        val safeOwner = sanitizeInteractiveOwnerId(ownerId)
        val result = host.ensureInteractiveDisplay(
            ownerId = safeOwner,
            packageName = packageName,
            applicationExists = { target ->
                withContext(Dispatchers.IO) {
                    val app = applications.get(target)
                    if (app != null && app.label.isNotBlank()) {
                        appLabelCache[target] = app.label
                    }
                    app != null
                }
            },
        )
        if (result.isFailure) {
            val msg = result.exceptionOrNull()?.message ?: "虚拟屏启动应用失败"
            return VirtualDisplayReply(
                ok = false,
                errorCode = "launchFailed",
                message = msg,
                state = buildState(errorMessage = msg),
            )
        }
        activeInfo = resolveActiveInfo() ?: result.getOrNull()
        val active = activeInfo
        if (active != null && workbenchVisible && floatingOverlay?.isVisible != true) {
            ensureSurfaceProducer(active.width, active.height)
        }
        reconcileSurface()
        val state = buildState()
        publishState(force = true)
        return VirtualDisplayReply(ok = true, state = state)
    }

    override suspend fun closeInteractive(ownerId: String?): VirtualDisplayReply {
        val info = activeInfo
        if (info == null) {
            return VirtualDisplayReply(ok = true, state = buildState())
        }
        if (info.agentControlled) {
            return VirtualDisplayReply(
                ok = false,
                errorCode = "agentControlled",
                message = "相月正在操作此虚拟屏，请在对话中停止任务后再关闭",
                state = buildState(),
            )
        }
        val targetOwner = ownerId?.takeIf { it.isNotBlank() }?.let(::sanitizeInteractiveOwnerId) ?: info.ownerId
        val host = hostFor(info)
        host?.endOwner(targetOwner)
        if (targetOwner != info.ownerId) {
            host?.endOwner(info.ownerId)
        }
        activeInfo = resolveActiveInfo()
        if (activeInfo == null) {
            dismissFloatingInternal()
            reconcileSurface()
            releaseSurfaceProducer()
        } else {
            reconcileSurface()
        }
        val state = buildState()
        publishState(force = true)
        return VirtualDisplayReply(ok = true, state = state)
    }

    override fun injectTouch(action: Long, x: Double, y: Double) {
        dispatchTouchInternal(action.toInt(), x.toFloat(), y.toFloat())
    }

    override fun injectKey(key: String) {
        dispatchKeyInternal(key)
    }

    override fun setTheme(darkTheme: Boolean) {
        this.darkTheme = darkTheme
        floatingOverlay?.updateTheme(darkTheme)
    }

    private fun dispatchTouchInternal(action: Int, x: Float, y: Float) {
        val info = activeInfo ?: return
        if (info.agentControlled) return
        val host = hostFor(info) ?: return
        val clampedX = x.coerceIn(0f, (info.width - 1).coerceAtLeast(0).toFloat())
        val clampedY = y.coerceIn(0f, (info.height - 1).coerceAtLeast(0).toFloat())
        val now = SystemClock.uptimeMillis()
        val downTime = if (action == MotionEvent.ACTION_DOWN) {
            activeTouchDownUptimeMs.set(now)
            now
        } else {
            activeTouchDownUptimeMs.get().takeIf { it > 0L } ?: now
        }
        inputExecutor.execute {
            val event = MotionEvent.obtain(downTime, now, action, clampedX, clampedY, 0)
            host.injectTouch(info.ownerId, event)
        }
    }

    private fun dispatchKeyInternal(key: String) {
        val info = activeInfo ?: return
        if (info.agentControlled) return
        val host = hostFor(info) ?: return
        val keyCode = INTERACTIVE_KEY_MAP[key] ?: return
        inputExecutor.execute {
            host.injectKey(info.ownerId, keyCode)
        }
    }

    private suspend fun ensureFloatingWindowPermission(): OverlayWindowMode {
        val accessibilityConnected = PhaseAccessibilityService.instance != null
        val initial = OverlayPermissionPolicy.resolveWindowMode(
            accessibilityConnected = accessibilityConnected,
            canDrawOverlays = overlayPermissions.canDrawOverlays(),
        )
        if (initial != OverlayWindowMode.NONE) return initial
        val rootAvail = rootDisplay.available()
        val shizukuAvail = shizuku.available()
        if (OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = accessibilityConnected,
                canDrawOverlays = false,
                rootAvailable = rootAvail,
                shizukuAvailable = shizukuAvail,
            )
        ) {
            withTimeoutOrNull(2500L) {
                overlayPermissions.ensureGrantedViaPrivileged(
                    rootAvailable = rootAvail,
                    shizukuAvailable = shizukuAvail,
                    force = true,
                )
            }
        }
        return OverlayPermissionPolicy.resolveWindowMode(
            accessibilityConnected = PhaseAccessibilityService.instance != null,
            canDrawOverlays = overlayPermissions.canDrawOverlays(),
        )
    }

    private fun ensureFloatingOverlay(mode: OverlayWindowMode): FloatingVirtualDisplayOverlay {
        val existing = floatingOverlay
        if (existing != null && floatingWindowMode == mode) return existing
        dismissFloatingInternal()

        val windowType = if (mode == OverlayWindowMode.ACCESSIBILITY) {
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        } else {
            OverlayPermissionPolicy.applicationOverlayWindowType()
        }
        val overlayContext: Context = if (mode == OverlayWindowMode.ACCESSIBILITY) {
            PhaseAccessibilityService.instance ?: createOverlayWindowContext(windowType)
        } else {
            createOverlayWindowContext(windowType)
        }
        floatingWindowContext = overlayContext
        floatingWindowMode = mode
        runCatching { overlayContext.registerComponentCallbacks(configCallbacks) }
        registerScreenOffOnce()

        return FloatingVirtualDisplayOverlay(
            context = overlayContext,
            windowType = windowType,
            onSurfaceAvailable = {
                scope.launch {
                    reconcileSurface()
                    publishState()
                }
            },
            onSurfaceUnavailable = {
                scope.launch {
                    reconcileSurface()
                    publishState()
                }
            },
            onFormChanged = {
                scope.launch {
                    reconcileSurface()
                    publishState(force = true)
                }
            },
            onReturnToWorkbench = {
                scope.launch {
                    // 先拉起相月再销毁悬浮窗，保留 Android 14+ BAL_ALLOW_VISIBLE_WINDOW 豁免。
                    if (!appResumed) openPhaseApp()
                    dismissFloatingInternal()
                    workbenchVisible = true
                    activeInfo?.let { ensureSurfaceProducer(it.width, it.height) }
                    reconcileSurface()
                    publishState(force = true)
                    runCatching { flutter.onReturnToWorkbenchRequested() }
                }
            },
            onCloseRequested = {
                scope.launch {
                    dismissFloatingInternal()
                    reconcileSurface()
                    publishState(force = true)
                }
            },
            onTouch = { action, x, y ->
                dispatchTouchInternal(action, x, y)
            },
            onKey = { key ->
                dispatchKeyInternal(key)
            },
        ).also { floatingOverlay = it }
    }

    private fun dismissFloatingInternal() {
        floatingOverlay?.dismiss()
        floatingOverlay = null
        floatingWindowContext?.let { ctx ->
            runCatching { ctx.unregisterComponentCallbacks(configCallbacks) }
        }
        floatingWindowContext = null
        floatingWindowMode = OverlayWindowMode.NONE
    }

    private fun createOverlayWindowContext(windowType: Int): Context {
        val dm = context.getSystemService(DisplayManager::class.java)
        val display = dm?.getDisplay(Display.DEFAULT_DISPLAY)
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && display != null ->
                context.createWindowContext(display, windowType, null)
            Build.VERSION.SDK_INT == Build.VERSION_CODES.R && display != null ->
                context.createDisplayContext(display).createWindowContext(windowType, null)
            display != null ->
                context.createDisplayContext(display)
            else -> context
        }
    }

    private fun registerScreenOffOnce() {
        if (screenOffRegistered) return
        val appContext = context.applicationContext ?: context
        val ok = runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                appContext.registerReceiver(
                    screenOffReceiver,
                    IntentFilter(Intent.ACTION_SCREEN_OFF),
                    Context.RECEIVER_NOT_EXPORTED,
                )
            } else {
                appContext.registerReceiver(
                    screenOffReceiver,
                    IntentFilter(Intent.ACTION_SCREEN_OFF),
                )
            }
        }.isSuccess
        if (ok) screenOffRegistered = true
    }

    companion object {
        private val INTERACTIVE_KEY_MAP = mapOf(
            "back" to KeyEvent.KEYCODE_BACK,
            "home" to KeyEvent.KEYCODE_HOME,
            "recents" to KeyEvent.KEYCODE_APP_SWITCH,
            "enter" to KeyEvent.KEYCODE_ENTER,
            "delete" to KeyEvent.KEYCODE_DEL,
            "tab" to KeyEvent.KEYCODE_TAB,
            "escape" to KeyEvent.KEYCODE_ESCAPE,
        )

        internal fun sanitizeInteractiveOwnerId(raw: String): String {
            val cleaned = raw.replace(Regex("[^a-zA-Z0-9_-]"), "_")
                .trim('_')
                .ifEmpty { "default" }
                .take(72)
            return "vdisp_$cleaned"
        }
    }
}
