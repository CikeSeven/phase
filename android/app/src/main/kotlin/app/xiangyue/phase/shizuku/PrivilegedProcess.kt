package app.xiangyue.phase.shizuku

import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import moe.shizuku.server.IRemoteProcess
import moe.shizuku.server.IShizukuService
import rikka.shizuku.Shizuku
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream

/**
 * Cancellable, bounded subprocess execution for privileged Android system binaries
 * (`am`, `cmd`, `dumpsys`, `screencap`).
 *
 * Input: command argv, timeout, output caps, and coroutine cancellation checkpoint.
 * Output: [Output] containing exit code, bounded stdout/stderr bytes, and timeout/overflow flags.
 * Side effects: spawns and force-terminates child processes on timeout or cancellation so
 * `owner.mutex` and IO threads never stay blocked.
 */
internal object PrivilegedProcess {
    private const val TAG = "PrivilegedProcess"
    private const val POLL_INTERVAL_MS = 25L
    private const val MAX_STDERR_BYTES = 64 * 1024

    data class Output(
        val exitCode: Int?,
        val stdout: ByteArray,
        val stderr: ByteArray,
        val timedOut: Boolean = false,
        val overflowed: Boolean = false,
    )

    /**
     * Runs [command] locally inside the current privileged process (Root / Shizuku UserService)
     * with sanitized environment variables so injected `app_process` classpaths or preloads do
     * not interfere with native system binaries.
     */
    suspend fun run(
        command: List<String>,
        timeoutMs: Long,
        maxStdoutBytes: Int,
        checkpoint: suspend () -> Unit = {},
    ): Output = withContext(Dispatchers.IO) {
        val builder = ProcessBuilder(command)
        val env = builder.environment()
        env.remove("CLASSPATH")
        env.remove("LD_PRELOAD")
        env.remove("LD_LIBRARY_PATH")
        val process = try {
            builder.start()
        } catch (error: Exception) {
            Log.w(TAG, "spawn failed cmd=${command.firstOrNull()} err=${error.javaClass.simpleName}")
            return@withContext Output(null, ByteArray(0), ByteArray(0))
        }
        runCatching { process.outputStream.close() }
        var finishedNormally = false
        try {
            coroutineScope {
                val outJob = async(Dispatchers.IO) { readBounded(process.inputStream, maxStdoutBytes) }
                val errJob = async(Dispatchers.IO) { readBounded(process.errorStream, MAX_STDERR_BYTES) }
                val deadline = SystemClock.uptimeMillis() + timeoutMs
                var exitCode: Int? = null
                var timedOut = false
                try {
                    while (true) {
                        checkpoint()
                        exitCode = try {
                            process.exitValue()
                        } catch (_: IllegalThreadStateException) {
                            null
                        }
                        if (exitCode != null) break
                        if (SystemClock.uptimeMillis() >= deadline) {
                            timedOut = true
                            break
                        }
                        delay(POLL_INTERVAL_MS)
                    }
                } catch (cancelled: CancellationException) {
                    terminate(process)
                    outJob.cancel()
                    errJob.cancel()
                    throw cancelled
                }
                if (timedOut) {
                    Log.w(TAG, "timed out cmd=${command.firstOrNull()} timeoutMs=$timeoutMs")
                    terminate(process)
                    outJob.cancel()
                    errJob.cancel()
                    return@coroutineScope Output(null, ByteArray(0), ByteArray(0), timedOut = true)
                }
                val (stdout, outOverflow) = outJob.await()
                val (stderr, _) = errJob.await()
                finishedNormally = true
                Output(exitCode, stdout, stderr, timedOut = false, overflowed = outOverflow)
            }
        } finally {
            if (!finishedNormally) {
                terminate(process)
            }
        }
    }

    /**
     * Runs [command] directly via `su -c` (Root) or `IShizukuService.newProcess` (Shizuku) from
     * the app process as a resilient fallback when UserService execution fails.
     */
    suspend fun runDirectFromHost(
        rootBacked: Boolean,
        command: List<String>,
        timeoutMs: Long,
        maxStdoutBytes: Int,
        checkpoint: suspend () -> Unit = {},
    ): Output {
        if (rootBacked) {
            val quoted = command.joinToString(" ") { shellQuote(it) }
            return run(
                command = listOf("su", "-c", quoted),
                timeoutMs = timeoutMs,
                maxStdoutBytes = maxStdoutBytes,
                checkpoint = checkpoint,
            )
        }
        return runViaShizukuNewProcess(command, timeoutMs, maxStdoutBytes, checkpoint)
    }

    private suspend fun runViaShizukuNewProcess(
        command: List<String>,
        timeoutMs: Long,
        maxStdoutBytes: Int,
        checkpoint: suspend () -> Unit,
    ): Output = withContext(Dispatchers.IO) {
        if (!runCatching { Shizuku.pingBinder() }.getOrDefault(false) ||
            runCatching { Shizuku.checkSelfPermission() }.getOrDefault(PackageManager.PERMISSION_DENIED) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return@withContext Output(null, ByteArray(0), ByteArray(0))
        }
        val binder = Shizuku.getBinder() ?: return@withContext Output(null, ByteArray(0), ByteArray(0))
        val service = IShizukuService.Stub.asInterface(binder)
            ?: return@withContext Output(null, ByteArray(0), ByteArray(0))
        val remote: IRemoteProcess = try {
            service.newProcess(command.toTypedArray(), null, null)
                ?: return@withContext Output(null, ByteArray(0), ByteArray(0))
        } catch (error: Exception) {
            Log.w(TAG, "shizuku newProcess failed cmd=${command.firstOrNull()} err=${error.javaClass.simpleName}")
            return@withContext Output(null, ByteArray(0), ByteArray(0))
        }
        val outPfd = runCatching { remote.inputStream }.getOrNull()
        val errPfd = runCatching { remote.errorStream }.getOrNull()
        runCatching { remote.outputStream?.close() }
        try {
            coroutineScope {
                val outJob = async(Dispatchers.IO) { readBoundedPfd(outPfd, maxStdoutBytes) }
                val errJob = async(Dispatchers.IO) { readBoundedPfd(errPfd, MAX_STDERR_BYTES) }
                val deadline = SystemClock.uptimeMillis() + timeoutMs
                var exitCode: Int? = null
                var timedOut = false
                try {
                    while (true) {
                        checkpoint()
                        val alive = runCatching { remote.alive() }.getOrDefault(false)
                        if (!alive) {
                            exitCode = runCatching { remote.exitValue() }.getOrNull()
                            break
                        }
                        if (SystemClock.uptimeMillis() >= deadline) {
                            timedOut = true
                            break
                        }
                        delay(POLL_INTERVAL_MS)
                    }
                } catch (cancelled: CancellationException) {
                    terminateRemote(remote, outPfd, errPfd)
                    outJob.cancel()
                    errJob.cancel()
                    throw cancelled
                }
                if (timedOut) {
                    Log.w(TAG, "shizuku newProcess timed out cmd=${command.firstOrNull()} timeoutMs=$timeoutMs")
                    terminateRemote(remote, outPfd, errPfd)
                    outJob.cancel()
                    errJob.cancel()
                    return@coroutineScope Output(null, ByteArray(0), ByteArray(0), timedOut = true)
                }
                val (stdout, outOverflow) = outJob.await()
                val (stderr, _) = errJob.await()
                Output(exitCode, stdout, stderr, timedOut = false, overflowed = outOverflow)
            }
        } finally {
            terminateRemote(remote, outPfd, errPfd)
        }
    }

    private fun terminate(process: Process) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            runCatching { process.destroyForcibly() }
        } else {
            runCatching { process.destroy() }
        }
        runCatching { process.inputStream.close() }
        runCatching { process.errorStream.close() }
    }

    private fun terminateRemote(
        remote: IRemoteProcess,
        outPfd: ParcelFileDescriptor?,
        errPfd: ParcelFileDescriptor?,
    ) {
        runCatching { remote.destroy() }
        runCatching { outPfd?.close() }
        runCatching { errPfd?.close() }
    }

    private fun readBoundedPfd(pfd: ParcelFileDescriptor?, limit: Int): Pair<ByteArray, Boolean> {
        if (pfd == null) return ByteArray(0) to false
        return try {
            ParcelFileDescriptor.AutoCloseInputStream(pfd).use { readBounded(it, limit) }
        } catch (_: IOException) {
            ByteArray(0) to false
        }
    }

    private fun readBounded(stream: InputStream, limit: Int): Pair<ByteArray, Boolean> {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16384)
        var total = 0
        var overflow = false
        try {
            stream.use { input ->
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (!overflow) {
                        val next = total + count
                        if (next > limit) {
                            overflow = true
                        } else {
                            out.write(buffer, 0, count)
                            total = next
                        }
                    }
                }
            }
        } catch (_: IOException) {
            // Expected when the process is force-killed on timeout or cancellation.
        }
        return out.toByteArray() to overflow
    }

    private fun shellQuote(value: String): String = "'${value.replace("'", "'\"'\"'")}'"
}
