package app.xiangyue.phase.shizuku

import android.app.KeyguardManager
import android.content.Context
import android.os.*
import android.util.Log
import app.xiangyue.phase.bridge.*
import app.xiangyue.phase.bridge.commands.CommandChannelStatus
import java.io.File
import java.util.UUID
import kotlinx.coroutines.*
import rikka.shizuku.Shizuku

/** App-process checks and lifecycle; the privileged service never owns conversation state. */
class ShizukuDeviceHost(
    private val context: Context,
    private val stopped: (String, String) -> Unit,
    private val rootBacked: Boolean = false,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val statusListeners = java.util.concurrent.CopyOnWriteArrayList<() -> Unit>()
    fun addStatusListener(listener: () -> Unit) { statusListeners.add(listener) }
    private fun notifyStatusChanged() { statusListeners.forEach { runCatching(it) } }
    private val shizuku = if (rootBacked) null
        else ShizukuConnection(context, ::notifyStatusChanged, ::onDisconnected)
    private val connection: DisplayConnection = shizuku ?: RootDisplayConnection(context, ::onDisconnected)
    @Volatile private var enabled = false
    private class Owner(val uid: Long, val applicationExists: suspend (String) -> Boolean) {
        val client = Binder()
        var target: String? = null
        var monitor: Job? = null
        var hasVirtualDisplay: Boolean = false
    }
    private val owners = mutableMapOf<String, Owner>()
    private val ended = mutableSetOf<String>()
    private val backend = if (rootBacked) "root" else "shizuku"
    private val revision = if (rootBacked) "root_device_v1" else ShizukuDeviceService.REVISION

    private fun onDisconnected() {
        scope.launch {
            // Only virtual-display runs lose their display surface on UserService disconnect;
            // main-screen runs rebind or fall back cleanly on the next action.
            owners.entries
                .filter { it.value.hasVirtualDisplay }
                .map { it.key }
                .forEach { stop(it, "channelDisconnected") }
        }
    }

    fun status(): CommandChannelStatus {
        if (rootBacked) return if (enabled) {
            CommandChannelStatus(backend, "ready", "已启用 Root 执行通道", 0L, revision)
        } else {
            CommandChannelStatus(backend, "permissionRequired", "Root 模式未启用")
        }
        val service = checkNotNull(shizuku)
        val uid = service.uid()
        return when {
            !runCatching { context.packageManager.getApplicationInfo("moe.shizuku.privileged.api", 0) }.isSuccess -> CommandChannelStatus("shizuku", "notInstalled", "未安装 Shizuku")
            !service.running() -> CommandChannelStatus("shizuku", "notRunning", "Shizuku 未运行")
            !service.permission() -> CommandChannelStatus("shizuku", "permissionRequired", "未授权 Shizuku")
            uid < 0 -> CommandChannelStatus("shizuku", "unavailable", "无法读取 Shizuku 执行身份")
            else -> CommandChannelStatus("shizuku", "ready", "已授权", uid.toLong(), ShizukuDeviceService.REVISION)
        }
    }
    fun isEnabled() = enabled
    fun mainScreenAvailable() = enabled && status().state == "ready"
    fun available() = Build.VERSION.SDK_INT >= 30 && mainScreenAvailable()
    fun authorize() {
        check(shizuku?.running() == true)
        Shizuku.requestPermission(4601)
    }
    suspend fun initialize() {
        val reply = withContext(Dispatchers.IO) { connection.get().probe() }
        check(reply.getInt("uid") == shizuku?.uid() && reply.getString("revision") == ShizukuDeviceService.REVISION)
    }
    suspend fun setEnabled(value: Boolean) = withContext(Dispatchers.Main.immediate) {
        enabled = value
        if (!value) {
            owners.keys.toList().forEach { stop(it, "channelDisabled") }
        }
        notifyStatusChanged()
    }
    private fun locked() = context.getSystemService(KeyguardManager::class.java).isKeyguardLocked
    private fun permitted(uid: Long) = mainScreenAvailable() && (if (rootBacked) 0L else shizuku?.uid()?.toLong()) == uid
    private fun activeUid(): Long = if (rootBacked) 0L else shizuku?.uid()?.toLong() ?: -1L
    private suspend fun applicationExistsNow(owner: Owner, target: String): Boolean = try {
        owner.applicationExists(target)
    } catch (error: CancellationException) { throw error } catch (_: Exception) { false }
    private fun cacheDirectory(owner: String) = File(context.cacheDir, "virtual-display/$backend/$owner")

    private fun disconnectIfUnused(remote: IDeviceUserService?) {
        if (owners.isEmpty() && remote != null) connection.disconnect(remote)
    }

    suspend fun execute(request: ExecutionRequest, applicationExists: suspend (String) -> Boolean, checkpoint: (Map<String, Any?>) -> Unit): ExecutionResult {
        if (Build.VERSION.SDK_INT < 30) return failure(request, "displayUnsupported")
        if (!Regex("[a-zA-Z0-9_-]{1,100}").matches(request.runId)) return failure(request, "invalidArguments")
        val uid = (request.arguments["uid"] as? Number)?.toLong() ?: return failure(request, "identityChanged")
        if (request.arguments["revision"] != revision || !permitted(uid)) return failure(request, "identityChanged")
        if (request.runId in ended) return failure(request, "cancelled")
        if (locked()) return failure(request, "locked")
        val action = request.arguments["action"] as? String ?: return failure(request, "invalidArguments")
        val target = request.target.packageName
        if (request.arguments["packageName"] != target || action !in setOf("launch", "capture", "tap", "swipe", "key", "text", "close")) return failure(request, "invalidArguments")
        if (action != "close" && target.isNullOrBlank()) return failure(request, "invalidArguments")
        if (action != "close" && !applicationExists(target!!)) return failure(request, "applicationUnavailable")
        val owner = owners.getOrPut(request.runId) { Owner(uid, applicationExists) }
        owner.hasVirtualDisplay = true
        if (owner.uid != uid) return failure(request, "identityChanged")
        if (owner.monitor == null) owner.monitor = scope.launch {
            while (isActive && owners[request.runId] === owner) {
                delay(500)
                val reason = when {
                    !permitted(uid) -> "permissionRequired"
                    locked() -> "locked"
                    owner.target != null && !applicationExistsNow(owner, owner.target!!) -> "applicationUnavailable"
                    else -> null
                }
                if (reason != null) { stop(request.runId, reason); break }
            }
        }
        val directory = cacheDirectory(request.runId)
        val image = File(directory, "${UUID.randomUUID()}.png")
        var retained = false
        var dispatched = false
        var remote: IDeviceUserService? = null
        val result = CompletableDeferred<Bundle>()
        try {
            if (!directory.isDirectory && !directory.mkdirs()) return failure(request, "screenshotStorage")
            remote = connection.get()
            currentCoroutineContext().ensureActive()
            if (owners[request.runId] !== owner || !permitted(uid)) return failure(request, "permissionRequired")
            if (action != "close" && !applicationExists(target!!)) return failure(request, "applicationUnavailable")
            owner.target = if (action == "close") null else target
            ParcelFileDescriptor.open(image, ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE or ParcelFileDescriptor.MODE_WRITE_ONLY).use { fd ->
                val spec = Bundle().apply {
                    putString("owner", request.runId); putString("call", request.toolCallId); putLong("uid", uid)
                    for ((key, value) in request.arguments) when (value) {
                        is String -> putString(key, value)
                        is Long -> if (key != "uid") { require(value in Int.MIN_VALUE..Int.MAX_VALUE); putInt(key, value.toInt()) }
                        is Int -> if (key != "uid") putInt(key, value)
                    }
                    putString("revision", ShizukuDeviceService.REVISION)
                }
                checkpoint(mapOf("packageName" to target, "dispatchRequested" to true))
                dispatched = true
                withContext(Dispatchers.IO) { remote.execute(spec, fd, object : IDeviceCallback.Stub() {
                    override fun finished(value: Bundle) { result.complete(value) }
                    override fun stage(event: String?) {}
                }, owner.client) }
            }
            val reply = withTimeout(15000) { result.await() }
            currentCoroutineContext().ensureActive()
            if (!permitted(uid) || owners[request.runId] !== owner) return failure(request, "permissionRequired", dispatched)
            if (action != "close" && !applicationExists(target!!)) return failure(request, "applicationUnavailable", dispatched)
            currentCoroutineContext().ensureActive()
            if (locked()) { stop(request.runId, "locked"); return failure(request, "locked", dispatched) }
            val details = mutableMapOf<String, Any?>("action" to action, "packageName" to target)
            for (key in listOf("actionDispatched", "actionAccepted", "released")) if (reply.containsKey(key)) details[key] = reply.getBoolean(key)
            if (reply.containsKey("displayId")) details["displayId"] = reply.getInt("displayId")
            reply.getString("observationError")?.let { details["observationError"] = reason(it) }
            val artifacts = mutableListOf<ExecutionArtifact>()
            val snapshot = reply.getString("screenshotId")
            if (reply.getBoolean("ok") && snapshot != null && image.length() in 1..(4L * 1024 * 1024)) {
                details["screenshot"] = mapOf("screenshotId" to snapshot, "packageName" to target,
                    "displayId" to reply.getInt("displayId"), "imageWidth" to reply.getInt("imageWidth"),
                    "imageHeight" to reply.getInt("imageHeight"), "coordinateSpace" to "image_pixels")
                artifacts += ExecutionArtifact(image.toURI().toString(), image.name, image.length(), localPath = image.path)
                retained = true
            }
            if (reply.getBoolean("ok") && action != "close" && artifacts.isEmpty() && !details.containsKey("observationError")) {
                if (action == "capture") return failure(request, "screenshotFailed", dispatched)
                details["observationError"] = reason("screenshotFailed")
            }
            val code = reply.getString("error")
            if (code != null) details["reason"] = reason(code)
            val status = when {
                reply.getBoolean("cancelled") -> ExecutionStatus.CANCELLED
                reply.getBoolean("ok") -> ExecutionStatus.SUCCEEDED
                else -> ExecutionStatus.FAILED
            }
            return ExecutionResult(request.toolCallId, status, details, artifacts,
                if (status == ExecutionStatus.SUCCEEDED) null else if (status == ExecutionStatus.CANCELLED) ChannelError.CANCELLED else ChannelError.EXECUTION_FAILED)
        } catch (error: CancellationException) { throw error }
        catch (_: java.io.IOException) { return failure(request, "screenshotStorage", dispatched) }
        catch (_: Exception) { return failure(request, "deviceUnavailable", dispatched) }
        finally {
            if (!result.isCompleted && dispatched) withContext(NonCancellable + Dispatchers.IO) {
                runCatching { remote?.cancel(request.runId, request.toolCallId) }
            }
            if (!retained) image.delete()
            if (rootBacked && owners.isEmpty()) remote?.let(connection::disconnect)
        }
    }

    suspend fun executeMainScreen(
        request: ExecutionRequest,
        applicationExists: suspend (String) -> Boolean,
        launchComponent: suspend (String) -> String? = { null },
        checkpoint: (Map<String, Any?>) -> Unit,
        onScreenCaptured: () -> Unit = {},
    ): ExecutionResult {
        if (!Regex("[a-zA-Z0-9_-]{1,100}").matches(request.runId)) {
            return mainFailure(request, ChannelError.INVALID_ARGUMENTS, "invalidArguments")
        }
        val uid = activeUid()
        if (uid < 0L || !permitted(uid)) {
            return mainFailure(
                request,
                ChannelError.PERMISSION_REQUIRED,
                if (rootBacked) "Root 模式未启用或授权不可用" else "Shizuku 未启用或未授权",
            )
        }
        if (request.runId in ended) return mainFailure(request, ChannelError.CANCELLED, "cancelled")
        if (locked()) return mainFailure(request, ChannelError.PERMISSION_REQUIRED, "locked")
        val actionName = when (request.action) {
            ExecutionAction.OPEN_APP -> "openApp"
            ExecutionAction.INSPECT_UI -> "inspectUi"
            ExecutionAction.CLICK_NODE -> "clickNode"
            ExecutionAction.SCROLL -> "scroll"
            ExecutionAction.INPUT_TEXT -> "inputText"
            ExecutionAction.CAPTURE_SCREEN -> "captureScreen"
            ExecutionAction.PERFORM_GESTURES -> "performGestures"
            else -> return mainFailure(request, ChannelError.INVALID_ARGUMENTS, "invalidArguments")
        }
        val target = if (request.action == ExecutionAction.CAPTURE_SCREEN) {
            if (request.arguments.isNotEmpty() || request.target != ExecutionTarget()) {
                return mainFailure(request, ChannelError.INVALID_ARGUMENTS, "invalidArguments")
            }
            null
        } else {
            val pkg = request.target.packageName
            if (pkg.isNullOrBlank() || request.arguments["packageName"] != pkg) {
                return mainFailure(request, ChannelError.INVALID_ARGUMENTS, "invalidArguments")
            }
            if (!applicationExists(pkg)) {
                return ExecutionResult(
                    request.toolCallId,
                    ExecutionStatus.FAILED,
                    mapOf("reason" to "目标应用不存在或已不可用", "reasonCode" to "applicationUnavailable"),
                    emptyList(),
                    ChannelError.UNAVAILABLE,
                )
            }
            pkg
        }
        val resolvedComponent = if (request.action == ExecutionAction.OPEN_APP) {
            val comp = launchComponent(target!!)
            if (comp.isNullOrBlank()) {
                return ExecutionResult(
                    request.toolCallId,
                    ExecutionStatus.FAILED,
                    mapOf("reason" to "此应用没有可启动的界面"),
                    emptyList(),
                    ChannelError.UNAVAILABLE,
                )
            }
            comp
        } else {
            null
        }
        val owner = owners.getOrPut(request.runId) { Owner(uid, applicationExists) }
        if (owner.uid != uid) {
            return mainFailure(request, ChannelError.PERMISSION_REQUIRED, "identityChanged")
        }
        if (owner.monitor == null) owner.monitor = scope.launch {
            while (isActive && owners[request.runId] === owner) {
                delay(500)
                val reason = when {
                    !permitted(uid) -> "permissionRequired"
                    locked() -> "locked"
                    owner.target != null && !applicationExistsNow(owner, owner.target!!) -> "applicationUnavailable"
                    else -> null
                }
                if (reason != null) { stop(request.runId, reason); break }
            }
        }
        val directory = cacheDirectory(request.runId)
        val image = File(directory, "main-${UUID.randomUUID()}.png")
        var retained = false
        var dispatched = false
        var remote: IDeviceUserService? = null
        val result = CompletableDeferred<Bundle>()
        try {
            if (!directory.isDirectory && !directory.mkdirs()) {
                return mainFailure(request, ChannelError.EXECUTION_FAILED, "screenshotStorage")
            }
            remote = connection.get()
            currentCoroutineContext().ensureActive()
            if (owners[request.runId] !== owner || !permitted(uid)) {
                return mainFailure(request, ChannelError.PERMISSION_REQUIRED, "permissionRequired")
            }
            val supportsDirectFallback = request.action == ExecutionAction.OPEN_APP ||
                request.action == ExecutionAction.CAPTURE_SCREEN
            val serviceTimeoutMs = if (supportsDirectFallback) {
                request.timeoutMs.coerceIn(5000L, 9000L)
            } else {
                request.timeoutMs.coerceIn(5000L, 35000L)
            }
            ParcelFileDescriptor.open(
                image,
                ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE or ParcelFileDescriptor.MODE_WRITE_ONLY,
            ).use { fd ->
                val spec = Bundle().apply {
                    putString("scope", "main")
                    putString("owner", request.runId)
                    putString("call", request.toolCallId)
                    putLong("uid", uid)
                    putString("revision", ShizukuDeviceService.REVISION)
                    putString("action", actionName)
                    putLong("timeoutMs", serviceTimeoutMs)
                    if (target != null) putString("packageName", target)
                    if (resolvedComponent != null) putString("componentName", resolvedComponent)
                    request.target.snapshotId?.let { putString("snapshotId", it) }
                    request.target.nodeId?.let { putString("nodeId", it) }
                    putString("argumentsJson", JsonBundleCodec.encodeMap(request.arguments))
                }
                checkpoint(mapOf("packageName" to target, "dispatchRequested" to true))
                dispatched = true
                val notifiedCaptured = java.util.concurrent.atomic.AtomicBoolean(false)
                val notifyCapturedOnce = {
                    if (notifiedCaptured.compareAndSet(false, true)) {
                        scope.launch { runCatching { onScreenCaptured() } }
                    }
                }
                withContext(Dispatchers.IO) {
                    remote.execute(
                        spec,
                        fd,
                        object : IDeviceCallback.Stub() {
                            override fun finished(value: Bundle) { result.complete(value) }
                            override fun stage(event: String?) {
                                if (event == "captured") notifyCapturedOnce()
                            }
                        },
                        owner.client,
                    )
                }
            }
            val hostWaitMs = if (supportsDirectFallback) serviceTimeoutMs + 1000L else serviceTimeoutMs + 5000L
            val reply = withTimeout(hostWaitMs) { result.await() }
            currentCoroutineContext().ensureActive()
            if (!permitted(uid) || owners[request.runId] !== owner) {
                return mainFailure(request, ChannelError.PERMISSION_REQUIRED, "permissionRequired")
            }
            if (locked()) {
                stop(request.runId, "locked")
                return mainFailure(request, ChannelError.PERMISSION_REQUIRED, "locked")
            }
            val details = reply.getString("resultJson")
                ?.let { runCatching { JsonBundleCodec.decodeMap(it).toMutableMap() }.getOrNull() }
                ?: mutableMapOf()
            val artifacts = mutableListOf<ExecutionArtifact>()
            val screenshotMeta = details["screenshot"] as? Map<*, *>
            val screenshotId = screenshotMeta?.get("screenshotId") as? String
            if (reply.getBoolean("ok") && screenshotId != null && image.length() in 1..(4L * 1024 * 1024)) {
                artifacts += ExecutionArtifact(
                    image.toURI().toString(),
                    "screen-$screenshotId.png",
                    image.length(),
                    localPath = image.path,
                )
                retained = true
            }
            if (reply.getBoolean("cancelled")) {
                return ExecutionResult(request.toolCallId, ExecutionStatus.CANCELLED, details, emptyList(), ChannelError.CANCELLED)
            }
            val serviceError = reply.getString("error")
            val primaryCode = reply.getString("errorCode") ?: serviceError
            val emptyCapture = reply.getBoolean("ok") && request.action == ExecutionAction.CAPTURE_SCREEN && artifacts.isEmpty()
            val ok = reply.getBoolean("ok") && !emptyCapture
            if (!ok) {
                val failureCode = if (emptyCapture) "screenshotFailed" else primaryCode
                Log.w("ShizukuDeviceHost", "executeMainScreen failed backend=$backend action=$actionName code=$failureCode")
                val fallback = tryDirectFallback(
                    request = request,
                    target = target,
                    componentFlat = resolvedComponent,
                    directory = directory,
                    failureCode = failureCode,
                    reasonValue = details["reason"] as? String,
                    onScreenCaptured = onScreenCaptured,
                )
                if (fallback != null) return fallback
                if (emptyCapture) {
                    return mainFailure(request, ChannelError.EXECUTION_FAILED, "screenshotFailed")
                }
                if (serviceError != null && !details.containsKey("reason")) {
                    details["reason"] = serviceError
                }
            }
            val channelError = if (ok) null else when (primaryCode) {
                "targetChanged" -> ChannelError.TARGET_CHANGED
                "invalidArguments" -> ChannelError.INVALID_ARGUMENTS
                "timeout" -> ChannelError.TIMEOUT
                "unavailable" -> ChannelError.UNAVAILABLE
                "cancelled" -> ChannelError.CANCELLED
                "permissionRequired" -> ChannelError.PERMISSION_REQUIRED
                else -> ChannelError.EXECUTION_FAILED
            }
            return ExecutionResult(
                request.toolCallId,
                if (ok) ExecutionStatus.SUCCEEDED else ExecutionStatus.FAILED,
                details,
                artifacts,
                channelError,
            )
        } catch (timeout: TimeoutCancellationException) {
            // TimeoutCancellationException subclasses CancellationException; distinguish inner wait timeout from outer run cancellation.
            if (!currentCoroutineContext().isActive) throw timeout
            Log.w("ShizukuDeviceHost", "executeMainScreen timeout backend=$backend action=$actionName")
            if (!result.isCompleted && dispatched) {
                withContext(NonCancellable + Dispatchers.IO) {
                    runCatching { remote?.cancel(request.runId, request.toolCallId) }
                }
            }
            val fallback = tryDirectFallback(
                request = request,
                target = target,
                componentFlat = resolvedComponent,
                directory = directory,
                failureCode = "timeout",
                reasonValue = "timeout",
                onScreenCaptured = onScreenCaptured,
            )
            return fallback ?: mainFailure(request, ChannelError.TIMEOUT, "timeout")
        } catch (error: CancellationException) {
            throw error
        } catch (_: java.io.IOException) {
            return mainFailure(request, ChannelError.EXECUTION_FAILED, "screenshotStorage")
        } catch (error: Exception) {
            Log.w("ShizukuDeviceHost", "executeMainScreen exception backend=$backend action=$actionName err=${error.javaClass.simpleName}")
            val fallback = tryDirectFallback(
                request = request,
                target = target,
                componentFlat = resolvedComponent,
                directory = directory,
                failureCode = "deviceUnavailable",
                reasonValue = "deviceUnavailable",
                onScreenCaptured = onScreenCaptured,
            )
            if (fallback != null) return fallback
            val label = if (rootBacked) "Root 主屏服务暂不可用，请检查 Root 管理器授权" else "Shizuku 主屏服务暂不可用，请检查 Shizuku 服务与授权"
            return ExecutionResult(request.toolCallId, ExecutionStatus.FAILED, mapOf("reason" to label), emptyList(), ChannelError.UNAVAILABLE)
        } finally {
            if (!result.isCompleted && dispatched) withContext(NonCancellable + Dispatchers.IO) {
                runCatching { remote?.cancel(request.runId, request.toolCallId) }
            }
            if (!retained) image.delete()
            if (rootBacked && owners.isEmpty()) remote?.let(connection::disconnect)
        }
    }

    private suspend fun tryDirectFallback(
        request: ExecutionRequest,
        target: String?,
        componentFlat: String?,
        directory: File,
        failureCode: String?,
        reasonValue: String?,
        onScreenCaptured: () -> Unit = {},
    ): ExecutionResult? {
        val code = failureCode ?: reasonValue
        if (code in setOf("targetChanged", "invalidArguments", "manualIntervention", "secureWindow", "locked", "permissionRequired", "cancelled")) {
            return null
        }
        val uid = activeUid()
        if (uid < 0L || !permitted(uid) || locked()) return null
        val check: suspend () -> Unit = {
            currentCoroutineContext().ensureActive()
            if (!permitted(uid) || locked()) throw CancellationException()
        }
        return when (request.action) {
            ExecutionAction.OPEN_APP -> {
                if (target.isNullOrBlank() || componentFlat.isNullOrBlank()) return null
                Log.w("ShizukuDeviceHost", "fallback openAppDirect backend=$backend")
                MainScreenHostFallback.openAppDirect(rootBacked, request, target, componentFlat, check)
            }
            ExecutionAction.CAPTURE_SCREEN -> {
                Log.w("ShizukuDeviceHost", "fallback captureScreenDirect backend=$backend")
                val fallbackFile = File(directory, "main-fallback-${UUID.randomUUID()}.png")
                MainScreenHostFallback.captureScreenDirect(
                    context = context,
                    rootBacked = rootBacked,
                    request = request,
                    imageFile = fallbackFile,
                    checkpoint = check,
                    onScreenCaptured = { scope.launch { runCatching { onScreenCaptured() } } },
                )
            }
            else -> null
        }
    }

    private fun mainFailure(request: ExecutionRequest, error: ChannelError, reason: String) = ExecutionResult(
        request.toolCallId,
        ExecutionStatus.FAILED,
        mapOf("reason" to reason),
        emptyList(),
        error,
    )
    fun endOwner(ownerId: String) {
        val owner = owners.remove(ownerId) ?: return
        ended.add(ownerId)
        owner.monitor?.cancel()
        val remote = connection.remote
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { remote?.release(ownerId) }
                cacheDirectory(ownerId).deleteRecursively()
            }
            disconnectIfUnused(remote)
        }
    }
    private fun stop(owner: String, reason: String) {
        endOwner(owner)
        stopped(owner, when {
            rootBacked && reason in setOf("permissionRequired", "channelDisabled", "channelDisconnected") -> "rootDisplayStopped"
            reason == "permissionRequired" -> "shizukuPermissionRequired"
            else -> reason
        })
    }
    private fun failure(request: ExecutionRequest, code: String, dispatched: Boolean = false) = ExecutionResult(
        request.toolCallId, ExecutionStatus.FAILED,
        mapOf("reason" to (if (rootBacked) reason(code).replace("Shizuku", "Root") else reason(code)),
            "dispatchRequested" to dispatched), emptyList(), ChannelError.EXECUTION_FAILED)
    companion object {
        fun reason(code: String): String = when (code) {
            "identityChanged" -> "Shizuku 执行身份或设备组件已改变，请开始新运行"
            "permissionRequired", "channelDisabled" -> "Shizuku 虚拟屏未启用或授权已撤销"
            "systemOperationDenied" -> "Android 系统拒绝了虚拟屏操作"
            "launchDenied" -> "Android 系统拒绝在虚拟屏启动此应用"
            "launchCancelled" -> "虚拟屏应用启动已取消"
            "applicationUnavailable" -> "目标应用不存在或已不可用"
            "displayUnsupported" -> "此系统不支持独立焦点虚拟屏"
            "displayReleaseFailed" -> "未收到虚拟屏资源释放的完整回执"
            "displayMissing" -> "本次运行还没有虚拟屏，请先启动目标应用"
            "displayTargetChanged" -> "虚拟屏前台任务不属于目标应用，未继续操作或返回截图"
            "staleScreenshot" -> "虚拟屏截图已过期，请重新观察后操作"
            "textUnsupported" -> "此输入框不支持直接写入文字"
            "textConnectionUnavailable" -> "当前设备的虚拟屏文字输入服务不可用"
            "textFocusMissing" -> "虚拟屏上没有已聚焦的输入框"
            "textTargetChanged" -> "虚拟屏输入框或焦点已改变，未继续输入"
            "textSelectionUnavailable" -> "无法确定输入框光标或选区位置，未输入文字"
            "textFieldTooLarge" -> "输入框内容过长，未输入文字"
            "textRequiresManual" -> "此输入框需要用户手动输入"
            "textReadbackMismatch" -> "文字已提交，但输入框内容与预期不一致"
            "textCursorRejected" -> "文字已写入，但输入框拒绝调整光标"
            "textCleanupFailed" -> "文字输入连接未能完整释放"
            "notLaunchable" -> "此应用没有可启动的界面"
            "inputRejected" -> "系统拒绝了虚拟屏输入"
            "screenshotFailed" -> "未取得虚拟屏截图，可重新观察"
            "screenshotStorage" -> "无法创建或读取虚拟屏截图临时文件"
            "timeout" -> "虚拟屏操作超时"
            "screenshotTooLarge" -> "虚拟屏截图超过 4MB，未返回图片"
            "locked" -> "设备已锁定，虚拟屏操作已停止"
            "invalidArguments" -> "虚拟屏动作参数无效"
            "cancelled" -> "虚拟屏操作已停止"
            else -> "Shizuku 虚拟屏暂不可用，请检查授权、服务和设备支持情况"
        }
    }
}
