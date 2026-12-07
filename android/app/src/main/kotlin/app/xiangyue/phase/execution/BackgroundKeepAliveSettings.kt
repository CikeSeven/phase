package app.xiangyue.phase.execution

import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings

/**
 * Checks Android battery optimization exemption status and opens official Android / OEM
 * background keep-alive settings (battery unrestrict and autostart management).
 *
 * Input: application [Context] and host [Activity].
 * Output: boolean exemption status or launches the matching system settings screen.
 * Side effects: starts a system settings [Activity] via public Android / OEM intents.
 */
internal object BackgroundKeepAliveSettings {
    fun isIgnoringBatteryOptimizations(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val power = context.getSystemService(PowerManager::class.java) ?: return false
        return runCatching { power.isIgnoringBatteryOptimizations(context.packageName) }
            .getOrDefault(false)
    }

    fun openBatteryOptimization(activity: Activity, context: Context): Boolean {
        val pkgUri = Uri.parse("package:${context.packageName}")
        val candidates = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                add(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkgUri))
                add(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            }
            add(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri))
        }
        return launchFirstResolvable(activity, context, candidates)
    }

    fun openAutoStart(activity: Activity, context: Context): Boolean {
        val pkg = context.packageName
        val label = runCatching {
            context.applicationInfo.loadLabel(context.packageManager).toString()
        }.getOrDefault("相月")
        val oemCandidates = listOf(
            // Xiaomi / HyperOS / MIUI autostart & legacy powerkeeper
            componentIntent(
                "com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity",
            ),
            componentIntent(
                "com.miui.powerkeeper",
                "com.miui.powerkeeper.ui.HiddenAppsConfigActivity",
            ).apply {
                putExtra("package_name", pkg)
                putExtra("package_label", label)
            },
            // Huawei / Honor
            componentIntent(
                "com.huawei.systemmanager",
                "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            ),
            componentIntent(
                "com.huawei.systemmanager",
                "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity",
            ),
            // OPPO / OnePlus / Realme (ColorOS)
            componentIntent(
                "com.coloros.safecenter",
                "com.coloros.safecenter.permission.startup.StartupAppListActivity",
            ),
            componentIntent(
                "com.oplus.battery",
                "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity",
            ),
            // vivo / iQOO (OriginOS)
            componentIntent(
                "com.vivo.permissionmanager",
                "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
            ),
            componentIntent(
                "com.iqoo.secure",
                "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
            ),
            // Samsung OneUI
            componentIntent(
                "com.samsung.android.lool",
                "com.samsung.android.sm.battery.ui.BatteryActivity",
            ),
        )
        if (launchFirstResolvable(activity, context, oemCandidates)) return true
        return openBatteryOptimization(activity, context)
    }

    private fun componentIntent(pkg: String, cls: String): Intent =
        Intent().setComponent(ComponentName(pkg, cls))

    private fun launchFirstResolvable(
        activity: Activity,
        context: Context,
        candidates: List<Intent>,
    ): Boolean {
        val pm = context.packageManager
        for (intent in candidates) {
            val resolved = runCatching { pm.resolveActivity(intent, 0) }.getOrNull() ?: continue
            if (resolved.activityInfo?.exported == false) continue
            val started = runCatching {
                activity.startActivity(intent)
            }.isSuccess
            if (started) return true
        }
        return false
    }
}
