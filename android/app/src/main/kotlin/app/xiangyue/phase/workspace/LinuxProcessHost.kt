package app.xiangyue.phase.workspace

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import app.xiangyue.phase.bridge.process.*
import app.xiangyue.phase.commands.AndroidShellBridgeServer
import app.xiangyue.phase.execution.ExecutionService
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Runtime handles only. Dart owns persisted runs and all tool policy decisions. */
class LinuxProcessHost(
    private val context: Context,
    private val flutter: LinuxProcessFlutterApi,
    private val bridgeServer: AndroidShellBridgeServer? = null,
    private val isRootEnabled: () -> Boolean = { false },
    private val onOwnerStopped: (String) -> Unit = {},
) : LinuxProcessHostApi {
    companion object {
        private const val DEFAULT_PATH =
            "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

        private val ANDROID_SH_SCRIPT = """
            #!/usr/bin/env python3
            import json
            import os
            import sys
            import urllib.error
            import urllib.request

            def usage():
                sys.stderr.write("Usage: android-sh [-C dir] [-t timeout_sec] [command...]\n")
                sys.exit(2)

            def main():
                url = os.environ.get("PHASE_ANDROID_BRIDGE_URL")
                token = os.environ.get("PHASE_ANDROID_BRIDGE_TOKEN")
                if not url or not token:
                    sys.stderr.write("android-sh: bridge unavailable in this process\n")
                    sys.exit(126)

                args = sys.argv[1:]
                cwd = None
                timeout_sec = 60.0
                i = 0
                while i < len(args):
                    arg = args[i]
                    if arg == "--":
                        i += 1
                        break
                    if arg in ("-h", "--help"):
                        usage()
                    if arg in ("-C", "--cwd"):
                        if i + 1 >= len(args):
                            usage()
                        cwd = args[i + 1]
                        i += 2
                        continue
                    if arg in ("-t", "--timeout"):
                        if i + 1 >= len(args):
                            usage()
                        try:
                            timeout_sec = float(args[i + 1])
                        except ValueError:
                            usage()
                        i += 2
                        continue
                    if arg == "-c":
                        i += 1
                        break
                    break

                rest = args[i:]
                if rest:
                    command = rest[0] if len(rest) == 1 else " ".join(rest)
                elif not sys.stdin.isatty():
                    command = sys.stdin.read()
                else:
                    usage()

                if not command.strip():
                    usage()

                if cwd is None:
                    pwd = os.getcwd()
                    if pwd.startswith("/storage/"):
                        cwd = pwd
                    elif pwd == "/sdcard" or pwd.startswith("/sdcard/"):
                        sdcard = os.environ.get("PHASE_SDCARD", "/storage/emulated/0")
                        cwd = sdcard + pwd[len("/sdcard"):]

                payload = {
                    "command": command,
                    "timeoutMs": max(1000, min(300000, int(timeout_sec * 1000))),
                }
                if cwd:
                    payload["cwd"] = cwd

                headers = {
                    "Authorization": f"Bearer {token}",
                    "Content-Type": "application/json",
                }
                parent_id = os.environ.get("PHASE_PARENT_PROCESS_ID")
                if parent_id:
                    headers["X-Phase-Parent-Process"] = parent_id

                req = urllib.request.Request(
                    url,
                    data=json.dumps(payload).encode("utf-8"),
                    headers=headers,
                    method="POST",
                )
                try:
                    with urllib.request.urlopen(req, timeout=timeout_sec + 15) as resp:
                        data = json.loads(resp.read().decode("utf-8", errors="replace"))
                except urllib.error.HTTPError as err:
                    body = err.read().decode("utf-8", errors="replace")
                    sys.stderr.write(f"android-sh: HTTP {err.code}: {body}\n")
                    sys.exit(1)
                except Exception as err:
                    sys.stderr.write(f"android-sh: request failed: {err}\n")
                    sys.exit(1)

                stdout = data.get("stdout") or ""
                stderr = data.get("stderr") or ""
                if stdout:
                    sys.stdout.write(stdout)
                    sys.stdout.flush()
                if stderr:
                    sys.stderr.write(stderr)
                    sys.stderr.flush()

                status = data.get("status")
                if status == "exited":
                    code = data.get("exitCode")
                    sys.exit(int(code) if code is not None else 1)
                if status == "timedOut":
                    sys.stderr.write("android-sh: timed out\n")
                    sys.exit(124)
                if status == "cancelled":
                    sys.stderr.write("android-sh: cancelled\n")
                    sys.exit(130)
                err_msg = data.get("errorMessage") or "execution failed"
                sys.stderr.write(f"android-sh: {err_msg}\n")
                sys.exit(1)

            if __name__ == "__main__":
                main()
        """.trimIndent() + "\n"

        fun isValidStorageMount(path: String): Boolean =
            path.startsWith("/storage/") &&
                path != "/storage/emulated" &&
                !path.contains('\u0000') &&
                !path.split('/').contains("..")

        fun resolveBindMountPairs(
            bindMounts: List<String>,
            sharedStorageRoot: String?,
            sharedExchangeDir: File?,
        ): List<Pair<String, String>> {
            val candidates = LinkedHashSet<String>()
            sharedExchangeDir?.takeIf { it.isDirectory && isValidStorageMount(it.path) }?.let {
                candidates.add(it.path)
            }
            for (path in bindMounts) {
                if (isValidStorageMount(path) && File(path).isDirectory) {
                    candidates.add(path)
                }
            }
            val pairs = mutableListOf<Pair<String, String>>()
            val seenGuests = HashSet<String>()
            for (path in candidates) {
                if (seenGuests.add(path)) {
                    pairs.add(path to path)
                }
            }
            val normalizedSdcard = sharedStorageRoot?.trimEnd('/')
            if (normalizedSdcard != null &&
                normalizedSdcard in candidates &&
                seenGuests.add("/sdcard")
            ) {
                pairs.add(normalizedSdcard to "/sdcard")
            }
            return pairs
        }

        /** Shared with native acceptance fixtures; no session/service bind or shell rewriting. */
        fun commandArguments(
            nativeDir: File,
            resultFile: File,
            rootfs: File,
            spec: LinuxProcessSpec,
            extraEnvironment: Map<String, String> = emptyMap(),
            mountPairs: List<Pair<String, String>>? = null,
        ): List<String> {
            val resolvedPairs = mountPairs ?: spec.bindMounts
                .distinct()
                .filter { isValidStorageMount(it) && File(it).isDirectory }
                .map { it to it }
            val mounts = resolvedPairs.flatMap { (host, guest) -> listOf("-b", "$host:$guest") }
            val mergedEnv = LinkedHashMap<String, String>().apply {
                put("HOME", "/root")
                put("PATH", DEFAULT_PATH)
                put("LANG", "C.UTF-8")
                put("TMPDIR", "/tmp")
                putAll(extraEnvironment)
                putAll(spec.environment)
            }
            return listOf(
                File(nativeDir, "libphase_exec.so").path,
                resultFile.path,
                // --link2symlink: PRoot turns hard links into
                // symlinks; dpkg's link(status, status-old) fails without it.
                File(nativeDir, "libphase_proot.so").path,
                "--kill-on-exit",
                "--link2symlink",
                "-0",
                "-r",
                rootfs.path,
                "-b",
                "/dev",
                "-b",
                "/proc",
            ) + mounts + listOf(
                "-w",
                spec.cwd,
                // PRoot may fall back when -w is invalid; env -C must fail before dispatch.
                "/usr/bin/env",
                "-i",
                "-C",
                spec.cwd,
            ) + mergedEnv.map { (key, value) -> "$key=$value" } + listOf(spec.executable) + spec.argv
        }

        private fun shellQuote(value: String): String =
            "'" + value.replace("'", "'\"'\"'") + "'"
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val owners = ConcurrentHashMap<String, CompletableDeferred<Unit>>()
    private val tasks = ConcurrentHashMap<String, Running>()
    private val seenLock = Any()
    private val seen = LinkedHashSet<String>()
    private val guestEtcLock = Any()
    private var service: ExecutionService? = null
    private val root = File(context.noBackupFilesDir, "linux").canonicalFile.apply { mkdirs() }
    private val sharedExchangeDir =
        File(context.getExternalFilesDir(null) ?: File(context.noBackupFilesDir, "shared"), "shared")
            .apply { mkdirs() }
            .canonicalFile
    @Suppress("DEPRECATION")
    private val sharedStorageRoot: String = Environment.getExternalStorageDirectory().absolutePath
    private val nativeDir = File(context.applicationInfo.nativeLibraryDir)
    private val idPattern = Regex("[a-zA-Z0-9_-]{1,100}")

    override fun platformInfo() = LinuxPlatformInfo(
        root.path,
        Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown",
        Build.SUPPORTED_ABIS.firstOrNull() == "arm64-v8a" &&
            File(nativeDir, "libphase_proot.so").canExecute() &&
            File(nativeDir, "libphase_loader.so").canExecute(),
        root.usableSpace,
        PtyNative.isAvailable,
    )

    override suspend fun setModes(paths: List<String>, modes: List<Long>) = withContext(Dispatchers.IO) {
        require(paths.size == modes.size && paths.size <= 256)
        val base = File(root, "staging").canonicalPath + File.separator
        paths.zip(modes).forEach { (path, mode) ->
            val file = File(path)
            require(file.canonicalPath.startsWith(base) && file.canonicalPath == file.absolutePath && mode in 0..511)
            Os.chmod(path, mode.toInt())
        }
    }

    override suspend fun fixRootfsOwnership() = withContext(Dispatchers.IO) {
        if (!isRootEnabled()) return@withContext
        val rootfs = UbuntuFilesystemLayout.rootfs(root)
        if (!rootfs.isDirectory) return@withContext
        val execBin = File(nativeDir, "libphase_exec.so").path
        val uid = Os.getuid()
        val gid = Os.getgid()
        val command = "exec ${shellQuote(execBin)} --fix-owner ${shellQuote(rootfs.path)} $uid $gid"
        runCatching {
            val process = ProcessBuilder("su", "-c", command).start()
            runCatching { process.outputStream.close() }
            withTimeoutOrNull(30_000) {
                withContext(Dispatchers.IO) { process.waitFor() }
            } ?: runCatching { process.destroyForcibly() }
        }
        Unit
    }

    override suspend fun beginTask(ownerId: String, label: String) {
        require(idPattern.matches(ownerId))
        val ready = CompletableDeferred<Unit>()
        val existing = owners.putIfAbsent(ownerId, ready)
        if (existing != null) {
            existing.await()
            return
        }
        try {
            withContext(Dispatchers.Main) {
                val intent = Intent(context, ExecutionService::class.java)
                    .putExtra(ExecutionService.PROCESS_OWNER, ownerId)
                    .putExtra(ExecutionService.TASK_LABEL, label.take(80))
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
            }
            withTimeout(5000) { ready.await() }
        } catch (error: Exception) {
            owners.remove(ownerId, ready)
            ready.completeExceptionally(error)
            throw IllegalStateException("processHostUnavailable")
        }
    }

    fun expectsStart(id: String) = owners.containsKey(id)
    fun serviceStarted(host: ExecutionService, id: String) {
        service = host
        owners[id]?.complete(Unit)
    }

    fun serviceFailed(id: String) {
        owners[id]?.completeExceptionally(IllegalStateException("processHostUnavailable"))
    }

    fun serviceStopped(host: ExecutionService) {
        if (service !== host) return
        service = null
        owners.keys.toList().forEach(::stopFromSystem)
    }

    fun stopFromSystem(ownerId: String) {
        onOwnerStopped(ownerId)
        owners.remove(ownerId)?.completeExceptionally(IllegalStateException("cancelled"))
        tasks.values.filter { it.spec.ownerId == ownerId }.forEach { it.terminate(cancelled = true) }
        scope.launch(Dispatchers.Main) { flutter.taskStopped(ownerId) }
        scope.launch { endTask(ownerId) }
    }

    override suspend fun endTask(ownerId: String) {
        owners.remove(ownerId)
        val owned = tasks.values.filter { it.spec.ownerId == ownerId }
        owned.forEach { it.terminate(cancelled = true) }
        owned.forEach { it.done.await() }
        withContext(Dispatchers.Main) { service?.finishProcess(ownerId) }
    }

    private fun isAllowedAppShellCwd(path: String): Boolean {
        if (path == "/") return true
        val dir = runCatching { File(path).canonicalFile }.getOrNull() ?: return false
        if (!dir.isDirectory) return false
        val allowedRoots = listOf(
            root.canonicalPath,
            context.filesDir.canonicalPath,
            sharedExchangeDir.canonicalPath,
        )
        return allowedRoots.any { base ->
            dir.path == base || dir.path.startsWith(base + File.separator)
        }
    }

    override suspend fun start(spec: LinuxProcessSpec) {
        require(idPattern.matches(spec.ownerId) && owners[spec.ownerId]?.isCompleted == true && idPattern.matches(spec.processId))
        val appShellPty = spec.usePty && spec.rootfs.isEmpty()
        if (spec.usePty) {
            require(PtyNative.isAvailable) { "ptyUnavailable" }
            require(spec.ptyRows in 1..500 && spec.ptyColumns in 1..500)
        }
        val rootfs: File? = if (appShellPty) {
            require(spec.executable == "/system/bin/sh")
            require(isAllowedAppShellCwd(spec.cwd))
            null
        } else {
            require(platformInfo().available)
            // Only the fixed Ubuntu root or an installer staging root can execute.
            UbuntuFilesystemLayout.managedRootfs(root, spec.rootfs)
        }
        require(spec.executable.startsWith("/") && spec.executable.length <= 4096 && !spec.executable.contains('\u0000'))
        require(spec.cwd.startsWith("/") && spec.cwd.length <= 4096 && !spec.cwd.contains('\u0000'))
        require(spec.timeoutMs == null || spec.timeoutMs >= 1)
        require(spec.outputLimitBytes == null || spec.outputLimitBytes in 1..(64L * 1024 * 1024))
        require(spec.argv.size <= 128 && spec.argv.sumOf { it.length } <= 131072 && spec.argv.none { it.contains('\u0000') })
        require(spec.environment.size <= 64 && spec.environment.all { (key, value) -> key.matches(Regex("[A-Za-z_][A-Za-z0-9_]*")) && !value.contains('\u0000') && value.length <= 32768 })
        require(spec.bindMounts.size <= 32 && spec.bindMounts.all { isValidStorageMount(it) })
        val fixOwnerDir = if (appShellPty) {
            null
        } else {
            spec.fixOwnerDirectory?.let { raw ->
                val file = File(raw).canonicalFile
                val sessionsBase = UbuntuFilesystemLayout.sessions(root).canonicalPath + File.separator
                val projectsBase = UbuntuFilesystemLayout.projects(root).canonicalPath + File.separator
                require(
                    file.isDirectory &&
                        (file.path.startsWith(sessionsBase) || file.path.startsWith(projectsBase)),
                )
                file.path
            }
        }
        val registered = synchronized(seenLock) {
            if (seen.contains(spec.processId)) {
                false
            } else {
                if (seen.size >= 4096) {
                    val oldest = seen.iterator()
                    if (oldest.hasNext()) {
                        oldest.next()
                        oldest.remove()
                    }
                }
                seen.add(spec.processId)
                true
            }
        }
        require(registered) { "processIdAlreadyUsed" }
        val useRootChroot = !appShellPty && spec.useRootChroot && isRootEnabled()
        val running = Running(spec, rootfs, useRootChroot, fixOwnerDir)
        tasks[spec.processId] = running
        scope.launch { running.run() }
        try {
            withTimeout(10000) { running.awaitStarted() }
        } catch (t: Throwable) {
            running.terminate(cancelled = true)
            throw t
        }
    }

    private fun owned(owner: String, id: String): Running =
        tasks[id]?.takeIf { it.spec.ownerId == owner } ?: throw IllegalStateException("processUnavailable")

    override suspend fun writeStdin(ownerId: String, processId: String, bytes: ByteArray) {
        require(bytes.size <= 65536)
        owned(ownerId, processId).write(bytes)
    }

    override suspend fun closeStdin(ownerId: String, processId: String) {
        val running = tasks[processId] ?: return
        require(running.spec.ownerId == ownerId)
        running.closeInput()
    }

    override suspend fun cancel(ownerId: String, processId: String) {
        val running = tasks[processId] ?: return
        require(running.spec.ownerId == ownerId)
        running.terminate(cancelled = true)
        running.done.await()
    }

    override suspend fun resize(ownerId: String, processId: String, rows: Long, columns: Long) {
        require(rows in 1..500 && columns in 1..500)
        owned(ownerId, processId).resize(rows.toInt(), columns.toInt())
    }

    private fun resolveContainedDirectory(
        rootfs: File,
        relativeSegments: List<String>,
        createMissing: Boolean,
    ): File? {
        val canonicalRoot = rootfs.canonicalFile
        val rootPrefix = canonicalRoot.path + File.separator
        var current = canonicalRoot
        for (segment in relativeSegments) {
            val next = File(current, segment)
            val stat = runCatching { Os.lstat(next.path) }.getOrNull()
            if (stat != null) {
                if (!OsConstants.S_ISDIR(stat.st_mode)) return null
            } else if (createMissing) {
                if (!next.mkdir() && !next.isDirectory) return null
                val createdStat = runCatching { Os.lstat(next.path) }.getOrNull() ?: return null
                if (!OsConstants.S_ISDIR(createdStat.st_mode)) return null
            } else {
                return null
            }
            if (!next.canonicalPath.startsWith(rootPrefix)) return null
            current = next
        }
        return current
    }

    private fun writeContainedHelper(
        rootfs: File,
        directory: File,
        fileName: String,
        content: String,
        mode: Int? = null,
    ) {
        val rootPrefix = rootfs.canonicalPath + File.separator
        if (!directory.canonicalPath.startsWith(rootPrefix)) return
        val target = File(directory, fileName)
        val stat = runCatching { Os.lstat(target.path) }.getOrNull()
        if (stat != null) {
            if (OsConstants.S_ISLNK(stat.st_mode)) {
                if (!target.delete()) return
            } else if (!OsConstants.S_ISREG(stat.st_mode)) {
                return
            }
        }
        val current = if (target.isFile) runCatching { target.readText() }.getOrNull() else null
        if (current != content) {
            target.writeText(content)
        }
        if (mode != null) {
            Os.chmod(target.path, mode)
        }
    }

    private fun prepareGuestHelpers(rootfs: File, enableBridge: Boolean, useRootChroot: Boolean) {
        syncGuestGroups(rootfs, useRootChroot)
        if (enableBridge) {
            runCatching {
                val binDir = resolveContainedDirectory(
                    rootfs,
                    listOf("usr", "local", "bin"),
                    createMissing = true,
                )
                if (binDir != null) {
                    writeContainedHelper(
                        rootfs = rootfs,
                        directory = binDir,
                        fileName = "android-sh",
                        content = ANDROID_SH_SCRIPT,
                        mode = 493, // 0755
                    )
                }
            }
        }
        if (useRootChroot) {
            runCatching {
                val aptConfDir = resolveContainedDirectory(
                    rootfs,
                    listOf("etc", "apt", "apt.conf.d"),
                    createMissing = false,
                )
                if (aptConfDir != null) {
                    writeContainedHelper(
                        rootfs = rootfs,
                        directory = aptConfDir,
                        fileName = "99phase-chroot",
                        content = "APT::Sandbox::User \"root\";\n",
                    )
                }
            }
        }
    }

    private fun syncGuestGroups(rootfs: File, useRootChroot: Boolean) {
        runCatching {
            val targetGids = GuestGroupSync.collectTargetGids(
                processGids = GuestGroupSync.readProcessSupplementaryGids(),
                useRootChroot = useRootChroot,
            )
            if (targetGids.isEmpty()) return
            synchronized(guestEtcLock) {
                GuestGroupSync.sync(
                    rootfs = rootfs,
                    targetGids = targetGids,
                    readPosixMode = { file ->
                        runCatching { Os.lstat(file.path) }
                            .getOrNull()
                            ?.takeIf { OsConstants.S_ISREG(it.st_mode) }
                            ?.let { it.st_mode and 0x1FF }
                    },
                    writePosixMode = { file, mode ->
                        Os.chmod(file.path, mode)
                    },
                )
            }
        }
    }

    private fun writeChrootSpecFile(
        file: File,
        rootfs: File,
        spec: LinuxProcessSpec,
        mountPairs: List<Pair<String, String>>,
        mergedEnv: Map<String, String>,
        fixOwnerDir: String?,
    ) {
        val out = ByteArrayOutputStream()
        fun record(tag: Char, value: String) {
            out.write(tag.code)
            out.write(value.toByteArray(Charsets.UTF_8))
            out.write(0)
        }
        record('R', rootfs.path)
        record('W', spec.cwd)
        record('X', spec.executable)
        for (arg in spec.argv) {
            record('A', arg)
        }
        for ((key, value) in mergedEnv) {
            record('E', "$key=$value")
        }
        for ((host, guest) in mountPairs) {
            record('M', host)
            record('G', guest)
        }
        record('U', Os.getuid().toString())
        record('I', Os.getgid().toString())
        if (fixOwnerDir != null) {
            record('F', fixOwnerDir)
        }
        file.writeBytes(out.toByteArray())
        runCatching { Os.chmod(file.path, 420) } // 0644
    }

    private inner class Running(
        val spec: LinuxProcessSpec,
        val rootfs: File?,
        val useRootChroot: Boolean,
        val fixOwnerDir: String?,
    ) {
        val done = CompletableDeferred<Unit>()
        private val inputMutex = Mutex()
        private val eventMutex = Mutex()
        private val started = CompletableDeferred<Unit>()
        private val ptyFdLock = Any()
        @Volatile private var process: Process? = null
        @Volatile private var ptyFd: ParcelFileDescriptor? = null
        @Volatile private var ptyOut: FileOutputStream? = null
        @Volatile private var pid = 0
        @Volatile private var cancelled = false
        @Volatile private var timedOut = false
        @Volatile private var limited = false
        @Volatile private var terminating = false
        @Volatile private var reaped = false
        private var sequence = 0L
        private var received = 0L
        private val outputLimit = spec.outputLimitBytes ?: Long.MAX_VALUE
        private var error: String? = null
        private val resultFile = File(File(root, "processes").apply { mkdirs() }, spec.processId)
        private val temporary = File(resultFile.parentFile, "tmp-${spec.processId}").apply { mkdirs() }

        private fun closePtyMaster() {
            val fdToClose: ParcelFileDescriptor?
            val outToClose: FileOutputStream?
            synchronized(ptyFdLock) {
                fdToClose = ptyFd
                outToClose = ptyOut
                ptyFd = null
                ptyOut = null
            }
            try { outToClose?.close() } catch (_: Exception) { }
            try { fdToClose?.close() } catch (_: Exception) { }
        }

        fun resize(rows: Int, cols: Int) {
            if (!spec.usePty) return
            synchronized(ptyFdLock) {
                val fd = ptyFd?.fd ?: -1
                if (fd >= 0) {
                    PtyNative.setWindowSize(fd, rows, cols)
                }
            }
        }

        fun terminate(cancelled: Boolean = false, timeout: Boolean = false) {
            val targetPid: Int
            synchronized(this) {
                this.cancelled = this.cancelled || cancelled
                timedOut = timedOut || timeout
                terminating = true
                targetPid = pid
            }
            bridgeServer?.cancelForParent(spec.processId)
            if (spec.usePty) {
                if (targetPid > 0 && !reaped) {
                    PtyNative.killProcessGroup(targetPid, OsConstants.SIGHUP)
                    PtyNative.killProcessGroup(targetPid, OsConstants.SIGTERM)
                    scope.launch(Dispatchers.IO) {
                        if (useRootChroot && !reaped) {
                            runCatching {
                                ProcessBuilder("su", "-c", "kill -HUP -$targetPid 2>/dev/null; kill -TERM -$targetPid 2>/dev/null; kill -TERM $targetPid 2>/dev/null").start().waitFor()
                            }
                        }
                        delay(1_000)
                        if (!reaped && !done.isCompleted) {
                            PtyNative.killProcessGroup(targetPid, OsConstants.SIGKILL)
                            if (useRootChroot && !reaped) {
                                runCatching {
                                    ProcessBuilder("su", "-c", "kill -KILL -$targetPid 2>/dev/null; kill -KILL $targetPid 2>/dev/null").start().waitFor()
                                }
                            }
                            closePtyMaster()
                        }
                    }
                } else {
                    closePtyMaster()
                }
                return
            }
            if (targetPid > 0 && !reaped) {
                if (useRootChroot) {
                    scope.launch(Dispatchers.IO) {
                        if (!reaped) {
                            runCatching {
                                ProcessBuilder("su", "-c", "kill -TERM $targetPid").start().waitFor()
                            }
                        }
                        delay(1_200)
                        if (!reaped && !done.isCompleted) {
                            runCatching {
                                ProcessBuilder("su", "-c", "kill -KILL $targetPid").start().waitFor()
                            }
                            runCatching { process?.destroyForcibly() }
                        }
                    }
                } else {
                    try {
                        Os.kill(targetPid, OsConstants.SIGTERM)
                    } catch (_: Exception) {
                    }
                }
            } else if (useRootChroot && !reaped) {
                runCatching { process?.destroyForcibly() }
            }
            // The supervisor sends TERM, then KILL, and reaps the entire group.
        }

        suspend fun awaitStarted() {
            started.await()
        }

        suspend fun write(bytes: ByteArray) {
            started.await()
            inputMutex.withLock {
                check(!terminating && !done.isCompleted)
                withContext(Dispatchers.IO) {
                    if (spec.usePty) {
                        val out = ptyOut ?: throw IllegalStateException("processUnavailable")
                        out.write(bytes)
                        out.flush()
                    } else {
                        process!!.outputStream.write(bytes)
                        process!!.outputStream.flush()
                    }
                }
            }
        }

        suspend fun closeInput() {
            started.await()
            inputMutex.withLock {
                withContext(Dispatchers.IO) {
                    if (spec.usePty) {
                        // Send EOT (Ctrl-D) rather than closing the master PTY fd, which would drop output.
                        ptyOut?.let { out ->
                            runCatching {
                                out.write(0x04)
                                out.flush()
                            }
                        }
                    } else {
                        process!!.outputStream.close()
                    }
                }
            }
        }

        suspend fun emit(kind: LinuxEventKind, bytes: ByteArray? = null, code: Long? = null, signal: Long? = null) {
            eventMutex.withLock {
                val event = LinuxProcessEvent(
                    spec.ownerId,
                    spec.processId,
                    sequence++,
                    kind,
                    bytes,
                    code,
                    signal,
                    error,
                    cancelled,
                    timedOut,
                    limited,
                )
                withContext(Dispatchers.Main) {
                    withTimeout(10000) {
                        flutter.event(event)
                    }
                }
            }
        }

        suspend fun pump(input: java.io.InputStream, kind: LinuxEventKind) {
            val pending = ByteArrayOutputStream(32768)
            try {
                val buffer = ByteArray(16384)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    var chunk = count
                    while (chunk > 0) {
                        val accepted = synchronized(this) {
                            val size = minOf(chunk.toLong(), (outputLimit - received).coerceAtLeast(0)).toInt()
                            received += size
                            if (size < chunk || received == outputLimit) limited = true
                            size
                        }
                        if (accepted > 0) pending.write(buffer, 0, accepted)
                        if (limited || pending.size() >= 32768) break
                        val avail = runCatching { input.available() }.getOrDefault(0)
                        if (avail <= 0) break
                        val toRead = minOf(buffer.size, 32768 - pending.size(), avail)
                        if (toRead <= 0) break
                        chunk = input.read(buffer, 0, toRead)
                    }
                    if (pending.size() > 0) {
                        emit(kind, pending.toByteArray())
                        pending.reset()
                    }
                    if (limited) {
                        terminate()
                        break
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (pending.size() > 0) {
                    runCatching { emit(kind, pending.toByteArray()) }
                    pending.reset()
                }
                error = "outputReadFailed"
                terminate()
            }
        }

        suspend fun pumpPty(input: FileInputStream) {
            val buffer = ByteArray(8192)
            val pending = ByteArrayOutputStream(32768)
            try {
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (count > 0) {
                        pending.write(buffer, 0, count)
                        // Drain immediately buffered PTY bytes up to 32 KiB without delaying interactive echo.
                        while (pending.size() < 32768) {
                            val avail = runCatching { input.available() }.getOrDefault(0)
                            if (avail <= 0) break
                            val nextRead = input.read(buffer, 0, minOf(buffer.size, 32768 - pending.size(), avail))
                            if (nextRead <= 0) break
                            pending.write(buffer, 0, nextRead)
                        }
                        emit(LinuxEventKind.STDOUT, pending.toByteArray())
                        pending.reset()
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: IOException) {
                if (pending.size() > 0) {
                    runCatching { emit(LinuxEventKind.STDOUT, pending.toByteArray()) }
                    pending.reset()
                }
                // On Linux/Android, closing the slave PTY triggers EIO on master reads.
            } catch (_: Exception) {
                if (pending.size() > 0) {
                    runCatching { emit(LinuxEventKind.STDOUT, pending.toByteArray()) }
                    pending.reset()
                }
                if (!terminating) {
                    error = "outputReadFailed"
                    terminate()
                }
            }
        }

        private suspend fun runPty() {
            var timeout: Job? = null
            var exitCode: Long? = null
            var signal: Long? = null
            try {
                if (terminating) return
                sharedExchangeDir.mkdirs()
                val ptyCmd: String
                val hostCwd: String
                val ptyArgs: List<String>
                val hostEnv: Map<String, String>
                val managedRootfs = rootfs
                if (managedRootfs == null) {
                    ptyCmd = "/system/bin/sh"
                    hostCwd = spec.cwd
                    ptyArgs = listOf("/system/bin/sh") + spec.argv
                    hostEnv = LinkedHashMap<String, String>().apply {
                        put("TERM", "xterm-256color")
                        put("COLORTERM", "truecolor")
                        put("HOME", sharedExchangeDir.path)
                        put("PATH", "/system/bin:/system/xbin:/vendor/bin")
                        put("TMPDIR", temporary.path)
                        putAll(spec.environment)
                    }
                } else {
                    prepareGuestHelpers(
                        rootfs = managedRootfs,
                        enableBridge = spec.enableAndroidBridge && bridgeServer != null,
                        useRootChroot = useRootChroot,
                    )
                    val extraEnv = LinkedHashMap<String, String>().apply {
                        put("TERM", "xterm-256color")
                        put("COLORTERM", "truecolor")
                        put("PHASE_SHARED", sharedExchangeDir.path)
                        put("PHASE_SDCARD", sharedStorageRoot)
                        put("PHASE_CWD", spec.cwd)
                        put("PHASE_LINUX_BACKEND", if (useRootChroot) "root" else "proot")
                        if (spec.enableAndroidBridge && bridgeServer != null) {
                            val endpoint = bridgeServer.ensureStarted()
                            put("PHASE_ANDROID_BRIDGE_URL", endpoint.url)
                            put("PHASE_ANDROID_BRIDGE_TOKEN", endpoint.token)
                            put("PHASE_PARENT_PROCESS_ID", spec.processId)
                        }
                    }
                    val mountPairs = resolveBindMountPairs(
                        bindMounts = spec.bindMounts,
                        sharedStorageRoot = sharedStorageRoot,
                        sharedExchangeDir = sharedExchangeDir,
                    )
                    val mergedEnv = LinkedHashMap<String, String>().apply {
                        put("HOME", "/root")
                        put("PATH", DEFAULT_PATH)
                        put("LANG", "C.UTF-8")
                        put("TMPDIR", "/tmp")
                        putAll(extraEnv)
                        putAll(spec.environment)
                    }
                    if (useRootChroot) {
                        val specFile = File(temporary, "chroot.spec")
                        writeChrootSpecFile(
                            file = specFile,
                            rootfs = managedRootfs,
                            spec = spec,
                            mountPairs = mountPairs,
                            mergedEnv = mergedEnv,
                            fixOwnerDir = fixOwnerDir,
                        )
                        val execBin = File(nativeDir, "libphase_exec.so").path
                        val suCommand = "exec ${shellQuote(execBin)} --root-chroot-pty ${shellQuote(specFile.path)}"
                        ptyCmd = "/system/bin/sh"
                        hostCwd = managedRootfs.path
                        ptyArgs = listOf("/system/bin/sh", "-c", "exec su -c ${shellQuote(suCommand)}")
                        hostEnv = mapOf(
                            "PATH" to "/sbin:/system/sbin:/system/bin:/system/xbin:/su/bin:/debug_ramdisk:/vendor/bin",
                            "TERM" to (mergedEnv["TERM"] ?: "xterm-256color"),
                        )
                    } else {
                        val prootBin = File(nativeDir, "libphase_proot.so").path
                        val mounts = mountPairs.flatMap { (host, guest) -> listOf("-b", "$host:$guest") }
                        ptyCmd = prootBin
                        hostCwd = managedRootfs.path
                        ptyArgs = listOf(
                            prootBin,
                            "--kill-on-exit",
                            "--link2symlink",
                            "-0",
                            "-r",
                            managedRootfs.path,
                            "-b",
                            "/dev",
                            "-b",
                            "/proc",
                        ) + mounts + listOf(
                            "-w",
                            spec.cwd,
                            "/usr/bin/env",
                            "-i",
                            "-C",
                            spec.cwd,
                        ) + mergedEnv.map { (k, v) -> "$k=$v" } + listOf(spec.executable) + spec.argv
                        hostEnv = mapOf(
                            "PROOT_LOADER" to File(nativeDir, "libphase_loader.so").path,
                            "PROOT_NO_SECCOMP" to "1",
                            "LD_LIBRARY_PATH" to nativeDir.path,
                            "TMPDIR" to temporary.path,
                            "PROOT_TMP_DIR" to temporary.path,
                        )
                    }
                }

                val pty = withContext(Dispatchers.IO) {
                    PtyNative.createSubprocess(
                        cmd = ptyCmd,
                        cwd = hostCwd,
                        args = ptyArgs,
                        env = hostEnv,
                        rows = spec.ptyRows.toInt(),
                        cols = spec.ptyColumns.toInt(),
                    )
                }
                val masterInput: FileInputStream
                synchronized(ptyFdLock) {
                    ptyFd = pty.masterFd
                    ptyOut = FileOutputStream(pty.masterFd.fileDescriptor)
                    masterInput = FileInputStream(pty.masterFd.fileDescriptor)
                }
                synchronized(this) {
                    pid = pty.pid
                    if (terminating) terminate()
                }
                timeout = spec.timeoutMs?.let { milliseconds ->
                    scope.launch {
                        delay(milliseconds)
                        terminate(timeout = true)
                    }
                }
                started.complete(Unit)
                emit(LinuxEventKind.STARTED)
                coroutineScope {
                    val pumpJob = launch(Dispatchers.IO) { pumpPty(masterInput) }
                    val waitResult = withContext(Dispatchers.IO) { PtyNative.waitFor(pty.pid) }
                    reaped = true
                    if (waitResult >= 0) {
                        exitCode = waitResult.toLong()
                    } else if (waitResult != Int.MIN_VALUE) {
                        signal = (-waitResult).toLong()
                    }
                    // Allow trailing PTY buffer bytes to drain, then close master if a detached grandchild held slave open.
                    withTimeoutOrNull(1_200) { pumpJob.join() }
                    closePtyMaster()
                    pumpJob.cancel()
                }
            } catch (_: Exception) {
                error = "processFailed"
                terminate()
                val targetPid = pid
                if (targetPid > 0 && !reaped) {
                    withContext(Dispatchers.IO) { PtyNative.waitFor(targetPid) }
                    reaped = true
                }
            } finally {
                timeout?.cancel()
                bridgeServer?.cancelForParent(spec.processId)
                started.completeExceptionally(IllegalStateException("processExited"))
                closePtyMaster()
                resultFile.delete()
                temporary.deleteRecursively()
                try { emit(LinuxEventKind.EXITED, code = exitCode, signal = signal) } catch (_: Exception) { }
                tasks.remove(spec.processId, this)
                done.complete(Unit)
            }
        }

        suspend fun run() {
            if (spec.usePty) {
                runPty()
                return
            }
            val managedRootfs = rootfs ?: return
            var timeout: Job? = null
            var exitCode: Long? = null
            var signal: Long? = null
            try {
                if (terminating) return
                sharedExchangeDir.mkdirs()
                prepareGuestHelpers(
                    rootfs = managedRootfs,
                    enableBridge = spec.enableAndroidBridge && bridgeServer != null,
                    useRootChroot = useRootChroot,
                )
                val extraEnv = LinkedHashMap<String, String>().apply {
                    put("PHASE_SHARED", sharedExchangeDir.path)
                    put("PHASE_SDCARD", sharedStorageRoot)
                    put("PHASE_CWD", spec.cwd)
                    put("PHASE_LINUX_BACKEND", if (useRootChroot) "root" else "proot")
                    if (spec.enableAndroidBridge && bridgeServer != null) {
                        val endpoint = bridgeServer.ensureStarted()
                        put("PHASE_ANDROID_BRIDGE_URL", endpoint.url)
                        put("PHASE_ANDROID_BRIDGE_TOKEN", endpoint.token)
                        put("PHASE_PARENT_PROCESS_ID", spec.processId)
                    }
                }
                val mountPairs = resolveBindMountPairs(
                    bindMounts = spec.bindMounts,
                    sharedStorageRoot = sharedStorageRoot,
                    sharedExchangeDir = sharedExchangeDir,
                )
                val child = if (useRootChroot) {
                    val mergedEnv = LinkedHashMap<String, String>().apply {
                        put("HOME", "/root")
                        put("PATH", DEFAULT_PATH)
                        put("LANG", "C.UTF-8")
                        put("TMPDIR", "/tmp")
                        putAll(extraEnv)
                        putAll(spec.environment)
                    }
                    val specFile = File(temporary, "chroot.spec")
                    writeChrootSpecFile(
                        file = specFile,
                        rootfs = managedRootfs,
                        spec = spec,
                        mountPairs = mountPairs,
                        mergedEnv = mergedEnv,
                        fixOwnerDir = fixOwnerDir,
                    )
                    val execBin = File(nativeDir, "libphase_exec.so").path
                    val suCommand = "exec ${shellQuote(execBin)} --root-chroot ${shellQuote(resultFile.path)} ${shellQuote(specFile.path)}"
                    ProcessBuilder("su", "-c", suCommand).start()
                } else {
                    val args = commandArguments(
                        nativeDir = nativeDir,
                        resultFile = resultFile,
                        rootfs = managedRootfs,
                        spec = spec,
                        extraEnvironment = extraEnv,
                        mountPairs = mountPairs,
                    )
                    val builder = ProcessBuilder(args).directory(managedRootfs)
                    builder.environment().apply {
                        clear()
                        put("PROOT_LOADER", File(nativeDir, "libphase_loader.so").path)
                        put("PROOT_NO_SECCOMP", "1")
                        put("LD_LIBRARY_PATH", nativeDir.path)
                        put("TMPDIR", temporary.path)
                        put("PROOT_TMP_DIR", temporary.path)
                    }
                    builder.start()
                }
                process = child
                timeout = spec.timeoutMs?.let { milliseconds ->
                    scope.launch {
                        delay(milliseconds)
                        terminate(timeout = true)
                    }
                }
                val header = ByteArray(8)
                java.io.DataInputStream(child.inputStream).readFully(header)
                val words = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
                check(words.int == 0x50484153)
                synchronized(this) {
                    pid = words.int
                    if (terminating) terminate()
                }
                started.complete(Unit)
                emit(LinuxEventKind.STARTED)
                coroutineScope {
                    val out = launch(Dispatchers.IO) { pump(child.inputStream, LinuxEventKind.STDOUT) }
                    val err = launch(Dispatchers.IO) { pump(child.errorStream, LinuxEventKind.STDERR) }
                    exitCode = withContext(Dispatchers.IO) { child.waitFor().toLong() }
                    reaped = true
                    out.join()
                    err.join()
                }
                val status = if (resultFile.isFile) {
                    resultFile.readText().trim().split(' ').mapNotNull(String::toLongOrNull)
                } else {
                    emptyList()
                }
                if (status.size == 2) {
                    exitCode = status[0].takeIf { it >= 0 }
                    signal = status[1].takeIf { it > 0 }
                }
            } catch (_: Exception) {
                error = "processFailed"
                terminate()
                if (!reaped) {
                    process?.waitFor()
                    reaped = true
                }
            } finally {
                timeout?.cancel()
                bridgeServer?.cancelForParent(spec.processId)
                started.completeExceptionally(IllegalStateException("processExited"))
                process?.let { p ->
                    try { p.outputStream.close() } catch (_: Exception) { }
                    try { p.inputStream.close() } catch (_: Exception) { }
                    try { p.errorStream.close() } catch (_: Exception) { }
                }
                resultFile.delete()
                temporary.deleteRecursively()
                try { emit(LinuxEventKind.EXITED, code = exitCode, signal = signal) } catch (_: Exception) { }
                tasks.remove(spec.processId, this)
                done.complete(Unit)
            }
        }
    }
}
