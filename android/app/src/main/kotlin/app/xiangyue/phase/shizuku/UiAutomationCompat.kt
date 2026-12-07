package app.xiangyue.phase.shizuku

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.UiAutomation
import android.content.Context
import android.hardware.display.DisplayManager
import android.os.Binder
import android.os.Build
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Proxy

internal class UiAutomationOccupiedException(cause: Throwable? = null) :
    IllegalStateException("UiAutomation is already registered by another service", cause)

/**
 * Short-lived `UiAutomation` connection compatible across Android 8–17.
 *
 * Uses a custom `IUiAutomationConnection` proxy instead of the system `UiAutomationConnection`
 * so disconnecting never resets the device screen rotation, and sets
 * `FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES` so existing accessibility services keep running.
 */
internal class UiAutomationCompat(
    private val context: Context,
    private val targetPackage: String? = null,
    private val includeViewIds: Boolean = true,
) {
    private val clientType = Class.forName("android.accessibilityservice.IAccessibilityServiceClient")
    private val managerType = Class.forName("android.view.accessibility.IAccessibilityManager")
    private val manager = Class.forName("android.view.accessibility.IAccessibilityManager\$Stub")
        .getMethod("asInterface", IBinder::class.java)
        .invoke(
            null,
            Class.forName("android.os.ServiceManager")
                .getMethod("getService", String::class.java)
                .invoke(null, Context.ACCESSIBILITY_SERVICE),
        )
    private val token = Binder()
    private var client: Any? = null
    private var automation: UiAutomation? = null
    private var thread: HandlerThread? = null
    @Volatile
    private var registrationError: Throwable? = null

    fun open(display: Display? = null): UiAutomation {
        registrationError = null
        val connectionType = Class.forName("android.app.IUiAutomationConnection")
        val connection = Proxy.newProxyInstance(connectionType.classLoader, arrayOf(connectionType)) { proxy, method, args ->
            when (method.name) {
                "asBinder" -> token
                "connect" -> {
                    // Let UiAutomation's bounded wait finish even if registration is rejected.
                    // Throwing here leaves its callback thread stuck in CONNECTING on Android 14+.
                    try {
                        register(requireNotNull(args?.get(0)))
                    } catch (error: Throwable) {
                        registrationError = unwrapReflective(error)
                    }
                    null
                }
                "disconnect", "shutdown" -> {
                    unregister()
                    null
                }
                "toString" -> "UiAutomationCompatConnection"
                "hashCode" -> System.identityHashCode(proxy)
                "equals" -> proxy === args?.get(0)
                else -> throw UnsupportedOperationException("Unsupported IUiAutomationConnection method: ${method.name}")
            }
        }
        val resolvedDisplay = display
            ?: runCatching {
                context.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY)
            }.getOrNull()
        val displayContext = if (resolvedDisplay != null) {
            context.createDisplayContext(resolvedDisplay)
        } else {
            context
        }
        val value = createUiAutomation(displayContext, connectionType, connection)
        automation = value
        try {
            connect(value)
        } catch (error: Throwable) {
            close()
            val regErr = registrationError
            if (isAlreadyRegistered(regErr)) {
                Log.w(TAG, "UiAutomation registration occupied by another service")
                throw UiAutomationOccupiedException(regErr)
            }
            val unwrapped = unwrapReflective(regErr ?: error)
            Log.w(TAG, "UiAutomation open failed: ${unwrapped.javaClass.simpleName}")
            throw unwrapped
        }
        return value
    }

    private fun createUiAutomation(
        displayContext: Context,
        connectionType: Class<*>,
        connection: Any,
    ): UiAutomation {
        // Android 14+ exposes UiAutomation(Context, IUiAutomationConnection).
        val contextCtor = runCatching {
            UiAutomation::class.java.getConstructor(Context::class.java, connectionType)
        }.getOrNull()
        if (contextCtor != null) {
            return contextCtor.newInstance(displayContext, connection)
        }
        // Android 7–13 uses UiAutomation(Looper, IUiAutomationConnection) backed by a worker thread.
        val looperThread = HandlerThread("phase-uiautomation").apply { start() }
        thread = looperThread
        val looperCtor = UiAutomation::class.java.getConstructor(Looper::class.java, connectionType)
        return looperCtor.newInstance(looperThread.looper, connection)
    }

    private fun connect(value: UiAutomation) {
        val flags = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        val withTimeout = runCatching {
            UiAutomation::class.java.getMethod(
                "connectWithTimeout",
                Int::class.javaPrimitiveType,
                Long::class.javaPrimitiveType,
            )
        }.getOrNull()
        if (withTimeout != null) {
            // Normal registration completes in <50ms; 1200ms bounds wait if another tool holds UiAutomation.
            withTimeout.invoke(value, flags, CONNECT_TIMEOUT_MS)
            return
        }
        val withFlags = runCatching {
            UiAutomation::class.java.getMethod("connect", Int::class.javaPrimitiveType)
        }.getOrNull()
        if (withFlags != null) {
            withFlags.invoke(value, flags)
            return
        }
        UiAutomation::class.java.getMethod("connect").invoke(value)
    }

    private fun register(value: Any) {
        val info = AccessibilityServiceInfo().apply {
            if (targetPackage != null) packageNames = arrayOf(targetPackage)
            eventTypes = AccessibilityEvent.TYPE_VIEW_FOCUSED or
                AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED or
                AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED or
                AccessibilityEvent.TYPE_WINDOWS_CHANGED or
                AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or
                AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED or
                AccessibilityEvent.TYPE_VIEW_SCROLLED
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            flags = AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
                AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS or
                if (includeViewIds) AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS else 0
        }
        runCatching {
            AccessibilityServiceInfo::class.java
                .getMethod("setCapabilities", Int::class.javaPrimitiveType)
                .invoke(info, AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT)
        }
        val flags = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        val userId = runCatching {
            Class.forName("android.os.UserHandle")
                .getMethod("getUserId", Int::class.javaPrimitiveType)
                .invoke(null, context.applicationInfo.uid) as Int
        }.getOrDefault(0)

        // Probe signatures from newest (Android 14+, 5 args) down to legacy (4 args, 3 args).
        val register5 = runCatching {
            managerType.getMethod(
                "registerUiTestAutomationService",
                IBinder::class.java,
                clientType,
                AccessibilityServiceInfo::class.java,
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
            )
        }.getOrNull()
        if (register5 != null) {
            register5.invoke(manager, token, value, info, userId, flags)
            client = value
            return
        }
        val register4 = runCatching {
            managerType.getMethod(
                "registerUiTestAutomationService",
                IBinder::class.java,
                clientType,
                AccessibilityServiceInfo::class.java,
                Int::class.javaPrimitiveType,
            )
        }.getOrNull()
        if (register4 != null) {
            register4.invoke(manager, token, value, info, flags)
            client = value
            return
        }
        val register3 = managerType.getMethod(
            "registerUiTestAutomationService",
            IBinder::class.java,
            clientType,
            AccessibilityServiceInfo::class.java,
        )
        register3.invoke(manager, token, value, info)
        client = value
    }

    private fun unregister() {
        val value = client ?: return
        client = null
        runCatching {
            managerType.getMethod("unregisterUiTestAutomationService", clientType).invoke(manager, value)
        }
    }

    fun close(): Boolean {
        val disconnected = runCatching {
            automation?.let { UiAutomation::class.java.getMethod("disconnect").invoke(it) }
        }.isSuccess
        automation = null
        val released = runCatching { unregister() }.isSuccess
        thread?.quitSafely()
        thread = null
        return disconnected && released
    }

    companion object {
        private const val TAG = "UiAutomationCompat"
        // Normal registration completes in <30ms; 500ms bounds wait if another tool holds UiAutomation.
        private const val CONNECT_TIMEOUT_MS = 500L

        private fun unwrapReflective(error: Throwable): Throwable =
            if (error is InvocationTargetException && error.targetException != null) {
                unwrapReflective(error.targetException)
            } else {
                error
            }

        private fun isAlreadyRegistered(error: Throwable?): Boolean {
            var cursor = error
            while (cursor != null) {
                val msg = cursor.message.orEmpty()
                if (msg.contains("already registered", ignoreCase = true)) return true
                cursor = cursor.cause
            }
            return false
        }

        /** Returns windows on [displayId], falling back gracefully on pre-API-30 devices. */
        fun windowsForDisplay(automation: UiAutomation, displayId: Int): List<AccessibilityWindowInfo> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val all = automation.windowsOnAllDisplays
                val matched = all[displayId]
                val copy = matched?.toList().orEmpty()
                for (index in 0 until all.size()) {
                    if (all.keyAt(index) != displayId) {
                        all.valueAt(index).forEach { it.recycle() }
                    }
                }
                if (copy.isNotEmpty() || displayId != Display.DEFAULT_DISPLAY) return copy
            }
            return if (displayId == Display.DEFAULT_DISPLAY) automation.windows.orEmpty() else emptyList()
        }

        /** Finds the active application window on the default display. */
        fun activeMainWindow(automation: UiAutomation): Pair<AccessibilityWindowInfo?, AccessibilityNodeInfo?> {
            val windows = windowsForDisplay(automation, Display.DEFAULT_DISPLAY)
            if (windows.isNotEmpty()) {
                val appWindows = windows.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
                val chosen = appWindows.firstOrNull { it.isActive }
                    ?: appWindows.firstOrNull { it.isFocused }
                    ?: appWindows.lastOrNull()
                val root = chosen?.root
                for (window in windows) {
                    if (window !== chosen) window.recycle()
                }
                if (chosen != null && root != null) return chosen to root
                chosen?.recycle()
                root?.recycle()
            }
            val fallbackRoot = automation.rootInActiveWindow
            return null to fallbackRoot
        }
    }
}
