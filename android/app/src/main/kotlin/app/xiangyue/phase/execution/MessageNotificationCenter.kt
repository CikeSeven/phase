package app.xiangyue.phase.execution

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.util.Log
import app.xiangyue.phase.MainActivity
import app.xiangyue.phase.R
import app.xiangyue.phase.bridge.MessageNotificationKind
import app.xiangyue.phase.bridge.MessageNotificationPayload

internal data class PostedMessageAlert(
    val tag: String,
    val title: String,
    val subText: String,
    val body: String,
    val conversationId: String,
    val silent: Boolean,
    val includeRetryAction: Boolean = false,
)

/**
 * 纯决策状态机：管理后台消息通知的发送、按会话独立标记与多次重试去重。
 *
 * 与 Android [NotificationManager] 解耦，便于直接进行 JVM 单元测试。
 */
internal class MessageAlertDispatcher(
    private val post: (PostedMessageAlert) -> Unit,
    private val cancel: (tag: String) -> Unit,
) {
    private val failureAlertedRuns = mutableSetOf<String>()
    private val retryingConversationByRun = mutableMapOf<String, String>()

    fun dispatch(payload: MessageNotificationPayload, isForeground: Boolean) {
        if (isForeground) return
        val conversationId = payload.conversationId.trim()
        if (conversationId.isEmpty()) return
        val tag = conversationTag(conversationId)
        val title = payload.title.trim().ifEmpty { DEFAULT_CONVERSATION_TITLE }

        when (payload.kind) {
            MessageNotificationKind.COMPLETED -> {
                failureAlertedRuns.remove(payload.runId)
                retryingConversationByRun.remove(payload.runId)
                val body = payload.body.trim().ifEmpty { COMPLETED_FALLBACK_BODY }
                post(
                    PostedMessageAlert(
                        tag = tag,
                        title = title,
                        subText = SUBTEXT_COMPLETED,
                        body = body,
                        conversationId = conversationId,
                        silent = false,
                    ),
                )
            }

            MessageNotificationKind.RETRYING -> {
                // 多次自动重试仅在后台首次失败时弹窗提醒，后续重试静默跳过。
                if (!failureAlertedRuns.add(payload.runId)) return
                retryingConversationByRun[payload.runId] = conversationId
                val body = payload.body.trim().ifEmpty { FAILED_FALLBACK_BODY }
                post(
                    PostedMessageAlert(
                        tag = tag,
                        title = title,
                        subText = SUBTEXT_FAILED,
                        body = body,
                        conversationId = conversationId,
                        silent = false,
                    ),
                )
            }

            MessageNotificationKind.FAILED -> {
                val alreadyAlerted = !failureAlertedRuns.add(payload.runId)
                retryingConversationByRun.remove(payload.runId)
                val body = payload.body.trim().ifEmpty { FAILED_FALLBACK_BODY }
                post(
                    PostedMessageAlert(
                        tag = tag,
                        title = title,
                        subText = SUBTEXT_INTERRUPTED,
                        body = body,
                        conversationId = conversationId,
                        silent = alreadyAlerted,
                        includeRetryAction = true,
                    ),
                )
            }
        }
    }

    fun clearRun(runId: String, stoppedByUser: Boolean = false) {
        failureAlertedRuns.remove(runId)
        val retryingConversation = retryingConversationByRun.remove(runId)
        if (stoppedByUser && retryingConversation != null) {
            cancel(conversationTag(retryingConversation))
        }
    }

    fun clearConversation(conversationId: String) {
        val trimmed = conversationId.trim()
        if (trimmed.isEmpty()) return
        cancel(conversationTag(trimmed))
    }

    companion object {
        const val DEFAULT_CONVERSATION_TITLE = "新对话"
        const val COMPLETED_FALLBACK_BODY = "已生成新内容"
        const val FAILED_FALLBACK_BODY = "回复生成失败"
        const val SUBTEXT_COMPLETED = "回复完成"
        const val SUBTEXT_FAILED = "回复失败"
        const val SUBTEXT_INTERRUPTED = "回复未完成"

        fun conversationTag(conversationId: String): String = "conv:$conversationId"
    }
}

/**
 * 统一管理相月的通知通道、Android 13+ 通知权限与后台回复提醒通知。
 *
 * 职责边界：
 * - 输入：会话通知事件、前后台状态、权限请求触发。
 * - 输出：创建/检查双通道、拉起系统权限、按会话独立展示或清除后台弹出通知。
 * - 副作用：调用系统 [NotificationManager] 与读写本地权限申请标记。
 */
class MessageNotificationCenter(private val context: Context) {
    private val prefs by lazy {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    private val dispatcher = MessageAlertDispatcher(
        post = ::postAlertNotification,
        cancel = ::cancelAlertByTag,
    )

    fun ensureChannels() {
        ensureChannels(context)
    }

    fun isPostNotificationsGranted(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED

    fun hasRequestedPostNotifications(): Boolean =
        prefs.getBoolean(KEY_POST_NOTIFICATIONS_REQUESTED, false)

    fun markPostNotificationsRequested() {
        prefs.edit().putBoolean(KEY_POST_NOTIFICATIONS_REQUESTED, true).apply()
    }

    fun shouldRequestOnLaunch(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !isPostNotificationsGranted() &&
            !hasRequestedPostNotifications()

    fun canRequestInSettings(activity: Activity): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        if (isPostNotificationsGranted()) return false
        return !hasRequestedPostNotifications() ||
            activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)
    }

    fun areNotificationsAllowed(): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        if (!manager.areNotificationsEnabled() || !isPostNotificationsGranted()) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        ensureChannels()
        val executionEnabled =
            manager.getNotificationChannel(EXECUTION_CHANNEL_ID)?.importance !=
                NotificationManager.IMPORTANCE_NONE
        val alertEnabled =
            manager.getNotificationChannel(ALERT_CHANNEL_ID)?.importance !=
                NotificationManager.IMPORTANCE_NONE
        return executionEnabled && alertEnabled
    }

    fun isLiveUpdatesSupported(): Boolean = Build.VERSION.SDK_INT >= 36

    fun canPostLiveUpdates(): Boolean {
        if (Build.VERSION.SDK_INT < 36) return false
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        if (!manager.areNotificationsEnabled() || !isPostNotificationsGranted()) return false
        ensureChannels()
        val liveChannelEnabled =
            manager.getNotificationChannel(LIVE_UPDATES_CHANNEL_ID)?.importance !=
                NotificationManager.IMPORTANCE_NONE
        return liveChannelEnabled && manager.canPostPromotedNotifications()
    }

    fun notifyMessageEvent(payload: MessageNotificationPayload, isForeground: Boolean) {
        dispatcher.dispatch(payload, isForeground)
    }

    fun clearRun(runId: String, stoppedByUser: Boolean = false) {
        dispatcher.clearRun(runId, stoppedByUser)
    }

    fun clearConversation(conversationId: String) {
        dispatcher.clearConversation(conversationId)
    }

    private fun canPostAlerts(manager: NotificationManager): Boolean {
        if (!manager.areNotificationsEnabled() || !isPostNotificationsGranted()) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        ensureChannels()
        return manager.getNotificationChannel(ALERT_CHANNEL_ID)?.importance !=
            NotificationManager.IMPORTANCE_NONE
    }

    private fun postAlertNotification(alert: PostedMessageAlert) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (!canPostAlerts(manager)) return

        if (alert.silent) {
            // 仅在前一次重试失败通知仍在通知栏时原位静默更新，避免已滑掉后再次打扰。
            val existing = runCatching {
                manager.activeNotifications.any {
                    it.id == ALERT_NOTIFICATION_ID && it.tag == alert.tag
                }
            }.getOrDefault(false)
            if (!existing) return
        }

        val openIntent = Intent(context, MainActivity::class.java)
            .setAction(ACTION_OPEN_CONVERSATION)
            .setData(
                Uri.Builder()
                    .scheme("phase")
                    .authority("conversation")
                    .appendPath(alert.conversationId)
                    .build(),
            )
            .putExtra(EXTRA_CONVERSATION_ID, alert.conversationId)
            .addFlags(
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_NEW_TASK,
            )
        val contentIntent = PendingIntent.getActivity(
            context,
            alert.conversationId.hashCode(),
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, ALERT_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).apply {
                if (!alert.silent) {
                    setPriority(Notification.PRIORITY_HIGH)
                    setDefaults(Notification.DEFAULT_ALL)
                } else {
                    setPriority(Notification.PRIORITY_LOW)
                }
            }
        }

        val collapsedBody = alert.body
            .replace('\n', ' ')
            .replace(Regex("[ \\t]+"), " ")
            .trim()
        val iconColor = when (alert.subText) {
            MessageAlertDispatcher.SUBTEXT_COMPLETED -> LiveIslandNotificationRenderer.READY_LIGHT
            MessageAlertDispatcher.SUBTEXT_INTERRUPTED,
            MessageAlertDispatcher.SUBTEXT_FAILED,
            -> LiveIslandNotificationRenderer.FAIL_LIGHT
            else -> LiveIslandNotificationRenderer.ACCENT_LIGHT
        }
        builder.setSmallIcon(R.drawable.ic_notification_knot)
            .setColor(iconColor)
            .setContentTitle(alert.title)
            .setSubText(alert.subText)
            .setContentText(collapsedBody)
            .setContentIntent(contentIntent)
            .setAutoCancel(true)
            .setShowWhen(true)
            .setWhen(System.currentTimeMillis())
            .setOnlyAlertOnce(alert.silent)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)

        if (alert.includeRetryAction) {
            val retryIntent = Intent(context, MainActivity::class.java)
                .setAction(ACTION_RETRY_CONVERSATION)
                .setData(
                    Uri.Builder()
                        .scheme("phase")
                        .authority("retry")
                        .appendPath(alert.conversationId)
                        .build(),
                )
                .putExtra(EXTRA_CONVERSATION_ID, alert.conversationId)
                .addFlags(
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_NEW_TASK,
                )
            val retryPendingIntent = PendingIntent.getActivity(
                context,
                alert.conversationId.hashCode() xor 0x5A5A,
                retryIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(Notification.Action.Builder(null, "重试", retryPendingIntent).build())
            builder.addAction(Notification.Action.Builder(null, "打开", contentIntent).build())
        }

        if (alert.body.contains('\n') || alert.body.length > 18) {
            builder.setStyle(Notification.BigTextStyle().bigText(alert.body))
        }

        runCatching {
            manager.notify(alert.tag, ALERT_NOTIFICATION_ID, builder.build())
        }.onFailure { error ->
            Log.w(TAG, "post alert notification failed err=${error.javaClass.simpleName}")
        }
    }

    private fun cancelAlertByTag(tag: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        runCatching {
            manager.cancel(tag, ALERT_NOTIFICATION_ID)
        }
    }

    companion object {
        private const val TAG = "MessageNotifications"
        private const val PREFS_NAME = "phase_notification_prefs"
        private const val KEY_POST_NOTIFICATIONS_REQUESTED = "post_notifications_requested_once"

        const val EXECUTION_CHANNEL_ID = "phase_execution"
        const val LIVE_UPDATES_CHANNEL_ID = "phase_live_updates"
        const val ALERT_CHANNEL_ID = "phase_message_alerts"
        const val ALERT_NOTIFICATION_ID = 4103

        const val ACTION_OPEN_CONVERSATION = "app.xiangyue.phase.OPEN_CONVERSATION"
        const val ACTION_RETRY_CONVERSATION = "app.xiangyue.phase.RETRY_CONVERSATION"
        const val EXTRA_CONVERSATION_ID = "app.xiangyue.phase.extra.CONVERSATION_ID"

        const val REQUEST_NOTIFICATION_PERMISSION = 7412
        const val REQUEST_STARTUP_PERMISSIONS = 7413

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val executionChannel = NotificationChannel(
                EXECUTION_CHANNEL_ID,
                "消息生成状态",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "显示消息生成进度与后台运行状态"
                setShowBadge(false)
                setSound(null, null)
                enableVibration(false)
            }
            val alertChannel = NotificationChannel(
                ALERT_CHANNEL_ID,
                "消息回复提醒",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "应用处于后台时，弹出提醒消息生成完成或异常失败"
                setShowBadge(true)
                enableVibration(true)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            }
            val channels = mutableListOf(executionChannel, alertChannel)
            if (Build.VERSION.SDK_INT >= 36) {
                channels.add(
                    NotificationChannel(
                        LIVE_UPDATES_CHANNEL_ID,
                        "灵动岛实时动态",
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ).apply {
                        description = "离开相月后在状态栏芯片与实时动态区域展示进行中的 Agent 任务"
                        setShowBadge(false)
                        setSound(null, null)
                        enableVibration(false)
                        lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                    },
                )
            }
            manager.createNotificationChannels(channels)
        }
    }
}
