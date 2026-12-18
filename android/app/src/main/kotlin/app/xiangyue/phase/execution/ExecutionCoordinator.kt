package app.xiangyue.phase.execution

import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.KeyguardManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Point
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.util.Log
import android.view.Display
import android.widget.Toast
import app.xiangyue.phase.MainActivity
import app.xiangyue.phase.accessibility.OverlayHost
import app.xiangyue.phase.accessibility.OverlayLayoutEngine
import app.xiangyue.phase.accessibility.OverlayPermissionManager
import app.xiangyue.phase.accessibility.OverlayPermissionPolicy
import app.xiangyue.phase.accessibility.OverlayRect
import app.xiangyue.phase.accessibility.OverlayWindowMode
import app.xiangyue.phase.accessibility.SwipeIndicatorSegment
import app.xiangyue.phase.accessibility.TaskOverlay
import app.xiangyue.phase.accessibility.TaskPanelSession
import app.xiangyue.phase.shizuku.MainScreenDriver
import app.xiangyue.phase.shizuku.PrivilegedProcess
import app.xiangyue.phase.vision.GestureBounds
import app.xiangyue.phase.vision.GestureCoordinates
import app.xiangyue.phase.vision.GesturePlan
import app.xiangyue.phase.vision.GestureStep
import kotlin.math.roundToInt
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import app.xiangyue.phase.bridge.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import app.xiangyue.phase.accessibility.PhaseAccessibilityService
import app.xiangyue.phase.accessibility.DeviceActionQueue
import app.xiangyue.phase.applications.ApplicationCatalog
import app.xiangyue.phase.applications.ApplicationCatalogRestricted
import app.xiangyue.phase.applications.ApplicationListPermissionRequired
import app.xiangyue.phase.shizuku.ShizukuDeviceHost

class ExecutionCoordinator(private val context: Context, private val flutter: ExecutionFlutterApi) : ExecutionHostApi {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val shizuku = ShizukuDeviceHost(context, ::stopFromSystem)
    val rootDisplay = ShizukuDeviceHost(context, ::stopFromSystem, rootBacked = true)
    internal val applications = ApplicationCatalog(context)
    internal val notifications = MessageNotificationCenter(context)
    private val liveIsland = LiveIslandStateMachine()
    private val islandRenderer = LiveIslandNotificationRenderer(context)
    private var liveIslandTimer: Job? = null
    private var currentLiveIslandModel: LiveIslandRenderModel? = null
    private var detachedSpotlightPosted = false
    private val pendingCompletedPayloads = mutableMapOf<String, MessageNotificationPayload>()
    private val appLabelCache = mutableMapOf<String, String>()
    val setup = ExecutionSetup(context, applications, notifications, ::refreshCapabilities)
    private val sessions = mutableMapOf<String, ExecutionSession>()
    private val runNotificationPreviews = mutableMapOf<String, String?>()
    private var pendingOpenConversationId: String? = null
    private var pendingRetryConversationId: String? = null
    private var flutterOpenListenerReady = false
    private val startGate = Mutex()
    private val deviceQueue = DeviceActionQueue()
    private enum class MainScreenBackend { ROOT, SHIZUKU, ACCESSIBILITY }

    private var deviceActive = false
    private var deviceRunId: String? = null
    private var virtualDeviceActive = false
    private var activeMainScreenBackend: MainScreenBackend? = null
    private var lastMainScreenPackage: String? = null
    private data class CachedPrivilegedNode(val bounds: Rect, val label: String?)
    private var privilegedSnapshotId: String? = null
    private var privilegedNodes: Map<String, CachedPrivilegedNode> = emptyMap()
    private var launching = false
    private var overlaySuppressed = false
    private var openAppJob: Job? = null
    internal val overlayPermissions = OverlayPermissionManager(context)
    private val overlayHost = OverlayHost(
        context = context,
        permissions = overlayPermissions,
        onConfigurationReset = { refreshOverlay() },
        onScreenOff = { interruptDevice("locked") },
    )
    private val panel = TaskPanelSession()
    private data class PanelSubmission(val sourceRunId: String, var nextRunId: String? = null, var cancelled: Boolean = false)
    private var panelSubmission: PanelSubmission? = null
    private val visualActions = setOf(ExecutionAction.CAPTURE_SCREEN, ExecutionAction.PERFORM_GESTURES)
    private val tasks: NativeExecutionTasks = NativeExecutionTasks(scope, ExecutionAction.entries.associateWith { action ->
        NativeAction { request, progress ->
            if (action == ExecutionAction.LIST_APPS) listApplications(request)
            else if (action == ExecutionAction.CONTROL_DISPLAY) deviceQueue.withLock {
                val display = when (request.arguments["backend"]) {
                    null -> shizuku
                    "root" -> rootDisplay
                    else -> null
                }
                if (sessions[request.runId] == null || display == null) {
                    return@withLock NativeExecutionTasks.result(
                        request.toolCallId,
                        ExecutionStatus.FAILED,
                        ChannelError.PERMISSION_REQUIRED,
                    )
                }
                if (request.runId == deviceRunId) virtualDeviceActive = true
                display.execute(request, applicationExists = { target ->
                    applications.get(target) != null
                }, checkpoint = { tasks.checkpoint(request.runId, request.toolCallId, it) })
            }
            else executeUi(request, progress)
        }
    }) { progress ->
        send { flutter.progress(progress) }
    }
    private var resumed = false
    private var service: ExecutionService? = null
    private val starting = mutableMapOf<String, CompletableDeferred<HostReply>>()
    private var confirmationExpiry: Job? = null
    // Only transient presentation state. ToolExecutor/Drift remains the business source of truth.
    var confirmation: ExecutionConfirmation? = null
        private set

    init {
        notifications.ensureChannels()
        shizuku.addStatusListener(::accessibilityChanged)
        rootDisplay.addStatusListener(::accessibilityChanged)
    }

    fun refreshCapabilities() {
        send { flutter.capabilityChanged(queryCapabilities()) }
    }

    fun handleLaunchIntent(intent: Intent?) {
        val conversationId = intent
            ?.getStringExtra(MessageNotificationCenter.EXTRA_CONVERSATION_ID)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return
        val action = intent.action
        // 移除已消费的跳转参数，避免 Activity 重建或旋转屏幕时重复切换会话。
        intent.removeExtra(MessageNotificationCenter.EXTRA_CONVERSATION_ID)
        notifications.clearConversation(conversationId)
        applyLiveIslandDecision(liveIsland.clearConversation(conversationId, System.currentTimeMillis()))
        if (action == MessageNotificationCenter.ACTION_RETRY_CONVERSATION) {
            if (flutterOpenListenerReady) {
                send { flutter.retryConversationRequested(conversationId) }
            } else {
                pendingRetryConversationId = conversationId
            }
            return
        }
        if (flutterOpenListenerReady) {
            send { flutter.openConversationRequested(conversationId) }
        } else {
            pendingOpenConversationId = conversationId
        }
    }

    private fun resolveMainScreenBackend(): MainScreenBackend? = when {
        rootDisplay.mainScreenAvailable() -> MainScreenBackend.ROOT
        shizuku.mainScreenAvailable() -> MainScreenBackend.SHIZUKU
        PhaseAccessibilityService.instance != null -> MainScreenBackend.ACCESSIBILITY
        else -> null
    }

    private fun missingMainScreenMessage(): String = if (shizuku.isEnabled()) {
        "Shizuku 服务未运行或未授权，且无障碍服务未开启，请检查权限后重试"
    } else {
        "未开启应用操作权限，请在「执行与权限」中启用 Root、Shizuku 或无障碍服务"
    }

    override suspend fun execute(request: ExecutionRequest): ExecutionResult = tasks.execute(request)
    override fun cancel(toolCallId: String) = tasks.cancel(toolCallId)

    override fun queryCapabilities(): ExecutionCapabilities {
        val notificationsAllowed = notifications.areNotificationsAllowed()
        val accessibility = PhaseAccessibilityService.instance
        val connected = accessibility != null
        val screenshots = Build.VERSION.SDK_INT >= 34 &&
            ((accessibility?.serviceInfo?.capabilities ?: 0) and
                android.accessibilityservice.AccessibilityServiceInfo.CAPABILITY_CAN_TAKE_SCREENSHOT) != 0
        val storageAccessGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            true
        }
        @Suppress("DEPRECATION")
        val sharedStorageRoot = Environment.getExternalStorageDirectory().absolutePath
        val sharedExchangeFile = java.io.File(
            context.getExternalFilesDir(null) ?: java.io.File(context.noBackupFilesDir, "shared"),
            "shared",
        )
        scope.launch(Dispatchers.IO) { runCatching { sharedExchangeFile.mkdirs() } }
        val sharedExchangeDirectory = sharedExchangeFile.absolutePath
        val rootAvailable = rootDisplay.mainScreenAvailable()
        val shizukuAvailable = shizuku.mainScreenAvailable()
        val ignoringBatteryOptimizations = BackgroundKeepAliveSettings.isIgnoringBatteryOptimizations(context)
        val mainScreenReady = rootAvailable || shizukuAvailable || connected
        val canCaptureScreen = rootAvailable || shizukuAvailable || screenshots
        val liveUpdatesSupported = notifications.isLiveUpdatesSupported()
        val liveUpdatesAllowed = notifications.canPostLiveUpdates()
        return ExecutionCapabilities(
            tasks.capabilities.filter {
                (if (it == ExecutionAction.CONTROL_DISPLAY) shizuku.available() || rootDisplay.available()
                    else it == ExecutionAction.LIST_APPS || mainScreenReady) &&
                    (it != ExecutionAction.CAPTURE_SCREEN || canCaptureScreen)
            },
            notificationsAllowed,
            resumed,
            connected,
            storageAccessGranted,
            sharedStorageRoot,
            sharedExchangeDirectory,
            rootAvailable,
            shizukuAvailable,
            ignoringBatteryOptimizations,
            overlayPermissions.canDrawOverlays(),
            liveUpdatesSupported,
            liveUpdatesAllowed,
        )
    }

    fun setActivityResumed(value: Boolean) {
        resumed = value
        if (value) {
            openAppJob?.cancel()
            openAppJob = null
            // 无论用户通过悬浮窗、桌面还是多任务返回相月，已结束的终态悬浮窗都应立即收口，
            // 避免下次切到其他应用时重新弹出旧任务卡片。
            if (panelSubmission == null && panel.dismissFinished()) {
                overlayHost.dismissAll()
            }
            clearConfirmation()
            requestPrivilegedOverlayGrantAsync()
        }
        applyLiveIslandDecision(liveIsland.setForeground(value, System.currentTimeMillis()))
        refreshOverlay()
        send { flutter.capabilityChanged(queryCapabilities()) }
    }

    override suspend fun startRun(session: ExecutionSession): HostReply {
        return startGate.withLock { startRunLocked(session) }
    }

    private suspend fun startRunLocked(session: ExecutionSession): HostReply {
        val runId = session.runId
        val existing = sessions[runId]
        val deviceRequested = existing?.deviceTask == true || session.deviceTask
        if (runId.isBlank() ||
            (existing != null && existing.fileUris != session.fileUris)) return HostReply(ChannelError.INVALID_ARGUMENTS)
        if (deviceRequested && deviceRunId != null && deviceRunId != runId) {
            return HostReply(ChannelError.UNAVAILABLE)
        }
        val fromPanel = panelSubmission?.takeIf {
            !it.cancelled && it.nextRunId == null && it.sourceRunId == panel.runId && panel.finished
        }
        val canUpgradeInBackground = existing != null &&
            service != null &&
            (rootDisplay.mainScreenAvailable() || shizuku.mainScreenAvailable())
        if (deviceRequested && !deviceActive && deviceRunId == null) {
            if (!resumed && fromPanel == null && !canUpgradeInBackground) {
                return HostReply(ChannelError.UNAVAILABLE, "请返回相月前台后重试")
            }
            if (context.getSystemService(KeyguardManager::class.java).isKeyguardLocked) {
                return HostReply(ChannelError.PERMISSION_REQUIRED, "设备已锁定，请解锁后重试")
            }
            if (resolveMainScreenBackend() == null) {
                return HostReply(ChannelError.PERMISSION_REQUIRED, missingMainScreenMessage())
            }
        }
        if (fromPanel != null) fromPanel.nextRunId = runId
        if (existing == null) {
            tasks.begin(runId)
            if (deviceRequested && fromPanel == null && deviceRunId == null) {
                panel.clear()
                lastMainScreenPackage = null
            }
        }
        val conversationId = session.conversationId?.takeIf { it.isNotBlank() }
            ?: existing?.conversationId
        val isAgentMode = session.isAgentMode || existing?.isAgentMode == true
        val conversationTitle = session.conversationTitle?.takeIf { it.isNotBlank() }
            ?: existing?.conversationTitle
        val registeredSession = ExecutionSession(
            runId,
            deviceRequested,
            session.fileUris,
            conversationId,
            isAgentMode,
            conversationTitle,
        )
        sessions[runId] = registeredSession
        // 会话生成开始即预置思考态实时动态模型，确保首次 startForeground 直接走 phase_live_updates，
        // 从而在上滑 Home 条离开应用时立即触发系统原生窗口入岛动画。
        if (!conversationId.isNullOrBlank() && liveIsland.latestSnapshot(runId) == null) {
            val nowMs = System.currentTimeMillis()
            val seedDecision = liveIsland.upsertRun(
                LiveIslandRunSnapshot(
                    runId = runId,
                    conversationId = conversationId,
                    title = conversationTitle ?: "",
                    phase = LiveIslandPhase.THINKING,
                    stepCount = 0L,
                    primaryText = "正在思考",
                    secondaryText = null,
                    segments = listOf(LiveIslandSegmentKind.THINK),
                    startedAtMs = nowMs,
                    durationMs = null,
                    confirmation = null,
                ),
                nowMs,
            )
            val canPromote = Build.VERSION.SDK_INT >= 36 && notifications.canPostLiveUpdates()
            currentLiveIslandModel = if (canPromote) seedDecision.render else null
        }
        if (deviceActive && deviceRunId == runId) return HostReply()
        val ready = CompletableDeferred<HostReply>()
        starting[runId] = ready
        return try {
            val intent = Intent(context, ExecutionService::class.java)
                .putExtra(ExecutionService.RUN_ID, runId)
                .putExtra(ExecutionService.DEVICE_TASK, registeredSession.deviceTask)
                .putExtra(ExecutionService.IS_CHAT, registeredSession.conversationId != null)
            if (service == null && Build.VERSION.SDK_INT >= 26) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            val reply = withTimeout(5000) { ready.await() }
            if (reply.error != null) { endRun(runId); return reply }
            if (fromPanel?.cancelled == true || !tasks.contains(runId)) {
                endRun(runId); return HostReply(ChannelError.CANCELLED)
            }
            if (registeredSession.deviceTask) {
                ensurePrivilegedOverlayReadyForRun()
                if (fromPanel?.cancelled == true || !tasks.contains(runId)) {
                    endRun(runId); return HostReply(ChannelError.CANCELLED)
                }
                deviceActive = true
                deviceRunId = runId
                panel.begin(runId)
                refreshOverlay()
            }
            reply
        } catch (_: Exception) {
            endRun(runId)
            HostReply(ChannelError.UNAVAILABLE)
        } finally {
            launching = false
            if (starting[runId] === ready) starting.remove(runId)
        }
    }

    internal fun currentLiveIslandForService(): LiveIslandRenderModel? = currentLiveIslandModel

    fun expectsStart(runId: String): Boolean = tasks.contains(runId) && starting.containsKey(runId)

    fun serviceStarted(host: ExecutionService, runId: String): Boolean {
        if (!expectsStart(runId)) return false
        service = host
        detachedSpotlightPosted = false
        if (runNotificationPreviews.containsKey(runId)) {
            host.updateRunNotification(runId, runNotificationPreviews[runId])
        }
        host.applyLiveIsland(currentLiveIslandModel)
        starting[runId]?.complete(HostReply())
        return true
    }

    fun serviceFailed(runId: String) {
        starting[runId]?.complete(HostReply(ChannelError.UNAVAILABLE))
    }

    override fun endRun(runId: String) {
        if (!tasks.contains(runId)) return
        if (deviceRunId == runId) {
            if (panel.finishOrClear(runId, retainTerminal = !resumed || panelSubmission != null)) {
                overlayHost.dismissAll()
            }
            deviceActive = false
            deviceRunId = null
            virtualDeviceActive = false
            activeMainScreenBackend = null
            clearPrivilegedSnapshotCache()
            PhaseAccessibilityService.instance?.driver?.clear()
            PhaseAccessibilityService.instance?.visual?.clear()
        }
        if (confirmation?.runId == runId) clearConfirmation()
        shizuku.endOwner(runId)
        rootDisplay.endOwner(runId)
        tasks.end(runId)
        sessions.remove(runId)
        runNotificationPreviews.remove(runId)
        applyLiveIslandDecision(
            liveIsland.removeRun(runId, System.currentTimeMillis(), stoppedByUser = false),
        )
        notifications.clearRun(runId, stoppedByUser = true)
        refreshOverlay()
        starting.remove(runId)?.complete(HostReply(ChannelError.CANCELLED))
        service?.finishTask(runId)
    }

    override fun updateRunNotification(runId: String, previewText: String?) {
        if (!tasks.contains(runId)) return
        val normalized = previewText?.trim()?.takeIf { it.isNotEmpty() }
        runNotificationPreviews[runId] = normalized
        service?.updateRunNotification(runId, normalized)
    }

    override fun setLiveIslandEnabled(enabled: Boolean) {
        applyLiveIslandDecision(liveIsland.setEnabled(enabled, System.currentTimeMillis()))
    }

    override fun updateLiveIslandRun(snapshot: LiveIslandRunSnapshot) {
        val session = sessions[snapshot.runId]
        // 仅允许已注册的会话生成进入灵动岛；后台 Linux 命令不升格。
        if (session == null || session.conversationId.isNullOrBlank()) return
        applyLiveIslandDecision(liveIsland.upsertRun(snapshot, System.currentTimeMillis()))
    }

    override fun clearLiveIslandRun(runId: String) {
        pendingCompletedPayloads.remove(runId)
        applyLiveIslandDecision(
            liveIsland.removeRun(runId, System.currentTimeMillis(), stoppedByUser = true),
        )
    }

    override fun notifyMessageEvent(payload: MessageNotificationPayload) {
        val session = sessions[payload.runId]
        val nowMs = System.currentTimeMillis()
        if (payload.kind == MessageNotificationKind.COMPLETED &&
            !resumed &&
            !session?.conversationId.isNullOrBlank() &&
            notifications.canPostLiveUpdates() &&
            liveIsland.isEnabled()) {
            if (liveIsland.hasSpotlightOrSeenCompleted(payload.runId)) {
                return
            }
            pendingCompletedPayloads[payload.runId] = payload
            val prior = liveIsland.latestSnapshot(payload.runId)
            val completedSnapshot = LiveIslandRunSnapshot(
                runId = payload.runId,
                conversationId = payload.conversationId,
                title = payload.title,
                phase = LiveIslandPhase.COMPLETED,
                stepCount = prior?.stepCount ?: 0L,
                primaryText = payload.body,
                secondaryText = prior?.secondaryText,
                segments = prior?.segments ?: emptyList(),
                startedAtMs = prior?.startedAtMs ?: 0L,
                durationMs = null,
                confirmation = null,
            )
            applyLiveIslandDecision(liveIsland.upsertRun(completedSnapshot, nowMs))
            return
        }
        if (payload.kind == MessageNotificationKind.FAILED) {
            pendingCompletedPayloads.remove(payload.runId)
            applyLiveIslandDecision(
                liveIsland.upsertRun(
                    LiveIslandRunSnapshot(
                        runId = payload.runId,
                        conversationId = payload.conversationId,
                        title = payload.title,
                        phase = LiveIslandPhase.FAILED,
                        stepCount = 0L,
                        primaryText = payload.body,
                        secondaryText = null,
                        segments = emptyList(),
                        startedAtMs = 0L,
                        durationMs = null,
                        confirmation = null,
                    ),
                    nowMs,
                ),
            )
        }
        notifications.notifyMessageEvent(payload, isForeground = resumed)
    }

    override fun clearConversationNotification(conversationId: String) {
        notifications.clearConversation(conversationId)
        applyLiveIslandDecision(liveIsland.clearConversation(conversationId, System.currentTimeMillis()))
    }

    override fun takePendingOpenConversation(): String? {
        flutterOpenListenerReady = true
        val pending = pendingOpenConversationId
        pendingOpenConversationId = null
        return pending
    }

    override fun takePendingRetryConversation(): String? {
        flutterOpenListenerReady = true
        val pending = pendingRetryConversationId
        pendingRetryConversationId = null
        return pending
    }

    fun hasActiveLiveIslandSpotlight(): Boolean =
        Build.VERSION.SDK_INT >= 36 &&
            notifications.canPostLiveUpdates() &&
            liveIsland.hasActiveSpotlight()

    fun cycleLiveIslandNext() {
        applyLiveIslandDecision(liveIsland.cycleNext(System.currentTimeMillis()))
    }

    fun onLiveIslandDismissed() {
        applyLiveIslandDecision(liveIsland.onUserDismissed(System.currentTimeMillis()))
    }

    /** 通知内仅接受「允许一次」与「拒绝」，严禁在此路径提交整轮放行。 */
    fun decideFromIsland(runId: String, toolCallId: String, decision: ConfirmationDecision) {
        if (resumed || !tasks.contains(runId)) return
        if (decision != ConfirmationDecision.APPROVE && decision != ConfirmationDecision.REJECT) return
        if (confirmation?.runId == runId && confirmation?.toolCallId == toolCallId) {
            clearConfirmation()
        }
        send { flutter.confirmationDecision(runId, toolCallId, decision) }
    }

    fun takeoverFromIsland(runId: String) {
        if (!tasks.contains(runId)) return
        tasks.cancelPending(runId)
        if (confirmation?.runId == runId) clearConfirmation()
        send { flutter.takeoverRequested(runId) }
    }

    private fun applyLiveIslandDecision(decision: LiveIslandDecision) {
        liveIslandTimer?.cancel()
        liveIslandTimer = null
        val delayMs = decision.nextTimerDelayMs
        if (delayMs != null && delayMs > 0L) {
            liveIslandTimer = scope.launch {
                delay(delayMs)
                applyLiveIslandDecision(liveIsland.onTimerTick(System.currentTimeMillis()))
            }
        }

        val canPromote = Build.VERSION.SDK_INT >= 36 && notifications.canPostLiveUpdates()
        val effectiveModel = if (canPromote) decision.render else null
        if (decision.render != null && !canPromote) {
            Log.i(
                "ExecutionCoordinator",
                "liveIsland skipped: sdk=${Build.VERSION.SDK_INT} canPostLiveUpdates=${notifications.canPostLiveUpdates()}",
            )
        }
        currentLiveIslandModel = effectiveModel

        val host = service
        if (host != null) {
            detachedSpotlightPosted = false
            host.applyLiveIsland(effectiveModel)
        } else {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 36 && effectiveModel != null) {
                runCatching {
                    val built = islandRenderer.build(effectiveModel)
                    Log.i(
                        "ExecutionCoordinator",
                        "post detached liveIsland phase=${effectiveModel.phase} channel=${built.channelId} " +
                            "promotable=${built.hasPromotableCharacteristics()} flags=0x${built.flags.toString(16)}",
                    )
                    manager?.notify(ExecutionService.NOTIFICATION_ID, built)
                    detachedSpotlightPosted = true
                }.onFailure { error ->
                    Log.w("ExecutionCoordinator", "post detached live island failed err=${error.javaClass.simpleName}")
                }
            } else if (detachedSpotlightPosted) {
                detachedSpotlightPosted = false
                runCatching { manager?.cancel(ExecutionService.NOTIFICATION_ID) }
            }
        }

        for (handoff in decision.handoffCompleted) {
            val payload = pendingCompletedPayloads.remove(handoff.runId) ?: MessageNotificationPayload(
                runId = handoff.runId,
                conversationId = handoff.conversationId,
                title = handoff.title,
                body = handoff.body,
                kind = MessageNotificationKind.COMPLETED,
            )
            notifications.notifyMessageEvent(payload, isForeground = resumed)
        }
    }

    fun externalOwnerStopped(owner: String) { scope.launch { stopFromSystem(owner, "serviceStopped") } }

    /** Latch native stop before notifying Dart, so a late dispatch cannot escape cancellation. */
    fun stopFromSystem(runId: String, reason: String? = null) {
        val submission = panelSubmission
        if (reason != "panelMessage" && submission != null &&
            runId in setOf(submission.sourceRunId, submission.nextRunId)) cancelPanelSubmission()
        if (!tasks.contains(runId)) return
        shizuku.endOwner(runId)
        rootDisplay.endOwner(runId)
        tasks.stop(runId)
        if (deviceRunId == runId) {
            deviceActive = false
            deviceRunId = null
            val stoppedBackend = activeMainScreenBackend
            activeMainScreenBackend = null
            clearPrivilegedSnapshotCache()
            val (terminal, failTitle, failDetail) = when (reason) {
                null, "panelMessage" -> Triple(TaskPanelTerminalState.STOPPED, null, null)
                "locked" -> Triple(TaskPanelTerminalState.FAILED, "设备已锁屏", "屏幕锁定打断了操作，剩余步骤未执行，已完成的结果保留。回到相月可重试。")
                "permissionRequired" -> if (stoppedBackend == MainScreenBackend.ACCESSIBILITY) {
                    Triple(TaskPanelTerminalState.FAILED, "无障碍授权已关闭", "无障碍服务中断，剩余步骤未执行。重新开启权限后回到相月可重试。")
                } else {
                    Triple(TaskPanelTerminalState.FAILED, "执行授权已关闭", "设备操作权限中断，剩余步骤未执行。重新开启权限后回到相月可重试。")
                }
                "applicationUnavailable" -> Triple(TaskPanelTerminalState.FAILED, "目标应用不可用", "目标应用已退出或不可访问，剩余步骤未执行。回到相月可重试。")
                else -> Triple(TaskPanelTerminalState.FAILED, "任务已中断", "任务通道中断，剩余步骤未执行，已完成的结果保留。回到相月可重试。")
            }
            if (panel.finishOrClear(
                    runId,
                    retainTerminal = !resumed || panelSubmission != null,
                    terminalState = terminal,
                    failureTitle = failTitle,
                    failureDetail = failDetail,
                )
            ) {
                overlayHost.dismissAll()
            }
        }
        if (confirmation?.runId == runId) clearConfirmation()
        runNotificationPreviews.remove(runId)
        pendingCompletedPayloads.remove(runId)
        applyLiveIslandDecision(
            liveIsland.removeRun(runId, System.currentTimeMillis(), stoppedByUser = true),
        )
        notifications.clearRun(runId, stoppedByUser = true)
        refreshOverlay()
        send { flutter.stopRequested(runId, reason) }
        service?.finishTask(runId)
    }

    fun serviceDestroyed(host: ExecutionService, runIds: Set<String>) {
        if (service !== host) return
        service = null
        if (runIds.isEmpty() && hasActiveLiveIslandSpotlight()) {
            detachedSpotlightPosted = true
        }
        runIds.forEach { stopFromSystem(it, "serviceStopped") }
    }

    override fun setConfirmation(confirmation: ExecutionConfirmation?) {
        clearConfirmation()
        val hasExpiry = confirmation != null && confirmation.expiresAtMs > 0L
        if (confirmation == null || resumed || !tasks.contains(confirmation.runId) ||
            (hasExpiry && confirmation.expiresAtMs <= System.currentTimeMillis())) return
        this.confirmation = enrichConfirmationTarget(confirmation)
        if (hasExpiry) {
            confirmationExpiry = scope.launch {
                delay(confirmation.expiresAtMs - System.currentTimeMillis())
                clearConfirmation()
            }
        }
        refreshOverlay()
    }

    private fun enrichConfirmationTarget(value: ExecutionConfirmation): ExecutionConfirmation {
        val driver = PhaseAccessibilityService.instance?.driver
        val args = value.arguments
        val snapshotId = args["snapshotId"] as? String
        val nodeId = args["nodeId"] as? String
        val cachedBounds = if (value.targetBounds == null && nodeId != null) {
            resolveNodeBounds(snapshotId, nodeId)?.let {
                listOf(it.left.toLong(), it.top.toLong(), it.right.toLong(), it.bottom.toLong())
            }
        } else {
            value.targetBounds
        }
        val cachedPoint = value.targetPoint ?: cachedBounds?.takeIf { it.size == 4 }?.let {
            listOf((it[0] + it[2]) / 2L, (it[1] + it[3]) / 2L)
        }
        val cachedNodeLabel = value.targetNodeLabel ?: if (nodeId != null) resolveNodeLabel(snapshotId, nodeId) else null
        val cachedPkg = value.targetPackageName
            ?: (args["packageName"] as? String)
            ?: driver?.activePackage()?.takeIf { it != context.packageName }
            ?: lastMainScreenPackage?.takeIf { it != context.packageName }
        return value.copy(
            targetPackageName = cachedPkg,
            targetNodeLabel = cachedNodeLabel,
            targetBounds = cachedBounds,
            targetPoint = cachedPoint,
        )
    }

    /** Native panel passes only the decision; never executes an action itself. */
    fun decide(runId: String, toolCallId: String, decision: ConfirmationDecision) {
        val pending = confirmation ?: return
        val hasExpiry = pending.expiresAtMs > 0L
        if (resumed || pending.runId != runId || pending.toolCallId != toolCallId ||
            (hasExpiry && pending.expiresAtMs <= System.currentTimeMillis())) return
        clearConfirmation()
        if (decision == ConfirmationDecision.STOP) stopFromSystem(runId)
        else send { flutter.confirmationDecision(runId, toolCallId, decision) }
    }

    private fun clearConfirmation() {
        confirmationExpiry?.cancel()
        confirmationExpiry = null
        confirmation = null
        refreshOverlay()
    }

    private suspend fun executeUi(request: ExecutionRequest, progress: suspend (ProgressKind, String) -> Unit): ExecutionResult = deviceQueue.withLock {
        virtualDeviceActive = false
        val accessibility = PhaseAccessibilityService.instance
        overlayHost.activeOrAttached()?.awaitInputIdle()
        currentCoroutineContext().ensureActive()
        if (!deviceActive || request.runId != deviceRunId) {
            return@withLock ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to "设备执行会话尚未激活或已结束，请重试"),
                emptyList(),
                ChannelError.PERMISSION_REQUIRED,
            )
        }
        val backend = resolveMainScreenBackend()
        if (backend == null) {
            return@withLock ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to missingMainScreenMessage()),
                emptyList(),
                ChannelError.PERMISSION_REQUIRED,
            )
        }
        activeMainScreenBackend = backend
        request.target.packageName?.takeIf { it.isNotBlank() && it != context.packageName }?.let {
            lastMainScreenPackage = it
        }
        if (backend == MainScreenBackend.ROOT || backend == MainScreenBackend.SHIZUKU) {
            val host = if (backend == MainScreenBackend.ROOT) rootDisplay else shizuku
            val needsCleanCapture = request.action in visualActions
            if (request.action == ExecutionAction.PERFORM_GESTURES) {
                val activeOverlay = overlayHost.resolveActive()?.first
                val steps = resolvePrivilegedGestureSteps(request.arguments)
                if (activeOverlay != null && steps.isNotEmpty()) {
                    val pointRadiusPx = (28f * context.resources.displayMetrics.density).roundToInt()
                    activeOverlay.avoidTargets(buildGestureRegions(steps, pointRadiusPx))
                    showGestureIndicators(activeOverlay, steps)
                    val hasSwipeOrBatch = steps.size > 1 || steps.any { it.type == "swipe" }
                    delay(if (hasSwipeOrBatch) 360L else 280L)
                }
            }
            if (needsCleanCapture) {
                overlaySuppressed = true
                overlayHost.activeOrAttached()?.hideForCapture()
                delay(16L)
            } else if (request.action in setOf(ExecutionAction.CLICK_NODE, ExecutionAction.SCROLL, ExecutionAction.INPUT_TEXT)) {
                val bounds = resolveNodeBounds(request.target.snapshotId, request.target.nodeId)
                val activeOverlay = overlayHost.resolveActive()?.first
                if (bounds != null && activeOverlay != null) {
                    activeOverlay.avoidTargets(
                        listOf(OverlayRect(bounds.left, bounds.top, bounds.right, bounds.bottom)),
                    )
                    showNodeActionIndicator(activeOverlay, request, bounds)
                    delay(120L)
                }
            }
            var captureRevealed = false
            var captureSucceeded = false
            var capturedThumbPath: String? = null
            val privilegedResult = try {
                host.executeMainScreen(
                    request,
                    applicationExists = { target ->
                        val app = applications.get(target)
                        if (app != null && app.label.isNotBlank()) appLabelCache[target] = app.label
                        app != null
                    },
                    launchComponent = { target -> applications.launchIntent(target)?.component?.flattenToShortString() },
                    checkpoint = { tasks.checkpoint(request.runId, request.toolCallId, it) },
                    onScreenCaptured = {
                        if (needsCleanCapture && !captureRevealed) {
                            captureRevealed = true
                            overlaySuppressed = false
                            overlayHost.resolveActive()?.first?.onCaptureCompleted(null)
                            refreshOverlay()
                        }
                    },
                ).also { res ->
                    if (res.status == ExecutionStatus.SUCCEEDED) {
                        cachePrivilegedSnapshot(res.result["snapshot"])
                        val observedPkg = (res.result["packageName"] as? String)
                            ?: ((res.result["snapshot"] as? Map<*, *>)?.get("packageName") as? String)
                            ?: ((res.result["screenshot"] as? Map<*, *>)?.get("packageName") as? String)
                        observedPkg?.takeIf { it.isNotBlank() && it != context.packageName }?.let {
                            lastMainScreenPackage = it
                        }
                    }
                    if (request.action in visualActions && res.status == ExecutionStatus.SUCCEEDED) {
                        captureSucceeded = true
                        capturedThumbPath = res.artifacts.firstOrNull()?.localPath
                    }
                }
            } finally {
                launching = false
                overlaySuppressed = false
                val activeOverlay = overlayHost.resolveActive()?.first
                val shouldShowCapture = capturedThumbPath != null ||
                    (captureSucceeded && request.action == ExecutionAction.CAPTURE_SCREEN && activeOverlay != null)
                if (!captureRevealed && shouldShowCapture) {
                    captureRevealed = true
                    activeOverlay?.onCaptureCompleted(null)
                }
                refreshOverlay()
                val thumbPath = capturedThumbPath
                if (!thumbPath.isNullOrBlank()) {
                    scope.launch {
                        val thumb = withContext(Dispatchers.IO) { decodeMiniThumbnail(thumbPath) }
                        if (thumb != null) {
                            overlayHost.resolveActive()?.first?.updateLatestThumbnail(thumb)
                                ?: thumb.recycle()
                        }
                    }
                }
            }
            val reason = privilegedResult.result["reason"] as? String
            val canFallbackToAccessibility = accessibility != null &&
                privilegedResult.status == ExecutionStatus.FAILED &&
                reason in setOf("uiAutomationOccupied", "uiAutomationUnavailable") &&
                request.action in setOf(
                    ExecutionAction.INSPECT_UI,
                    ExecutionAction.CLICK_NODE,
                    ExecutionAction.SCROLL,
                    ExecutionAction.INPUT_TEXT,
                )
            if (!canFallbackToAccessibility) {
                return@withLock privilegedResult
            }
            activeMainScreenBackend = MainScreenBackend.ACCESSIBILITY
        }
        if (accessibility == null) {
            return@withLock ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to "无障碍服务未开启或已断开，请重新授权"),
                emptyList(),
                ChannelError.PERMISSION_REQUIRED,
            )
        }
        val target = try { resolveUiTarget(request) { accessibility.driver.activePackage() } }
        catch (_: IllegalArgumentException) {
            return@withLock NativeExecutionTasks.result(request.toolCallId, ExecutionStatus.FAILED, ChannelError.INVALID_ARGUMENTS)
        } ?: return@withLock ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
            mapOf("reason" to "当前没有可截图的前台应用窗口"), emptyList(), ChannelError.UNAVAILABLE)
        val application = applications.get(target)
        if (application == null || application.packageName != target) return@withLock applicationUnavailable(request)
        if (application.label.isNotBlank()) appLabelCache[target] = application.label
        windowChanged(accessibility.driver.activePackage())
        try {
            if (request.action == ExecutionAction.OPEN_APP) {
                val intent = applications.launchIntent(target) ?: return@withLock NativeExecutionTasks.result(request.toolCallId, ExecutionStatus.FAILED, ChannelError.UNAVAILABLE)
                if (intent.component?.packageName != target) return@withLock ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
                    mapOf("reason" to "应用启动目标与指定包名不一致", "reasonCode" to "targetChanged"), emptyList(), ChannelError.TARGET_CHANGED)
                launching = true
                overlaySuppressed = true
                accessibility.overlay.hide()
                context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                if (!accessibility.driver.awaitTarget(target)) return@withLock ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
                    mapOf("packageName" to target, "actionAccepted" to true, "observationChanged" to false), emptyList(), ChannelError.TIMEOUT)
                ExecutionResult(request.toolCallId, ExecutionStatus.SUCCEEDED, mapOf("packageName" to target, "actionAccepted" to true,
                    "observationChanged" to true, "snapshot" to accessibility.driver.snapshot(target)), emptyList())
            } else if (request.action in visualActions) {
                val density = context.resources.displayMetrics.density
                val pointRadiusPx = (28f * density).roundToInt()
                accessibility.visual.execute(
                    request,
                    target,
                    validateTarget = { packageName ->
                        currentCoroutineContext().ensureActive()
                        val current = applications.get(packageName)
                        if (current == null) throw app.xiangyue.phase.vision.VisualBlocked("applicationUnavailable")
                    },
                    checkpoint = { tasks.checkpoint(request.runId, request.toolCallId, it) },
                    progress = progress,
                    onBeforeGestures = { steps ->
                        val regions = buildGestureRegions(steps, pointRadiusPx)
                        accessibility.overlay.avoidTargets(regions)
                        showGestureIndicators(accessibility.overlay, steps)
                    },
                    onBeforeCapture = {
                        overlaySuppressed = true
                        accessibility.overlay.hideForCapture()
                        // 等待一帧提交，确保悬浮窗与落点层彻底离开合成缓冲再截屏。
                        delay(16L)
                    },
                    onAfterCapture = { thumb ->
                        overlaySuppressed = false
                        accessibility.overlay.onCaptureCompleted(thumb)
                        refreshOverlay()
                    },
                )
            } else {
                // 节点点击 / 滚动 / 输入：保持线卡在线，派发前先检查避让并亮起落点提示。
                if (request.action in setOf(ExecutionAction.CLICK_NODE, ExecutionAction.SCROLL, ExecutionAction.INPUT_TEXT)) {
                    val bounds = accessibility.driver.nodeBounds(request.target.snapshotId, request.target.nodeId)
                    if (bounds != null) {
                        accessibility.overlay.avoidTargets(
                            listOf(OverlayRect(bounds.left, bounds.top, bounds.right, bounds.bottom)),
                        )
                        showNodeActionIndicator(accessibility.overlay, request, bounds)
                        delay(120L)
                    }
                }
                // No implicit launch or switch: snapshot/package/window identity is checked by the driver.
                accessibility.driver.execute(request, target)
            }
        } finally { launching = false; overlaySuppressed = false; refreshOverlay() }
    }

    private suspend fun listApplications(request: ExecutionRequest): ExecutionResult {
        val all = try { applications.list() }
        catch (error: CancellationException) { throw error }
        catch (_: ApplicationListPermissionRequired) {
            return ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
                mapOf("reason" to "未授权获取应用列表，请在相月应用权限设置中允许后重试"), emptyList(), ChannelError.PERMISSION_REQUIRED)
        } catch (_: ApplicationCatalogRestricted) {
            return ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
                mapOf("reason" to "系统仅返回相月或基础系统包，应用列表访问受限，请检查应用列表权限"), emptyList(), ChannelError.PERMISSION_REQUIRED)
        } catch (_: Exception) {
            return ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
                mapOf("reason" to "应用列表暂不可读取，请检查系统的应用列表访问权限或稍后重试"), emptyList(), ChannelError.UNAVAILABLE)
        }
        val query = (request.arguments["query"] as? String ?: "").lowercase(java.util.Locale.ROOT)
        val offset = (request.arguments["offset"] as? Number)?.toLong() ?: 0L
        val limit = (request.arguments["limit"] as? Number)?.toInt() ?: 30
        val sort = request.arguments["sort"] as? String ?: "name"
        if (offset !in 0..Int.MAX_VALUE.toLong() || limit !in 1..50 || sort !in setOf("name", "installedAt", "size")) return NativeExecutionTasks.result(request.toolCallId, ExecutionStatus.FAILED, ChannelError.INVALID_ARGUMENTS)
        val filtered = ApplicationCatalog.sorted(all.filter { "${it.label} ${it.packageName}".lowercase(java.util.Locale.ROOT).contains(query) }, sort)
        val page = mutableListOf<Map<String, Any?>>()
        var bytes = 0
        for (app in filtered.drop(offset.toInt()).take(limit)) {
            val entry = ApplicationCatalog.details(app)
            val size = org.json.JSONObject(entry).toString().toByteArray(Charsets.UTF_8).size
            if (page.isNotEmpty() && bytes + size > 48 * 1024) break
            page.add(entry); bytes += size
        }
        return ExecutionResult(request.toolCallId, ExecutionStatus.SUCCEEDED,
            mapOf("applications" to page, "total" to filtered.size,
                "nextOffset" to if (offset + page.size < filtered.size) offset + page.size else null), emptyList())
    }

    private fun applicationUnavailable(request: ExecutionRequest) = ExecutionResult(request.toolCallId, ExecutionStatus.FAILED,
        mapOf("reason" to "目标应用不存在或已不可用", "reasonCode" to "applicationUnavailable"), emptyList(), ChannelError.UNAVAILABLE)

    override fun setTaskPanel(snapshot: TaskPanelSnapshot) {
        if (snapshot.runId != deviceRunId || !deviceActive) return
        val wasWaiting = panel.waitingForUser
        panel.update(snapshot)
        if (wasWaiting && !panel.waitingForUser) clearHandoffTarget()
        refreshOverlay()
    }

    private fun clearHandoffTarget() {
        clearPrivilegedSnapshotCache()
        PhaseAccessibilityService.instance?.driver?.clear()
        PhaseAccessibilityService.instance?.visual?.clear()
    }

    private fun continueFromPanel(runId: String, toolCallId: String) {
        if (resumed || !deviceActive || !panel.takeContinue(runId, toolCallId)) return
        clearHandoffTarget()
        refreshOverlay()
        scope.launch {
            try { withTimeout(2000) { flutter.continueRequested(runId, toolCallId) } }
            catch (_: Exception) { stopFromSystem(runId, "serviceStopped") }
        }
    }

    private fun submitFromPanel(runId: String, text: String) {
        val overlay = overlayHost.activeOrAttached() ?: return
        if (resumed || panel.runId != runId || panelSubmission != null ||
            context.getSystemService(KeyguardManager::class.java).isKeyguardLocked ||
            text.isBlank() || text.length > 16000) {
            overlay.inputFinished(text, "当前无法发送，请返回相月重试")
            return
        }
        val submission = PanelSubmission(runId)
        panelSubmission = submission
        if (tasks.contains(runId)) stopFromSystem(runId, "panelMessage")
        refreshOverlay()
        scope.launch {
            val error = try {
                withTimeout(60000) { flutter.messageRequested(runId, text) }
            } catch (_: TimeoutCancellationException) {
                cancelPanelSubmission()
                "发送超时，请返回相月查看"
            } catch (_: Exception) {
                cancelPanelSubmission()
                "任务通道暂不可用，请返回相月重试"
            }
            if (panelSubmission !== submission) return@launch
            panelSubmission = null
            // An accepted message remains accepted even if its new run was immediately stopped.
            (overlayHost.activeOrAttached() ?: overlay).inputFinished(text, error)
            if (resumed && panel.dismissFinished()) {
                overlayHost.dismissAll()
            }
            refreshOverlay()
        }
    }

    private fun cancelPanelSubmission() {
        val submission = panelSubmission ?: return
        if (submission.cancelled) return
        submission.cancelled = true
        send { flutter.stopRequested(submission.sourceRunId, "panelMessageCancelled") }
        submission.nextRunId?.let { if (tasks.contains(it)) stopFromSystem(it) }
    }

    private fun stopFromPanel(runId: String) {
        cancelPanelSubmission()
        stopFromSystem(runId)
        refreshOverlay()
    }

    fun refreshOverlay() {
        val id = panel.runId
        val locked = context.getSystemService(KeyguardManager::class.java).isKeyguardLocked
        if (id == null || resumed || locked || (!deviceActive && !panel.finished) || overlaySuppressed || launching) {
            overlayHost.hideAll()
            return
        }
        val resolved = overlayHost.resolveActive()
        if (resolved == null) {
            overlayHost.hideAll()
            return
        }
        val (overlay, mode) = resolved
        val pending = confirmation
        val resolvedPkg = pending?.targetPackageName
            ?: panel.snapshot?.targetPackageName
            ?: PhaseAccessibilityService.instance?.driver?.activePackage()?.takeIf { it != context.packageName }
            ?: lastMainScreenPackage?.takeIf { it != context.packageName }
        val resolvedAppName = panel.snapshot?.targetAppName
            ?: resolvedPkg?.let(::cachedAppLabel)
        try {
            overlay.show(
                id, panel.snapshot, pending, panel.finished, panel.continuing, panelSubmission != null,
                fallbackAppName = resolvedAppName,
                fallbackPackageName = resolvedPkg,
                finishedAt = panel.finishedAtMs,
                decide = { decision -> if (pending != null) decide(id, pending.toolCallId, decision) },
                stop = { stopFromPanel(id) },
                resume = { callId -> continueFromPanel(id, callId) },
                send = { text -> submitFromPanel(id, text) },
                open = {
                    if (panel.runId == id) {
                        openPhaseApp()
                    }
                },
                close = {
                    if (panelSubmission == null && panel.dismiss(id)) overlayHost.dismissAll()
                },
            )
        } catch (error: Exception) {
            Log.w("ExecutionCoordinator", "overlay show failed mode=$mode err=${error.javaClass.simpleName}")
            overlay.hide()
            if (mode == OverlayWindowMode.ACCESSIBILITY && activeMainScreenBackend == MainScreenBackend.ACCESSIBILITY) {
                if (deviceActive) stopFromSystem(id, "serviceStopped") else panel.clear()
            }
        }
    }

    /**
     * 将相月拉回前台：
     * 1. 拉起前保留悬浮窗挂载以维持 Android `BAL_ALLOW_VISIBLE_WINDOW` 豁免，待 MainActivity resume 后再收起/销毁；
     * 2. 依次尝试 AppTask.moveToFront、带后台启动豁免的 PendingIntent 与 startActivity；
     * 3. 若 140ms 后仍未进入前台（如国产 ROM 拦截后台弹出）且 Root/Shizuku 可用，走特权 `am start` 补救；
     * 4. 若无特权通道仍被系统拦截，保留悬浮卡并给 Toast 提示，避免无响应。
     */
    internal fun openPhaseApp() {
        val launchIntent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
            )
        }

        runCatching {
            val am = context.getSystemService(ActivityManager::class.java)
            am?.appTasks?.firstOrNull()?.moveToFront()
        }

        val sentPending = runCatching {
            val pending = PendingIntent.getActivity(
                context,
                4109,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val options = ActivityOptions.makeBasic()
                    .setPendingIntentBackgroundActivityStartMode(
                        ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED,
                    )
                    .toBundle()
                pending.send(context, 0, null, null, null, null, options)
            } else {
                pending.send()
            }
            true
        }.getOrDefault(false)

        if (!sentPending) {
            runCatching { context.startActivity(launchIntent) }
        }

        openAppJob?.cancel()
        openAppJob = scope.launch {
            delay(140L)
            if (resumed) return@launch
            val rootAvailable = rootDisplay.mainScreenAvailable()
            val shizukuAvailable = shizuku.mainScreenAvailable()
            if (rootAvailable || shizukuAvailable) {
                val commands = OverlayPermissionPolicy.bringToFrontCommands(
                    packageName = context.packageName,
                    activityName = MainActivity::class.java.name,
                )
                val backends = buildList {
                    if (rootAvailable) add(true)
                    if (shizukuAvailable) add(false)
                }
                outer@ for (rootBacked in backends) {
                    for (cmd in commands) {
                        val out = PrivilegedProcess.runDirectFromHost(
                            rootBacked = rootBacked,
                            command = cmd,
                            timeoutMs = 2500L,
                            maxStdoutBytes = 16 * 1024,
                        )
                        if (MainScreenDriver.isAmStartSuccess(out)) break@outer
                    }
                }
                repeat(10) {
                    if (resumed) return@launch
                    delay(50L)
                }
            } else {
                runCatching { context.startActivity(launchIntent) }
                delay(350L)
            }
            if (!resumed) {
                runCatching {
                    Toast.makeText(
                        context,
                        "系统拦截了后台弹出，请点击桌面或通知栏返回相月",
                        Toast.LENGTH_SHORT,
                    ).show()
                }
            }
        }
    }

    private suspend fun ensurePrivilegedOverlayReadyForRun() {
        val rootAvailable = rootDisplay.mainScreenAvailable()
        val shizukuAvailable = shizuku.mainScreenAvailable()
        if (!OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = PhaseAccessibilityService.instance != null,
                canDrawOverlays = overlayPermissions.canDrawOverlays(),
                rootAvailable = rootAvailable,
                shizukuAvailable = shizukuAvailable,
            )
        ) {
            return
        }
        val granted = withTimeoutOrNull(2500L) {
            overlayPermissions.ensureGrantedViaPrivileged(
                rootAvailable = rootAvailable,
                shizukuAvailable = shizukuAvailable,
            )
        } == true
        if (granted) {
            send { flutter.capabilityChanged(queryCapabilities()) }
        }
    }

    private fun requestPrivilegedOverlayGrantAsync() {
        val rootAvailable = rootDisplay.mainScreenAvailable()
        val shizukuAvailable = shizuku.mainScreenAvailable()
        if (!OverlayPermissionPolicy.shouldAttemptPrivilegedGrant(
                accessibilityConnected = PhaseAccessibilityService.instance != null,
                canDrawOverlays = overlayPermissions.canDrawOverlays(),
                rootAvailable = rootAvailable,
                shizukuAvailable = shizukuAvailable,
            )
        ) {
            return
        }
        scope.launch {
            val granted = overlayPermissions.ensureGrantedViaPrivileged(
                rootAvailable = rootAvailable,
                shizukuAvailable = shizukuAvailable,
            )
            if (granted) {
                send { flutter.capabilityChanged(queryCapabilities()) }
                refreshOverlay()
            }
        }
    }

    private fun showNodeActionIndicator(overlay: TaskOverlay, request: ExecutionRequest, bounds: Rect) {
        val dark = overlay.dark
        if (request.action == ExecutionAction.SCROLL) {
            val cx = bounds.exactCenterX()
            val span = (bounds.height() * 0.28f).coerceAtLeast(36f * context.resources.displayMetrics.density)
            val forward = request.arguments["direction"] == "forward"
            val y1 = if (forward) bounds.exactCenterY() + span else bounds.exactCenterY() - span
            val y2 = if (forward) bounds.exactCenterY() - span else bounds.exactCenterY() + span
            overlay.indicators.showSwipe(cx, y1, cx, y2, dark)
        } else {
            overlay.indicators.showTap(bounds.exactCenterX(), bounds.exactCenterY(), dark)
        }
    }

    private fun cachePrivilegedSnapshot(rawSnapshot: Any?) {
        val snapshot = rawSnapshot as? Map<*, *> ?: return
        val snapshotId = snapshot["snapshotId"] as? String ?: return
        val nodes = snapshot["nodes"] as? List<*> ?: return
        val parsed = HashMap<String, CachedPrivilegedNode>(nodes.size)
        for (entry in nodes) {
            val node = entry as? Map<*, *> ?: continue
            val id = node["id"] as? String ?: continue
            val rawBounds = node["bounds"] as? List<*> ?: continue
            if (rawBounds.size < 4) continue
            val l = (rawBounds[0] as? Number)?.toInt() ?: continue
            val t = (rawBounds[1] as? Number)?.toInt() ?: continue
            val r = (rawBounds[2] as? Number)?.toInt() ?: continue
            val b = (rawBounds[3] as? Number)?.toInt() ?: continue
            val label = (node["text"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                ?: (node["description"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            parsed[id] = CachedPrivilegedNode(Rect(l, t, r, b), label)
        }
        privilegedSnapshotId = snapshotId
        privilegedNodes = parsed
    }

    private fun clearPrivilegedSnapshotCache() {
        privilegedSnapshotId = null
        privilegedNodes = emptyMap()
    }

    private fun resolveNodeBounds(snapshotId: String?, nodeId: String?): Rect? {
        if (nodeId == null) return null
        PhaseAccessibilityService.instance?.driver?.nodeBounds(snapshotId, nodeId)?.let { return it }
        if (snapshotId != null && privilegedSnapshotId != null && snapshotId != privilegedSnapshotId) return null
        return privilegedNodes[nodeId]?.bounds
    }

    private fun resolveNodeLabel(snapshotId: String?, nodeId: String?): String? {
        if (nodeId == null) return null
        PhaseAccessibilityService.instance?.driver?.nodeLabel(snapshotId, nodeId)?.let { return it }
        if (snapshotId != null && privilegedSnapshotId != null && snapshotId != privilegedSnapshotId) return null
        return privilegedNodes[nodeId]?.label
    }

    private fun buildGestureRegions(steps: List<GestureStep>, radiusPx: Int): List<OverlayRect> =
        steps.mapNotNull { step ->
            val x = step.x?.roundToInt() ?: return@mapNotNull null
            val y = step.y?.roundToInt() ?: return@mapNotNull null
            if (step.type == "swipe" && step.endX != null && step.endY != null) {
                OverlayLayoutEngine.segmentRegion(x, y, step.endX.roundToInt(), step.endY.roundToInt(), radiusPx)
            } else {
                OverlayLayoutEngine.pointRegion(x, y, radiusPx)
            }
        }

    private fun resolvePrivilegedGestureSteps(arguments: Map<String, Any?>): List<GestureStep> = runCatching {
        val bounds = displayScreenBounds() ?: return@runCatching emptyList()
        val coordinates = GestureCoordinates.parse(arguments)
        val parsed = GesturePlan.parse(arguments["actions"])
        coordinates.toScreen(parsed, GestureBounds(bounds.left, bounds.top, bounds.right, bounds.bottom))
    }.getOrDefault(emptyList())

    private fun displayScreenBounds(): Rect? = runCatching {
        val display = context.getSystemService(DisplayManager::class.java)
            ?.getDisplay(Display.DEFAULT_DISPLAY)
            ?: return@runCatching null
        val size = Point()
        @Suppress("DEPRECATION")
        display.getRealSize(size)
        if (size.x > 0 && size.y > 0) Rect(0, 0, size.x, size.y) else null
    }.getOrNull()

    private fun showGestureIndicators(overlay: TaskOverlay, steps: List<GestureStep>) {
        val points = mutableListOf<Pair<Float, Float>>()
        val swipes = mutableListOf<SwipeIndicatorSegment>()
        for (step in steps) {
            val x = step.x?.toFloat() ?: continue
            val y = step.y?.toFloat() ?: continue
            if (step.type == "swipe" && step.endX != null && step.endY != null) {
                swipes.add(SwipeIndicatorSegment(x, y, step.endX.toFloat(), step.endY.toFloat()))
                if (steps.size > 1) points.add(x to y)
            } else {
                points.add(x to y)
            }
        }
        overlay.indicators.showGestureBatch(points, swipes, overlay.dark)
    }

    private fun cachedAppLabel(packageName: String): String? {
        appLabelCache[packageName]?.let { return it }
        val resolved = try {
            val info = context.packageManager.getApplicationInfo(packageName, 0)
            context.packageManager.getApplicationLabel(info).toString().trim().takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
        if (resolved != null) appLabelCache[packageName] = resolved
        return resolved
    }

    private fun decodeMiniThumbnail(path: String): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            null
        } else {
            val sample = (bounds.outWidth / 64).coerceAtLeast(1)
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            BitmapFactory.decodeFile(path, opts)
        }
    } catch (_: Exception) {
        null
    }

    fun accessibilityChanged() {
        send { flutter.capabilityChanged(queryCapabilities()) }
        requestPrivilegedOverlayGrantAsync()
        refreshOverlay()
    }
    fun networkChanged() { send { flutter.capabilityChanged(queryCapabilities()) } }
    fun interruptDevice(reason: String) {
        cancelPanelSubmission()
        // 无障碍服务断开时，若当前主屏由 Root 或 Shizuku 接管，则仅隐藏悬浮条而不打断任务。
        val shouldStop = deviceActive && !virtualDeviceActive &&
            (reason != "permissionRequired" ||
                (activeMainScreenBackend == MainScreenBackend.ACCESSIBILITY && resolveMainScreenBackend() == null))
        if (shouldStop) {
            deviceRunId?.let { stopFromSystem(it, reason) }
        }
        refreshOverlay()
    }
    fun windowChanged(packageName: String?) {
        // Navigation invalidates old node identities, not the logical agent run.
        PhaseAccessibilityService.instance?.driver?.invalidateForeground(packageName)
        if (panel.finished) refreshOverlay()
    }

    private fun send(block: suspend () -> Unit) {
        scope.launch {
            try { withTimeout(2000) { block() } } catch (_: Exception) {
                // No replay on reconnect. Missing business results are recovered from Drift.
            }
        }
    }
}
