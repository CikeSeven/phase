package app.xiangyue.phase.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

class BrowserDownloadHelperTest {
    @Test
    fun derivesSafeFileNameFromDispositionUrlAndMime() {
        assertEquals(
            "年度报告 2026.pdf",
            BrowserDownloadHelper.deriveSafeFileName(
                suggestedFileName = null,
                contentDisposition = "attachment; filename*=UTF-8''%E5%B9%B4%E5%BA%A6%E6%8A%A5%E5%91%8A%202026.pdf",
                url = "https://example.com/files/raw",
                mimeType = "application/pdf",
            ),
        )
        assertEquals(
            "passwd",
            BrowserDownloadHelper.deriveSafeFileName(
                suggestedFileName = "../../etc/passwd",
                contentDisposition = null,
                url = "https://example.com/a",
                mimeType = null,
            ),
        )
        assertEquals(
            "report.pdf",
            BrowserDownloadHelper.deriveSafeFileName(
                suggestedFileName = null,
                contentDisposition = "attachment; filename=\"report\"",
                url = "https://example.com/get?id=1",
                mimeType = "application/pdf",
            ),
        )
        assertEquals(
            "download.png",
            BrowserDownloadHelper.deriveSafeFileName(
                suggestedFileName = null,
                contentDisposition = null,
                url = "https://example.com/",
                mimeType = "image/png",
            ),
        )
    }

    @Test
    fun downloadsFileStreamsWithCookieAndComputesSha256() {
        val tempRoot = Files.createTempDirectory("phase_dl_test_").toFile()
        val payload = "hello phase browser download".toByteArray()
        var receivedCookie: String? = null
        val server = LoopbackHttpServer { path, headers ->
            receivedCookie = headers["cookie"]
            assertEquals("/files/sample", path)
            HttpResponse(
                status = 200,
                headers = mapOf(
                    "Content-Type" to "text/plain; charset=utf-8",
                    "Content-Disposition" to "attachment; filename=\"note.txt\"",
                ),
                body = payload,
            )
        }
        try {
            val url = "http://127.0.0.1:${server.port}/files/sample"
            val result = BrowserDownloadHelper.downloadToTempFile(
                url = url,
                cacheDir = tempRoot,
                userAgent = "PhaseTest/1.0",
                cookieProvider = { "sid=abc123" },
            )
            assertTrue(result is BrowserDownloadHelper.DownloadResult.Success)
            val ok = result as BrowserDownloadHelper.DownloadResult.Success
            assertEquals("note.txt", ok.fileName)
            assertEquals("text/plain", ok.mimeType)
            assertEquals(payload.size.toLong(), ok.sizeBytes)
            assertEquals("sid=abc123", receivedCookie)
            assertEquals(64, ok.sha256.length)
            assertTrue(ok.tempFile.exists())
            assertEquals("hello phase browser download", ok.tempFile.readText())
        } finally {
            server.close()
            tempRoot.deleteRecursively()
        }
    }

    @Test
    fun enforcesMaxBytesRedirectSafetyAndCancellation() {
        val tempRoot = Files.createTempDirectory("phase_dl_guard_").toFile()
        val server = LoopbackHttpServer { path, _ ->
            when (path) {
                "/big" -> HttpResponse(200, emptyMap(), ByteArray(4096) { 0x41 })
                "/bad-redirect" -> HttpResponse(
                    302,
                    mapOf("Location" to "file:///etc/hosts"),
                    ByteArray(0),
                )
                else -> HttpResponse(404, emptyMap(), ByteArray(0))
            }
        }
        try {
            val base = "http://127.0.0.1:${server.port}"
            val tooLarge = BrowserDownloadHelper.downloadToTempFile(
                url = "$base/big",
                cacheDir = tempRoot,
                userAgent = "PhaseTest/1.0",
                cookieProvider = { null },
                maxBytes = 1024L,
            )
            assertTrue(tooLarge is BrowserDownloadHelper.DownloadResult.Failure)
            assertEquals("downloadTooLarge", (tooLarge as BrowserDownloadHelper.DownloadResult.Failure).errorCode)

            val badRedirect = BrowserDownloadHelper.downloadToTempFile(
                url = "$base/bad-redirect",
                cacheDir = tempRoot,
                userAgent = "PhaseTest/1.0",
                cookieProvider = { null },
            )
            assertTrue(badRedirect is BrowserDownloadHelper.DownloadResult.Failure)
            assertEquals("unsupportedUrlScheme", (badRedirect as BrowserDownloadHelper.DownloadResult.Failure).errorCode)

            val cancelled = AtomicBoolean(true)
            val aborted = BrowserDownloadHelper.downloadToTempFile(
                url = "$base/big",
                cacheDir = tempRoot,
                userAgent = "PhaseTest/1.0",
                cookieProvider = { null },
                isCancelled = { cancelled.get() },
            )
            assertTrue(aborted is BrowserDownloadHelper.DownloadResult.Failure)
            assertEquals("cancelled", (aborted as BrowserDownloadHelper.DownloadResult.Failure).errorCode)

            val cacheSub = File(tempRoot, "browser_downloads")
            assertFalse(cacheSub.listFiles()?.any { it.isFile } == true)
        } finally {
            server.close()
            tempRoot.deleteRecursively()
        }
    }

    private data class HttpResponse(
        val status: Int,
        val headers: Map<String, String>,
        val body: ByteArray,
    )

    private class LoopbackHttpServer(
        private val handler: (path: String, headers: Map<String, String>) -> HttpResponse,
    ) : AutoCloseable {
        private val socket = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val port: Int get() = socket.localPort
        @Volatile private var running = true
        private val worker = thread(isDaemon = true) {
            while (running) {
                val client = try {
                    socket.accept()
                } catch (_: Throwable) {
                    break
                }
                try {
                    client.use { conn ->
                        val reader = BufferedReader(InputStreamReader(conn.getInputStream()))
                        val requestLine = reader.readLine() ?: return@use
                        val path = requestLine.split(' ').getOrNull(1) ?: "/"
                        val headers = LinkedHashMap<String, String>()
                        while (true) {
                            val line = reader.readLine() ?: break
                            if (line.isEmpty()) break
                            val sep = line.indexOf(':')
                            if (sep > 0) {
                                headers[line.substring(0, sep).trim().lowercase()] =
                                    line.substring(sep + 1).trim()
                            }
                        }
                        val resp = handler(path, headers)
                        val sb = StringBuilder()
                        sb.append("HTTP/1.1 ${resp.status} OK\r\n")
                        sb.append("Content-Length: ${resp.body.size}\r\n")
                        sb.append("Connection: close\r\n")
                        for ((k, v) in resp.headers) {
                            sb.append("$k: $v\r\n")
                        }
                        sb.append("\r\n")
                        val out = conn.getOutputStream()
                        out.write(sb.toString().toByteArray())
                        out.write(resp.body)
                        out.flush()
                    }
                } catch (_: Throwable) {
                    // 测试连接关闭忽略
                }
            }
        }

        override fun close() {
            running = false
            runCatching { socket.close() }
            worker.join(1000)
        }
    }
}
