package app.xiangyue.phase.accessibility

import android.content.BroadcastReceiver
import android.content.ComponentCallbacks
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.hardware.input.InputManager
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Display
import android.view.WindowManager
import app.xiangyue.phase.shizuku.PrivilegedProcess
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * 悬浮窗宿主窗口类型决策：
 * - [ACCESSIBILITY]：已连接无障碍服务，使用 TYPE_ACCESSIBILITY_OVERLAY，免悬浮窗权限；
 * - [APPLICATION_OVERLAY]：未开无障碍但已获 SYSTEM_ALERT_WINDOW（自动或手动授权），使用 TYPE_APPLICATION_OVERLAY；
 * - [NONE]：当前无可用悬浮窗通道，主屏任务仍可正常执行但跳过悬浮窗渲染。
 */
enum class OverlayWindowMode {
    ACCESSIBILITY,
    APPLICATION_OVERLAY,
    NONE,
}

/**
 * 悬浮窗权限与窗口参数纯决策逻辑（无 Android 运行时强依赖，供单测直接验证）。
 */
object OverlayPermissionPolicy {
    fun resolveWindowMode(
        accessibilityConnected: Boolean,
        canDrawOverlays: Boolean,
    ): OverlayWindowMode = when {
        accessibilityConnected -> OverlayWindowMode.ACCESSIBILITY
        canDrawOverlays -> OverlayWindowMode.APPLICATION_OVERLAY
        else -> OverlayWindowMode.NONE
    }

    fun shouldAttemptPrivilegedGrant(
        accessibilityConnected: Boolean,
        canDrawOverlays: Boolean,
        rootAvailable: Boolean,
        shizukuAvailable: Boolean,
    ): Boolean = !accessibilityConnected && !canDrawOverlays && (rootAvailable || shizukuAvailable)

    fun appOpsGrantCommands(packageName: String, userId: Int? = null): List<List<String>> {
        val userArgs = if (userId != null && userId >= 0) listOf("--user", userId.toString()) else emptyList()
        val tail = userArgs + listOf(packageName, "SYSTEM_ALERT_WINDOW", "allow")
        return listOf(
            listOf("appops", "set") + tail,
            listOf("cmd", "appops", "set") + tail,
        )
    }

    fun applicationOverlayWindowType(sdkInt: Int = Build.VERSION.SDK_INT): Int =
        if (sdkInt >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

    /**
     * Android 12+ 对不可触摸的 TYPE_APPLICATION_OVERLAY 全屏覆层有非信任触控遮挡阈值；
     * 将窗口 alpha 收敛至系统允许上限以内，避免全屏取景框或落点提示层拦截底层应用点击。
     */
    fun untrustedTouchOverlayAlpha(
        windowType: Int,
        sdkInt: Int = Build.VERSION.SDK_INT,
        maxObscuringOpacity: Float? = null,
    ): Float? {
        if (windowType == WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY) return null
        if (sdkInt < Build.VERSION_CODES.S) return null
        return (maxObscuringOpacity ?: 0.8f).coerceIn(0.1f, 0.8f)
    }

    /** 构造通过特权通道将相月拉回前台的 `am start` 命令列表（规避国产 ROM 后台弹窗限制）。 */
    fun bringToFrontCommands(
        packageName: String,
        activityName: String,
        sdkInt: Int = Build.VERSION.SDK_INT,
    ): List<List<String>> {
        val component = "$packageName/$activityName"
        val base = listOf(
            "/system/bin/am",
            "start",
            "-a",
            Intent.ACTION_MAIN,
            "-c",
            Intent.CATEGORY_LAUNCHER,
            "-n",
            component,
            "-f",
            "0x34020000",
        )
        return if (sdkInt >= Build.VERSION_CODES.O) {
            listOf(base + listOf("--display", "0"), base)
        } else {
            listOf(base)
        }
    }
}

/**
 * 负责检测 SYSTEM_ALERT_WINDOW 并在已启用 Root / Shizuku 时自动静默授予 AppOps 权限。
 *
 * 输入：应用上下文与 Root/Shizuku 可用状态。
 * 输出：当前是否可绘制应用层悬浮窗。
 * 副作用：通过特权通道执行 `appops set ... SYSTEM_ALERT_WINDOW allow`；自带并发互斥与失败冷却避免重复拉起子进程。
 */
class OverlayPermissionManager(private val context: Context) {
    private val grantMutex = Mutex()
    private var lastFailedSignature: Pair<Boolean, Boolean>? = null
    private var lastFailedAtMs: Long = 0L

    fun canDrawOverlays(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            runCatching { Settings.canDrawOverlays(context) }.getOrDefault(false)

    suspend fun ensureGrantedViaPrivileged(
        rootAvailable: Boolean,
        shizukuAvailable: Boolean,
        force: Boolean = false,
    ): Boolean = grantMutex.withLock {
        if (canDrawOverlays()) return@withLock true
        if (!rootAvailable && !shizukuAvailable) return@withLock false

        val signature = rootAvailable to shizukuAvailable
        val now = SystemClock.uptimeMillis()
        if (!force &&
            lastFailedSignature == signature &&
            now - lastFailedAtMs < FAILURE_COOLDOWN_MS
        ) {
            return@withLock false
        }

        val userId = Process.myUid() / PER_USER_RANGE
        val commands = OverlayPermissionPolicy.appOpsGrantCommands(context.packageName, userId)
        val backends = buildList {
            if (rootAvailable) add(true)
            if (shizukuAvailable) add(false)
        }

        for (rootBacked in backends) {
            for (command in commands) {
                val output = PrivilegedProcess.runDirectFromHost(
                    rootBacked = rootBacked,
                    command = command,
                    timeoutMs = GRANT_TIMEOUT_MS,
                    maxStdoutBytes = 4096,
                )
                if (output.exitCode == 0) {
                    if (canDrawOverlays()) return@withLock true
                    // AppOps 状态同步存在短暂延迟，轻量复检一次确认生效。
                    delay(60L)
                    if (canDrawOverlays()) return@withLock true
                }
            }
        }

        Log.w(
            TAG,
            "privileged SYSTEM_ALERT_WINDOW grant did not take effect root=$rootAvailable shizuku=$shizukuAvailable",
        )
        lastFailedSignature = signature
        lastFailedAtMs = SystemClock.uptimeMillis()
        canDrawOverlays()
    }

    companion object {
        private const val TAG = "OverlayPermissionMgr"
        private const val PER_USER_RANGE = 100000
        private const val GRANT_TIMEOUT_MS = 2000L
        private const val FAILURE_COOLDOWN_MS = 15_000L
    }
}

/**
 * 统一托管无障碍悬浮窗与独立应用悬浮窗，屏蔽双通道切换、旋转/深浅色重建与锁屏隐藏差异。
 *
 * 输入：应用上下文、权限管理器与配置变更/锁屏回调。
 * 输出：当前可用的 [TaskOverlay] 及对应 [OverlayWindowMode]。
 * 副作用：按需创建 WindowContext 视觉上下文、注册配置变化监听与锁屏广播，并确保两种覆层不同时挂载。
 */
class OverlayHost(
    private val context: Context,
    private val permissions: OverlayPermissionManager,
    private val onConfigurationReset: () -> Unit,
    private val onScreenOff: () -> Unit,
) {
    private var appWindowContext: Context? = null
    private var appOverlay: TaskOverlay? = null
    private var screenOffRegistered = false

    private val configCallbacks = object : ComponentCallbacks {
        override fun onConfigurationChanged(newConfig: Configuration) {
            appOverlay?.hide()
            onConfigurationReset()
        }

        @Deprecated("Deprecated in Java")
        override fun onLowMemory() {}
    }

    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (PhaseAccessibilityService.instance == null) {
                onScreenOff()
            }
        }
    }

    fun resolveActive(): Pair<TaskOverlay, OverlayWindowMode>? {
        val accessibility = PhaseAccessibilityService.instance
        val mode = OverlayPermissionPolicy.resolveWindowMode(
            accessibilityConnected = accessibility != null,
            canDrawOverlays = permissions.canDrawOverlays(),
        )
        return when (mode) {
            OverlayWindowMode.ACCESSIBILITY -> {
                appOverlay?.hide()
                accessibility?.overlay?.let { it to OverlayWindowMode.ACCESSIBILITY }
            }
            OverlayWindowMode.APPLICATION_OVERLAY -> {
                ensureAppOverlay() to OverlayWindowMode.APPLICATION_OVERLAY
            }
            OverlayWindowMode.NONE -> {
                appOverlay?.hide()
                null
            }
        }
    }

    fun activeOrAttached(): TaskOverlay? = PhaseAccessibilityService.instance?.overlay ?: appOverlay

    fun hideAll() {
        PhaseAccessibilityService.instance?.overlay?.hide()
        appOverlay?.hide()
    }

    fun dismissAll() {
        PhaseAccessibilityService.instance?.overlay?.dismiss()
        appOverlay?.dismiss()
    }

    private fun ensureAppOverlay(): TaskOverlay {
        appOverlay?.let { return it }
        val windowType = OverlayPermissionPolicy.applicationOverlayWindowType()
        val visualContext = createApplicationOverlayContext(context, windowType)
        appWindowContext = visualContext
        runCatching { visualContext.registerComponentCallbacks(configCallbacks) }
        registerScreenOffOnce()
        return TaskOverlay(visualContext, windowType).also { appOverlay = it }
    }

    private fun registerScreenOffOnce() {
        if (screenOffRegistered) return
        val appContext = context.applicationContext ?: context
        val registered = runCatching {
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
        if (registered) screenOffRegistered = true
    }

    private fun createApplicationOverlayContext(base: Context, windowType: Int): Context {
        val dm = base.getSystemService(DisplayManager::class.java)
        val display = dm?.getDisplay(Display.DEFAULT_DISPLAY)
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && display != null ->
                base.createWindowContext(display, windowType, null)
            Build.VERSION.SDK_INT == Build.VERSION_CODES.R && display != null ->
                base.createDisplayContext(display).createWindowContext(windowType, null)
            display != null ->
                base.createDisplayContext(display)
            else -> base
        }
    }

    companion object {
        internal fun resolveNonTouchableAlpha(context: Context, windowType: Int): Float? {
            if (windowType == WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY) return null
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
            val maxOpacity = runCatching {
                context.getSystemService(InputManager::class.java)?.maximumObscuringOpacityForTouch
            }.getOrNull()
            return OverlayPermissionPolicy.untrustedTouchOverlayAlpha(
                windowType = windowType,
                sdkInt = Build.VERSION.SDK_INT,
                maxObscuringOpacity = maxOpacity,
            )
        }
    }
}
