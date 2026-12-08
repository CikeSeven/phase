package app.xiangyue.phase.browser

import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.UUID

/**
 * 浏览器受控下载工具（纯 JVM 可测）：
 *
 * - 强校验初始 URL 与每一跳重定向均符合 [BrowserUrlPolicy]（仅允许 http/https，禁携带 userinfo）；
 * - 流式落盘至应用私有临时目录，实时校验最大字节上限（50 MiB）与取消标记并同步计算 SHA-256；
 * - 统一清理 `Content-Disposition` 与 URL 中的路径遍历字符，生成安全落盘文件名。
 */
object BrowserDownloadHelper {
    const val MAX_DOWNLOAD_BYTES = 50L * 1024L * 1024L
    const val MAX_UPLOAD_BYTES = 10L * 1024L * 1024L
    private const val MAX_REDIRECTS = 5
    private const val MAX_FILENAME_LENGTH = 120
    private const val BUFFER_BYTES = 16 * 1024

    sealed interface DownloadResult {
        data class Success(
            val tempFile: File,
            val fileName: String,
            val mimeType: String?,
            val sizeBytes: Long,
            val sha256: String,
        ) : DownloadResult

        data class Failure(val errorCode: String, val message: String) : DownloadResult
    }

    /**
     * 按优先级（`suggestedFileName` -> `Content-Disposition` -> URL 路径段 -> 默认名 + MIME 后缀）
     * 派生不含路径遍历与控制字符的安全文件名。
     */
    fun deriveSafeFileName(
        suggestedFileName: String?,
        contentDisposition: String?,
        url: String,
        mimeType: String?,
    ): String {
        val candidates = listOfNotNull(
            suggestedFileName?.trim()?.takeIf { it.isNotEmpty() },
            parseContentDispositionFileName(contentDisposition),
            extractUrlFileName(url),
        )
        for (candidate in candidates) {
            val cleaned = sanitizeFileNameSegment(candidate)
            if (cleaned.isNotEmpty()) {
                return ensureExtension(cleaned, mimeType)
            }
        }
        val ext = extensionForMimeType(mimeType)
        return if (ext != null) "download.$ext" else "download.bin"
    }

    internal fun parseContentDispositionFileName(header: String?): String? {
        if (header.isNullOrBlank()) return null
        // 优先匹配 RFC 5987 `filename*=UTF-8''...`
        val extMatch = Regex(
            """filename\*\s*=\s*[^']*''([^;]+)""",
            RegexOption.IGNORE_CASE,
        ).find(header)
        if (extMatch != null) {
            val raw = extMatch.groupValues[1].trim().trim('"')
            val decoded = runCatching { URLDecoder.decode(raw, "UTF-8") }.getOrDefault(raw)
            if (decoded.isNotBlank()) return decoded
        }
        val quotedMatch = Regex(
            """filename\s*=\s*"([^"]+)"""",
            RegexOption.IGNORE_CASE,
        ).find(header)
        if (quotedMatch != null) {
            val value = quotedMatch.groupValues[1].trim()
            if (value.isNotBlank()) return value
        }
        val bareMatch = Regex(
            """filename\s*=\s*([^;\s]+)""",
            RegexOption.IGNORE_CASE,
        ).find(header)
        return bareMatch?.groupValues?.get(1)?.trim()?.trim('"')?.takeIf { it.isNotBlank() }
    }

    internal fun extractUrlFileName(url: String): String? {
        val path = runCatching { URI(url).rawPath }.getOrNull().orEmpty()
        if (path.isBlank()) return null
        val segment = path.substringAfterLast('/').trim()
        if (segment.isBlank()) return null
        return runCatching { URLDecoder.decode(segment, "UTF-8") }.getOrDefault(segment)
    }

    internal fun sanitizeFileNameSegment(raw: String): String {
        val leaf = raw.replace('\\', '/').substringAfterLast('/')
        val sb = StringBuilder(leaf.length)
        for (ch in leaf) {
            if (ch.code < 0x20 || ch == '\u007F') continue
            if (ch == '/' || ch == '\\' || ch == ':' || ch == '*' || ch == '?' ||
                ch == '"' || ch == '<' || ch == '>' || ch == '|'
            ) {
                sb.append('_')
            } else {
                sb.append(ch)
            }
        }
        var cleaned = sb.toString().trim().trimStart('.')
        while (cleaned.contains("..")) {
            cleaned = cleaned.replace("..", "_")
        }
        cleaned = cleaned.trim()
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "_") return ""
        if (cleaned.length <= MAX_FILENAME_LENGTH) return cleaned
        val dot = cleaned.lastIndexOf('.')
        return if (dot > 0 && cleaned.length - dot <= 12) {
            val ext = cleaned.substring(dot)
            cleaned.substring(0, MAX_FILENAME_LENGTH - ext.length) + ext
        } else {
            cleaned.substring(0, MAX_FILENAME_LENGTH)
        }
    }

    private fun ensureExtension(name: String, mimeType: String?): String {
        if (name.contains('.') && !name.endsWith('.')) return name
        val ext = extensionForMimeType(mimeType) ?: return name
        return "$name.$ext"
    }

    private fun extensionForMimeType(mimeType: String?): String? {
        val clean = mimeType?.substringBefore(';')?.trim()?.lowercase().orEmpty()
        return when (clean) {
            "application/pdf" -> "pdf"
            "image/png" -> "png"
            "image/jpeg" -> "jpg"
            "image/webp" -> "webp"
            "image/gif" -> "gif"
            "image/svg+xml" -> "svg"
            "application/zip", "application/x-zip-compressed" -> "zip"
            "application/gzip" -> "gz"
            "application/json" -> "json"
            "text/plain" -> "txt"
            "text/csv" -> "csv"
            "text/html" -> "html"
            "text/markdown" -> "md"
            "video/mp4" -> "mp4"
            "audio/mpeg" -> "mp3"
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "xlsx"
            "application/vnd.android.package-archive" -> "apk"
            else -> null
        }
    }

    /**
     * 执行带 Cookie、UA 与重定向安全检查的流式下载。
     */
    fun downloadToTempFile(
        url: String,
        cacheDir: File,
        userAgent: String,
        cookieProvider: (String) -> String?,
        referer: String? = null,
        suggestedFileName: String? = null,
        hintedContentDisposition: String? = null,
        hintedMimeType: String? = null,
        timeoutMs: Int = 30_000,
        maxBytes: Long = MAX_DOWNLOAD_BYTES,
        isCancelled: () -> Boolean = { false },
    ): DownloadResult {
        var currentUrl = when (val check = BrowserUrlPolicy.validateNavigationUrl(url)) {
            is BrowserUrlPolicy.ValidationResult.Rejected ->
                return DownloadResult.Failure(check.errorCode, check.message)
            is BrowserUrlPolicy.ValidationResult.Allowed -> check.normalizedUrl
        }
        val safeReferer = BrowserUrlPolicy.sanitizeUrlForDisplay(referer).takeIf { it.isNotEmpty() }
        val boundedTimeout = timeoutMs.coerceIn(3_000, 60_000)

        var conn: HttpURLConnection? = null
        var tempFile: File? = null
        try {
            var redirects = 0
            while (true) {
                if (isCancelled()) {
                    return DownloadResult.Failure("cancelled", "下载已取消")
                }
                val connection = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    requestMethod = "GET"
                    connectTimeout = boundedTimeout.coerceAtMost(20_000)
                    readTimeout = boundedTimeout
                    setRequestProperty("User-Agent", userAgent)
                    setRequestProperty("Accept", "*/*")
                    if (safeReferer != null) {
                        setRequestProperty("Referer", safeReferer)
                    }
                    val cookie = cookieProvider(currentUrl)
                    if (!cookie.isNullOrBlank()) {
                        setRequestProperty("Cookie", cookie)
                    }
                }
                conn = connection
                val status = connection.responseCode
                if (status in listOf(301, 302, 303, 307, 308)) {
                    val location = connection.getHeaderField("Location")?.trim()
                    connection.disconnect()
                    conn = null
                    if (location.isNullOrEmpty()) {
                        return DownloadResult.Failure("downloadFailed", "下载重定向缺少目标地址")
                    }
                    if (++redirects > MAX_REDIRECTS) {
                        return DownloadResult.Failure("downloadFailed", "下载重定向次数过多")
                    }
                    val resolved = runCatching { URI(currentUrl).resolve(location).toString() }.getOrNull()
                        ?: return DownloadResult.Failure("invalidUrl", "无法解析下载重定向地址")
                    currentUrl = when (val check = BrowserUrlPolicy.validateNavigationUrl(resolved)) {
                        is BrowserUrlPolicy.ValidationResult.Rejected ->
                            return DownloadResult.Failure(check.errorCode, check.message)
                        is BrowserUrlPolicy.ValidationResult.Allowed -> check.normalizedUrl
                    }
                    continue
                }
                if (status !in 200..299) {
                    return DownloadResult.Failure(
                        "downloadFailed",
                        "下载失败（HTTP $status）",
                    )
                }

                val declaredLength = connection.contentLengthLong
                if (declaredLength > maxBytes) {
                    val maxMb = maxBytes / (1024L * 1024L)
                    return DownloadResult.Failure(
                        "downloadTooLarge",
                        "目标文件超过单次下载上限（$maxMb MiB）",
                    )
                }

                val responseDisposition = connection.getHeaderField("Content-Disposition")
                    ?: hintedContentDisposition
                val responseMime = connection.contentType?.substringBefore(';')?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: hintedMimeType?.substringBefore(';')?.trim()?.takeIf { it.isNotEmpty() }
                val safeName = deriveSafeFileName(
                    suggestedFileName = suggestedFileName,
                    contentDisposition = responseDisposition,
                    url = currentUrl,
                    mimeType = responseMime,
                )

                val dir = File(cacheDir, DOWNLOAD_CACHE_DIR).apply { mkdirs() }
                pruneOldDownloads(dir)
                val out = File(dir, "dl_${UUID.randomUUID()}_$safeName")
                tempFile = out

                val digest = MessageDigest.getInstance("SHA-256")
                var total = 0L
                connection.inputStream.use { input ->
                    FileOutputStream(out).use { output ->
                        val buffer = ByteArray(BUFFER_BYTES)
                        while (true) {
                            if (isCancelled()) {
                                out.delete()
                                return DownloadResult.Failure("cancelled", "下载已取消")
                            }
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read == 0) continue
                            total += read
                            if (total > maxBytes) {
                                out.delete()
                                val maxMb = maxBytes / (1024L * 1024L)
                                return DownloadResult.Failure(
                                    "downloadTooLarge",
                                    "目标文件超过单次下载上限（$maxMb MiB）",
                                )
                            }
                            digest.update(buffer, 0, read)
                            output.write(buffer, 0, read)
                        }
                    }
                }
                val sha256 = digest.digest().joinToString("") { "%02x".format(it) }
                return DownloadResult.Success(
                    tempFile = out,
                    fileName = safeName,
                    mimeType = responseMime,
                    sizeBytes = total,
                    sha256 = sha256,
                )
            }
        } catch (e: Throwable) {
            tempFile?.delete()
            if (isCancelled()) {
                return DownloadResult.Failure("cancelled", "下载已取消")
            }
            val msg = e.message?.trim()?.takeIf { it.isNotEmpty() } ?: "网络异常"
            return DownloadResult.Failure("downloadFailed", "文件下载失败：$msg")
        } finally {
            conn?.disconnect()
        }
    }

    fun clearDownloadCache(cacheDir: File) {
        val dir = File(cacheDir, DOWNLOAD_CACHE_DIR)
        if (!dir.exists()) return
        dir.listFiles()?.forEach { file ->
            if (file.isFile) file.delete()
        }
    }

    private fun pruneOldDownloads(dir: File) {
        val cutoff = System.currentTimeMillis() - DOWNLOAD_TTL_MS
        dir.listFiles()?.forEach { file ->
            if (file.isFile && file.lastModified() < cutoff) {
                file.delete()
            }
        }
    }

    private const val DOWNLOAD_CACHE_DIR = "browser_downloads"
    private const val DOWNLOAD_TTL_MS = 60 * 60 * 1000L
}
