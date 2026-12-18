package app.xiangyue.phase.execution

import app.xiangyue.phase.workspace.UbuntuFilesystemLayout

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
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
import app.xiangyue.phase.files.AllowedLocalFiles
import app.xiangyue.phase.files.DownloadFileSaver
import app.xiangyue.phase.files.PhaseExternalFileProvider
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
class ExecutionSetup(
    private val context: Context,
    private val applications: ApplicationCatalog,
    private val notifications: MessageNotificationCenter,
    private val onCapabilitiesChanged: () -> Unit,
) : ExecutionSetupApi {
    private var activity = WeakReference<MainActivity>(null)
    private var pending: CompletableDeferred<Uri?>? = null
    private var pendingMultiple: CompletableDeferred<List<Uri>>? = null
    private var pendingCode = PICK_FILE
    private var pendingStoragePermission: CompletableDeferred<Boolean>? = null
    private var pendingStoragePermissionCode = REQUEST_GALLERY_WRITE_PERMISSION
    private var importId: String? = null
    private val skillImporter = SkillDirectoryImporter(context)

    fun attach(value: MainActivity) { activity = WeakReference(value) }
    fun detach(value: MainActivity) { if (activity.get() === value) activity.clear() }

    private suspend fun pick(directory: Boolean, exportName: String? = null, exportMime: String? = null): Uri? {
        if (pending != null || pendingMultiple != null) throw FlutterError("unavailable", "已有文件选择器", null)
        val host = activity.get() ?: throw FlutterError("unavailable", "请返回相月", null)
        val result = CompletableDeferred<Uri?>()
        pending = result
        pendingCode = if (pendingCode == 65534) PICK_FILE else pendingCode + 1
        try {
            host.startActivityForResult(Intent(if (exportName != null) Intent.ACTION_CREATE_DOCUMENT else if (directory) Intent.ACTION_OPEN_DOCUMENT_TREE else Intent.ACTION_OPEN_DOCUMENT).apply {
                if (!directory) { type = exportMime ?: "*/*"; addCategory(Intent.CATEGORY_OPENABLE) }
                if (exportName != null) { putExtra(Intent.EXTRA_TITLE, exportName); addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION) }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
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
        request.complete(data.data)
    }

    fun permissionResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == MessageNotificationCenter.REQUEST_NOTIFICATION_PERMISSION ||
            requestCode == MessageNotificationCenter.REQUEST_STARTUP_PERMISSIONS ||
            permissions.contains(Manifest.permission.POST_NOTIFICATIONS)) {
            onCapabilitiesChanged()
        }
        if (requestCode != pendingStoragePermissionCode) return
        val pendingPerm = pendingStoragePermission ?: return
        if (pendingPerm.isCompleted) return
        val index = permissions.indexOf(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        val granted = index >= 0 &&
            index < grantResults.size &&
            grantResults[index] == PackageManager.PERMISSION_GRANTED
        pendingPerm.complete(granted)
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
        val source = AllowedLocalFiles.resolve(context, path, includeCache = false)
            ?: throw FlutterError("invalidArguments", "附件路径无效", null)
        return exportFile(path, source, name, mimeType, MAX_ATTACHMENT_EXPORT_BYTES)
    }

    override suspend fun saveImageToGallery(
        path: String,
        name: String,
        mimeType: String,
    ): GallerySaveResult {
        val source = resolveAllowedGallerySource(path)
            ?: return GallerySaveResult(
                status = GallerySaveStatus.INVALID_IMAGE,
                message = "图片文件暂不可用或超过 64 MiB 上限",
            )
        val safeMime = normalizeGalleryMimeType(mimeType, name, source.name)
        val safeName = normalizeGalleryFileName(name, safeMime)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return saveImageViaMediaStore(source, safeName, safeMime)
        }

        // Android 9 及以下写入公共 Pictures 目录前需动态检查并申请 WRITE_EXTERNAL_STORAGE。
        val permCheck = ensureLegacyWriteStoragePermission().toGalleryFailure()
        if (permCheck != null) return permCheck
        return saveImageToLegacyPicturesDir(source, safeName, safeMime)
    }

    override suspend fun saveFileToDownloads(
        path: String,
        name: String,
        mimeType: String,
    ): DownloadSaveResult {
        val source = withContext(Dispatchers.IO) {
            resolveAllowedDownloadSource(path)
        } ?: return DownloadSaveResult(
            status = DownloadSaveStatus.INVALID_FILE,
            message = "导出文件暂不可用或超过 128 MiB 上限",
        )
        val safeName = DownloadFileSaver.normalizeFileName(name, source.name)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return DownloadFileSaver.saveViaMediaStore(context, source, safeName, mimeType)
        }

        // Android 9 及以下写入公共 Download 目录前需动态检查并申请 WRITE_EXTERNAL_STORAGE。
        val permCheck = ensureLegacyWriteStoragePermission().toDownloadFailure()
        if (permCheck != null) return permCheck
        return DownloadFileSaver.saveToLegacyDownloadsDir(context, source, safeName, mimeType)
    }

    override suspend fun openFileExternally(
        path: String,
        name: String,
        mimeType: String,
    ): ExternalOpenResult {
        val host = activity.get()
            ?: return ExternalOpenResult(
                status = ExternalOpenStatus.FAILED,
                message = "请返回相月后重试打开文件",
            )
        val raw = File(path.trim())
        if (path.trim().isEmpty() || !raw.exists()) {
            return ExternalOpenResult(
                status = ExternalOpenStatus.FILE_NOT_FOUND,
                message = "文件已不存在，可能已被移动或删除",
            )
        }
        val source = withContext(Dispatchers.IO) {
            AllowedLocalFiles.resolve(context, path, includeCache = true)
        } ?: return ExternalOpenResult(
            status = ExternalOpenStatus.INVALID_PATH,
            message = "文件不在允许外部打开的目录内",
        )
        val displayName = name.trim().ifEmpty { source.name }
        val resolvedMime = AllowedLocalFiles.resolveMimeType(mimeType, displayName, source.name)
        val contentUri = PhaseExternalFileProvider.grant(
            context = context,
            file = source,
            displayName = displayName,
            mimeType = resolvedMime,
        )

        fun launchWithMime(targetMime: String): Boolean {
            val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, targetMime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                clipData = ClipData.newRawUri(displayName, contentUri)
            }
            val chooser = Intent.createChooser(viewIntent, "用其他应用打开").apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            host.startActivity(chooser)
            return true
        }

        return try {
            launchWithMime(resolvedMime)
            ExternalOpenResult(status = ExternalOpenStatus.OPENED)
        } catch (_: ActivityNotFoundException) {
            if (resolvedMime != "*/*") {
                try {
                    launchWithMime("*/*")
                    return ExternalOpenResult(status = ExternalOpenStatus.OPENED)
                } catch (_: ActivityNotFoundException) {
                    return ExternalOpenResult(
                        status = ExternalOpenStatus.NO_APP_FOUND,
                        message = "未找到可打开此文件的应用",
                    )
                } catch (_: Exception) {
                    return ExternalOpenResult(
                        status = ExternalOpenStatus.FAILED,
                        message = "调用系统打开方式失败",
                    )
                }
            }
            ExternalOpenResult(
                status = ExternalOpenStatus.NO_APP_FOUND,
                message = "未找到可打开此文件的应用",
            )
        } catch (_: Exception) {
            ExternalOpenResult(
                status = ExternalOpenStatus.FAILED,
                message = "调用系统打开方式失败",
            )
        }
    }

    private fun resolveAllowedGallerySource(path: String): File? {
        val candidate = AllowedLocalFiles.resolve(context, path, includeCache = true) ?: return null
        val size = candidate.length()
        if (size <= 0L || size > MAX_GALLERY_IMAGE_BYTES) return null
        return candidate
    }

    private fun resolveAllowedDownloadSource(path: String): File? {
        val candidate = AllowedLocalFiles.resolve(context, path, includeCache = true) ?: return null
        val size = candidate.length()
        if (size < 0L || size > DownloadFileSaver.MAX_DOWNLOAD_FILE_BYTES) return null
        return candidate
    }

    private fun normalizeGalleryMimeType(rawMime: String, name: String, fallbackName: String): String {
        val lower = rawMime.trim().lowercase()
        val mapped = when (lower) {
            "image/jpg" -> "image/jpeg"
            "image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp", "image/heic", "image/heif", "image/avif" -> lower
            else -> null
        }
        if (mapped != null) return mapped
        val ext = File(name).extension.ifEmpty { File(fallbackName).extension }.lowercase()
        return when (ext) {
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            "bmp" -> "image/bmp"
            "heic" -> "image/heic"
            "heif" -> "image/heif"
            "avif" -> "image/avif"
            else -> "image/png"
        }
    }

    private fun extensionForGalleryMime(mimeType: String): String = when (mimeType) {
        "image/jpeg" -> "jpg"
        "image/webp" -> "webp"
        "image/gif" -> "gif"
        "image/bmp" -> "bmp"
        "image/heic" -> "heic"
        "image/heif" -> "heif"
        "image/avif" -> "avif"
        else -> "png"
    }

    private fun normalizeGalleryFileName(rawName: String, mimeType: String): String {
        val baseOnly = File(rawName).name
            .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
            .trim()
            .trimStart('.')
        val ext = extensionForGalleryMime(mimeType)
        val stem = if (baseOnly.isEmpty()) "phase_image_${System.currentTimeMillis()}" else {
            val dot = baseOnly.lastIndexOf('.')
            if (dot > 0) baseOnly.substring(0, dot) else baseOnly
        }
        val cleanStem = stem.take(80).ifEmpty { "phase_image_${System.currentTimeMillis()}" }
        return "$cleanStem.$ext"
    }

    private suspend fun saveImageViaMediaStore(
        source: File,
        displayName: String,
        mimeType: String,
    ): GallerySaveResult = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
            put(MediaStore.Images.Media.MIME_TYPE, mimeType)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/Phase")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }
        var insertedUri: Uri? = null
        try {
            insertedUri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: return@withContext GallerySaveResult(
                    status = GallerySaveStatus.FAILED,
                    message = "无法在系统相册中创建图片记录",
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
                        check(total <= MAX_GALLERY_IMAGE_BYTES)
                        output.write(buffer, 0, count)
                    }
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val ready = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
                resolver.update(insertedUri, ready, null, null)
            }
            GallerySaveResult(
                status = GallerySaveStatus.SAVED,
                uri = insertedUri.toString(),
                displayName = displayName,
            )
        } catch (error: CancellationException) {
            insertedUri?.let { runCatching { resolver.delete(it, null, null) } }
            throw error
        } catch (_: SecurityException) {
            insertedUri?.let { runCatching { resolver.delete(it, null, null) } }
            GallerySaveResult(
                status = GallerySaveStatus.PERMISSION_PERMANENTLY_DENIED,
                message = "系统拒绝写入相册，请在应用权限设置中开启存储/相册权限",
            )
        } catch (_: Exception) {
            insertedUri?.let { runCatching { resolver.delete(it, null, null) } }
            GallerySaveResult(
                status = GallerySaveStatus.FAILED,
                message = "保存到相册失败，请检查存储空间后重试",
            )
        }
    }

    private enum class LegacyWritePermissionOutcome {
        GRANTED,
        BUSY,
        NO_ACTIVITY,
        DENIED,
        PERMANENTLY_DENIED,
        INTERRUPTED,
    }

    private fun LegacyWritePermissionOutcome.toGalleryFailure(): GallerySaveResult? = when (this) {
        LegacyWritePermissionOutcome.GRANTED -> null
        LegacyWritePermissionOutcome.BUSY -> GallerySaveResult(
            status = GallerySaveStatus.FAILED,
            message = "正在等待权限确认，请稍候",
        )
        LegacyWritePermissionOutcome.NO_ACTIVITY -> GallerySaveResult(
            status = GallerySaveStatus.FAILED,
            message = "请返回相月后重试保存图片",
        )
        LegacyWritePermissionOutcome.DENIED -> GallerySaveResult(
            status = GallerySaveStatus.PERMISSION_DENIED,
            message = "需要存储权限才能将图片保存到系统相册",
        )
        LegacyWritePermissionOutcome.PERMANENTLY_DENIED -> GallerySaveResult(
            status = GallerySaveStatus.PERMISSION_PERMANENTLY_DENIED,
            message = "存储权限已被设为不再询问，请前往系统设置开启",
        )
        LegacyWritePermissionOutcome.INTERRUPTED -> GallerySaveResult(
            status = GallerySaveStatus.PERMISSION_DENIED,
            message = "权限申请未完成，请重试",
        )
    }

    private fun LegacyWritePermissionOutcome.toDownloadFailure(): DownloadSaveResult? = when (this) {
        LegacyWritePermissionOutcome.GRANTED -> null
        LegacyWritePermissionOutcome.BUSY -> DownloadSaveResult(
            status = DownloadSaveStatus.FAILED,
            message = "正在等待权限确认，请稍候",
        )
        LegacyWritePermissionOutcome.NO_ACTIVITY -> DownloadSaveResult(
            status = DownloadSaveStatus.FAILED,
            message = "请返回相月后重试导出",
        )
        LegacyWritePermissionOutcome.DENIED -> DownloadSaveResult(
            status = DownloadSaveStatus.PERMISSION_DENIED,
            message = "需要存储权限才能将文件导出到下载文件夹",
        )
        LegacyWritePermissionOutcome.PERMANENTLY_DENIED -> DownloadSaveResult(
            status = DownloadSaveStatus.PERMISSION_PERMANENTLY_DENIED,
            message = "存储权限已被设为不再询问，请前往系统设置开启",
        )
        LegacyWritePermissionOutcome.INTERRUPTED -> DownloadSaveResult(
            status = DownloadSaveStatus.PERMISSION_DENIED,
            message = "权限申请未完成，请重试",
        )
    }

    private suspend fun ensureLegacyWriteStoragePermission(): LegacyWritePermissionOutcome {
        if (context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return LegacyWritePermissionOutcome.GRANTED
        }
        if (pendingStoragePermission != null) {
            return LegacyWritePermissionOutcome.BUSY
        }
        val host = activity.get() ?: return LegacyWritePermissionOutcome.NO_ACTIVITY
        val deferred = CompletableDeferred<Boolean>()
        pendingStoragePermission = deferred
        pendingStoragePermissionCode =
            if (pendingStoragePermissionCode == 65530) REQUEST_GALLERY_WRITE_PERMISSION
            else pendingStoragePermissionCode + 1
        try {
            withContext(Dispatchers.Main.immediate) {
                host.requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    pendingStoragePermissionCode,
                )
            }
            val granted = withTimeout(120000) { deferred.await() }
            if (granted) return LegacyWritePermissionOutcome.GRANTED
            val canAskAgain = withContext(Dispatchers.Main.immediate) {
                host.shouldShowRequestPermissionRationale(Manifest.permission.WRITE_EXTERNAL_STORAGE)
            }
            return if (canAskAgain) {
                LegacyWritePermissionOutcome.DENIED
            } else {
                LegacyWritePermissionOutcome.PERMANENTLY_DENIED
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            return LegacyWritePermissionOutcome.INTERRUPTED
        } finally {
            if (pendingStoragePermission === deferred) {
                pendingStoragePermission = null
            }
        }
    }

    private suspend fun saveImageToLegacyPicturesDir(
        source: File,
        displayName: String,
        mimeType: String,
    ): GallerySaveResult = withContext(Dispatchers.IO) {
        try {
            @Suppress("DEPRECATION")
            val picturesRoot = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            val dir = File(picturesRoot, "Phase")
            if (!dir.exists() && !dir.mkdirs()) {
                return@withContext GallerySaveResult(
                    status = GallerySaveStatus.FAILED,
                    message = "无法创建相册目录 Pictures/Phase",
                )
            }
            var target = File(dir, displayName)
            if (target.exists()) {
                val dot = displayName.lastIndexOf('.')
                val stem = if (dot > 0) displayName.substring(0, dot) else displayName
                val ext = if (dot > 0) displayName.substring(dot) else ""
                var seq = 1
                while (target.exists() && seq < 1000) {
                    target = File(dir, "${stem}_$seq$ext")
                    seq += 1
                }
            }
            source.inputStream().use { input ->
                target.outputStream().use { output ->
                    val buffer = ByteArray(65536)
                    var total = 0L
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= MAX_GALLERY_IMAGE_BYTES)
                        output.write(buffer, 0, count)
                    }
                }
            }
            MediaScannerConnection.scanFile(
                context,
                arrayOf(target.absolutePath),
                arrayOf(mimeType),
                null,
            )
            GallerySaveResult(
                status = GallerySaveStatus.SAVED,
                uri = Uri.fromFile(target).toString(),
                displayName = target.name,
            )
        } catch (error: CancellationException) {
            throw error
        } catch (_: SecurityException) {
            GallerySaveResult(
                status = GallerySaveStatus.PERMISSION_PERMANENTLY_DENIED,
                message = "存储权限不足，请前往系统设置开启",
            )
        } catch (_: Exception) {
            GallerySaveResult(
                status = GallerySaveStatus.FAILED,
                message = "保存到相册失败，请检查存储空间后重试",
            )
        }
    }

    private suspend fun exportFile(path: String, source: File, name: String, mimeType: String, limit: Long): Boolean {
        if (!source.isFile || source.length() > limit)
            throw FlutterError("invalidArguments", "文件路径无效或超过 ${limit / (1024 * 1024)} MiB 导出上限", null)
        val uri = pick(directory = false, exportName = File(name).name, exportMime = mimeType) ?: return false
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
            val uri = pick(directory = true) ?: return null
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

    override suspend fun installedApplications(): List<InstalledApplication> = try { applications.list() }
        catch (error: CancellationException) { throw error }
        catch (_: ApplicationListPermissionRequired) { throw FlutterError("applicationListPermissionRequired", "未授权获取应用列表", null) }
        catch (_: ApplicationCatalogRestricted) { throw FlutterError("applicationListRestricted", "应用列表访问受限", null) }
        catch (_: ApplicationCatalogUnavailable) { throw FlutterError("applicationListUnavailable", "系统未返回应用列表", null) }
        catch (_: Exception) { throw FlutterError("unavailable", "读取应用列表失败", null) }
    override fun openPermissionSettings(screen: PermissionScreen) {
        val host = activity.get() ?: throw FlutterError("unavailable", "请返回相月", null)
        if (screen == PermissionScreen.APP_SETTINGS) {
            try {
                host.startActivity(
                    Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${context.packageName}"),
                    ),
                )
            } catch (_: Exception) {
                throw FlutterError("unavailable", "无法打开应用权限设置", null)
            }
            return
        }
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
        if (screen == PermissionScreen.LIVE_UPDATES) {
            val intent = if (Build.VERSION.SDK_INT >= 36) {
                Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
            }
            try {
                host.startActivity(intent)
            } catch (_: Exception) {
                val fallback = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                } else {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
                }
                try {
                    host.startActivity(fallback)
                } catch (_: Exception) {
                    throw FlutterError("unavailable", "无法打开系统通知设置", null)
                }
            }
            return
        }
        if (screen == PermissionScreen.NOTIFICATIONS &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            notifications.canRequestInSettings(host)) {
            notifications.markPostNotificationsRequested()
            host.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                MessageNotificationCenter.REQUEST_NOTIFICATION_PERMISSION,
            )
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

    companion object {
        const val PICK_FILE = 7410
        const val REQUEST_GALLERY_WRITE_PERMISSION = 7420
        const val MAX_GALLERY_IMAGE_BYTES = 64L * 1024 * 1024
        const val MAX_ATTACHMENT_EXPORT_BYTES = 1024L * 1024 * 1024
    }
}
