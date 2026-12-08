package app.xiangyue.phase.workspace

import android.os.ParcelFileDescriptor
import java.io.IOException

/**
 * JNI wrapper for `libphase_pty.so`.
 *
 * Manages POSIX PTY creation (`open(/dev/ptmx)` + `fork` + `setsid` + `TIOCSCTTY`),
 * terminal window resizing (`TIOCSWINSZ`), process-group signalling, and exit status reaping.
 */
object PtyNative {
    val isAvailable: Boolean = runCatching {
        System.loadLibrary("phase_pty")
        true
    }.getOrDefault(false)

    @JvmStatic
    private external fun nativeCreateSubprocess(
        cmd: String,
        cwd: String?,
        args: Array<String>,
        env: Array<String>,
        rows: Int,
        cols: Int,
    ): IntArray?

    @JvmStatic
    private external fun nativeSetWindowSize(fd: Int, rows: Int, cols: Int): Int

    @JvmStatic
    private external fun nativeWaitFor(pid: Int): Int

    @JvmStatic
    private external fun nativeKillProcessGroup(pid: Int, sig: Int): Int

    @JvmStatic
    private external fun nativeCloseFd(fd: Int)

    data class PtyProcess(
        val masterFd: ParcelFileDescriptor,
        val pid: Int,
    )

    fun createSubprocess(
        cmd: String,
        cwd: String?,
        args: List<String>,
        env: Map<String, String>,
        rows: Int,
        cols: Int,
    ): PtyProcess {
        if (!isAvailable) {
            throw IOException("libphase_pty.so is not loaded")
        }
        val envArray = env.entries.map { (k, v) -> "$k=$v" }.toTypedArray()
        val pair = nativeCreateSubprocess(
            cmd = cmd,
            cwd = cwd,
            args = args.toTypedArray(),
            env = envArray,
            rows = rows.coerceIn(1, 500),
            cols = cols.coerceIn(1, 500),
        ) ?: throw IOException("pty native allocation failed")
        if (pair.size < 2 || pair[0] < 0 || pair[1] <= 0) {
            val errno = if (pair.size >= 2) pair[1] else -1
            throw IOException("pty subprocess creation failed (errno=$errno)")
        }
        return PtyProcess(
            masterFd = ParcelFileDescriptor.adoptFd(pair[0]),
            pid = pair[1],
        )
    }

    fun setWindowSize(fd: Int, rows: Int, cols: Int): Boolean {
        if (!isAvailable || fd < 0) return false
        return nativeSetWindowSize(fd, rows.coerceIn(1, 500), cols.coerceIn(1, 500)) == 0
    }

    fun waitFor(pid: Int): Int {
        if (!isAvailable || pid <= 0) return Int.MIN_VALUE
        return nativeWaitFor(pid)
    }

    fun killProcessGroup(pid: Int, signal: Int): Boolean {
        if (!isAvailable || pid <= 0) return false
        return nativeKillProcessGroup(pid, signal) == 0
    }

    fun closeFd(fd: Int) {
        if (isAvailable && fd >= 0) {
            nativeCloseFd(fd)
        }
    }
}
