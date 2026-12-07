package app.xiangyue.phase.shizuku

import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.PendingIntent
import android.app.TaskInfo
import android.app.UiAutomation
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Point
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import android.view.Display
import android.view.accessibility.AccessibilityNodeInfo
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import java.util.concurrent.ConcurrentHashMap

/**
 * Privileged main-screen UI automation driver executed inside Root or Shizuku UserService.
 *
 * Implements `openApp`, `inspectUi`, `clickNode`, `scroll`, `inputText`, `captureScreen`,
 * and `performGestures` without requiring the user to enable an Android AccessibilityService.
 */
internal class MainScreenDriver(internal val privileged: Context) {
    private val activities by lazy { privileged.getSystemService(ActivityManager::class.java) }
    private val displays by lazy { privileged.getSystemService(DisplayManager::class.java) }
    private val taskDisplayId by lazy {
        runCatching { TaskInfo::class.java.getField("displayId") }.getOrNull()
    }
    private val snapshots = ConcurrentHashMap<String, MainScreenSnapshotCache>()
    private val visual = MainScreenVisual(this)
    @Volatile
    private var uiAutomationOccupiedUntilMs = 0L

    fun clearOwner(ownerId: String) {
        snapshots.remove(ownerId)
    }

    internal fun saveSnapshot(ownerId: String, cache: MainScreenSnapshotCache) {
        snapshots[ownerId] = cache
    }

    suspend fun dispatch(
        ownerId: String,
        request: Bundle,
        output: ParcelFileDescriptor,
        result: Bundle,
        onStage: (String) -> Unit = {},
        checkpoint: suspend () -> Unit,
    ) {
        val action = request.getString("action") ?: throw MainScreenBlocked("invalidArguments")
        val target = request.getString("packageName")?.takeIf { it.isNotBlank() }
        val componentHint = request.getString("componentName")?.takeIf { it.isNotBlank() }
        val argsJson = request.getString("argumentsJson")
        val arguments = if (argsJson.isNullOrBlank()) emptyMap() else JsonBundleCodec.decodeMap(argsJson)
        val snapshotId = request.getString("snapshotId")
        val nodeId = request.getString("nodeId")

        val payload: Map<String, Any?> = try {
            when (action) {
                "openApp" -> openApp(
                    ownerId = ownerId,
                    target = target ?: throw MainScreenBlocked("invalidArguments"),
                    componentHint = componentHint,
                    checkpoint = checkpoint,
                )
                "inspectUi" -> inspectUi(ownerId, target ?: throw MainScreenBlocked("invalidArguments"), checkpoint)
                "clickNode", "scroll", "inputText" -> performNodeAction(
                    ownerId = ownerId,
                    action = action,
                    target = target ?: throw MainScreenBlocked("invalidArguments"),
                    snapshotId = snapshotId,
                    nodeId = nodeId,
                    arguments = arguments,
                    checkpoint = checkpoint,
                )
                "captureScreen" -> visual.captureScreen(
                    ownerId = ownerId,
                    output = output,
                    checkpoint = checkpoint,
                    onRawCaptured = { onStage("captured") },
                )
                "performGestures" -> visual.performGestures(
                    ownerId = ownerId,
                    target = target ?: throw MainScreenBlocked("invalidArguments"),
                    arguments = arguments,
                    output = output,
                    checkpoint = checkpoint,
                    onRawCaptured = { onStage("captured") },
                )
                else -> throw MainScreenBlocked("invalidArguments")
            }
        } catch (error: CancellationException) {
            throw error
        } catch (blocked: MainScreenBlocked) {
            Log.w(TAG, "dispatch action=$action blocked=${blocked.reason}")
            val code = when (blocked.reason) {
                "targetChanged" -> "targetChanged"
                "invalidArguments" -> "invalidArguments"
                else -> "executionFailed"
            }
            val failPayload = buildMap<String, Any?> {
                put("reason", blocked.reason)
                if (action == "captureScreen") {
                    runningMainPackage(checkpoint)?.let { put("foregroundPackageName", it) }
                }
            }
            result.putString("errorCode", code)
            result.putString("resultJson", JsonBundleCodec.encodeMap(failPayload))
            result.putBoolean("ok", false)
            return
        } catch (_: IllegalArgumentException) {
            result.putString("errorCode", "invalidArguments")
            result.putString("resultJson", JsonBundleCodec.encodeMap(mapOf("reason" to "invalidArguments")))
            result.putBoolean("ok", false)
            return
        }

        val succeeded = payload["__failed__"] != true
        val errorCode = payload["__errorCode__"] as? String
        val clean = payload.filterKeys { !it.startsWith("__") }
        result.putString("resultJson", JsonBundleCodec.encodeMap(clean))
        if (errorCode != null) result.putString("errorCode", errorCode)
        result.putBoolean("ok", succeeded)
    }

    internal fun rotation(): Int = runCatching {
        displays?.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: 0
    }.getOrDefault(0)

    internal fun displayBounds(): Rect? = runCatching {
        val display = displays?.getDisplay(Display.DEFAULT_DISPLAY) ?: return@runCatching null
        val size = Point()
        @Suppress("DEPRECATION")
        display.getRealSize(size)
        if (size.x > 0 && size.y > 0) Rect(0, 0, size.x, size.y) else null
    }.getOrNull()

    internal suspend fun runningMainPackage(checkpoint: suspend () -> Unit = {}): String? {
        val fromTasks = runCatching {
            @Suppress("DEPRECATION")
            val tasks = activities?.getRunningTasks(20).orEmpty()
            val field = taskDisplayId
            val task = if (field != null) {
                tasks.firstOrNull { runCatching { field.getInt(it) == Display.DEFAULT_DISPLAY }.getOrDefault(false) }
                    ?: tasks.firstOrNull()
            } else {
                tasks.firstOrNull()
            }
            task?.topActivity?.packageName
        }.getOrNull()
        if (!fromTasks.isNullOrBlank()) return fromTasks
        val output = PrivilegedProcess.run(
            command = listOf("/system/bin/dumpsys", "activity", "activities"),
            timeoutMs = DUMPSYS_TIMEOUT_MS,
            maxStdoutBytes = 2 * 1024 * 1024,
            checkpoint = checkpoint,
        )
        if (output.timedOut || output.stdout.isEmpty()) return null
        return parseResumedPackage(output.stdout.toString(Charsets.UTF_8))
    }

    internal suspend fun <T> withOptionalAutomation(
        allowCachedSkip: Boolean = true,
        block: suspend (UiAutomation?) -> T,
    ): T {
        if (allowCachedSkip && SystemClock.uptimeMillis() < uiAutomationOccupiedUntilMs) {
            return block(null)
        }
        val compat = UiAutomationCompat(privileged, targetPackage = null, includeViewIds = true)
        val automation = try {
            compat.open().also { uiAutomationOccupiedUntilMs = 0L }
        } catch (_: UiAutomationOccupiedException) {
            uiAutomationOccupiedUntilMs = SystemClock.uptimeMillis() + UI_AUTOMATION_COOLDOWN_MS
            null
        } catch (_: Throwable) {
            null
        }
        try {
            return block(automation)
        } finally {
            if (automation != null) compat.close()
        }
    }

    private suspend fun <T> withAutomation(
        allowCachedSkip: Boolean = false,
        block: suspend (UiAutomation) -> T,
    ): T {
        if (allowCachedSkip && SystemClock.uptimeMillis() < uiAutomationOccupiedUntilMs) {
            throw MainScreenBlocked("uiAutomationOccupied")
        }
        val compat = UiAutomationCompat(privileged, targetPackage = null, includeViewIds = true)
        val automation = try {
            compat.open().also { uiAutomationOccupiedUntilMs = 0L }
        } catch (_: UiAutomationOccupiedException) {
            uiAutomationOccupiedUntilMs = SystemClock.uptimeMillis() + UI_AUTOMATION_COOLDOWN_MS
            throw MainScreenBlocked("uiAutomationOccupied")
        } catch (_: Throwable) {
            throw MainScreenBlocked("uiAutomationUnavailable")
        }
        try {
            return block(automation)
        } finally {
            compat.close()
        }
    }

    internal fun activeMainWindowInfo(automation: UiAutomation): Triple<Int, Rect, AccessibilityNodeInfo> {
        runCatching { automation.clearCache() }
        val (window, root) = UiAutomationCompat.activeMainWindow(automation)
        if (root == null) {
            window?.recycle()
            throw MainScreenBlocked("unavailable")
        }
        val windowId = window?.id ?: root.windowId
        val bounds = Rect()
        if (window != null) {
            window.getBoundsInScreen(bounds)
            window.recycle()
        } else {
            root.getBoundsInScreen(bounds)
        }
        return Triple(windowId, bounds, root)
    }

    private fun requireTargetWindow(
        automation: UiAutomation,
        target: String,
    ): Triple<Int, Rect, AccessibilityNodeInfo> {
        val (windowId, bounds, root) = activeMainWindowInfo(automation)
        if (root.packageName?.toString() != target) {
            root.recycle()
            throw MainScreenBlocked("targetChanged")
        }
        return Triple(windowId, bounds, root)
    }

    private fun captureSnapshotFor(
        ownerId: String,
        automation: UiAutomation,
        target: String,
    ): Pair<Map<String, Any?>, MainScreenSnapshotCache> {
        val (_, bounds, root) = requireTargetWindow(automation, target)
        try {
            val pair = MainScreenSnapshot.capture(
                root = root,
                target = target,
                rotation = rotation(),
                screenBoundsOverride = bounds.takeUnless { it.isEmpty },
            )
            snapshots[ownerId] = pair.second
            return pair
        } finally {
            root.recycle()
        }
    }

    private suspend fun activePackage(automation: UiAutomation, checkpoint: suspend () -> Unit = {}): String? {
        runCatching { automation.clearCache() }
        val (window, root) = UiAutomationCompat.activeMainWindow(automation)
        window?.recycle()
        return if (root != null) {
            try {
                root.packageName?.toString()
            } finally {
                root.recycle()
            }
        } else {
            runningMainPackage(checkpoint)
        }
    }

    private suspend fun resolveLaunchComponent(
        target: String,
        componentHint: String?,
        checkpoint: suspend () -> Unit,
    ): Pair<ComponentName, Intent>? {
        val hinted = componentHint?.let { ComponentName.unflattenFromString(it) }
        if (hinted != null) {
            val intent = Intent(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .setComponent(hinted)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return hinted to intent
        }
        val fromPm = runCatching { privileged.packageManager.getLaunchIntentForPackage(target) }.getOrNull()
        if (fromPm?.component != null) {
            fromPm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return fromPm.component!! to fromPm
        }
        val resolved = PrivilegedProcess.run(
            command = listOf("/system/bin/cmd", "package", "resolve-activity", "--brief", target),
            timeoutMs = 3000L,
            maxStdoutBytes = 32 * 1024,
            checkpoint = checkpoint,
        )
        if (!resolved.timedOut && resolved.exitCode == 0) {
            val line = resolved.stdout.toString(Charsets.UTF_8)
                .lineSequence()
                .map { it.trim() }
                .lastOrNull { it.contains('/') && !it.startsWith("priority=") }
            val comp = line?.let { ComponentName.unflattenFromString(it) }
            if (comp != null) {
                val intent = Intent(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_LAUNCHER)
                    .setComponent(comp)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                return comp to intent
            }
        }
        return null
    }

    private suspend fun openApp(
        ownerId: String,
        target: String,
        componentHint: String?,
        checkpoint: suspend () -> Unit,
    ): Map<String, Any?> {
        val startMs = SystemClock.uptimeMillis()
        snapshots.remove(ownerId)
        val resolved = resolveLaunchComponent(target, componentHint, checkpoint)
            ?: return mapOf(
                "__failed__" to true,
                "__errorCode__" to "unavailable",
                "reason" to "此应用没有可启动的界面",
            )
        val (component, intent) = resolved
        if (component.packageName != target) {
            return mapOf(
                "__failed__" to true,
                "__errorCode__" to "targetChanged",
                "reason" to "应用启动目标与指定包名不一致",
                "reasonCode" to "targetChanged",
            )
        }
        checkpoint()
        launchOnDefaultDisplay(intent, component.flattenToShortString(), checkpoint)

        val deadline = SystemClock.uptimeMillis() + OPEN_APP_WAIT_MS
        var arrived = false
        while (SystemClock.uptimeMillis() < deadline) {
            checkpoint()
            if (runningMainPackage(checkpoint) == target) {
                delay(250L)
                checkpoint()
                if (runningMainPackage(checkpoint) == target) {
                    arrived = true
                    break
                }
            }
            delay(100L)
        }
        if (!arrived) {
            // Fallback for ROMs where getRunningTasks does not report the launched top activity.
            val viaAutomation = try {
                withAutomation(allowCachedSkip = true) { automation ->
                    if (activePackage(automation, checkpoint) == target) {
                        val (snapshot, _) = captureSnapshotFor(ownerId, automation, target)
                        mapOf(
                            "packageName" to target,
                            "actionAccepted" to true,
                            "observationChanged" to true,
                            "snapshot" to snapshot,
                        )
                    } else {
                        null
                    }
                }
            } catch (_: MainScreenBlocked) {
                null
            }
            return viaAutomation ?: mapOf(
                "__failed__" to true,
                "__errorCode__" to "timeout",
                "packageName" to target,
                "actionAccepted" to true,
                "observationChanged" to false,
                "foregroundPackageName" to runningMainPackage(checkpoint),
                "reason" to "等待应用进入前台超时，请重试",
            )
        }
        Log.i(TAG, "openApp arrived ms=${SystemClock.uptimeMillis() - startMs}")
        return try {
            withAutomation(allowCachedSkip = true) { automation ->
                if (activePackage(automation, checkpoint) == target) {
                    val (snapshot, _) = captureSnapshotFor(ownerId, automation, target)
                    mapOf(
                        "packageName" to target,
                        "actionAccepted" to true,
                        "observationChanged" to true,
                        "snapshot" to snapshot,
                    )
                } else {
                    mapOf(
                        "packageName" to target,
                        "actionAccepted" to true,
                        "observationChanged" to true,
                    )
                }
            }
        } catch (blocked: MainScreenBlocked) {
            mapOf(
                "packageName" to target,
                "actionAccepted" to true,
                "observationChanged" to true,
                "observationError" to blocked.reason,
            )
        }
    }

    private suspend fun launchOnDefaultDisplay(
        intent: Intent,
        componentFlat: String,
        checkpoint: suspend () -> Unit,
    ) {
        // Prefer `am start` in privileged Root/Shell processes to bypass vendor BAL restrictions.
        val baseCmd = listOf(
            "/system/bin/am",
            "start",
            "-a",
            Intent.ACTION_MAIN,
            "-c",
            Intent.CATEGORY_LAUNCHER,
            "-n",
            componentFlat,
        )
        val commands = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            listOf(baseCmd + listOf("--display", "0"), baseCmd)
        } else {
            listOf(baseCmd)
        }
        for (cmd in commands) {
            val out = PrivilegedProcess.run(
                command = cmd,
                timeoutMs = AM_START_TIMEOUT_MS,
                maxStdoutBytes = 64 * 1024,
                checkpoint = checkpoint,
            )
            if (isAmStartSuccess(out)) return
            Log.w(TAG, "am start failed exit=${out.exitCode} timedOut=${out.timedOut}")
        }
        val pendingStarted = runCatching {
            val display = displays?.getDisplay(Display.DEFAULT_DISPLAY)
            val launchContext = if (display != null) privileged.createDisplayContext(display) else privileged
            val options = ActivityOptions.makeBasic().apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    launchDisplayId = Display.DEFAULT_DISPLAY
                }
            }
            val pending = PendingIntent.getActivity(
                launchContext,
                0,
                intent,
                PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE,
            )
            try {
                pending.send(privileged, 0, null, null, null, null, options.toBundle())
            } finally {
                runCatching { pending.cancel() }
            }
        }.isSuccess
        if (!pendingStarted) throw MainScreenBlocked("launchDenied")
    }

    private suspend fun inspectUi(
        ownerId: String,
        target: String,
        checkpoint: suspend () -> Unit,
    ): Map<String, Any?> {
        checkpoint()
        return withAutomation { automation ->
            val (snapshot, _) = captureSnapshotFor(ownerId, automation, target)
            mapOf("snapshot" to snapshot)
        }
    }

    private suspend fun performNodeAction(
        ownerId: String,
        action: String,
        target: String,
        snapshotId: String?,
        nodeId: String?,
        arguments: Map<String, Any?>,
        checkpoint: suspend () -> Unit,
    ): Map<String, Any?> {
        val cache = snapshots[ownerId]
        if (cache == null || cache.id != snapshotId || cache.packageName != target) {
            snapshots.remove(ownerId)
            throw MainScreenBlocked("targetChanged")
        }
        val expectedNode = cache.nodes[nodeId] ?: run {
            snapshots.remove(ownerId)
            throw MainScreenBlocked("targetChanged")
        }
        val expectedText = arguments["text"] as? String
        if (action == "inputText" && (expectedText == null || expectedText.length > 2000)) {
            throw MainScreenBlocked("invalidArguments")
        }
        val direction = arguments["direction"] as? String
        if (action == "scroll" && direction != "forward" && direction != "backward") {
            throw MainScreenBlocked("invalidArguments")
        }

        var accepted = false
        return try {
            withAutomation { automation ->
                checkpoint()
                val (windowId, _, root) = requireTargetWindow(automation, target)
                if (windowId != cache.windowId) {
                    root.recycle()
                    throw MainScreenBlocked("targetChanged")
                }
                val liveNode = try {
                    MainScreenSnapshot.locateNode(root, expectedNode)
                } finally {
                    root.recycle()
                } ?: throw MainScreenBlocked("targetChanged")

                try {
                    if (MainScreenSnapshot.isManualSensitive(liveNode)) {
                        throw MainScreenBlocked("manualIntervention")
                    }
                    accepted = when (action) {
                        "clickNode" -> {
                            val direct = if (liveNode.isClickable) {
                                liveNode.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                            } else {
                                false
                            }
                            if (direct) {
                                true
                            } else {
                                val bounds = Rect().also(liveNode::getBoundsInScreen)
                                InputInjector.stroke(
                                    displayId = Display.DEFAULT_DISPLAY,
                                    x = bounds.exactCenterX(),
                                    y = bounds.exactCenterY(),
                                    endX = bounds.exactCenterX(),
                                    endY = bounds.exactCenterY(),
                                    durationMs = 80L,
                                    checkpoint = checkpoint,
                                )
                            }
                        }
                        "scroll" -> {
                            if (!liveNode.isScrollable) throw MainScreenBlocked("invalidArguments")
                            val actionId = if (direction == "forward") {
                                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                            } else {
                                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
                            }
                            liveNode.performAction(actionId)
                        }
                        "inputText" -> {
                            if (!liveNode.isEditable) throw MainScreenBlocked("invalidArguments")
                            liveNode.performAction(
                                AccessibilityNodeInfo.ACTION_SET_TEXT,
                                Bundle().apply {
                                    putCharSequence(
                                        AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                                        expectedText,
                                    )
                                },
                            )
                        }
                        else -> throw MainScreenBlocked("invalidArguments")
                    }
                    if (!accepted) {
                        return@withAutomation mapOf(
                            "__failed__" to true,
                            "__errorCode__" to "executionFailed",
                            "reason" to "系统未接受动作",
                            "actionAccepted" to false,
                        )
                    }

                    val deadline = SystemClock.uptimeMillis() + 3000L
                    var observation: Map<String, Any?>? = null
                    var observed = false
                    while (SystemClock.uptimeMillis() < deadline) {
                        delay(100L)
                        checkpoint()
                        val foreground = activePackage(automation, checkpoint) ?: throw MainScreenBlocked("unavailable")
                        val (snap, nextCache) = captureSnapshotFor(ownerId, automation, foreground)
                        observation = snap
                        val confirmed = if (action == "inputText") {
                            liveNode.refresh() && (MainScreenSnapshot.readableText(liveNode).orEmpty() == expectedText)
                        } else {
                            foreground != target || nextCache.windowId != windowId || nextCache.fingerprint != cache.fingerprint
                        }
                        if (confirmed) {
                            observed = true
                            break
                        }
                    }
                    if (!observed && action == "inputText") {
                        return@withAutomation mapOf(
                            "__failed__" to true,
                            "__errorCode__" to "executionFailed",
                            "packageName" to target,
                            "actionAccepted" to true,
                            "textMatched" to false,
                            "snapshot" to observation,
                            "foregroundPackageName" to observation?.get("packageName"),
                            "reason" to "输入回读不匹配，请根据当前快照选择后续操作",
                        )
                    }
                    mapOf(
                        "packageName" to target,
                        "actionAccepted" to true,
                        "observationChanged" to observed,
                        "snapshot" to observation,
                        "foregroundPackageName" to observation?.get("packageName"),
                    )
                } finally {
                    liveNode.recycle()
                }
            }
        } catch (blocked: MainScreenBlocked) {
            if (!accepted) {
                snapshots.remove(ownerId)
                throw blocked
            }
            if (action != "inputText") {
                mapOf(
                    "packageName" to target,
                    "actionAccepted" to true,
                    "foregroundPackageName" to runningMainPackage(checkpoint),
                    "observationError" to blocked.reason,
                )
            } else {
                mapOf(
                    "__failed__" to true,
                    "__errorCode__" to "executionFailed",
                    "packageName" to target,
                    "actionAccepted" to true,
                    "reason" to blocked.reason,
                )
            }
        }
    }

    companion object {
        private const val TAG = "MainScreenDriver"
        private const val OPEN_APP_WAIT_MS = 6000L
        private const val AM_START_TIMEOUT_MS = 5000L
        private const val DUMPSYS_TIMEOUT_MS = 2500L
        private const val UI_AUTOMATION_COOLDOWN_MS = 60_000L
        private val RESUMED_ACTIVITY_REGEX = Regex(
            """(?:topResumedActivity|mResumedActivity|ResumedActivity)[:=][^\n]*?\s([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)/""",
        )

        internal fun parseResumedPackage(dumpsysOutput: String): String? =
            RESUMED_ACTIVITY_REGEX.find(dumpsysOutput)?.groupValues?.getOrNull(1)

        internal fun isAmStartSuccess(output: PrivilegedProcess.Output): Boolean {
            if (output.timedOut || output.exitCode != 0) return false
            val combined = output.stdout.toString(Charsets.UTF_8) + "\n" + output.stderr.toString(Charsets.UTF_8)
            return !combined.contains("Error:", ignoreCase = true) &&
                !combined.contains("Exception", ignoreCase = true)
        }
    }
}
