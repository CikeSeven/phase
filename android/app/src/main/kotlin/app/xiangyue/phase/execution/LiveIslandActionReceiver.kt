package app.xiangyue.phase.execution

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import app.xiangyue.phase.PhaseApplication
import app.xiangyue.phase.bridge.ConfirmationDecision

/**
 * 接收灵动岛实时动态通知上的动作按钮与划掉广播。
 *
 * 按钮动作走显式内部广播而非 `PendingIntent.getService`，避免应用在后台且
 * 前台服务已 detach（如完成态 4 秒停留期）时触发 Android 12+ 后台启动服务限制。
 */
class LiveIslandActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        val coordinator = (context.applicationContext as? PhaseApplication)
            ?.runtime
            ?.coordinator
            ?: return
        val runId = intent.getStringExtra(ExecutionService.RUN_ID)
        val toolCallId = intent.getStringExtra(ExecutionService.TOOL_CALL_ID)

        when (action) {
            ExecutionService.ACTION_ISLAND_STOP -> {
                if (!runId.isNullOrBlank()) {
                    coordinator.stopFromSystem(runId)
                }
            }

            ExecutionService.ACTION_ISLAND_NEXT -> {
                coordinator.cycleLiveIslandNext()
            }

            ExecutionService.ACTION_ISLAND_APPROVE -> {
                if (!runId.isNullOrBlank() && !toolCallId.isNullOrBlank()) {
                    coordinator.decideFromIsland(runId, toolCallId, ConfirmationDecision.APPROVE)
                }
            }

            ExecutionService.ACTION_ISLAND_REJECT -> {
                if (!runId.isNullOrBlank() && !toolCallId.isNullOrBlank()) {
                    coordinator.decideFromIsland(runId, toolCallId, ConfirmationDecision.REJECT)
                }
            }

            ExecutionService.ACTION_ISLAND_TAKEOVER -> {
                if (!runId.isNullOrBlank()) {
                    coordinator.takeoverFromIsland(runId)
                }
            }

            ExecutionService.ACTION_ISLAND_DISMISSED -> {
                coordinator.onLiveIslandDismissed()
            }
        }
    }
}
