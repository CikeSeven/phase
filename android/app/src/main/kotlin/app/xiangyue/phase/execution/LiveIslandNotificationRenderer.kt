package app.xiangyue.phase.execution

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import androidx.annotation.RequiresApi
import app.xiangyue.phase.MainActivity
import app.xiangyue.phase.R
import app.xiangyue.phase.bridge.LiveIslandPhase
import app.xiangyue.phase.bridge.LiveIslandSegmentKind

/**
 * 厂商灵动岛扩展适配器接口。
 *
 * 第一期默认走 [NoOpLiveIslandVendorAdapter]（纯 Android 16+ 原生 Live Updates）；
 * 后续若通过小米焦点通知等开放平台审核，可在此注入 `miui.focus.param` 等私有扩展字段，
 * 业务状态机与通知生命周期无需改动。
 */
internal interface LiveIslandVendorAdapter {
    fun applyExtras(
        builder: Notification.Builder,
        model: LiveIslandRenderModel,
        isNight: Boolean,
    )
}

internal object NoOpLiveIslandVendorAdapter : LiveIslandVendorAdapter {
    override fun applyExtras(
        builder: Notification.Builder,
        model: LiveIslandRenderModel,
        isNight: Boolean,
    ) = Unit
}

/**
 * 将 [LiveIslandRenderModel] 渲染为符合 Android 16+ Live Updates 规范的原生通知。
 *
 * 职责边界：
 * - 输入：纯状态机产出的 [LiveIslandRenderModel] 与系统深浅色配置。
 * - 输出：满足升格条件的 [Notification]（弦上结单色小图标、茜色强调、ProgressStyle 分段针脚、
 *   短芯片词、锁屏脱敏公开版、确认安全边界按钮与划掉回调）。
 * - 副作用：无。
 */
internal class LiveIslandNotificationRenderer(
    private val context: Context,
    private val vendorAdapter: LiveIslandVendorAdapter = NoOpLiveIslandVendorAdapter,
) {
    @RequiresApi(36)
    fun build(model: LiveIslandRenderModel): Notification {
        val isNight = isNightMode(context)
        val channelId = if (model.shouldAlertOnce) {
            MessageNotificationCenter.ALERT_CHANNEL_ID
        } else {
            MessageNotificationCenter.LIVE_UPDATES_CHANNEL_ID
        }

        val openIntent = buildOpenConversationIntent(model.primaryConversationId)
        val dismissIntent = PendingIntent.getBroadcast(
            context,
            REQUEST_CODE_DISMISS,
            Intent(context, LiveIslandActionReceiver::class.java)
                .setAction(ExecutionService.ACTION_ISLAND_DISMISSED)
                .setData(Uri.Builder().scheme("phase-island").authority("dismiss").build()),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val accentColor = notificationAccentColor(model.phase)
        val iconRes = smallIconRes(model.phase)
        val publicVersion = Notification.Builder(context, channelId)
            .setSmallIcon(iconRes)
            .setColor(accentColor)
            .setContentTitle(model.publicText)
            .setOngoing(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .build()

        val builder = Notification.Builder(context, channelId)
            .setSmallIcon(iconRes)
            .setColor(accentColor)
            .setContentTitle(model.contentTitle)
            .setSubText(model.subText)
            .setContentText(model.contentText)
            .setContentIntent(openIntent)
            .setDeleteIntent(dismissIntent)
            .setOngoing(true)
            .setRequestPromotedOngoing(true)
            .setShortCriticalText(model.chipText)
            .setOnlyAlertOnce(!model.shouldAlertOnce)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setStyle(buildProgressStyle(model, isNight))

        for (action in model.actions.take(MAX_ACTIONS)) {
            builder.addAction(buildAction(action))
        }
        vendorAdapter.applyExtras(builder, model, isNight)
        return builder.build()
    }

    @RequiresApi(36)
    private fun buildProgressStyle(
        model: LiveIslandRenderModel,
        isNight: Boolean,
    ): Notification.ProgressStyle {
        val sourceSegments = model.segments.takeLast(MAX_SEGMENTS)
            .ifEmpty { listOf(LiveIslandSegmentKind.THINK) }

        val segments = mutableListOf<Notification.ProgressStyle.Segment>()
        var completedLength = 0
        for (kind in sourceSegments) {
            val length = segmentLength(kind)
            completedLength += length
            segments.add(
                Notification.ProgressStyle.Segment(length)
                    .setColor(segmentColor(kind, isNight)),
            )
        }

        val style = Notification.ProgressStyle()
            .setStyledByProgress(false)
            .setProgress(completedLength)

        if (model.marker != LiveIslandMarker.DONE_CHECK) {
            // 总长取「已完成步数 + 1」，结停在倒数第二格，尾部留空轨表达仍在推进。
            segments.add(
                Notification.ProgressStyle.Segment(TRAILING_TRACK_LENGTH)
                    .setColor(if (isNight) TRACK_DARK else TRACK_LIGHT),
            )
        }
        style.setProgressSegments(segments)

        when (model.marker) {
            LiveIslandMarker.DIAMOND -> {
                val iconRes = if (isNight) {
                    R.drawable.ic_progress_knot_dark
                } else {
                    R.drawable.ic_progress_knot_light
                }
                style.setProgressTrackerIcon(Icon.createWithResource(context, iconRes))
            }

            LiveIslandMarker.CONFIRM_POINT -> {
                val accent = if (isNight) ACCENT_DARK else ACCENT_LIGHT
                val iconRes = if (isNight) {
                    R.drawable.ic_progress_confirm_dark
                } else {
                    R.drawable.ic_progress_confirm_light
                }
                style.addProgressPoint(
                    Notification.ProgressStyle.Point(completedLength).setColor(accent),
                )
                style.setProgressTrackerIcon(Icon.createWithResource(context, iconRes))
            }

            LiveIslandMarker.DONE_CHECK -> {
                val iconRes = if (isNight) {
                    R.drawable.ic_progress_done_dark
                } else {
                    R.drawable.ic_progress_done_light
                }
                style.setProgressTrackerIcon(Icon.createWithResource(context, iconRes))
            }
        }
        return style
    }

    private fun buildAction(spec: LiveIslandActionSpec): Notification.Action {
        val pendingIntent = when (spec.kind) {
            LiveIslandActionKind.OPEN,
            LiveIslandActionKind.DETAIL,
            LiveIslandActionKind.VIEW,
            -> buildOpenConversationIntent(spec.conversationId)

            LiveIslandActionKind.STOP -> buildBroadcastActionIntent(
                action = ExecutionService.ACTION_ISLAND_STOP,
                runId = spec.runId,
                toolCallId = null,
                requestCode = REQUEST_CODE_STOP,
            )

            LiveIslandActionKind.NEXT -> buildBroadcastActionIntent(
                action = ExecutionService.ACTION_ISLAND_NEXT,
                runId = spec.runId,
                toolCallId = null,
                requestCode = REQUEST_CODE_NEXT,
            )

            LiveIslandActionKind.APPROVE -> buildBroadcastActionIntent(
                action = ExecutionService.ACTION_ISLAND_APPROVE,
                runId = spec.runId,
                toolCallId = spec.toolCallId,
                requestCode = REQUEST_CODE_APPROVE,
            )

            LiveIslandActionKind.REJECT -> buildBroadcastActionIntent(
                action = ExecutionService.ACTION_ISLAND_REJECT,
                runId = spec.runId,
                toolCallId = spec.toolCallId,
                requestCode = REQUEST_CODE_REJECT,
            )

            LiveIslandActionKind.TAKEOVER -> buildBroadcastActionIntent(
                action = ExecutionService.ACTION_ISLAND_TAKEOVER,
                runId = spec.runId,
                toolCallId = null,
                requestCode = REQUEST_CODE_TAKEOVER,
            )
        }

        val builder = Notification.Action.Builder(null, spec.label, pendingIntent)
        if (spec.authRequired && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAuthenticationRequired(true)
        }
        return builder.build()
    }

    private fun buildOpenConversationIntent(conversationId: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .setAction(MessageNotificationCenter.ACTION_OPEN_CONVERSATION)
            .setData(
                Uri.Builder()
                    .scheme("phase")
                    .authority("conversation")
                    .appendPath(conversationId)
                    .build(),
            )
            .putExtra(MessageNotificationCenter.EXTRA_CONVERSATION_ID, conversationId)
            .addFlags(
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_NEW_TASK,
            )
        return PendingIntent.getActivity(
            context,
            conversationId.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun buildBroadcastActionIntent(
        action: String,
        runId: String,
        toolCallId: String?,
        requestCode: Int,
    ): PendingIntent {
        val uriBuilder = Uri.Builder()
            .scheme("phase-island")
            .authority(action)
            .appendPath(runId)
        if (!toolCallId.isNullOrEmpty()) {
            uriBuilder.appendPath(toolCallId)
        }
        val intent = Intent(context, LiveIslandActionReceiver::class.java)
            .setAction(action)
            .setData(uriBuilder.build())
            .putExtra(ExecutionService.RUN_ID, runId)
            .apply {
                if (!toolCallId.isNullOrEmpty()) {
                    putExtra(ExecutionService.TOOL_CALL_ID, toolCallId)
                }
            }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        private const val MAX_ACTIONS = 3
        private const val MAX_SEGMENTS = 24
        private const val SHORT_SEGMENT_LENGTH = 10
        private const val LONG_SEGMENT_LENGTH = 20
        private const val TRAILING_TRACK_LENGTH = 15

        private const val REQUEST_CODE_DISMISS = 4201
        private const val REQUEST_CODE_STOP = 4202
        private const val REQUEST_CODE_NEXT = 4203
        private const val REQUEST_CODE_APPROVE = 4204
        private const val REQUEST_CODE_REJECT = 4205
        private const val REQUEST_CODE_TAKEOVER = 4206

        // 素绢（浅色）针脚与强调色值，与设计稿 02/03 严格一致。
        internal const val ACCENT_LIGHT = 0xFFB83A4B.toInt()
        internal const val READY_LIGHT = 0xFF2F5A2E.toInt()
        internal const val THINK_LIGHT = 0xFFD9A2A9.toInt()
        internal const val READ_LIGHT = 0xFFC98F97.toInt()
        internal const val ACT_LIGHT = 0xFF8C8476.toInt()
        internal const val EDIT_LIGHT = 0xFF1F2328.toInt()
        internal const val FAIL_LIGHT = 0xFF9C4F1E.toInt()
        internal const val TRACK_LIGHT = 0xFFE8DFCF.toInt()

        // 墨纸（深色）针脚与强调色值，与设计稿 03/04 严格一致。
        internal const val ACCENT_DARK = 0xFFE0707E.toInt()
        internal const val READY_DARK = 0xFFA9CF9B.toInt()
        internal const val THINK_DARK = 0xFF7A4D53.toInt()
        internal const val READ_DARK = 0xFF9A6A70.toInt()
        internal const val ACT_DARK = 0xFF8C8372.toInt()
        internal const val EDIT_DARK = 0xFFEFE8DA.toInt()
        internal const val FAIL_DARK = 0xFFF0A877.toInt()
        internal const val TRACK_DARK = 0xFF3A3328.toInt()

        /** 进行中取茜色，完成态切苔绿，与巧月语义色令牌一致并交由系统适配深浅背景。 */
        internal fun notificationAccentColor(phase: LiveIslandPhase): Int = when (phase) {
            LiveIslandPhase.COMPLETED -> READY_LIGHT
            LiveIslandPhase.FAILED -> FAIL_LIGHT
            LiveIslandPhase.THINKING,
            LiveIslandPhase.EXECUTING_TOOL,
            LiveIslandPhase.AWAITING_CONFIRMATION,
            LiveIslandPhase.OPERATING_DEVICE,
            -> ACCENT_LIGHT
        }

        /** 完成态切换为独立的苔绿弦上结资源，确保收起态胶囊（如 HyperOS 超级岛）同步刷新图标色。 */
        internal fun smallIconRes(phase: LiveIslandPhase): Int = when (phase) {
            LiveIslandPhase.COMPLETED -> R.drawable.ic_notification_knot_done
            LiveIslandPhase.FAILED,
            LiveIslandPhase.THINKING,
            LiveIslandPhase.EXECUTING_TOOL,
            LiveIslandPhase.AWAITING_CONFIRMATION,
            LiveIslandPhase.OPERATING_DEVICE,
            -> R.drawable.ic_notification_knot
        }

        internal fun isNightMode(context: Context): Boolean =
            (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
                Configuration.UI_MODE_NIGHT_YES

        internal fun segmentLength(kind: LiveIslandSegmentKind): Int = when (kind) {
            LiveIslandSegmentKind.THINK,
            LiveIslandSegmentKind.READ,
            -> SHORT_SEGMENT_LENGTH

            LiveIslandSegmentKind.ACT,
            LiveIslandSegmentKind.EDIT,
            LiveIslandSegmentKind.FAIL,
            -> LONG_SEGMENT_LENGTH
        }

        internal fun segmentColor(kind: LiveIslandSegmentKind, isNight: Boolean): Int = when (kind) {
            LiveIslandSegmentKind.THINK -> if (isNight) THINK_DARK else THINK_LIGHT
            LiveIslandSegmentKind.READ -> if (isNight) READ_DARK else READ_LIGHT
            LiveIslandSegmentKind.ACT -> if (isNight) ACT_DARK else ACT_LIGHT
            LiveIslandSegmentKind.EDIT -> if (isNight) EDIT_DARK else EDIT_LIGHT
            LiveIslandSegmentKind.FAIL -> if (isNight) FAIL_DARK else FAIL_LIGHT
        }
    }
}
