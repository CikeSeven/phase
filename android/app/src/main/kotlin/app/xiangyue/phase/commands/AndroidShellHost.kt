package app.xiangyue.phase.commands

import android.content.pm.PackageManager
import android.os.ParcelFileDescriptor
import app.xiangyue.phase.bridge.commands.ShellExecutionRequest
import app.xiangyue.phase.bridge.commands.ShellExecutionResult
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import moe.shizuku.server.IRemoteProcess
import moe.shizuku.server.IShizukuService
import rikka.shizuku.Shizuku

/**
 * Unified Android host shell executor across Root (`su -c`), Shizuku (`IShizukuService.newProcess`),
 * and unprivileged app `/system/bin/sh -c`.
 */
class AndroidShellHost(
    private val isRootEnabled: () -> Boolean,
    private val isShizukuEnabled: () -> Boolean,
    private val defaultEnvironment: () -> Map<String, String> = { emptyMap() },
) {
    private class ActiveHandle(val destroy: () -> Unit) {
        val cancelled = AtomicBoolean(false)
        fun cancel() {
            if (cancelled.compareAndSet(false, true)) runCatching(destroy)
        }
    }

    private val active = ConcurrentHashMap<String, ActiveHandle>()

    fun cancel(id: String) {
        active[id]?.cancel()
    }

    fun cancelAll() {
        active.values.forEach { it.cancel() }
    }

    suspend fun authorizeRoot(): Boolean = withContext(Dispatchers.IO) {
        val process = try {
            ProcessBuilder("su", "-c", "/system/bin/id -u").start()
        } catch (_: IOException) {
            return@withContext false
        }
        try {
            runCatching { process.outputStream.close() }
            val result = collectJavaProcess(
                id = "__authorize_root__",
                process = process,
                timeoutMs = ROOT_AUTH_TIMEOUT_MS,
            )
            result.status == "exited" &&
                result.exitCode == 0L &&
                result.stdout.lineSequence().any { it.trim() == "0" }
        } finally {
            runCatching { process.destroyForcibly() }
        }
    }

    suspend fun execute(request: ShellExecutionRequest): ShellExecutionResult = withContext(Dispatchers.IO) {
        val id = request.id
        val command = request.command
        if (id.isBlank() || id.length > 100 || command.isBlank() || '\u0000' in command ||
            command.toByteArray(Charsets.UTF_8).size > MAX_COMMAND_BYTES) {
            return@withContext errorResult("invalidCommand", "命令为空、包含非法字符或超过 64 KiB")
        }
        val cwd = request.cwd?.trim()?.takeIf { it.isNotEmpty() }
        if (cwd != null && ('\u0000' in cwd || !cwd.startsWith("/"))) {
            return@withContext errorResult("invalidArguments", "工作目录必须是绝对路径")
        }
        val env = buildEnvironment(request.environment)
            ?: return@withContext errorResult("invalidArguments", "环境变量格式无效")
        val timeoutMs = request.timeoutMs.coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)

        when (request.channel) {
            "app" -> executeAppShell(id, command, cwd, env, timeoutMs)
            "root" -> {
                if (!isRootEnabled()) {
                    return@withContext errorResult("channelDisabled", "Root 模式未启用")
                }
                executeRootShell(id, command, cwd, env, timeoutMs)
            }
            "shizuku" -> {
                if (isRootEnabled() || !isShizukuEnabled()) {
                    return@withContext errorResult("channelDisabled", "Shizuku 通道未启用")
                }
                executeShizukuShell(id, command, cwd, env, timeoutMs)
            }
            else -> errorResult("invalidChannel", "未知的 Android 命令通道")
        }
    }

    private fun buildEnvironment(extra: Map<String, String>): Map<String, String>? {
        val merged = LinkedHashMap<String, String>()
        merged.putAll(defaultEnvironment())
        for ((key, value) in extra) {
            if (!ENV_KEY_PATTERN.matches(key) || '\u0000' in value || value.length > MAX_ENV_VALUE_BYTES) {
                return null
            }
            merged[key] = value
        }
        return merged
    }

    private fun exportPrefix(env: Map<String, String>): String {
        if (env.isEmpty()) return ""
        return buildString {
            for ((key, value) in env) {
                append("export ").append(key).append('=').append(shellQuote(value)).append('\n')
            }
        }
    }

    private suspend fun executeAppShell(
        id: String,
        command: String,
        cwd: String?,
        env: Map<String, String>,
        timeoutMs: Long,
    ): ShellExecutionResult {
        val builder = ProcessBuilder("/system/bin/sh", "-c", command)
        if (env.isNotEmpty()) {
            builder.environment().putAll(env)
        }
        if (cwd != null) {
            val directory = File(cwd)
            if (!directory.isDirectory) {
                return errorResult("invalidArguments", "工作目录不存在：$cwd")
            }
            builder.directory(directory)
        }
        val process = try {
            builder.start()
        } catch (error: IOException) {
            return errorResult("executionFailed", "无法启动 Android Shell：${error.message ?: "IO 错误"}")
        }
        return collectJavaProcess(id, process, timeoutMs)
    }

    private suspend fun executeRootShell(
        id: String,
        command: String,
        cwd: String?,
        env: Map<String, String>,
        timeoutMs: Long,
    ): ShellExecutionResult {
        val script = buildString {
            append(exportPrefix(env))
            if (cwd != null) {
                append("cd ").append(shellQuote(cwd)).append(" || exit 1\n")
            }
            append(command)
        }
        val process = try {
            ProcessBuilder("su", "-c", script).start()
        } catch (_: IOException) {
            return errorResult("suUnavailable", "找不到可用的 su，请确认设备已 Root")
        }
        return collectJavaProcess(id, process, timeoutMs)
    }

    private suspend fun executeShizukuShell(
        id: String,
        command: String,
        cwd: String?,
        env: Map<String, String>,
        timeoutMs: Long,
    ): ShellExecutionResult {
        if (!runCatching { Shizuku.pingBinder() }.getOrDefault(false)) {
            return errorResult("shizukuUnavailable", "Shizuku 服务未运行")
        }
        if (runCatching { Shizuku.checkSelfPermission() }.getOrDefault(PackageManager.PERMISSION_DENIED) !=
            PackageManager.PERMISSION_GRANTED) {
            return errorResult("permissionRequired", "未获得 Shizuku 授权")
        }
        val binder = Shizuku.getBinder()
            ?: return errorResult("shizukuUnavailable", "无法获取 Shizuku 服务连接")
        val service = IShizukuService.Stub.asInterface(binder)
            ?: return errorResult("shizukuUnavailable", "无法初始化 Shizuku 服务接口")

        val script = exportPrefix(env) + command
        val remote: IRemoteProcess = try {
            service.newProcess(arrayOf("/system/bin/sh", "-c", script), null, cwd)
                ?: return errorResult("shizukuUnavailable", "Shizuku 未能创建远端进程")
        } catch (error: Exception) {
            return errorResult("shizukuUnavailable", "Shizuku 进程创建失败：${error.message ?: "服务异常"}")
        }

        val handle = ActiveHandle { runCatching { remote.destroy() } }
        if (active.putIfAbsent(id, handle) != null) {
            handle.cancel()
            return errorResult("busy", "重复的命令调用 ID")
        }

        val outPfd = runCatching { remote.inputStream }.getOrNull()
        val errPfd = runCatching { remote.errorStream }.getOrNull()
        runCatching { remote.outputStream?.close() }
        try {
            return coroutineScope {
                val stdoutJob = async(Dispatchers.IO) { readBoundedPfd(outPfd) }
                val stderrJob = async(Dispatchers.IO) { readBoundedPfd(errPfd) }
                val exitCode = withTimeoutOrNull(timeoutMs) {
                    withContext(Dispatchers.IO) {
                        runCatching { remote.waitFor() }.getOrNull()
                    }
                }
                val timedOut = exitCode == null && !handle.cancelled.get()
                if (exitCode == null) {
                    runCatching { remote.destroy() }
                    runCatching { outPfd?.close() }
                    runCatching { errPfd?.close() }
                }
                val (stdout, outTruncated) = withTimeoutOrNull(1_000L) {
                    runCatching { stdoutJob.await() }.getOrDefault("" to false)
                } ?: run {
                    stdoutJob.cancel()
                    runCatching { outPfd?.close() }
                    "" to false
                }
                val (stderr, errTruncated) = withTimeoutOrNull(1_000L) {
                    runCatching { stderrJob.await() }.getOrDefault("" to false)
                } ?: run {
                    stderrJob.cancel()
                    runCatching { errPfd?.close() }
                    "" to false
                }
                val status = when {
                    handle.cancelled.get() -> "cancelled"
                    timedOut -> "timedOut"
                    exitCode != null -> "exited"
                    else -> "error"
                }
                ShellExecutionResult(
                    status = status,
                    exitCode = exitCode?.toLong(),
                    stdout = stdout,
                    stderr = stderr,
                    truncated = outTruncated || errTruncated,
                    errorCode = if (status == "error") "executionFailed" else null,
                    errorMessage = if (status == "error") "Shizuku 命令未返回退出码" else null,
                )
            }
        } catch (error: CancellationException) {
            handle.cancel()
            throw error
        } catch (error: Exception) {
            return errorResult("shizukuUnavailable", "Shizuku 命令执行异常：${error.message ?: "未知错误"}")
        } finally {
            active.remove(id, handle)
            runCatching { outPfd?.close() }
            runCatching { errPfd?.close() }
            runCatching { remote.destroy() }
        }
    }

    private suspend fun collectJavaProcess(
        id: String,
        process: Process,
        timeoutMs: Long,
    ): ShellExecutionResult {
        val handle = ActiveHandle { runCatching { process.destroyForcibly() } }
        if (id != "__authorize_root__" && active.putIfAbsent(id, handle) != null) {
            handle.cancel()
            return errorResult("busy", "重复的命令调用 ID")
        }
        runCatching { process.outputStream.close() }
        try {
            return coroutineScope {
                val stdoutJob = async(Dispatchers.IO) { readBoundedStream(process.inputStream) }
                val stderrJob = async(Dispatchers.IO) { readBoundedStream(process.errorStream) }
                val exitCode = withTimeoutOrNull(timeoutMs) {
                    withContext(Dispatchers.IO) {
                        runCatching { process.waitFor() }.getOrNull()
                    }
                }
                val timedOut = exitCode == null && !handle.cancelled.get()
                if (exitCode == null) {
                    runCatching { process.destroyForcibly() }
                    runCatching { process.inputStream.close() }
                    runCatching { process.errorStream.close() }
                }
                val (stdout, outTruncated) = withTimeoutOrNull(1_000L) {
                    runCatching { stdoutJob.await() }.getOrDefault("" to false)
                } ?: run {
                    stdoutJob.cancel()
                    runCatching { process.inputStream.close() }
                    "" to false
                }
                val (stderr, errTruncated) = withTimeoutOrNull(1_000L) {
                    runCatching { stderrJob.await() }.getOrDefault("" to false)
                } ?: run {
                    stderrJob.cancel()
                    runCatching { process.errorStream.close() }
                    "" to false
                }
                val status = when {
                    handle.cancelled.get() -> "cancelled"
                    timedOut -> "timedOut"
                    exitCode != null -> "exited"
                    else -> "error"
                }
                ShellExecutionResult(
                    status = status,
                    exitCode = exitCode?.toLong(),
                    stdout = stdout,
                    stderr = stderr,
                    truncated = outTruncated || errTruncated,
                    errorCode = if (status == "error") "executionFailed" else null,
                    errorMessage = if (status == "error") "命令进程未返回退出码" else null,
                )
            }
        } catch (error: CancellationException) {
            handle.cancel()
            throw error
        } finally {
            if (id != "__authorize_root__") active.remove(id, handle)
            runCatching { process.inputStream.close() }
            runCatching { process.errorStream.close() }
            runCatching { process.destroyForcibly() }
        }
    }

    private fun readBoundedPfd(pfd: ParcelFileDescriptor?): Pair<String, Boolean> {
        if (pfd == null) return "" to false
        return ParcelFileDescriptor.AutoCloseInputStream(pfd).use { readBoundedStream(it) }
    }

    private fun readBoundedStream(input: InputStream): Pair<String, Boolean> {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        var truncated = false
        try {
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                val remaining = MAX_STREAM_BYTES - output.size()
                if (remaining > 0) {
                    val kept = minOf(count, remaining)
                    output.write(buffer, 0, kept)
                    if (kept < count) truncated = true
                } else {
                    truncated = true
                }
            }
        } catch (_: IOException) {
            // Process destroyed on timeout/cancel; return bytes collected so far.
        }
        return output.toString(Charsets.UTF_8.name()) to truncated
    }

    private fun shellQuote(value: String): String = "'" + value.replace("'", "'\"'\"'") + "'"

    private fun errorResult(code: String, message: String) = ShellExecutionResult(
        status = "error",
        exitCode = null,
        stdout = "",
        stderr = "",
        truncated = false,
        errorCode = code,
        errorMessage = message,
    )

    companion object {
        private val ENV_KEY_PATTERN = Regex("[A-Za-z_][A-Za-z0-9_]*")
        private const val MAX_COMMAND_BYTES = 64 * 1024
        private const val MAX_ENV_VALUE_BYTES = 8 * 1024
        private const val MAX_STREAM_BYTES = 256 * 1024
        private const val MIN_TIMEOUT_MS = 1_000L
        private const val MAX_TIMEOUT_MS = 300_000L
        private const val ROOT_AUTH_TIMEOUT_MS = 30_000L
    }
}
