package app.xiangyue.phase.shizuku

import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.KeyguardManager
import android.app.PendingIntent
import android.app.TaskInfo
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.os.*
import android.os.Process
import android.util.Log
import android.view.*
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Privileged display operations, zero-copy live preview surface routing, and Android diagnostics
 * for the app process.
 *
 * - 实时预览通过 Binder 跨进程直传 App 端 `Surface`（IGraphicBufferProducer），由 SurfaceFlinger 直接零拷贝合成；
 * - 截图捕获使用 `ImageReader.OnImageAvailableListener` 事件唤醒，取到单帧后立即切回预览 Surface 再做 PNG 编码；
 * - 实时触控与导航按键经 `oneway` Binder + `InputInjector.injectAsync` 异步直投，不阻塞主线程或抢占主屏焦点。
 */
@androidx.annotation.Keep
class ShizukuDeviceService(private val context: Context) : IDeviceUserService.Stub() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val privileged by lazy {
        if (Process.myUid() == Process.SHELL_UID)
            context.createPackageContext("com.android.shell", Context.CONTEXT_IGNORE_SECURITY)
        else context
    }
    private val displays by lazy { privileged.getSystemService(DisplayManager::class.java) }
    private val activities by lazy { privileged.getSystemService(ActivityManager::class.java) }
    private val mainScreen by lazy { MainScreenDriver(privileged) }
    private val captureThread by lazy {
        HandlerThread("phase-vdisp-capture").apply { start() }
    }
    private val captureHandler by lazy { Handler(captureThread.looper) }
    private val owners = ConcurrentHashMap<String, Owner>()
    private val endedLock = Any()
    private val ended = LinkedHashSet<String>()
    private val jobs = ConcurrentHashMap<String, Job>()
    private val cancelled = ConcurrentHashMap.newKeySet<String>()
    private val lock = Any()
    private val taskDisplayId by lazy { TaskInfo::class.java.getField("displayId") }

    private class Owner(val client: IBinder, val death: IBinder.DeathRecipient) {
        val mutex = Mutex()
        val seen = mutableSetOf<String>()
        @Volatile var closed = false
        @Volatile var display: VirtualDisplay? = null
        @Volatile var idleReader: ImageReader? = null
        @Volatile var previewSurface: Surface? = null
        @Volatile var capturing: Boolean = false
        var screenshotId: String? = null
    }

    private class DeviceFault(val code: String) : Exception()

    private fun caller() { check(Binder.getCallingUid() == context.applicationInfo.uid) }

    private fun isKeyguardLocked(): Boolean = runCatching {
        privileged.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
    }.getOrDefault(false)

    override fun probe(): Bundle {
        caller()
        return Bundle().apply { putInt("uid", Process.myUid()); putString("revision", REVISION) }
    }

    override fun execute(request: Bundle, screenshot: ParcelFileDescriptor, callback: IDeviceCallback, client: IBinder) {
        try {
            caller()
            check(request.getLong("uid", -1) == Process.myUid().toLong())
            check(request.getString("revision") == REVISION)
        } catch (error: Exception) {
            screenshot.close()
            throw error
        }
        val ownerId = request.getString("owner").orEmpty()
        val callId = request.getString("call").orEmpty()
        val key = "$ownerId/$callId"
        val owner: Owner
        try {
            check(ID.matches(ownerId) && ID.matches(callId))
            synchronized(lock) {
                synchronized(endedLock) { check(ownerId !in ended) }
                owner = owners[ownerId] ?: run {
                    val death = IBinder.DeathRecipient { runCatching { releaseOwned(ownerId) } }
                    client.linkToDeath(death, 0)
                    Owner(client, death).also { owners[ownerId] = it }
                }
                check(owner.client == client && !owner.closed && owner.seen.add(callId))
            }
        } catch (error: Exception) {
            screenshot.close()
            throw error
        }
        val result = Bundle()
        val finished = AtomicBoolean(false)
        fun finish(cancelledBeforeStart: Boolean = false) {
            if (!finished.compareAndSet(false, true)) return
            if (cancelledBeforeStart) {
                result.putBoolean("cancelled", true)
                result.putString("error", "cancelled")
            }
            runCatching { screenshot.close() }
            jobs.remove(key)
            cancelled.remove(key)
            runCatching { callback.finished(result) }
        }
        val job = scope.launch(start = CoroutineStart.LAZY) {
            try {
                val timeoutMs = request.getLong("timeoutMs", 12000L).coerceIn(5000L, 35000L)
                withTimeout(timeoutMs) {
                    owner.mutex.withLock {
                        checkpoint(owner, key)
                        if (request.getString("scope") == "main") {
                            mainScreen.dispatch(
                                ownerId = ownerId,
                                request = request,
                                output = screenshot,
                                result = result,
                                onStage = { event -> runCatching { callback.stage(event) } },
                                checkpoint = { checkpoint(owner, key) },
                            )
                        } else {
                            dispatch(owner, key, request, screenshot, result) { event ->
                                runCatching { callback.stage(event) }
                            }
                            result.putBoolean("ok", true)
                        }
                    }
                }
            } catch (_: TimeoutCancellationException) {
                result.putString("error", "timeout")
            } catch (_: CancellationException) {
                result.putBoolean("cancelled", true)
                result.putString("error", "cancelled")
            } catch (error: DeviceFault) {
                result.putString("error", error.code)
            } catch (error: DisplayTextFault) {
                result.putString("error", error.code)
            } catch (_: SecurityException) {
                Log.w("ShizukuDeviceService", "execute denied scope=${request.getString("scope")} action=${request.getString("action")}")
                result.putString("error", "systemOperationDenied")
            } catch (error: Exception) {
                val trace = error.stackTrace.take(5).joinToString(" <- ") {
                    "${it.className.substringAfterLast('.')}.${it.methodName}:${it.lineNumber}"
                }
                Log.w("ShizukuDeviceService", "execute failed scope=${request.getString("scope")} action=${request.getString("action")} err=${error.javaClass.simpleName} at=$trace")
                result.putString("error", "deviceUnavailable")
            } finally {
                finish()
            }
        }
        jobs[key] = job
        // A lazy job cancelled before its body starts must still close the received FD.
        job.invokeOnCompletion { finish(cancelledBeforeStart = true) }
        job.start()
    }

    override fun attachPreviewSurface(ownerId: String, surface: Surface?): Bundle {
        caller()
        val reply = Bundle()
        if (!ID.matches(ownerId)) {
            runCatching { surface?.release() }
            return reply.apply { putBoolean("ok", false); putString("error", "invalidArguments") }
        }
        var staleToRelease: Surface? = null
        try {
            synchronized(lock) {
                val owner = owners[ownerId]
                val display = owner?.display
                if (owner == null || owner.closed || display == null || !display.display.isValid) {
                    runCatching { surface?.release() }
                    return reply.apply { putBoolean("ok", false); putString("error", "displayMissing") }
                }
                val previous = owner.previewSurface
                if (surface == null) {
                    owner.previewSurface = null
                    staleToRelease = previous
                    // 隐藏/最小化预览时切回轻量保活 Surface，避免 SurfaceFlinger 继续渲染到不可见消费者。
                    if (!owner.capturing) {
                        runCatching { display.surface = owner.idleReader?.surface }
                    }
                    reply.putBoolean("ok", true)
                    reply.putBoolean("detached", true)
                } else {
                    if (!surface.isValid) {
                        runCatching { surface.release() }
                        return reply.apply { putBoolean("ok", false); putString("error", "invalidSurface") }
                    }
                    if (!owner.capturing) {
                        try {
                            display.surface = surface
                        } catch (_: Exception) {
                            runCatching { surface.release() }
                            runCatching { display.surface = owner.idleReader?.surface }
                            return reply.apply { putBoolean("ok", false); putString("error", "surfaceAttachFailed") }
                        }
                    }
                    owner.previewSurface = surface
                    if (previous !== surface) staleToRelease = previous
                    reply.putBoolean("ok", true)
                    reply.putInt("displayId", display.display.displayId)
                    reply.putInt("width", WIDTH)
                    reply.putInt("height", HEIGHT)
                }
            }
        } finally {
            runCatching { staleToRelease?.release() }
        }
        return reply
    }

    override fun ensureInteractiveDisplay(ownerId: String, packageName: String, client: IBinder): Bundle {
        caller()
        val reply = Bundle()
        if (!ID.matches(ownerId) || !PACKAGE.matches(packageName)) {
            return reply.apply { putBoolean("ok", false); putString("error", "invalidArguments") }
        }
        if (isKeyguardLocked()) {
            return reply.apply { putBoolean("ok", false); putString("error", "locked") }
        }
        val owner: Owner
        try {
            synchronized(lock) {
                synchronized(endedLock) {
                    if (ownerId in ended) {
                        return reply.apply { putBoolean("ok", false); putString("error", "cancelled") }
                    }
                }
                owner = owners[ownerId] ?: run {
                    val death = IBinder.DeathRecipient { runCatching { releaseOwned(ownerId) } }
                    client.linkToDeath(death, 0)
                    Owner(client, death).also { owners[ownerId] = it }
                }
                if (owner.client != client || owner.closed) {
                    return reply.apply { putBoolean("ok", false); putString("error", "cancelled") }
                }
            }
            create(owner)
            val display = managed(owner).display
            if (!display.isValid || display.displayId <= Display.DEFAULT_DISPLAY) {
                return reply.apply { putBoolean("ok", false); putString("error", "displayMissing") }
            }
            val intent = privileged.packageManager.getLaunchIntentForPackage(packageName)
                ?: return reply.apply { putBoolean("ok", false); putString("error", "notLaunchable") }
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
            val options = ActivityOptions.makeBasic().apply { launchDisplayId = display.displayId }
            var pending: PendingIntent? = null
            try {
                val launch = PendingIntent.getActivity(
                    privileged.createDisplayContext(display),
                    display.displayId,
                    intent,
                    PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE,
                )
                pending = launch
                owner.screenshotId = null
                launch.send(privileged, 0, null, null, null, null, options.toBundle())
            } finally {
                pending?.let { runCatching { it.cancel() } }
            }
            reply.putBoolean("ok", true)
            reply.putInt("displayId", display.displayId)
            reply.putInt("width", WIDTH)
            reply.putInt("height", HEIGHT)
            reply.putString("packageName", packageName)
        } catch (error: DeviceFault) {
            reply.putBoolean("ok", false)
            reply.putString("error", error.code)
        } catch (_: SecurityException) {
            reply.putBoolean("ok", false)
            reply.putString("error", "launchDenied")
        } catch (_: PendingIntent.CanceledException) {
            reply.putBoolean("ok", false)
            reply.putString("error", "launchCancelled")
        } catch (_: Exception) {
            reply.putBoolean("ok", false)
            reply.putString("error", "deviceUnavailable")
        }
        return reply
    }

    override fun injectTouch(ownerId: String, event: MotionEvent) {
        try {
            caller()
            if (!ID.matches(ownerId) || isKeyguardLocked()) return
            val display = synchronized(lock) {
                val owner = owners[ownerId] ?: return
                if (owner.closed) return
                owner.display?.display
            } ?: return
            if (!display.isValid || display.displayId <= Display.DEFAULT_DISPLAY) return
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            InputInjector.injectAsync(event, display.displayId)
        } catch (_: Exception) {
            // oneway 通道吞掉瞬态竞态，避免污染客户端调用流。
        } finally {
            runCatching { event.recycle() }
        }
    }

    override fun injectKey(ownerId: String, keyCode: Int) {
        try {
            caller()
            if (!ID.matches(ownerId) || keyCode !in INTERACTIVE_KEYS || isKeyguardLocked()) return
            val display = synchronized(lock) {
                val owner = owners[ownerId] ?: return
                if (owner.closed) return
                owner.display?.display
            } ?: return
            if (!display.isValid || display.displayId <= Display.DEFAULT_DISPLAY) return
            val now = SystemClock.uptimeMillis()
            val down = KeyEvent(
                now,
                now,
                KeyEvent.ACTION_DOWN,
                keyCode,
                0,
                0,
                KeyCharacterMap.VIRTUAL_KEYBOARD,
                0,
                0,
                InputDevice.SOURCE_KEYBOARD,
            )
            val up = KeyEvent(
                now,
                now + 12L,
                KeyEvent.ACTION_UP,
                keyCode,
                0,
                0,
                KeyCharacterMap.VIRTUAL_KEYBOARD,
                0,
                0,
                InputDevice.SOURCE_KEYBOARD,
            )
            InputInjector.injectAsync(down, display.displayId)
            InputInjector.injectAsync(up, display.displayId)
        } catch (_: Exception) {
            // 忽略 oneway 瞬态错误。
        }
    }

    private suspend fun checkpoint(owner: Owner, key: String) {
        currentCoroutineContext().ensureActive()
        if (owner.closed || key in cancelled) throw CancellationException()
        if (isKeyguardLocked()) throw DeviceFault("locked")
    }

    private fun managed(owner: Owner): VirtualDisplay = owner.display ?: throw DeviceFault("displayMissing")

    private fun foreground(owner: Owner, target: String) {
        val id = managed(owner).display.displayId
        @Suppress("DEPRECATION")
        val task = activities.getRunningTasks(100).firstOrNull { taskDisplayId.getInt(it) == id }
        if (task?.topActivity?.packageName != target) throw DeviceFault("displayTargetChanged")
    }

    private fun restoreActiveSurfaceLocked(owner: Owner) {
        val display = owner.display ?: return
        val preview = owner.previewSurface
        if (preview != null && preview.isValid) {
            val attached = runCatching { display.surface = preview }.isSuccess
            if (attached) return
            owner.previewSurface = null
            runCatching { preview.release() }
        }
        runCatching { display.surface = owner.idleReader?.surface }
    }

    private fun create(owner: Owner) {
        if (owner.display != null) return
        // 单缓冲轻量保活 ImageReader：无预览或预览不可见时保持 VirtualDisplay 为 STATE_ON 且最小化显存占用。
        val idle = ImageReader.newInstance(WIDTH, HEIGHT, PixelFormat.RGBA_8888, 1)
        try {
            // Required system flags must exist; never silently create a main-focus display on an older ROM.
            // Do not request SECURE: protected content must remain protected by Android.
            val flags = try {
                listOf(
                    "PUBLIC", "OWN_CONTENT_ONLY", "SUPPORTS_TOUCH", "DESTROY_CONTENT_ON_REMOVAL",
                    "TRUSTED", "OWN_FOCUS", "STEAL_TOP_FOCUS_DISABLED",
                ).fold(0) { bits, name ->
                    bits or DisplayManager::class.java.getDeclaredField("VIRTUAL_DISPLAY_FLAG_$name").getInt(null)
                }
            } catch (_: ReflectiveOperationException) {
                throw DeviceFault("displayUnsupported")
            }
            val display = displays.createVirtualDisplay("相月虚拟屏", WIDTH, HEIGHT, 320, idle.surface, flags)
            if (display.display.displayId <= Display.DEFAULT_DISPLAY) {
                display.release()
                throw DeviceFault("deviceUnavailable")
            }
            synchronized(lock) {
                if (owner.closed) {
                    display.release()
                    throw CancellationException()
                }
                owner.idleReader = idle
                owner.display = display
                restoreActiveSurfaceLocked(owner)
            }
        } catch (error: Exception) {
            idle.close()
            throw error
        }
    }

    private suspend fun launch(owner: Owner, key: String, target: String, result: Bundle) {
        var pending: PendingIntent? = null
        try {
            val intent = privileged.packageManager.getLaunchIntentForPackage(target)
                ?: throw DeviceFault("notLaunchable")
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
            val display = managed(owner).display
            if (!display.isValid || display.displayId <= Display.DEFAULT_DISPLAY) throw DeviceFault("displayMissing")
            val options = ActivityOptions.makeBasic().apply { launchDisplayId = display.displayId }
            // A Shizuku UserService is not an ActivityManager-attached app process.
            // PendingIntent avoids Context.startActivity's application-thread caller check.
            val launch = PendingIntent.getActivity(
                privileged.createDisplayContext(display), display.displayId, intent,
                PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE,
            )
            pending = launch
            checkpoint(owner, key)
            owner.screenshotId = null
            result.putBoolean("actionDispatched", true)
            launch.send(privileged, 0, null, null, null, null, options.toBundle())
            result.putBoolean("actionAccepted", true)
        } catch (_: SecurityException) {
            result.putBoolean("actionAccepted", false)
            throw DeviceFault("launchDenied")
        } catch (_: PendingIntent.CanceledException) {
            result.putBoolean("actionAccepted", false)
            throw DeviceFault("launchCancelled")
        } finally {
            // Do not leave a reusable launch token after cancellation or a rejected send.
            pending?.let { runCatching { it.cancel() } }
        }
    }

    private suspend fun dispatch(
        owner: Owner,
        key: String,
        request: Bundle,
        output: ParcelFileDescriptor,
        result: Bundle,
        onStage: (String) -> Unit,
    ) {
        val action = request.getString("action") ?: throw DeviceFault("invalidArguments")
        val target = request.getString("packageName").orEmpty()
        if (action == "close") {
            closeDisplay(owner)
            result.putBoolean("released", true)
            return
        }
        if (!PACKAGE.matches(target)) throw DeviceFault("invalidArguments")
        if (action !in setOf("launch", "capture", "tap", "swipe", "key", "text")) throw DeviceFault("invalidArguments")
        if (action == "launch") create(owner) else managed(owner)
        val currentDisplayId = managed(owner).display.displayId
        result.putInt("displayId", currentDisplayId)
        result.putString("packageName", target)
        if (action == "launch") {
            // 虚拟屏创建完成瞬间即通知宿主，以便实时预览在应用启动动画阶段即完成零拷贝挂接。
            onStage("displayReady:$currentDisplayId:$target")
        }
        if (action != "launch") foreground(owner, target)
        if (action !in setOf("launch", "capture")) {
            if (owner.screenshotId == null || request.getString("screenshotId") != owner.screenshotId)
                throw DeviceFault("staleScreenshot")
        }
        suspend fun beforeInput() {
            checkpoint(owner, key)
            foreground(owner, target)
            result.putBoolean("actionDispatched", true)
        }
        when (action) {
            "launch" -> {
                launch(owner, key, target, result)
                val deadline = SystemClock.uptimeMillis() + 4000
                while (true) {
                    checkpoint(owner, key)
                    try {
                        foreground(owner, target)
                        break
                    } catch (error: DeviceFault) {
                        if (SystemClock.uptimeMillis() >= deadline) throw error
                        delay(100)
                    }
                }
                delay(250)
            }
            "tap", "swipe" -> {
                fun coordinate(name: String, maximum: Int): Int {
                    if (!request.containsKey(name)) throw DeviceFault("invalidArguments")
                    val value = request.getInt(name, -1)
                    if (value !in 0 until maximum) throw DeviceFault("invalidArguments")
                    return value
                }
                val x = coordinate("x", WIDTH)
                val y = coordinate("y", HEIGHT)
                val endX = if (action == "swipe") coordinate("endX", WIDTH) else x
                val endY = if (action == "swipe") coordinate("endY", HEIGHT) else y
                val duration = if (action == "swipe") request.getInt("durationMs", 400) else 60
                if (duration !in 50..2000) throw DeviceFault("invalidArguments")
                owner.screenshotId = null
                beforeInput()
                gesture(owner, key, x, y, endX, endY, duration) { beforeInput() }
                result.putBoolean("actionAccepted", true)
            }
            "text" -> {
                val text = request.getString("text").orEmpty()
                if (text.isEmpty() || text.length > 500 || '\u0000' in text) throw DeviceFault("invalidArguments")
                DisplayTextInput.insert(
                    privileged, managed(owner).display, target, text, result,
                    validate = { checkpoint(owner, key); foreground(owner, target) },
                    beforeDispatch = { owner.screenshotId = null },
                )
            }
            "key" -> {
                val code = KEYS[request.getString("key")] ?: throw DeviceFault("invalidArguments")
                val now = SystemClock.uptimeMillis()
                val events = arrayOf(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0), KeyEvent(now, now, KeyEvent.ACTION_UP, code, 0))
                owner.screenshotId = null
                val held = linkedMapOf<Int, KeyEvent>()
                try {
                    for (event in events) {
                        beforeInput()
                        val tick = SystemClock.uptimeMillis()
                        val downTime = held[event.keyCode]?.downTime ?: tick
                        val value = KeyEvent(
                            downTime, tick, event.action, event.keyCode, 0, event.metaState,
                            KeyCharacterMap.VIRTUAL_KEYBOARD, event.scanCode, event.flags, InputDevice.SOURCE_KEYBOARD,
                        )
                        inject(owner, value)
                        if (value.action == KeyEvent.ACTION_DOWN) held[value.keyCode] = value else held.remove(value.keyCode)
                        delay(4)
                    }
                } finally {
                    held.values.toList().asReversed().forEach { event ->
                        runCatching { inject(owner, KeyEvent.changeAction(event, KeyEvent.ACTION_UP)) }
                    }
                }
                result.putBoolean("actionAccepted", true)
            }
        }
        if (action != "capture") delay(180)
        try {
            checkpoint(owner, key)
            foreground(owner, target)
            capture(owner, key, target, output, result)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            owner.screenshotId = null
            if (action == "capture") throw error
            result.putString("observationError", (error as? DeviceFault)?.code ?: "screenshotFailed")
        }
    }

    private suspend fun gesture(owner: Owner, key: String, x: Int, y: Int, endX: Int, endY: Int, duration: Int, validate: suspend () -> Unit) {
        val down = SystemClock.uptimeMillis()
        var pressed = false
        fun send(action: Int, px: Float, py: Float) {
            val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, px, py, 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            try { inject(owner, event) } finally { event.recycle() }
        }
        try {
            send(MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat())
            pressed = true
            val steps = (duration / 16).coerceAtLeast(1)
            for (step in 1..steps) {
                delay((duration / steps).toLong())
                checkpoint(owner, key)
                validate()
                val fraction = step.toFloat() / steps
                if (step < steps) send(MotionEvent.ACTION_MOVE, x + (endX - x) * fraction, y + (endY - y) * fraction)
            }
            send(MotionEvent.ACTION_UP, endX.toFloat(), endY.toFloat())
            pressed = false
        } finally {
            if (pressed) runCatching { send(MotionEvent.ACTION_CANCEL, x.toFloat(), y.toFloat()) }
        }
    }

    private fun inject(owner: Owner, event: InputEvent) {
        if (owner.closed) throw CancellationException()
        val display = managed(owner).display
        if (!display.isValid || display.displayId <= Display.DEFAULT_DISPLAY) throw DeviceFault("displayMissing")
        if (!InputInjector.inject(event, display.displayId)) throw DeviceFault("inputRejected")
    }

    private suspend fun capture(owner: Owner, key: String, target: String, output: ParcelFileDescriptor, result: Bundle) {
        managed(owner)
        val captureReader = ImageReader.newInstance(WIDTH, HEIGHT, PixelFormat.RGBA_8888, 2)
        val frameReady = CompletableDeferred<Unit>()
        captureReader.setOnImageAvailableListener({ frameReady.complete(Unit) }, captureHandler)
        var restoredSurface = false
        fun restorePreviewNow() {
            if (restoredSurface) return
            restoredSurface = true
            synchronized(lock) {
                owner.capturing = false
                if (!owner.closed) restoreActiveSurfaceLocked(owner)
            }
        }
        try {
            synchronized(lock) {
                if (owner.closed) throw CancellationException()
                owner.capturing = true
                // 临时切到全新捕获 Surface 触发 SurfaceFlinger 立即提交一帧，取帧后立刻切回实时预览 Surface。
                managed(owner).surface = captureReader.surface
            }
            var image: Image? = captureReader.acquireLatestImage()
            if (image == null) {
                val deadline = SystemClock.uptimeMillis() + 2500L
                while (image == null) {
                    checkpoint(owner, key)
                    val remaining = deadline - SystemClock.uptimeMillis()
                    if (remaining <= 0L) throw DeviceFault("screenshotFailed")
                    withTimeoutOrNull(minOf(remaining, 120L)) { frameReady.await() }
                    image = captureReader.acquireLatestImage()
                }
            }
            // 在耗时的像素拷贝与 PNG 压缩前立刻恢复实时预览 Surface，确保用户预览仅暂停约 1 帧。
            restorePreviewNow()
            val bytes = try {
                if (image.width != WIDTH || image.height != HEIGHT) throw DeviceFault("screenshotFailed")
                val plane = image.planes.singleOrNull() ?: throw DeviceFault("screenshotFailed")
                if (plane.pixelStride != 4 || plane.rowStride < WIDTH * 4) throw DeviceFault("screenshotFailed")
                val bitmap = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
                try {
                    val source = plane.buffer.duplicate()
                    if (plane.rowStride == WIDTH * 4 && source.remaining() >= WIDTH * HEIGHT * 4) {
                        // 无行对齐填充时直接零中间缓冲拷贝到 Bitmap，省去 3.6MB 堆分配与 1280 次循环。
                        bitmap.copyPixelsFromBuffer(source)
                    } else {
                        val pixels = ByteBuffer.allocate(WIDTH * HEIGHT * 4)
                        for (row in 0 until HEIGHT) {
                            currentCoroutineContext().ensureActive()
                            if (owner.closed || key in cancelled) throw CancellationException()
                            val start = row * plane.rowStride
                            val end = start + WIDTH * 4
                            if (end > source.capacity()) throw DeviceFault("screenshotFailed")
                            source.limit(source.capacity())
                            source.position(start)
                            source.limit(end)
                            pixels.put(source)
                        }
                        pixels.flip()
                        bitmap.copyPixelsFromBuffer(pixels)
                    }
                    val buffer = ByteArrayOutputStream(128 * 1024)
                    if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, buffer)) throw DeviceFault("screenshotFailed")
                    buffer.toByteArray().also { if (it.size > 4 * 1024 * 1024) throw DeviceFault("screenshotTooLarge") }
                } finally {
                    bitmap.recycle()
                }
            } finally {
                image.close()
            }
            checkpoint(owner, key)
            foreground(owner, target)
            ParcelFileDescriptor.AutoCloseOutputStream(output).use { it.write(bytes) }
            val snapshot = UUID.randomUUID().toString()
            owner.screenshotId = snapshot
            result.putString("screenshotId", snapshot)
            result.putInt("imageWidth", WIDTH)
            result.putInt("imageHeight", HEIGHT)
        } finally {
            restorePreviewNow()
            runCatching { captureReader.setOnImageAvailableListener(null, null) }
            runCatching { captureReader.close() }
        }
    }

    override fun cancel(owner: String, call: String) {
        caller()
        val key = "$owner/$call"
        cancelled.add(key)
        jobs[key]?.cancel()
    }

    private fun closeDisplay(owner: Owner) {
        val staleSurface: Surface?
        var failed = false
        synchronized(lock) {
            owner.screenshotId = null
            owner.capturing = false
            staleSurface = owner.previewSurface
            owner.previewSurface = null
            try { owner.display?.release(); owner.display = null } catch (_: Exception) { failed = true }
            try { owner.idleReader?.close(); owner.idleReader = null } catch (_: Exception) { failed = true }
        }
        runCatching { staleSurface?.release() }
        if (failed) throw DeviceFault("displayReleaseFailed")
    }

    private fun releaseOwned(ownerId: String) {
        synchronized(endedLock) {
            if (ended.size >= 4096) {
                val oldest = ended.iterator()
                if (oldest.hasNext()) {
                    oldest.next()
                    oldest.remove()
                }
            }
            ended.add(ownerId)
        }
        cancelled.removeIf { it.startsWith("$ownerId/") }
        mainScreen.clearOwner(ownerId)
        synchronized(lock) {
            owners.remove(ownerId)?.let { owner ->
                owner.closed = true
                jobs.filterKeys { it.startsWith("$ownerId/") }.values.forEach { it.cancel() }
                try {
                    closeDisplay(owner)
                } finally {
                    runCatching { owner.client.unlinkToDeath(owner.death, 0) }
                }
            }
        }
    }

    override fun release(owner: String) {
        caller()
        releaseOwned(owner)
    }

    internal fun releaseAll() {
        owners.keys.toList().forEach { runCatching { releaseOwned(it) } }
        scope.cancel()
        runCatching { captureThread.quitSafely() }
    }

    override fun destroy() {
        check(Binder.getCallingUid() in setOf(context.applicationInfo.uid, Process.myUid(), 0))
        releaseAll()
        kotlin.system.exitProcess(0)
    }

    companion object {
        const val REVISION = "virtual-display-1"
        const val WIDTH = 720
        const val HEIGHT = 1280
        private val ID = Regex("[a-zA-Z0-9_-]{1,100}")
        private val PACKAGE = Regex("[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z0-9_]+)+")
        private val KEYS = mapOf(
            "back" to KeyEvent.KEYCODE_BACK,
            "enter" to KeyEvent.KEYCODE_ENTER,
            "tab" to KeyEvent.KEYCODE_TAB,
            "delete" to KeyEvent.KEYCODE_DEL,
            "escape" to KeyEvent.KEYCODE_ESCAPE,
            "up" to KeyEvent.KEYCODE_DPAD_UP,
            "down" to KeyEvent.KEYCODE_DPAD_DOWN,
            "left" to KeyEvent.KEYCODE_DPAD_LEFT,
            "right" to KeyEvent.KEYCODE_DPAD_RIGHT,
        )
        private val INTERACTIVE_KEYS = setOf(
            KeyEvent.KEYCODE_BACK,
            KeyEvent.KEYCODE_HOME,
            KeyEvent.KEYCODE_APP_SWITCH,
            KeyEvent.KEYCODE_ENTER,
            KeyEvent.KEYCODE_DEL,
            KeyEvent.KEYCODE_TAB,
            KeyEvent.KEYCODE_ESCAPE,
            KeyEvent.KEYCODE_DPAD_UP,
            KeyEvent.KEYCODE_DPAD_DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT,
        )
    }
}
