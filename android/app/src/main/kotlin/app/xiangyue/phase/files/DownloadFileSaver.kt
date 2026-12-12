package app.xiangyue.phase.files

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.annotation.RequiresApi
import app.xiangyue.phase.bridge.DownloadSaveResult
import app.xiangyue.phase.bridge.DownloadSaveStatus
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/**
 * 将本地允许读取的文件写入 Android 系统公共下载目录（`Download`），确保在手机文件管理器中直接可见。
 *
 * - 输入：已通过 [AllowedLocalFiles] 边界校验的源文件、期望文件名与期望 MIME 类型。
 * - 输出：[DownloadSaveResult]，包含保存状态、内容 URI、最终文件名、相对展示路径与实际文件路径（若可用）。
 * - 副作用：Android 10+ 经 `MediaStore.Downloads` 写入并在失败时删除未提交记录；Android 9 及以下写入公共
 *   `Download` 目录并在完成后触发 `MediaScannerConnection` 扫描。
 */
object DownloadFileSaver {
    const val MAX_DOWNLOAD_FILE_BYTES = 128L * 1024 * 1024
    private const val DEFAULT_DOWNLOADS_DIR = "Download"
    private const val MAX_STEM_UTF8_BYTES = 180
    private const val MAX_EXTENSION_CHARS = 16

    /**
     * 规范化下载文件名：剥离目录段、替换非法字符、去除前导点，并按 UTF-8 字节预算保留扩展名。
     */
    internal fun normalizeFileName(rawName: String, fallbackName: String = "phase_export"): String {
        val candidate = sanitizeBaseName(rawName).ifEmpty {
            sanitizeBaseName(fallbackName).ifEmpty { "phase_export" }
        }
        val dot = candidate.lastIndexOf('.')
        val hasValidExtension =
            dot > 0 && dot < candidate.length - 1 && candidate.length - dot - 1 <= MAX_EXTENSION_CHARS
        val rawStem = if (hasValidExtension) candidate.substring(0, dot) else candidate
        val ext = if (hasValidExtension) candidate.substring(dot) else ""
        val stem = truncateUtf8(rawStem, MAX_STEM_UTF8_BYTES).ifEmpty { "phase_export" }
        return "$stem$ext"
    }

    /**
     * 解析写入 `MediaStore.Downloads` 时使用的 MIME 类型。
     *
     * Android 10+ 的 MediaProvider 会校验 `DISPLAY_NAME` 扩展名与 `MIME_TYPE` 是否一致；
     * 若系统 `MimeTypeMap` 不认识该扩展名而强行传入自定义 MIME，可能被追加额外后缀（如 `.md.txt`）。
     * 因此优先采用系统 `MimeTypeMap` 对该扩展名的原生映射，不认识时回退为 `application/octet-stream` 以保持原扩展名。
     */
    internal fun resolveMediaStoreMimeType(
        rawMime: String?,
        displayName: String,
        platformMimeLookup: (String) -> String? = { ext ->
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
        },
    ): String {
        val ext = File(displayName).extension.lowercase()
        if (ext.isNotEmpty()) {
            val platformMime = platformMimeLookup(ext)?.trim()?.lowercase()
            if (!platformMime.isNullOrEmpty()) {
                return platformMime
            }
            return "application/octet-stream"
        }
        val clean = rawMime?.trim()?.lowercase().orEmpty()
        return clean.ifEmpty { "application/octet-stream" }
    }

    internal fun formatRelativeDownloadPath(relativeDir: String?, displayName: String): String {
        val dir = relativeDir
            ?.trim()
            ?.trim('/')
            ?.takeIf { it.isNotEmpty() }
            ?: DEFAULT_DOWNLOADS_DIR
        return "$dir/$displayName"
    }

    internal fun nextUniqueFile(dir: File, displayName: String): File {
        var target = File(dir, displayName)
        if (!target.exists()) return target
        val dot = displayName.lastIndexOf('.')
        val hasExtension = dot > 0 && dot < displayName.length - 1
        val stem = if (hasExtension) displayName.substring(0, dot) else displayName
        val ext = if (hasExtension) displayName.substring(dot) else ""
        var seq = 1
        while (target.exists() && seq < 1000) {
            target = File(dir, "${stem}_$seq$ext")
            seq += 1
        }
        if (target.exists()) {
            val suffix = UUID.randomUUID().toString().replace("-", "").take(8)
            target = File(dir, "${stem}_$suffix$ext")
        }
        return target
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    suspend fun saveViaMediaStore(
        context: Context,
        source: File,
        displayName: String,
        rawMimeType: String,
    ): DownloadSaveResult = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val storeMime = resolveMediaStoreMimeType(rawMimeType, displayName)
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, displayName)
            put(MediaStore.Downloads.MIME_TYPE, storeMime)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        var insertedUri: Uri? = null
        try {
            insertedUri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: return@withContext DownloadSaveResult(
                    status = DownloadSaveStatus.FAILED,
                    message = "无法在系统下载目录中创建文件记录",
                )
            source.inputStream().use { input ->
                (resolver.openOutputStream(insertedUri, "w") ?: error("outputUnavailable")).use { output ->
                    val buffer = ByteArray(65536)
                    var total = 0L
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= MAX_DOWNLOAD_FILE_BYTES)
                        output.write(buffer, 0, count)
                    }
                    output.flush()
                }
            }
            val ready = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
            resolver.update(insertedUri, ready, null, null)

            val savedInfo = querySavedMetadata(context, insertedUri)
            val actualName = savedInfo.displayName?.takeIf { it.isNotBlank() } ?: displayName
            val actualRelativePath = formatRelativeDownloadPath(savedInfo.relativePath, actualName)
            val actualFilePath = savedInfo.filePath?.takeIf { it.isNotBlank() }
                ?: runCatching {
                    @Suppress("DEPRECATION")
                    val root = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                    File(root, actualName).absolutePath
                }.getOrNull()

            DownloadSaveResult(
                status = DownloadSaveStatus.SAVED,
                uri = insertedUri.toString(),
                displayName = actualName,
                relativePath = actualRelativePath,
                filePath = actualFilePath,
            )
        } catch (error: CancellationException) {
            insertedUri?.let { runCatching { resolver.delete(it, null, null) } }
            throw error
        } catch (_: SecurityException) {
            insertedUri?.let { runCatching { resolver.delete(it, null, null) } }
            DownloadSaveResult(
                status = DownloadSaveStatus.PERMISSION_PERMANENTLY_DENIED,
                message = "系统拒绝写入下载目录，请在应用权限设置中检查存储权限",
            )
        } catch (_: Exception) {
            insertedUri?.let { runCatching { resolver.delete(it, null, null) } }
            DownloadSaveResult(
                status = DownloadSaveStatus.FAILED,
                message = "保存到下载目录失败，请检查存储空间后重试",
            )
        }
    }

    suspend fun saveToLegacyDownloadsDir(
        context: Context,
        source: File,
        displayName: String,
        rawMimeType: String,
    ): DownloadSaveResult = withContext(Dispatchers.IO) {
        var target: File? = null
        try {
            @Suppress("DEPRECATION")
            val downloadsRoot = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            if (!downloadsRoot.exists() && !downloadsRoot.mkdirs()) {
                return@withContext DownloadSaveResult(
                    status = DownloadSaveStatus.FAILED,
                    message = "无法创建系统下载目录 Download",
                )
            }
            val destination = nextUniqueFile(downloadsRoot, displayName)
            target = destination
            source.inputStream().use { input ->
                destination.outputStream().use { output ->
                    val buffer = ByteArray(65536)
                    var total = 0L
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= MAX_DOWNLOAD_FILE_BYTES)
                        output.write(buffer, 0, count)
                    }
                    output.flush()
                }
            }
            val scanMime = AllowedLocalFiles.resolveMimeType(rawMimeType, destination.name, source.name)
            MediaScannerConnection.scanFile(
                context,
                arrayOf(destination.absolutePath),
                arrayOf(scanMime),
                null,
            )
            DownloadSaveResult(
                status = DownloadSaveStatus.SAVED,
                uri = Uri.fromFile(destination).toString(),
                displayName = destination.name,
                relativePath = formatRelativeDownloadPath(Environment.DIRECTORY_DOWNLOADS, destination.name),
                filePath = destination.absolutePath,
            )
        } catch (error: CancellationException) {
            target?.let { runCatching { if (it.exists()) it.delete() } }
            throw error
        } catch (_: SecurityException) {
            target?.let { runCatching { if (it.exists()) it.delete() } }
            DownloadSaveResult(
                status = DownloadSaveStatus.PERMISSION_PERMANENTLY_DENIED,
                message = "存储权限不足，请前往系统设置开启",
            )
        } catch (_: Exception) {
            target?.let { runCatching { if (it.exists()) it.delete() } }
            DownloadSaveResult(
                status = DownloadSaveStatus.FAILED,
                message = "保存到下载目录失败，请检查存储空间后重试",
            )
        }
    }

    private data class SavedMetadata(
        val displayName: String? = null,
        val relativePath: String? = null,
        val filePath: String? = null,
    )

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun querySavedMetadata(context: Context, uri: Uri): SavedMetadata {
        return runCatching {
            @Suppress("DEPRECATION")
            val projection = arrayOf(
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.RELATIVE_PATH,
                MediaStore.MediaColumns.DATA,
            )
            context.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use SavedMetadata()
                val nameIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                val relIdx = cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                @Suppress("DEPRECATION")
                val dataIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                SavedMetadata(
                    displayName = if (nameIdx >= 0) cursor.getString(nameIdx) else null,
                    relativePath = if (relIdx >= 0) cursor.getString(relIdx) else null,
                    filePath = if (dataIdx >= 0) cursor.getString(dataIdx) else null,
                )
            } ?: SavedMetadata()
        }.getOrDefault(SavedMetadata())
    }

    private fun sanitizeBaseName(raw: String): String {
        return File(raw).name
            .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
            .trim()
            .trimStart('.')
    }

    private fun truncateUtf8(text: String, maxBytes: Int): String {
        val builder = StringBuilder()
        var usedBytes = 0
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            val charCount = Character.charCount(codePoint)
            val chunk = text.substring(index, index + charCount)
            val bytes = chunk.toByteArray(Charsets.UTF_8).size
            if (usedBytes + bytes > maxBytes) break
            builder.append(chunk)
            usedBytes += bytes
            index += charCount
        }
        return builder.toString().trim()
    }
}
