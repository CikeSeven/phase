package app.xiangyue.phase.execution

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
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
    private lateinit var runtime: ExecutionRuntime
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val runOwners = linkedMapOf<String, Boolean>()
    private val processOwners = linkedMapOf<String, String>()
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var keepAliveJob: Job? = null
    private var activePhaseLabel: String? = null

    override fun onCreate() {
        super.onCreate()
        runtime = (application as PhaseApplication).runtime
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "任务执行", NotificationManager.IMPORTANCE_LOW),
            )
        }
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
        runOwners[id] = intent.getBooleanExtra(DEVICE_TASK, false)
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

    /** Updates the ongoing notification with a generic privacy-safe phase label. */
    fun updatePhase(phaseLabel: String?) {
        if (activePhaseLabel == phaseLabel) return
        activePhaseLabel = phaseLabel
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
        val count = runOwners.size + processOwners.size
        val stopIntent = Intent(this, ExecutionService::class.java)
            .setAction(ACTION_STOP_ALL)
            .setData(Uri.Builder().scheme("phase-task").authority("stop-all").build())
        val stop = PendingIntent.getService(
            this,
            0,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val bodyText = when {
            count > 1 -> "${count} 个会话任务正在运行"
            !activePhaseLabel.isNullOrBlank() -> "${activePhaseLabel} · 点按返回相月"
            else -> "点按返回相月，可随时停止任务"
        }
        builder.addAction(Notification.Action.Builder(null, "停止所有任务", stop).build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.setSmallIcon(R.drawable.ic_execution_notification)
            .setContentTitle("相月任务执行中")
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
        if (runOwners.isEmpty()) activePhaseLabel = null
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
            activePhaseLabel = null
            stopKeepAliveLoop()
            unregisterNetworkMonitor()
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
        registerNetworkMonitor()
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

    private fun registerNetworkMonitor() {
        if (networkCallback != null) return
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                runtime.coordinator.networkChanged()
            }
        }
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        val registered = runCatching { cm.registerNetworkCallback(request, callback) }.isSuccess
        if (registered) networkCallback = callback
    }

    private fun unregisterNetworkMonitor() {
        val callback = networkCallback ?: return
        networkCallback = null
        runCatching {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(callback)
        }
    }

    override fun onDestroy() {
        stopKeepAliveLoop()
        unregisterNetworkMonitor()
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
        const val CHANNEL_ID = "phase_execution"
        const val RUN_ID = "runId"
        const val DEVICE_TASK = "deviceTask"
        const val PROCESS_OWNER = "processOwner"
        const val TASK_LABEL = "taskLabel"
        private const val ACTION_STOP = "app.xiangyue.phase.STOP_EXECUTION"
        private const val ACTION_STOP_ALL = "app.xiangyue.phase.STOP_ALL_EXECUTION"
        private const val NOTIFICATION_ID = 4102
    }
}
