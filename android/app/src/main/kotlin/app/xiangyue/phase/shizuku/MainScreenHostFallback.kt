package app.xiangyue.phase.shizuku

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Point
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.Display
import app.xiangyue.phase.bridge.ChannelError
import app.xiangyue.phase.bridge.ExecutionArtifact
import app.xiangyue.phase.bridge.ExecutionRequest
import app.xiangyue.phase.bridge.ExecutionResult
import app.xiangyue.phase.bridge.ExecutionStatus
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import java.io.File

/**
 * Direct-process fallback (`su -c` for Root, `IShizukuService.newProcess` for Shizuku) invoked
 * from [ShizukuDeviceHost] if the `app_process` UserService fails or times out on `open_app` or
 * `capture_screen`.
 *
 * Input: app [Context], backend flag, [ExecutionRequest], destination file / launch component.
 * Output: [ExecutionResult] with identical schema to [ShizukuDeviceService] main-screen actions.
 * Side effects: launches the target activity or captures a main-screen PNG into [imageFile].
 */
internal object MainScreenHostFallback {
    private const val TAG = "MainScreenHostFallback"
    private const val CAPTURE_TIMEOUT_MS = 6000L
    private const val DUMPSYS_TIMEOUT_MS = 2500L
    private const val OPEN_APP_WAIT_MS = 4500L

    suspend fun openAppDirect(
        rootBacked: Boolean,
        request: ExecutionRequest,
        target: String,
        componentFlat: String,
        checkpoint: suspend () -> Unit,
    ): ExecutionResult {
        val comp = ComponentName.unflattenFromString(componentFlat)
        if (comp == null || comp.packageName != target) {
            return ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to "应用启动目标与指定包名不一致", "reasonCode" to "targetChanged"),
                emptyList(),
                ChannelError.TARGET_CHANGED,
            )
        }
        val baseCmd = listOf(
            "/system/bin/am",
            "start",
            "-a",
            Intent.ACTION_MAIN,
            "-c",
            Intent.CATEGORY_LAUNCHER,
            "-n",
            componentFlat,
        )
        val commands = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            listOf(baseCmd + listOf("--display", "0"), baseCmd)
        } else {
            listOf(baseCmd)
        }
        var launched = false
        for (cmd in commands) {
            val out = PrivilegedProcess.runDirectFromHost(
                rootBacked = rootBacked,
                command = cmd,
                timeoutMs = 4000L,
                maxStdoutBytes = 64 * 1024,
                checkpoint = checkpoint,
            )
            if (MainScreenDriver.isAmStartSuccess(out)) {
                launched = true
                break
            }
            Log.w(TAG, "openAppDirect am failed exit=${out.exitCode} timedOut=${out.timedOut}")
        }
        if (!launched) {
            return ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to "launchDenied"),
                emptyList(),
                ChannelError.EXECUTION_FAILED,
            )
        }
        val deadline = SystemClock.uptimeMillis() + OPEN_APP_WAIT_MS
        while (SystemClock.uptimeMillis() < deadline) {
            checkpoint()
            if (foregroundPackageDirect(rootBacked, checkpoint) == target) {
                delay(200L)
                checkpoint()
                if (foregroundPackageDirect(rootBacked, checkpoint) == target) {
                    Log.i(TAG, "openAppDirect succeeded root=$rootBacked")
                    return ExecutionResult(
                        request.toolCallId,
                        ExecutionStatus.SUCCEEDED,
                        mapOf(
                            "packageName" to target,
                            "actionAccepted" to true,
                            "observationChanged" to true,
                        ),
                        emptyList(),
                    )
                }
            }
            delay(120L)
        }
        return ExecutionResult(
            request.toolCallId,
            ExecutionStatus.FAILED,
            mapOf(
                "packageName" to target,
                "actionAccepted" to true,
                "observationChanged" to false,
                "foregroundPackageName" to foregroundPackageDirect(rootBacked, checkpoint),
                "reason" to "等待应用进入前台超时，请重试",
            ),
            emptyList(),
            ChannelError.TIMEOUT,
        )
    }

    suspend fun captureScreenDirect(
        context: Context,
        rootBacked: Boolean,
        request: ExecutionRequest,
        imageFile: File,
        checkpoint: suspend () -> Unit,
        onScreenCaptured: () -> Unit = {},
    ): ExecutionResult {
        val t0 = SystemClock.uptimeMillis()
        var retained = false
        return try {
            checkpoint()
            val fgBefore = foregroundPackageDirect(rootBacked, checkpoint)
                ?: return ExecutionResult(
                    request.toolCallId,
                    ExecutionStatus.FAILED,
                    mapOf("reason" to "unavailable"),
                    emptyList(),
                    ChannelError.EXECUTION_FAILED,
                )
            val rot = defaultRotation(context)
            val bounds = defaultBounds(context)
            val capOut = PrivilegedProcess.runDirectFromHost(
                rootBacked = rootBacked,
                command = listOf("/system/bin/screencap", "-p"),
                timeoutMs = CAPTURE_TIMEOUT_MS,
                maxStdoutBytes = MainScreenCapture.MAX_RAW_PNG_BYTES,
                checkpoint = checkpoint,
            )
            val rawPng = MainScreenCapture.validateScreencapOutput(capOut)
            runCatching { onScreenCaptured() }
            val frame = MainScreenCapture.encodeScreenshotToFile(
                rawPng = rawPng,
                target = fgBefore,
                windowId = -1,
                windowBounds = bounds,
                rotation = rot,
                destination = imageFile,
                checkpoint = checkpoint,
            )
            val fgAfter = foregroundPackageDirect(rootBacked, checkpoint)
            if (fgAfter != null && fgAfter != fgBefore) {
                return ExecutionResult(
                    request.toolCallId,
                    ExecutionStatus.FAILED,
                    mapOf("reason" to "targetChanged", "foregroundPackageName" to fgAfter),
                    emptyList(),
                    ChannelError.TARGET_CHANGED,
                )
            }
            val size = imageFile.length()
            if (size !in 1..(4L * 1024 * 1024)) {
                return ExecutionResult(
                    request.toolCallId,
                    ExecutionStatus.FAILED,
                    mapOf("reason" to "screenshotFailed", "foregroundPackageName" to fgBefore),
                    emptyList(),
                    ChannelError.EXECUTION_FAILED,
                )
            }
            retained = true
            Log.i(TAG, "captureScreenDirect ok root=$rootBacked totalMs=${SystemClock.uptimeMillis() - t0} bytes=$size")
            ExecutionResult(
                request.toolCallId,
                ExecutionStatus.SUCCEEDED,
                mapOf(
                    "foregroundPackageName" to frame.packageName,
                    "screenshot" to frame.metadata(),
                ),
                listOf(
                    ExecutionArtifact(
                        imageFile.toURI().toString(),
                        "screen-${frame.id}.jpg",
                        size,
                        localPath = imageFile.path,
                    ),
                ),
            )
        } catch (error: CancellationException) {
            throw error
        } catch (blocked: MainScreenBlocked) {
            val err = when (blocked.reason) {
                "timeout" -> ChannelError.TIMEOUT
                "targetChanged" -> ChannelError.TARGET_CHANGED
                else -> ChannelError.EXECUTION_FAILED
            }
            ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to blocked.reason),
                emptyList(),
                err,
            )
        } catch (error: Exception) {
            Log.w(TAG, "captureScreenDirect exception err=${error.javaClass.simpleName}")
            ExecutionResult(
                request.toolCallId,
                ExecutionStatus.FAILED,
                mapOf("reason" to "screenshotFailed"),
                emptyList(),
                ChannelError.EXECUTION_FAILED,
            )
        } finally {
            if (!retained) imageFile.delete()
        }
    }

    private suspend fun foregroundPackageDirect(
        rootBacked: Boolean,
        checkpoint: suspend () -> Unit,
    ): String? {
        val out = PrivilegedProcess.runDirectFromHost(
            rootBacked = rootBacked,
            command = listOf("/system/bin/dumpsys", "activity", "activities"),
            timeoutMs = DUMPSYS_TIMEOUT_MS,
            maxStdoutBytes = 2 * 1024 * 1024,
            checkpoint = checkpoint,
        )
        if (out.timedOut || out.stdout.isEmpty()) return null
        return MainScreenDriver.parseResumedPackage(out.stdout.toString(Charsets.UTF_8))
    }

    private fun defaultRotation(context: Context): Int = runCatching {
        context.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: 0
    }.getOrDefault(0)

    private fun defaultBounds(context: Context): Rect? = runCatching {
        val display = context.getSystemService(DisplayManager::class.java)
            ?.getDisplay(Display.DEFAULT_DISPLAY)
            ?: return@runCatching null
        val size = Point()
        @Suppress("DEPRECATION")
        display.getRealSize(size)
        if (size.x > 0 && size.y > 0) Rect(0, 0, size.x, size.y) else null
    }.getOrNull()
}
