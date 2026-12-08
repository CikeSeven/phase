package app.xiangyue.phase.execution

import android.content.Context
import app.xiangyue.phase.bridge.ExecutionFlutterApi
import app.xiangyue.phase.bridge.ExecutionHostApi
import app.xiangyue.phase.bridge.ExecutionSetupApi
import app.xiangyue.phase.bridge.browser.BrowserHostApi
import app.xiangyue.phase.bridge.commands.CommandChannelFlutterApi
import app.xiangyue.phase.bridge.commands.CommandChannelHostApi
import app.xiangyue.phase.bridge.process.LinuxProcessFlutterApi
import app.xiangyue.phase.bridge.process.LinuxProcessHostApi
import app.xiangyue.phase.browser.BrowserSessionHost
import app.xiangyue.phase.commands.CommandChannelHost
import app.xiangyue.phase.workspace.LinuxProcessHost
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

class ExecutionRuntime(context: Context) {
    val engine = FlutterEngine(context.applicationContext)
    val coordinator = ExecutionCoordinator(
        context.applicationContext,
        ExecutionFlutterApi(engine.dartExecutor.binaryMessenger),
    )

    val commands: CommandChannelHost = CommandChannelHost(
        context.applicationContext,
        CommandChannelFlutterApi(engine.dartExecutor.binaryMessenger),
        coordinator.shizuku,
        coordinator.rootDisplay,
    )
    val processes: LinuxProcessHost = LinuxProcessHost(
        context.applicationContext,
        LinuxProcessFlutterApi(engine.dartExecutor.binaryMessenger),
        bridgeServer = commands.bridgeServer,
        isRootEnabled = commands::isRootEnabled,
    ) { owner -> coordinator.externalOwnerStopped(owner) }
    val browser: BrowserSessionHost = BrowserSessionHost(context.applicationContext)

    init {
        CommandChannelHostApi.setUp(engine.dartExecutor.binaryMessenger, commands)
        LinuxProcessHostApi.setUp(engine.dartExecutor.binaryMessenger, processes)
        BrowserHostApi.setUp(engine.dartExecutor.binaryMessenger, browser)
        ExecutionHostApi.setUp(engine.dartExecutor.binaryMessenger, coordinator)
        ExecutionSetupApi.setUp(engine.dartExecutor.binaryMessenger, coordinator.setup)
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }

    companion object {
        const val ENGINE_ID = "phase.execution"
    }
}
