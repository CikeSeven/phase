package app.xiangyue.phase.shizuku

import android.app.UiAutomation
import android.graphics.Rect
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import android.view.Display
import app.xiangyue.phase.vision.GestureBatch
import app.xiangyue.phase.vision.GestureBounds
import app.xiangyue.phase.vision.GestureCoordinates
import app.xiangyue.phase.vision.GesturePlan
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

/**
 * Main-screen visual observation (`captureScreen`) and gesture batch execution (`performGestures`)
 * executed inside the privileged Root / Shizuku service.
 */
internal class MainScreenVisual(private val driver: MainScreenDriver) {
    private data class VisualWindow(
        val packageName: String,
        val windowId: Int,
        val bounds: Rect?,
        val rotation: Int,
    )

    suspend fun captureScreen(
        ownerId: String,
        output: ParcelFileDescriptor,
        checkpoint: suspend () -> Unit,
        onRawCaptured: () -> Unit = {},
    ): Map<String, Any?> = driver.withOptionalAutomation(allowCachedSkip = true) { automation ->
        captureWithAutomation(ownerId, automation, output, checkpoint, onRawCaptured)
    }

    suspend fun performGestures(
        ownerId: String,
        target: String,
        arguments: Map<String, Any?>,
        output: ParcelFileDescriptor,
        checkpoint: suspend () -> Unit,
        onRawCaptured: () -> Unit = {},
    ): Map<String, Any?> = driver.withOptionalAutomation(allowCachedSkip = true) { automation ->
        val coordinates = GestureCoordinates.parse(arguments)
        val parsed = GesturePlan.parse(arguments["actions"])
        val (_, initialWindowId, initialBounds, initialRot) = inspectForegroundWindow(
            ownerId = ownerId,
            automation = automation,
            requiredTarget = target,
            checkpoint = checkpoint,
        )
        val resolvedBounds = initialBounds ?: driver.displayBounds()
            ?: throw MainScreenBlocked("unavailable")
        val steps = coordinates.toScreen(
            parsed,
            GestureBounds(
                resolvedBounds.left,
                resolvedBounds.top,
                resolvedBounds.right,
                resolvedBounds.bottom,
            ),
        )
        val batch = GestureBatch {}
        var stepIndex = 0
        val accepted = try {
            batch.execute(
                steps = steps,
                validate = {
                    checkpoint()
                    val (livePkg, liveWinId, liveBounds, liveRot) = inspectForegroundWindow(
                        ownerId = ownerId,
                        automation = automation,
                        requiredTarget = target,
                        checkpoint = checkpoint,
                    )
                    if (livePkg != target ||
                        (initialWindowId >= 0 && liveWinId >= 0 && liveWinId != initialWindowId) ||
                        (initialBounds != null && liveBounds != null && liveBounds != initialBounds) ||
                        liveRot != initialRot
                    ) {
                        throw MainScreenBlocked("targetChanged")
                    }
                    val activeBounds = liveBounds ?: resolvedBounds
                    GestureBounds(
                        activeBounds.left,
                        activeBounds.top,
                        activeBounds.right,
                        activeBounds.bottom,
                    ).check(steps[stepIndex])
                    stepIndex++
                },
                dispatch = { step ->
                    InputInjector.gestureStep(Display.DEFAULT_DISPLAY, step, checkpoint)
                },
            )
        } catch (blocked: MainScreenBlocked) {
            val errCode = if (blocked.reason == "targetChanged") "targetChanged" else "executionFailed"
            return@withOptionalAutomation batch.state() + mapOf(
                "__failed__" to true,
                "__errorCode__" to errCode,
                "reason" to blocked.reason,
                "foregroundPackageName" to driver.runningMainPackage(checkpoint),
            )
        }
        if (!accepted) {
            return@withOptionalAutomation batch.state() + mapOf(
                "__failed__" to true,
                "__errorCode__" to "executionFailed",
                "reason" to "gestureRejected",
                "foregroundPackageName" to driver.runningMainPackage(checkpoint),
            )
        }
        delay(180L)
        try {
            val captured = captureWithAutomation(ownerId, automation, output, checkpoint, onRawCaptured)
            batch.state() + captured
        } catch (error: CancellationException) {
            throw error
        } catch (blocked: MainScreenBlocked) {
            batch.state() + mapOf(
                "observationError" to blocked.reason,
                "foregroundPackageName" to driver.runningMainPackage(checkpoint),
            )
        } catch (_: Exception) {
            batch.state() + mapOf(
                "observationError" to "screenshotFailed",
                "foregroundPackageName" to driver.runningMainPackage(checkpoint),
            )
        }
    }

    private suspend fun captureWithAutomation(
        ownerId: String,
        automation: UiAutomation?,
        output: ParcelFileDescriptor,
        checkpoint: suspend () -> Unit,
        onRawCaptured: () -> Unit = {},
    ): Map<String, Any?> {
        val t0 = SystemClock.uptimeMillis()
        checkpoint()
        val (target, windowId, bounds, rot) = inspectForegroundWindow(
            ownerId = ownerId,
            automation = automation,
            requiredTarget = null,
            checkpoint = checkpoint,
        )
        val t1 = SystemClock.uptimeMillis()
        val frame = MainScreenCapture.captureToFd(
            target = target,
            windowId = windowId,
            windowBounds = bounds,
            rotation = rot,
            output = output,
            checkpoint = checkpoint,
            onRawCaptured = onRawCaptured,
        )
        val t2 = SystemClock.uptimeMillis()
        val (afterTarget, afterWindowId, afterBounds, afterRot) = inspectForegroundWindow(
            ownerId = ownerId,
            automation = automation,
            requiredTarget = target,
            scanSensitive = false,
            checkpoint = checkpoint,
        )
        val t3 = SystemClock.uptimeMillis()
        Log.i(TAG, "captureScreen timing auto=${automation != null} fg1=${t1 - t0}ms cap=${t2 - t1}ms fg2=${t3 - t2}ms")
        if (afterTarget != target ||
            (windowId >= 0 && afterWindowId >= 0 && afterWindowId != windowId) ||
            (bounds != null && afterBounds != null && bounds != afterBounds) ||
            afterRot != rot
        ) {
            throw MainScreenBlocked("targetChanged")
        }
        return mapOf(
            "foregroundPackageName" to frame.packageName,
            "screenshot" to frame.metadata(),
        )
    }

    private suspend fun inspectForegroundWindow(
        ownerId: String,
        automation: UiAutomation?,
        requiredTarget: String?,
        scanSensitive: Boolean = true,
        checkpoint: suspend () -> Unit = {},
    ): VisualWindow {
        val rot = driver.rotation()
        if (automation != null) {
            val info = runCatching { driver.activeMainWindowInfo(automation) }.getOrNull()
            if (info != null) {
                val (windowId, bounds, root) = info
                try {
                    val pkg = root.packageName?.toString()?.takeIf { it.isNotBlank() }
                    if (pkg != null) {
                        if (requiredTarget != null && pkg != requiredTarget) {
                            throw MainScreenBlocked("targetChanged")
                        }
                        if (scanSensitive) {
                            val (_, cache) = MainScreenSnapshot.capture(
                                root = root,
                                target = pkg,
                                rotation = rot,
                                screenBoundsOverride = bounds.takeUnless { it.isEmpty },
                            )
                            driver.saveSnapshot(ownerId, cache)
                        }
                        return VisualWindow(pkg, windowId, bounds.takeUnless { it.isEmpty }, rot)
                    }
                } finally {
                    root.recycle()
                }
            }
        }
        val pkg = driver.runningMainPackage(checkpoint)?.takeIf { it.isNotBlank() }
            ?: throw MainScreenBlocked("unavailable")
        if (requiredTarget != null && pkg != requiredTarget) {
            throw MainScreenBlocked("targetChanged")
        }
        return VisualWindow(pkg, -1, driver.displayBounds(), rot)
    }

    companion object {
        private const val TAG = "MainScreenVisual"
    }
}
