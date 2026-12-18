package app.xiangyue.phase.execution

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import app.xiangyue.phase.MainActivity
import app.xiangyue.phase.PhaseApplication
import app.xiangyue.phase.R
import kotlinx.coroutines.*

/**
 * User-visible foreground service shared by chat runs, device automation, and Linux tasks.
 *
 * Keeps CPU (`PARTIAL_WAKE_LOCK`), Wi-Fi (`WifiLock`), and active network monitoring alive while
 * runs execute in the background, and displays an immediate ongoing notification with live
 * privacy-safe phase status and one-tap stop control.
 */
class ExecutionService : Service() {
    internal data class RunEntry(
        val deviceTask: Boolean,
        val isChat: Boolean,
        var previewText: String? = null,
        var updatedAtMs: Long = 0L,
    )

    private lateinit var runtime: ExecutionRuntime
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val runOwners = linkedMapOf<String, RunEntry>()
    private val processOwners = linkedMapOf<String, String>()
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var keepAliveJob: Job? = null

    override fun onCreate() {
        super.onCreate()
        runtime = (application as PhaseApplication).runtime
        MessageNotificationCenter.ensureChannels(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP_ALL) {
            runOwners.keys.toList().forEach { runtime.coordinator.stopFromSystem(it) }
            processOwners.keys.toList().forEach { runtime.processes.stopFromSystem(it) }
            refreshOrStop(startId)
            return START_NOT_STICKY
        }
        val processOwner = intent?.getStringExtra(PROCESS_OWNER)
        if (processOwner != null) {
            if (intent.action == ACTION_STOP) {
                runtime.processes.stopFromSystem(processOwner)
                if (runOwners.containsKey(processOwner)) {
                    runtime.coordinator.stopFromSystem(processOwner)
                }
                stopSafelyIfIdle(startId)
                return START_NOT_STICKY
            }
            if (!runtime.processes.expectsStart(processOwner)) {
                stopSafelyIfIdle(startId)
                return START_NOT_STICKY
            }
            processOwners[processOwner] = intent.getStringExtra(TASK_LABEL) ?: "Linux 任务"
            try {
                updateForeground()
                runtime.processes.serviceStarted(this, processOwner)
            } catch (error: Exception) {
                Log.w(TAG, "startForeground failed for process err=${error.javaClass.simpleName}")
                runtime.processes.serviceFailed(processOwner)
                finishProcess(processOwner)
            }
            return START_NOT_STICKY
        }
        val id = intent?.getStringExtra(RUN_ID)
        if (id == null) {
            stopSafelyIfIdle(startId)
            return START_NOT_STICKY
        }
        if (intent.action == ACTION_STOP) {
            runtime.coordinator.stopFromSystem(id)
            if (processOwners.containsKey(id)) runtime.processes.stopFromSystem(id)
            stopSafelyIfIdle(startId)
            return START_NOT_STICKY
        }
        if (!runtime.coordinator.expectsStart(id)) {
            // An old start intent must not stop or relabel a newer task's service.
            stopSafelyIfIdle(startId)
            return START_NOT_STICKY
        }
        val existing = runOwners[id]
        val deviceTask = intent.getBooleanExtra(DEVICE_TASK, false) || existing?.deviceTask == true
        val isChat = intent.getBooleanExtra(IS_CHAT, false) || existing?.isChat == true
        runOwners[id] = existing?.copy(deviceTask = deviceTask, isChat = isChat)
            ?: RunEntry(deviceTask = deviceTask, isChat = isChat)
        try {
            updateForeground()
            if (!runtime.coordinator.serviceStarted(this, id)) finishTask(id)
        } catch (error: Exception) {
            Log.w(TAG, "startForeground failed for run err=${error.javaClass.simpleName}")
            runtime.coordinator.serviceFailed(id)
            finishTask(id)
        }
        return START_NOT_STICKY
    }

    /** Updates the ongoing single-line preview for an active run. */
    fun updateRunNotification(runId: String, previewText: String?) {
        val entry = runOwners[runId] ?: return
        val normalized = previewText?.trim()?.takeIf { it.isNotEmpty() }
        if (entry.previewText == normalized) return
        entry.previewText = normalized
        entry.updatedAtMs = System.currentTimeMillis()
        if (runOwners.isNotEmpty() || processOwners.isNotEmpty()) {
            runCatching {
                getSystemService(NotificationManager::class.java)
                    ?.notify(NOTIFICATION_ID, notification())
            }
        }
    }

    private fun notification(): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(
                Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP,
            ),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val stopIntent = Intent(this, ExecutionService::class.java)
            .setAction(ACTION_STOP_ALL)
            .setData(Uri.Builder().scheme("phase-task").authority("stop-all").build())
        val stop = PendingIntent.getService(
            this,
            0,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val bodyText = formatOngoingBody(runOwners.values, processOwners.values)
        builder.addAction(Notification.Action.Builder(null, "停止所有任务", stop).build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.setSmallIcon(R.drawable.ic_execution_notification)
            .setContentTitle(ONGOING_TITLE)
            .setContentText(bodyText)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }

    fun finishTask(id: String) {
        runOwners.remove(id)
        refreshOrStop()
    }

    fun finishProcess(owner: String) {
        processOwners.remove(owner)
        refreshOrStop()
    }

    private fun stopSafelyIfIdle(startId: Int) {
        if (runOwners.isNotEmpty() || processOwners.isNotEmpty()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // Android 8+ requires startForeground() before stopSelf() when launched via startForegroundService.
            runCatching {
                val value = notification()
                if (Build.VERSION.SDK_INT >= 34) {
                    startForeground(
                        NOTIFICATION_ID,
                        value,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, value)
                }
                stopForeground(STOP_FOREGROUND_REMOVE)
            }
        }
        stopSelf(startId)
    }

    private fun refreshOrStop(startId: Int? = null) {
        if (runOwners.isEmpty() && processOwners.isEmpty()) {
            stopKeepAliveLoop()
            if (startId != null) {
                stopSafelyIfIdle(startId)
            } else {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
            releaseLocks()
        } else {
            updateForeground()
        }
    }

    private fun updateForeground() {
        acquireLocks()
        startKeepAliveLoop()
        val value = notification()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, value, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, value)
        }
    }

    private fun acquireLocks() {
        runCatching {
            val lock = wakeLock ?: getSystemService(PowerManager::class.java)
                ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "phase:chat-runs")
                ?.apply { setReferenceCounted(false) }
                ?.also { wakeLock = it }
            // Renew with a bounded 10-minute lease so power monitors do not flag an unbounded lock.
            lock?.acquire(WAKELOCK_LEASE_MS)
        }
        runCatching {
            if (wifiLock?.isHeld == true) return@runCatching
            val wifi = applicationContext.getSystemService(WifiManager::class.java) ?: return@runCatching
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wifi.createWifiLock(mode, "phase:chat-wifi").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun releaseLocks() {
        runCatching { wakeLock?.takeIf { it.isHeld }?.release() }
        wakeLock = null
        runCatching { wifiLock?.takeIf { it.isHeld }?.release() }
        wifiLock = null
    }

    private fun startKeepAliveLoop() {
        if (keepAliveJob?.isActive == true) return
        keepAliveJob = serviceScope.launch {
            while (isActive && (runOwners.isNotEmpty() || processOwners.isNotEmpty())) {
                delay(LOCK_RENEWAL_INTERVAL_MS)
                if (runOwners.isNotEmpty() || processOwners.isNotEmpty()) {
                    acquireLocks()
                }
            }
        }
    }

    private fun stopKeepAliveLoop() {
        keepAliveJob?.cancel()
        keepAliveJob = null
    }

    override fun onDestroy() {
        stopKeepAliveLoop()
        serviceScope.cancel()
        runtime.processes.serviceStopped(this)
        runtime.coordinator.serviceDestroyed(this, runOwners.keys.toSet())
        releaseLocks()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val TAG = "ExecutionService"
        private const val WAKELOCK_LEASE_MS = 10L * 60L * 1000L
        private const val LOCK_RENEWAL_INTERVAL_MS = 60L * 1000L
        const val ONGOING_TITLE = "相月"
        const val ONGOING_GENERATING_TEXT = "消息生成中"
        const val CHANNEL_ID = MessageNotificationCenter.EXECUTION_CHANNEL_ID
        const val RUN_ID = "runId"
        const val DEVICE_TASK = "deviceTask"
        const val IS_CHAT = "isChat"
        const val PROCESS_OWNER = "processOwner"
        const val TASK_LABEL = "taskLabel"
        private const val ACTION_STOP = "app.xiangyue.phase.STOP_EXECUTION"
        private const val ACTION_STOP_ALL = "app.xiangyue.phase.STOP_ALL_EXECUTION"
        private const val NOTIFICATION_ID = 4102

        internal fun formatOngoingBody(
            runs: Collection<RunEntry>,
            processes: Collection<String>,
        ): String {
            val chatRuns = runs.filter { it.isChat }
            if (chatRuns.isNotEmpty()) {
                val latestPreview = chatRuns
                    .filter { !it.previewText.isNullOrBlank() }
                    .maxByOrNull { it.updatedAtMs }
                    ?.previewText
                return when {
                    !latestPreview.isNullOrBlank() -> latestPreview
                    chatRuns.size > 1 -> "${chatRuns.size} 条消息生成中"
                    else -> ONGOING_GENERATING_TEXT
                }
            }
            val total = runs.size + processes.size
            return when {
                processes.size == 1 && runs.isEmpty() -> processes.first()
                total > 1 -> "${total} 个后台任务运行中"
                else -> "后台任务运行中"
            }
        }
    }
}
