package app.xiangyue.phase.files

import android.content.Context
import android.webkit.MimeTypeMap
import app.xiangyue.phase.workspace.UbuntuFilesystemLayout
import java.io.File

/**
 * 应用内允许读取/导出/播放/外部分享的本地文件边界校验。
 *
 * 仅开放：
 * 1. 应用私有附件目录（`app_flutter/attachments`）
 * 2. 跨端公共交换目录（`shared`）
 * 3. 应用临时缓存目录（`cacheDir`）
 * 4. 受管工作区与 Ubuntu rootfs（`no_backup/linux/environments/ubuntu/rootfs` 与 `staging/workspace-*`）
 * 5. Android 共享存储（`/storage/...`）中的可读普通文件
 *
 * 不开放应用数据库、SharedPreferences、Keystore 或其他敏感私有目录。
 */
object AllowedLocalFiles {
    fun resolve(context: Context, rawPath: String, includeCache: Boolean = true): File? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.contains('\u0000')) return null
        return try {
            val candidate = File(trimmed).canonicalFile
            if (!candidate.isFile || !candidate.canRead()) return null
            if (isAllowedFile(context, candidate, includeCache = includeCache)) {
                candidate
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun isAllowedFile(
        context: Context,
        candidate: File,
        includeCache: Boolean,
    ): Boolean {
        val path = candidate.path
        val privateAttachments = File(
            context.getDir("flutter", Context.MODE_PRIVATE),
            "attachments",
        ).canonicalFile
        if (isWithin(privateAttachments, path)) return true

        val sharedRoot = File(
            context.getExternalFilesDir(null) ?: File(context.noBackupFilesDir, "shared"),
            "shared",
        ).canonicalFile
        if (isWithin(sharedRoot, path)) return true

        if (includeCache && isWithin(context.cacheDir.canonicalFile, path)) {
            return true
        }

        val linuxRoot = File(context.noBackupFilesDir, "linux").canonicalFile
        val rootfs = UbuntuFilesystemLayout.rootfs(linuxRoot).canonicalFile
        if (isWithin(rootfs, path)) return true

        val managedWorkspace = runCatching {
            UbuntuFilesystemLayout.managedFile(linuxRoot, path)
        }.getOrNull()
        if (managedWorkspace != null) return true

        if (path.startsWith("/storage/")) return true
        return false
    }

    private fun isWithin(root: File, canonicalPath: String): Boolean {
        val prefix = root.path.trimEnd(File.separatorChar) + File.separator
        return canonicalPath.startsWith(prefix)
    }

    fun resolveMimeType(rawMime: String?, name: String, fallbackFileName: String): String {
        val clean = rawMime?.trim()?.lowercase().orEmpty()
        if (clean.isNotEmpty() && clean != "application/octet-stream" && clean != "*/*") {
            return clean
        }
        val ext = File(name).extension.ifEmpty { File(fallbackFileName).extension }.lowercase()
        if (ext.isNotEmpty()) {
            when (ext) {
                "mp4", "m4v" -> return "video/mp4"
                "mov" -> return "video/quicktime"
                "webm" -> return "video/webm"
                "mkv" -> return "video/x-matroska"
                "avi" -> return "video/x-msvideo"
                "3gp" -> return "video/3gpp"
                "ts", "m2ts" -> return "video/mp2t"
                "flv" -> return "video/x-flv"
                "wmv" -> return "video/x-ms-wmv"
                "png" -> return "image/png"
                "jpg", "jpeg" -> return "image/jpeg"
                "webp" -> return "image/webp"
                "gif" -> return "image/gif"
                "svg" -> return "image/svg+xml"
                "heic" -> return "image/heic"
                "heif" -> return "image/heif"
                "avif" -> return "image/avif"
                "zip" -> return "application/zip"
                "7z" -> return "application/x-7z-compressed"
                "rar" -> return "application/vnd.rar"
                "tar" -> return "application/x-tar"
                "gz" -> return "application/gzip"
                "pdf" -> return "application/pdf"
                "apk" -> return "application/vnd.android.package-archive"
                "mp3" -> return "audio/mpeg"
                "wav" -> return "audio/wav"
                "m4a" -> return "audio/mp4"
                "flac" -> return "audio/flac"
                "ogg", "opus" -> return "audio/ogg"
                "aac" -> return "audio/aac"
                "md", "markdown" -> return "text/markdown"
                "json" -> return "application/json"
            }
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.let { return it }
        }
        return clean.ifEmpty { "application/octet-stream" }
    }
}
