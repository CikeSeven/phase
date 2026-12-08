package app.xiangyue.phase

import android.app.Application
import app.xiangyue.phase.execution.ExecutionRuntime
import app.xiangyue.phase.nativecore.PhaseCoreNative

class PhaseApplication : Application() {
    // 单进程单引擎；服务/Activity 只获得同一个运行宿主，不重新调用 Dart main。
    val runtime: ExecutionRuntime by lazy {
        ExecutionRuntime(this).also { isRuntimeInitialized = true }
    }

    override fun onCreate() {
        super.onCreate()
        PhaseCoreNative.bootstrap(this)
        PhaseCoreNative.setNetworkChangeListener {
            // Only forward to ExecutionCoordinator if FlutterEngine runtime is already active.
            if (isRuntimeInitialized) {
                runtime.coordinator.networkChanged()
            }
        }
    }

    @Volatile
    internal var isRuntimeInitialized: Boolean = false
}
