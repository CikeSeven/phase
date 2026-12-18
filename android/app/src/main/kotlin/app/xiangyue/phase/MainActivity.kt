package app.xiangyue.phase

import io.flutter.embedding.android.FlutterActivity
import android.Manifest
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import app.xiangyue.phase.applications.ApplicationListPermission
import app.xiangyue.phase.execution.MessageNotificationCenter
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private val runtime get() = (application as PhaseApplication).runtime
    private var checkedStartupPermissions = false

    override fun onCreate(savedInstanceState: Bundle?) {
        checkedStartupPermissions = savedInstanceState?.getBoolean("startupPermissionsChecked") ?: false
        super.onCreate(savedInstanceState)
        runtime.coordinator.handleLaunchIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        runtime.coordinator.handleLaunchIntent(intent)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("startupPermissionsChecked", checkedStartupPermissions)
        super.onSaveInstanceState(outState)
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine = runtime.engine

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onResume() {
        super.onResume()
        runtime.coordinator.setup.attach(this)
        runtime.browser.attachActivity(this)
        runtime.mediaPlayer.attachActivity(this)
        runtime.commands.changed()
        runtime.coordinator.setActivityResumed(true)
        runtime.virtualDisplay.setActivityResumed(true)
        runtime.mediaPlayer.setActivityResumed(true)
        if (!checkedStartupPermissions) {
            // Set before dispatch: dismissing the permission dialog resumes this Activity again.
            checkedStartupPermissions = true
            val permissions = mutableListOf<String>()
            if (ApplicationListPermission(this).isRequired()) {
                permissions.add(ApplicationListPermission.PERMISSION)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                runtime.coordinator.notifications.shouldRequestOnLaunch()) {
                runtime.coordinator.notifications.markPostNotificationsRequested()
                permissions.add(Manifest.permission.POST_NOTIFICATIONS)
            }
            if (permissions.isNotEmpty()) {
                requestPermissions(
                    permissions.toTypedArray(),
                    MessageNotificationCenter.REQUEST_STARTUP_PERMISSIONS,
                )
            }
        }
    }

    override fun onPause() {
        runtime.mediaPlayer.setActivityResumed(false)
        runtime.virtualDisplay.setActivityResumed(false)
        runtime.coordinator.setActivityResumed(false)
        super.onPause()
    }

    override fun onDestroy() {
        runtime.mediaPlayer.detachActivity(this)
        runtime.coordinator.setup.detach(this)
        runtime.browser.detachActivity(this)
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        runtime.coordinator.setup.pickerResult(requestCode, resultCode, data)
        runtime.browser.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        runtime.coordinator.setup.permissionResult(requestCode, permissions, grantResults)
    }
}
