package app.xiangyue.phase.execution

import android.content.Context
import app.xiangyue.phase.bridge.ExecutionFlutterApi
import app.xiangyue.phase.bridge.ExecutionHostApi
import app.xiangyue.phase.bridge.ExecutionSetupApi
import app.xiangyue.phase.bridge.browser.BrowserFlutterApi
import app.xiangyue.phase.bridge.browser.BrowserHostApi
import app.xiangyue.phase.bridge.commands.CommandChannelFlutterApi
import app.xiangyue.phase.bridge.commands.CommandChannelHostApi
import app.xiangyue.phase.bridge.display.VirtualDisplayFlutterApi
import app.xiangyue.phase.bridge.display.VirtualDisplayHostApi
import app.xiangyue.phase.bridge.media.MediaExtractHostApi
import app.xiangyue.phase.bridge.media.MediaPlayerFlutterApi
import app.xiangyue.phase.bridge.media.MediaPlayerHostApi
import app.xiangyue.phase.bridge.process.LinuxProcessFlutterApi
import app.xiangyue.phase.bridge.process.LinuxProcessHostApi
import app.xiangyue.phase.browser.BrowserPlatformViewFactory
import app.xiangyue.phase.browser.BrowserSessionHost
import app.xiangyue.phase.commands.CommandChannelHost
import app.xiangyue.phase.display.VirtualDisplayPreviewController
import app.xiangyue.phase.media.LocalMediaExtractorHost
import app.xiangyue.phase.media.LocalVideoPlayerHost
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
    val browser: BrowserSessionHost = BrowserSessionHost(
        context.applicationContext,
        BrowserFlutterApi(engine.dartExecutor.binaryMessenger),
    )
    val virtualDisplay: VirtualDisplayPreviewController = VirtualDisplayPreviewController(
        context = context.applicationContext,
        textures = engine.renderer,
        shizuku = coordinator.shizuku,
        rootDisplay = coordinator.rootDisplay,
        applications = coordinator.applications,
        overlayPermissions = coordinator.overlayPermissions,
        flutter = VirtualDisplayFlutterApi(engine.dartExecutor.binaryMessenger),
        openPhaseApp = coordinator::openPhaseApp,
    )
    val mediaPlayer: LocalVideoPlayerHost = LocalVideoPlayerHost(
        context = context.applicationContext,
        textures = engine.renderer,
        flutter = MediaPlayerFlutterApi(engine.dartExecutor.binaryMessenger),
    )
    val mediaExtractor: LocalMediaExtractorHost = LocalMediaExtractorHost(
        context = context.applicationContext,
    )

    init {
        CommandChannelHostApi.setUp(engine.dartExecutor.binaryMessenger, commands)
        LinuxProcessHostApi.setUp(engine.dartExecutor.binaryMessenger, processes)
        BrowserHostApi.setUp(engine.dartExecutor.binaryMessenger, browser)
        VirtualDisplayHostApi.setUp(engine.dartExecutor.binaryMessenger, virtualDisplay)
        MediaPlayerHostApi.setUp(engine.dartExecutor.binaryMessenger, mediaPlayer)
        MediaExtractHostApi.setUp(engine.dartExecutor.binaryMessenger, mediaExtractor)
        engine.platformViewsController.registry.registerViewFactory(
            BrowserPlatformViewFactory.VIEW_TYPE,
            BrowserPlatformViewFactory(browser),
        )
        ExecutionHostApi.setUp(engine.dartExecutor.binaryMessenger, coordinator)
        ExecutionSetupApi.setUp(engine.dartExecutor.binaryMessenger, coordinator.setup)
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }

    companion object {
        const val ENGINE_ID = "phase.execution"
    }
}
