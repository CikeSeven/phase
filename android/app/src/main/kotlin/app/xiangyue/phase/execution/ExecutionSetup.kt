package app.xiangyue.phase.execution

import app.xiangyue.phase.workspace.UbuntuFilesystemLayout

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import app.xiangyue.phase.MainActivity
import app.xiangyue.phase.bridge.*
import app.xiangyue.phase.files.SkillDirectoryImporter
import app.xiangyue.phase.applications.ApplicationCatalog
import app.xiangyue.phase.applications.ApplicationCatalogUnavailable
import app.xiangyue.phase.applications.ApplicationCatalogRestricted
import app.xiangyue.phase.applications.ApplicationListPermission
import app.xiangyue.phase.applications.ApplicationListPermissionRequired
import kotlinx.coroutines.*
import java.lang.ref.WeakReference
import java.io.File
import java.util.UUID

/** User-driven setup only. Picker cancellation does not change the saved selection. */
class ExecutionSetup(private val context: Context,
    private val applications: ApplicationCatalog) : ExecutionSetupApi {
    private var activity = WeakReference<MainActivity>(null)
    private var pending: CompletableDeferred<Uri?>? = null
    private var pendingMultiple: CompletableDeferred<List<Uri>>? = null
    private var pendingCode = PICK_FILE
    private var persistSelection = true
    private var importId: String? = null
    private val skillImporter = SkillDirectoryImporter(context)

    fun attach(value: MainActivity) { activity = WeakReference(value) }
    fun detach(value: MainActivity) { if (activity.get() === value) activity.clear() }

    override suspend fun selectFile(directory: Boolean): FileGrant? = null

    private suspend fun pick(directory: Boolean, persist: Boolean, exportName: String? = null, exportMime: String? = null): Uri? {
        if (pending != null || pendingMultiple != null) throw FlutterError("unavailable", "已有文件选择器", null)
        val host = activity.get() ?: throw FlutterError("unavailable", "请返回相月", null)
        val result = CompletableDeferred<Uri?>()
        pending = result
        persistSelection = persist
        pendingCode = if (pendingCode == 65534) PICK_FILE else pendingCode + 1
        try {
            host.startActivityForResult(Intent(if (exportName != null) Intent.ACTION_CREATE_DOCUMENT else if (directory) Intent.ACTION_OPEN_DOCUMENT_TREE else Intent.ACTION_OPEN_DOCUMENT).apply {
                if (!directory) { type = exportMime ?: "*/*"; addCategory(Intent.CATEGORY_OPENABLE) }
                if (exportName != null) { putExtra(Intent.EXTRA_TITLE, exportName); addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION) }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                if (persist) addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }, pendingCode)
            return withTimeout(120000) { result.await() }
        } catch (error: FlutterError) { throw error }
        catch (_: Exception) { throw FlutterError("unavailable", "文件选择未完成", null) }
        finally { if (pending === result) pending = null }
    }

    private suspend fun pickMultipleOpenable(): List<Uri> {
        if (pending != null || pendingMultiple != null) throw FlutterError("unavailable", "已有文件选择器", null)
        val host = activity.get() ?: throw FlutterError("unavailable", "请返回相月", null)
        val result = CompletableDeferred<List<Uri>>()
        pendingMultiple = result
        persistSelection = false
        pendingCode = if (pendingCode == 65534) PICK_FILE else pendingCode + 1
        try {
            host.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    type = "*/*"
                    addCategory(Intent.CATEGORY_OPENABLE)
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                },
                pendingCode,
            )
            return withTimeout(300000) { result.await() }
        } catch (error: FlutterError) { throw error }
        catch (_: Exception) { throw FlutterError("unavailable", "文件选择未完成", null) }
        finally { if (pendingMultiple === result) pendingMultiple = null }
    }

    fun pickerResult(requestCode: Int, code: Int, data: Intent?) {
        if (requestCode != pendingCode) return
        val multi = pendingMultiple
        if (multi != null) {
            if (multi.isCompleted) return
            if (code != Activity.RESULT_OK || data == null) {
                multi.complete(emptyList())
                return
            }
            val uris = mutableListOf<Uri>()
            data.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i).uri?.let(uris::add)
                }
            }
            if (uris.isEmpty()) {
                data.data?.let(uris::add)
            }
            multi.complete(uris)
            return
        }
        val request = pending ?: return
        if (request.isCompleted) return
        if (code != Activity.RESULT_OK || data?.data == null) { request.complete(null); return }
        try {
            if (persistSelection) {
                val flags = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                context.contentResolver.takePersistableUriPermission(data.data!!, flags)
            }
            request.complete(data.data)
        } catch (_: Exception) { request.completeExceptionally(FlutterError("permissionRequired", "无法读取所选目录", null)) }
    }

    override suspend fun exportWorkspaceFile(path: String, name: String, mimeType: String): Boolean {
        val source = try {
            UbuntuFilesystemLayout.managedFile(File(context.noBackupFilesDir, "linux").canonicalFile, path)
        } catch (_: IllegalArgumentException) {
            throw FlutterError("invalidArguments", "会话文件路径无效", null)
        }
        return exportFile(path, source, name, mimeType, 64L * 1024 * 1024)
    }

    override suspend fun exportAttachment(path: String, name: String, mimeType: String): Boolean {
        val source = try {
            val privateRoot = File(context.getDir("flutter", Context.MODE_PRIVATE), "attachments").canonicalFile
            val sharedRoot = File(
                context.getExternalFilesDir(null) ?: File(context.noBackupFilesDir, "shared"),
                "shared",
            ).canonicalFile
            val candidate = File(path).canonicalFile
            val allowed = candidate.path.startsWith(privateRoot.path + File.separator) ||
                candidate.path.startsWith(sharedRoot.path + File.separator) ||
                (candidate.path.startsWith("/storage/") && candidate.isFile && candidate.canRead())
            require(allowed)
            candidate
        } catch (_: Exception) {
            throw FlutterError("invalidArguments", "附件路径无效", null)
        }
        return exportFile(path, source, name, mimeType, 256L * 1024 * 1024)
    }

    private suspend fun exportFile(path: String, source: File, name: String, mimeType: String, limit: Long): Boolean {
        if (!source.isFile || source.length() > limit)
            throw FlutterError("invalidArguments", "文件路径无效或超过 ${limit / (1024 * 1024)} MiB 导出上限", null)
        val uri = pick(directory = false, persist = false, exportName = File(name).name, exportMime = mimeType) ?: return false
        try {
            withContext(Dispatchers.IO) {
                // Recheck after the external picker; no large bytes cross Pigeon.
                check(File(path).canonicalPath == source.path && source.length() <= limit)
                source.inputStream().use { input ->
                    (context.contentResolver.openOutputStream(uri, "wt") ?: error("outputUnavailable")).use { output ->
                        val buffer = ByteArray(65536)
                        var total = 0L
                        while (true) {
                            ensureActive()
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            check(total <= limit)
                            output.write(buffer, 0, count)
                        }
                    }
                }
            }
            return true
        } catch (_: Exception) { throw FlutterError("exportFailed", "文件导出未完整保存，请检查目标位置后重试", null) }
    }

    override suspend fun importSkillDirectory(request: SkillDirectoryImport): SkillDirectoryCopy? {
        if (importId != null || pending != null) throw FlutterError("unavailable", "已有文件导入任务", null)
        importId = request.id
        skillImporter.begin(request.id)
        try {
            val uri = pick(directory = true, persist = false) ?: return null
            return skillImporter.copy(uri, request)
        } finally {
            skillImporter.finish(request.id)
            importId = null
        }
    }

    override fun cancelSkillImport(id: String) {
        if (id != importId) return
        skillImporter.cancel(id)
        pending?.takeUnless { it.isCompleted }?.complete(null)
    }

    override suspend fun fileGrants(): List<FileGrant> = emptyList()
    override fun releaseFileGrant(uri: String) {}

    override suspend fun installedApplications(): List<InstalledApplication> = try { applications.list() }
        catch (error: CancellationException) { throw error }
        catch (_: ApplicationListPermissionRequired) { throw FlutterError("applicationListPermissionRequired", "未授权获取应用列表", null) }
        catch (_: ApplicationCatalogRestricted) { throw FlutterError("applicationListRestricted", "应用列表访问受限", null) }
        catch (_: ApplicationCatalogUnavailable) { throw FlutterError("applicationListUnavailable", "系统未返回应用列表", null) }
        catch (_: Exception) { throw FlutterError("unavailable", "读取应用列表失败", null) }
    override fun openPermissionSettings(screen: PermissionScreen) {
        val host = activity.get() ?: throw FlutterError("unavailable", "请返回相月", null)
        if (screen == PermissionScreen.APPLICATIONS) {
            try { ApplicationListPermission(context).openSettings(host) }
            catch (_: Exception) { throw FlutterError("unavailable", "无法打开应用权限设置", null) }
            return
        }
        if (screen == PermissionScreen.ALL_FILES_ACCESS) {
            val intent = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:${context.packageName}"))
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
            }
            try {
                host.startActivity(intent)
            } catch (_: Exception) {
                try {
                    host.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                } catch (_: Exception) {
                    throw FlutterError("unavailable", "无法打开所有文件访问权限设置", null)
                }
            }
            return
        }
        if (screen == PermissionScreen.BATTERY_OPTIMIZATION) {
            if (!BackgroundKeepAliveSettings.openBatteryOptimization(host, context)) {
                throw FlutterError("unavailable", "无法打开电池优化设置", null)
            }
            return
        }
        if (screen == PermissionScreen.AUTO_START) {
            if (!BackgroundKeepAliveSettings.openAutoStart(host, context)) {
                throw FlutterError("unavailable", "无法打开后台保活设置", null)
            }
            return
        }
        if (screen == PermissionScreen.OVERLAY) {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${context.packageName}"))
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
            }
            try {
                host.startActivity(intent)
            } catch (_: Exception) {
                try {
                    host.startActivity(
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")),
                    )
                } catch (_: Exception) {
                    throw FlutterError("unavailable", "无法打开悬浮窗权限设置", null)
                }
            }
            return
        }
        val intent = if (screen == PermissionScreen.ACCESSIBILITY) Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
        else if (android.os.Build.VERSION.SDK_INT >= 26) Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
        try { host.startActivity(intent) } catch (_: Exception) { throw FlutterError("unavailable", "无法打开系统设置", null) }
    }

    override suspend fun pickSharedFiles(): List<PickedSharedFile> {
        val uris = pickMultipleOpenable()
        if (uris.isEmpty()) return emptyList()
        return withContext(Dispatchers.IO) {
            val sharedAttachmentsDir = File(
                File(
                    context.getExternalFilesDir(null) ?: File(context.noBackupFilesDir, "shared"),
                    "shared",
                ),
                "attachments",
            )
            val picked = mutableListOf<PickedSharedFile>()
            for (uri in uris) {
                val displayName = queryDisplayName(uri) ?: "file"
                val mimeType = resolveMimeType(uri, displayName)
                val directPath = resolveUriToFilePath(uri)
                    ?.let(::normalizeSharedCandidate)
                    ?.let { runCatching { File(it).canonicalFile }.getOrNull() }
                    ?.takeIf { it.path.startsWith("/storage/") && it.isFile && it.canRead() }
                if (directPath != null) {
                    picked.add(
                        PickedSharedFile(
                            name = displayName,
                            path = directPath.path,
                            mimeType = mimeType,
                            size = directPath.length(),
                        ),
                    )
                    continue
                }
                val id = UUID.randomUUID().toString().replace("-", "").take(16)
                val safeName = displayName.replace(Regex("[/\\\\\\u0000]"), "_").ifBlank { "file" }
                val targetDir = File(sharedAttachmentsDir, id).apply { mkdirs() }
                val targetFile = File(targetDir, safeName)
                var copied = 0L
                try {
                    val input = context.contentResolver.openInputStream(uri)
                        ?: throw FlutterError("unavailable", "无法读取所选文件：$displayName", null)
                    input.use { stream ->
                        targetFile.outputStream().use { out ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                ensureActive()
                                val count = stream.read(buffer)
                                if (count < 0) break
                                out.write(buffer, 0, count)
                                copied += count
                            }
                            out.flush()
                        }
                    }
                } catch (error: FlutterError) {
                    targetDir.deleteRecursively()
                    throw error
                } catch (_: Exception) {
                    targetDir.deleteRecursively()
                    throw FlutterError("unavailable", "复制所选文件失败：$displayName", null)
                }
                picked.add(
                    PickedSharedFile(
                        name = displayName,
                        path = targetFile.path,
                        mimeType = mimeType,
                        size = copied,
                    ),
                )
            }
            picked
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val value = cursor.getString(idx)
                        if (!value.isNullOrBlank()) return value
                    }
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
    }

    private fun resolveMimeType(uri: Uri, name: String): String {
        val fromResolver = runCatching { context.contentResolver.getType(uri) }.getOrNull()
        if (!fromResolver.isNullOrBlank() && fromResolver != "*/*") return fromResolver
        val ext = name.substringAfterLast('.', "").lowercase()
        if (ext.isNotEmpty()) {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.let { return it }
        }
        return "application/octet-stream"
    }

    override suspend fun resolveSharedFilePath(uri: String): String? = withContext(Dispatchers.IO) {
        val trimmed = uri.trim()
        if (trimmed.isEmpty()) return@withContext null
        val candidate = if (trimmed.startsWith("/")) {
            trimmed
        } else {
            resolveUriToFilePath(Uri.parse(trimmed))
        } ?: return@withContext null
        val normalized = normalizeSharedCandidate(candidate) ?: return@withContext null
        val file = runCatching { File(normalized).canonicalFile }.getOrNull() ?: return@withContext null
        if (file.path.startsWith("/storage/") && file.isFile && file.canRead()) {
            file.path
        } else {
            null
        }
    }

    private fun normalizeSharedCandidate(path: String): String? {
        @Suppress("DEPRECATION")
        val primaryRoot = Environment.getExternalStorageDirectory().absolutePath.trimEnd('/')
        return when {
            path == "/sdcard" -> primaryRoot
            path.startsWith("/sdcard/") -> primaryRoot + path.removePrefix("/sdcard")
            path == "/mnt/sdcard" -> primaryRoot
            path.startsWith("/mnt/sdcard/") -> primaryRoot + path.removePrefix("/mnt/sdcard")
            path.startsWith("/storage/") -> path
            else -> null
        }
    }

    private fun resolveUriToFilePath(uri: Uri): String? {
        if ("file".equals(uri.scheme, ignoreCase = true)) {
            return uri.path
        }
        if (!"content".equals(uri.scheme, ignoreCase = true)) {
            return null
        }
        if (DocumentsContract.isDocumentUri(context, uri)) {
            val docId = runCatching { DocumentsContract.getDocumentId(uri) }.getOrNull()
            when (uri.authority) {
                "com.android.externalstorage.documents" -> if (docId != null) {
                    val split = docId.split(":", limit = 2)
                    if (split.size == 2) {
                        val volume = split[0]
                        val rel = split[1].trimStart('/')
                        @Suppress("DEPRECATION")
                        val base = if ("primary".equals(volume, ignoreCase = true)) {
                            Environment.getExternalStorageDirectory().absolutePath
                        } else {
                            "/storage/$volume"
                        }
                        return if (rel.isEmpty()) base else "$base/$rel"
                    }
                }
                "com.android.providers.downloads.documents" -> if (docId != null) {
                    if (docId.startsWith("raw:")) {
                        return docId.removePrefix("raw:")
                    }
                    if (docId.startsWith("msf:")) {
                        val id = docId.removePrefix("msf:").toLongOrNull()
                        if (id != null) {
                            queryDataColumn(MediaStore.Files.getContentUri("external"), "_id=?", arrayOf(id.toString()))?.let { return it }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                queryDataColumn(MediaStore.Downloads.EXTERNAL_CONTENT_URI, "_id=?", arrayOf(id.toString()))?.let { return it }
                            }
                        }
                    }
                    val numericId = docId.toLongOrNull()
                    if (numericId != null) {
                        val downloadUris = listOf(
                            "content://downloads/public_downloads",
                            "content://downloads/my_downloads",
                            "content://downloads/all_downloads",
                        )
                        for (prefix in downloadUris) {
                            val contentUri = ContentUris.withAppendedId(Uri.parse(prefix), numericId)
                            queryDataColumn(contentUri, null, null)?.let { return it }
                        }
                    }
                }
                "com.android.providers.media.documents" -> if (docId != null) {
                    val split = docId.split(":", limit = 2)
                    if (split.size == 2) {
                        val contentUri = when (split[0]) {
                            "image" -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                            "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                            "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                            else -> MediaStore.Files.getContentUri("external")
                        }
                        queryDataColumn(contentUri, "_id=?", arrayOf(split[1]))?.let { return it }
                    }
                }
            }
        }
        return queryDataColumn(uri, null, null)
    }

    private fun queryDataColumn(uri: Uri, selection: String?, selectionArgs: Array<String>?): String? {
        return runCatching {
            @Suppress("DEPRECATION")
            val column = MediaStore.MediaColumns.DATA
            context.contentResolver.query(uri, arrayOf(column), selection, selectionArgs, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(column)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        }.getOrNull()
    }

    companion object { const val PICK_FILE = 7410 }
}
