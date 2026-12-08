package app.xiangyue.phase.commands

import app.xiangyue.phase.bridge.commands.ShellExecutionRequest
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Loopback HTTP bridge allowing Ubuntu processes to invoke [AndroidShellHost]
 * via `/usr/local/bin/android-sh` using an ephemeral in-memory bearer token.
 */
class AndroidShellBridgeServer(
    private val shellHost: AndroidShellHost,
    private val resolveActiveChannel: () -> String,
) {
    data class Endpoint(val url: String, val token: String)

    private val exceptionHandler = CoroutineExceptionHandler { _, _ -> }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO + exceptionHandler)
    private val lock = Any()
    private val parentExecutions = ConcurrentHashMap<String, MutableSet<String>>()

    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var endpoint: Endpoint? = null

    fun ensureStarted(): Endpoint {
        endpoint?.let { return it }
        synchronized(lock) {
            endpoint?.let { return it }
            val socket = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
            val tokenBytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
            val token = tokenBytes.joinToString("") { "%02x".format(it) }
            val created = Endpoint("http://127.0.0.1:${socket.localPort}/exec", token)
            serverSocket = socket
            endpoint = created
            scope.launch { acceptLoop(socket, token) }
            return created
        }
    }

    fun cancelForParent(parentProcessId: String) {
        val ids = parentExecutions.remove(parentProcessId) ?: return
        ids.forEach { shellHost.cancel(it) }
    }

    fun close() {
        synchronized(lock) {
            runCatching { serverSocket?.close() }
            serverSocket = null
            endpoint = null
        }
        parentExecutions.keys.toList().forEach(::cancelForParent)
    }

    private fun acceptLoop(socket: ServerSocket, token: String) {
        while (!socket.isClosed) {
            val client = try {
                socket.accept()
            } catch (_: Exception) {
                break
            }
            scope.launch {
                try {
                    handleClient(client, token)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // Best-effort close on client timeout/reset without crashing host process.
                    runCatching { client.close() }
                }
            }
        }
    }

    private suspend fun handleClient(client: Socket, expectedToken: String) {
        client.use { socket ->
            socket.soTimeout = SOCKET_TIMEOUT_MS
            val input = BufferedInputStream(socket.getInputStream())
            val headerBytes = readUntilHeaderEnd(input) ?: run {
                writeResponse(socket, 400, errorJson("invalidRequest", "无效请求头"))
                return
            }
            val headerText = headerBytes.toString(Charsets.ISO_8859_1)
            val lines = headerText.split("\r\n")
            if (lines.isEmpty()) {
                writeResponse(socket, 400, errorJson("invalidRequest", "请求为空"))
                return
            }
            val requestLine = lines.first().split(" ")
            if (requestLine.size < 2 || requestLine[0] != "POST" || requestLine[1] != "/exec") {
                writeResponse(socket, 404, errorJson("notFound", "仅支持 POST /exec"))
                return
            }
            val headers = mutableMapOf<String, String>()
            for (line in lines.drop(1)) {
                val sep = line.indexOf(':')
                if (sep <= 0) continue
                headers[line.substring(0, sep).trim().lowercase()] =
                    line.substring(sep + 1).trim()
            }
            val auth = headers["authorization"] ?: ""
            val providedToken = auth.removePrefix("Bearer ").takeIf { auth.startsWith("Bearer ") } ?: ""
            if (!MessageDigest.isEqual(
                    providedToken.toByteArray(Charsets.UTF_8),
                    expectedToken.toByteArray(Charsets.UTF_8),
                )
            ) {
                writeResponse(socket, 403, errorJson("unauthorized", "桥接鉴权失败"))
                return
            }
            val contentLength = headers["content-length"]?.toIntOrNull() ?: 0
            if (contentLength <= 0 || contentLength > MAX_BODY_BYTES) {
                writeResponse(socket, 400, errorJson("invalidRequest", "请求体为空或超过限制"))
                return
            }
            val bodyBytes = readExact(input, contentLength) ?: run {
                writeResponse(socket, 400, errorJson("invalidRequest", "请求体不完整"))
                return
            }
            val payload = try {
                JSONObject(bodyBytes.toString(Charsets.UTF_8))
            } catch (_: Exception) {
                writeResponse(socket, 400, errorJson("invalidJson", "JSON 格式无效"))
                return
            }
            val command = payload.optString("command", "")
            if (command.isBlank()) {
                writeResponse(socket, 400, errorJson("invalidCommand", "命令不能为空"))
                return
            }
            val cwd = payload.optString("cwd", "").takeIf { it.isNotBlank() }
            val timeoutMs = payload.optLong("timeoutMs", DEFAULT_TIMEOUT_MS)
                .coerceIn(1_000L, MAX_TIMEOUT_MS)
            val parentId = headers["x-phase-parent-process"]?.takeIf { it.isNotBlank() }
            val execId = "bridge-${UUID.randomUUID().toString().replace("-", "").take(20)}"
            val channel = resolveActiveChannel()

            val tracked = parentId?.let {
                parentExecutions.computeIfAbsent(it) { ConcurrentHashMap.newKeySet() }
            }
            tracked?.add(execId)
            val result = try {
                shellHost.execute(
                    ShellExecutionRequest(
                        id = execId,
                        channel = channel,
                        command = command,
                        cwd = cwd,
                        timeoutMs = timeoutMs,
                        environment = emptyMap(),
                    ),
                )
            } finally {
                tracked?.remove(execId)
            }
            val response = JSONObject().apply {
                put("status", result.status)
                put("channel", channel)
                put("exitCode", result.exitCode ?: JSONObject.NULL)
                put("stdout", result.stdout)
                put("stderr", result.stderr)
                put("truncated", result.truncated)
                put("errorCode", result.errorCode ?: JSONObject.NULL)
                put("errorMessage", result.errorMessage ?: JSONObject.NULL)
            }
            writeResponse(socket, 200, response.toString())
        }
    }

    private fun readUntilHeaderEnd(input: BufferedInputStream): ByteArray? {
        val out = ByteArrayOutputStream()
        var state = 0
        while (out.size() < MAX_HEADER_BYTES) {
            val b = input.read()
            if (b < 0) return null
            out.write(b)
            state = when {
                state == 0 && b == '\r'.code -> 1
                state == 1 && b == '\n'.code -> 2
                state == 2 && b == '\r'.code -> 3
                state == 3 && b == '\n'.code -> return out.toByteArray()
                b == '\r'.code -> 1
                else -> 0
            }
        }
        return null
    }

    private fun readExact(input: BufferedInputStream, length: Int): ByteArray? {
        val out = ByteArray(length)
        var offset = 0
        while (offset < length) {
            val read = input.read(out, offset, length - offset)
            if (read < 0) return null
            offset += read
        }
        return out
    }

    private fun errorJson(code: String, message: String): String =
        JSONObject().apply {
            put("status", "error")
            put("exitCode", JSONObject.NULL)
            put("stdout", "")
            put("stderr", "")
            put("truncated", false)
            put("errorCode", code)
            put("errorMessage", message)
        }.toString()

    private fun writeResponse(socket: Socket, statusCode: Int, jsonBody: String) {
        val statusText = when (statusCode) {
            200 -> "OK"
            400 -> "Bad Request"
            403 -> "Forbidden"
            404 -> "Not Found"
            else -> "Error"
        }
        val bodyBytes = jsonBody.toByteArray(Charsets.UTF_8)
        val header = buildString {
            append("HTTP/1.1 ").append(statusCode).append(' ').append(statusText).append("\r\n")
            append("Content-Type: application/json; charset=utf-8\r\n")
            append("Content-Length: ").append(bodyBytes.size).append("\r\n")
            append("Connection: close\r\n\r\n")
        }.toByteArray(Charsets.ISO_8859_1)
        runCatching {
            val output = socket.getOutputStream()
            output.write(header)
            output.write(bodyBytes)
            output.flush()
        }
    }

    companion object {
        private const val MAX_HEADER_BYTES = 16 * 1024
        private const val MAX_BODY_BYTES = 128 * 1024
        private const val DEFAULT_TIMEOUT_MS = 60_000L
        private const val MAX_TIMEOUT_MS = 300_000L
        private const val SOCKET_TIMEOUT_MS = 310_000
    }
}
