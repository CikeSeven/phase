package app.xiangyue.phase.workspace

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.system.Os
import android.system.OsConstants
import app.xiangyue.phase.bridge.process.*
import app.xiangyue.phase.commands.AndroidShellBridgeServer
import app.xiangyue.phase.execution.ExecutionService
import java.io.ByteArrayOutputStream
import java.io.File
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
    private val seen = ConcurrentHashMap.newKeySet<String>()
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
        val notifications = context.getSystemService(NotificationManager::class.java)
        check(
            notifications.areNotificationsEnabled() &&
                (Build.VERSION.SDK_INT < 26 ||
                    notifications.getNotificationChannel(ExecutionService.CHANNEL_ID)?.importance != NotificationManager.IMPORTANCE_NONE),
        ) { "notificationsRequired" }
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

    override suspend fun start(spec: LinuxProcessSpec) {
        require(idPattern.matches(spec.ownerId) && owners[spec.ownerId]?.isCompleted == true && idPattern.matches(spec.processId))
        require(platformInfo().available)
        // Only the fixed Ubuntu root or an installer staging root can execute.
        val rootfs = UbuntuFilesystemLayout.managedRootfs(root, spec.rootfs)
        require(spec.executable.startsWith("/") && spec.executable.length <= 4096 && !spec.executable.contains('\u0000'))
        require(spec.cwd.startsWith("/") && spec.cwd.length <= 4096 && !spec.cwd.contains('\u0000'))
        require(spec.timeoutMs == null || spec.timeoutMs!! >= 1)
        require(spec.outputLimitBytes == null || spec.outputLimitBytes!! in 1..(64L * 1024 * 1024))
        require(spec.argv.size <= 128 && spec.argv.sumOf { it.length } <= 131072 && spec.argv.none { it.contains('\u0000') })
        require(spec.environment.size <= 64 && spec.environment.all { (key, value) -> key.matches(Regex("[A-Za-z_][A-Za-z0-9_]*")) && !value.contains('\u0000') && value.length <= 32768 })
        require(spec.bindMounts.size <= 32 && spec.bindMounts.all { isValidStorageMount(it) })
        val fixOwnerDir = spec.fixOwnerDirectory?.let { raw ->
            val file = File(raw).canonicalFile
            val sessionsBase = UbuntuFilesystemLayout.sessions(root).canonicalPath + File.separator
            val projectsBase = UbuntuFilesystemLayout.projects(root).canonicalPath + File.separator
            require(
                file.isDirectory &&
                    (file.path.startsWith(sessionsBase) || file.path.startsWith(projectsBase)),
            )
            file.path
        }
        require(seen.add(spec.processId)) { "processIdAlreadyUsed" }
        val useRootChroot = spec.useRootChroot && isRootEnabled()
        val running = Running(spec, rootfs, useRootChroot, fixOwnerDir)
        tasks[spec.processId] = running
        scope.launch { running.run() }
        withTimeout(10000) { running.awaitStarted() }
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

    private fun prepareGuestHelpers(rootfs: File, enableBridge: Boolean, useRootChroot: Boolean) {
        if (enableBridge) {
            runCatching {
                val binDir = File(rootfs, "usr/local/bin")
                if (binDir.isDirectory || binDir.mkdirs()) {
                    val scriptFile = File(binDir, "android-sh")
                    val current = if (scriptFile.isFile) runCatching { scriptFile.readText() }.getOrNull() else null
                    if (current != ANDROID_SH_SCRIPT) {
                        scriptFile.writeText(ANDROID_SH_SCRIPT)
                    }
                    Os.chmod(scriptFile.path, 493) // 0755
                }
            }
        }
        if (useRootChroot) {
            runCatching {
                val aptConfDir = File(rootfs, "etc/apt/apt.conf.d")
                if (aptConfDir.isDirectory) {
                    val conf = File(aptConfDir, "99phase-chroot")
                    val content = "APT::Sandbox::User \"root\";\n"
                    val current = if (conf.isFile) runCatching { conf.readText() }.getOrNull() else null
                    if (current != content) {
                        conf.writeText(content)
                    }
                }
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
        val rootfs: File,
        val useRootChroot: Boolean,
        val fixOwnerDir: String?,
    ) {
        val done = CompletableDeferred<Unit>()
        private val inputMutex = Mutex()
        private val eventMutex = Mutex()
        private val started = CompletableDeferred<Unit>()
        @Volatile private var process: Process? = null
        @Volatile private var pid = 0
        @Volatile private var cancelled = false
        @Volatile private var timedOut = false
        @Volatile private var limited = false
        @Volatile private var terminating = false
        private var sequence = 0L
        private var received = 0L
        private val outputLimit = spec.outputLimitBytes ?: Long.MAX_VALUE
        private var error: String? = null
        private val resultFile = File(File(root, "processes").apply { mkdirs() }, spec.processId)
        private val temporary = File(resultFile.parentFile, "tmp-${spec.processId}").apply { mkdirs() }

        fun terminate(cancelled: Boolean = false, timeout: Boolean = false) {
            val targetPid: Int
            synchronized(this) {
                this.cancelled = this.cancelled || cancelled
                timedOut = timedOut || timeout
                terminating = true
                targetPid = pid
            }
            bridgeServer?.cancelForParent(spec.processId)
            if (targetPid > 0) {
                if (useRootChroot) {
                    scope.launch(Dispatchers.IO) {
                        runCatching {
                            ProcessBuilder("su", "-c", "kill -TERM $targetPid").start().waitFor()
                        }
                        delay(1_200)
                        if (!done.isCompleted) {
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
            } else if (useRootChroot) {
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
                    process!!.outputStream.write(bytes)
                    process!!.outputStream.flush()
                }
            }
        }

        suspend fun closeInput() {
            started.await()
            inputMutex.withLock {
                withContext(Dispatchers.IO) { process!!.outputStream.close() }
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
            try {
                val buffer = ByteArray(16384)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    val accepted = synchronized(this) {
                        val size = minOf(count.toLong(), (outputLimit - received).coerceAtLeast(0)).toInt()
                        received += size
                        if (size < count || received == outputLimit) limited = true
                        size
                    }
                    if (accepted > 0) emit(kind, buffer.copyOf(accepted))
                    if (limited) terminate()
                }
            } catch (_: Exception) {
                error = "outputReadFailed"
                terminate()
            }
        }

        suspend fun run() {
            var timeout: Job? = null
            var exitCode: Long? = null
            var signal: Long? = null
            try {
                if (terminating) return
                sharedExchangeDir.mkdirs()
                prepareGuestHelpers(
                    rootfs = rootfs,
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
                        rootfs = rootfs,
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
                        rootfs = rootfs,
                        spec = spec,
                        extraEnvironment = extraEnv,
                        mountPairs = mountPairs,
                    )
                    val builder = ProcessBuilder(args).directory(rootfs)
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
                    out.join()
                    err.join()
                }
                val status = if (resultFile.isFile) resultFile.readText().trim().split(' ').map(String::toLong) else emptyList()
                if (status.size == 2) {
                    exitCode = status[0].takeIf { it >= 0 }
                    signal = status[1].takeIf { it > 0 }
                }
            } catch (_: Exception) {
                error = "processFailed"
                terminate()
                process?.waitFor()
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
