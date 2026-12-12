package app.xiangyue.phase.files

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * 面向外部应用的短生命周期只读文件 ContentProvider。
 *
 * 职责边界：
 * - 输入：由应用内部校验通过后调用 [grant] 登记的本地文件句柄；
 * - 输出：向系统 `ACTION_VIEW` 选择器选中的外部应用提供只读 `ParcelFileDescriptor` 与文件名/大小查询；
 * - 副作用：仅在内存中维护有界随机 Token 授权表（上限 64 条、有效期 30 分钟），不暴露真实文件路径，不支持写入。
 */
class PhaseExternalFileProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val grant = lookupGrant(uri) ?: return null
        val columns = projection ?: DEFAULT_COLUMNS
        val cols = ArrayList<String>(columns.size)
        val values = ArrayList<Any?>(columns.size)
        for (col in columns) {
            when (col) {
                OpenableColumns.DISPLAY_NAME -> {
                    cols.add(col)
                    values.add(grant.displayName)
                }
                OpenableColumns.SIZE -> {
                    cols.add(col)
                    values.add(grant.file.length())
                }
            }
        }
        return MatrixCursor(cols.toTypedArray(), 1).apply {
            addRow(values.toTypedArray())
        }
    }

    override fun getType(uri: Uri): String? = lookupGrant(uri)?.mimeType

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") {
            throw SecurityException("External file grants are read-only")
        }
        val grant = lookupGrant(uri)
            ?: throw FileNotFoundException("Granted file not found or expired")
        if (!grant.file.isFile || !grant.file.canRead()) {
            throw FileNotFoundException("Underlying file is no longer available")
        }
        return ParcelFileDescriptor.open(grant.file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("Read-only provider")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Read-only provider")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("Read-only provider")

    private fun lookupGrant(uri: Uri): GrantedFile? {
        val segments = uri.pathSegments
        if (segments.size < 2 || segments[0] != PATH_PREFIX) return null
        val token = segments[1]
        val grant = grants[token] ?: return null
        val now = System.currentTimeMillis()
        if (now > grant.expiresAtMs) {
            grants.remove(token, grant)
            return null
        }
        return grant
    }

    companion object {
        private const val PATH_PREFIX = "files"
        private const val MAX_GRANTS = 64
        private const val GRANT_TTL_MS = 30L * 60L * 1000L
        private val DEFAULT_COLUMNS = arrayOf(
            OpenableColumns.DISPLAY_NAME,
            OpenableColumns.SIZE,
        )

        private data class GrantedFile(
            val file: File,
            val displayName: String,
            val mimeType: String,
            val createdAtMs: Long,
            val expiresAtMs: Long,
        )

        private val grants = ConcurrentHashMap<String, GrantedFile>()

        fun authority(context: Context): String = "${context.packageName}.file_share"

        fun grant(
            context: Context,
            file: File,
            displayName: String,
            mimeType: String,
        ): Uri {
            val now = System.currentTimeMillis()
            prune(now)
            val token = UUID.randomUUID().toString().replace("-", "")
            val safeName = sanitizeDisplayName(displayName.ifBlank { file.name })
            grants[token] = GrantedFile(
                file = file,
                displayName = safeName,
                mimeType = mimeType,
                createdAtMs = now,
                expiresAtMs = now + GRANT_TTL_MS,
            )
            return Uri.Builder()
                .scheme("content")
                .authority(authority(context))
                .appendPath(PATH_PREFIX)
                .appendPath(token)
                .appendPath(safeName)
                .build()
        }

        private fun sanitizeDisplayName(raw: String): String {
            val base = File(raw).name
                .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
                .trim()
                .trimStart('.')
            return base.take(120).ifEmpty { "file" }
        }

        private fun prune(now: Long) {
            val iter = grants.entries.iterator()
            while (iter.hasNext()) {
                val entry = iter.next()
                if (now > entry.value.expiresAtMs) {
                    iter.remove()
                }
            }
            if (grants.size >= MAX_GRANTS) {
                val oldest = grants.entries
                    .sortedBy { it.value.createdAtMs }
                    .take(grants.size - MAX_GRANTS + 1)
                for (entry in oldest) {
                    grants.remove(entry.key, entry.value)
                }
            }
        }
    }
}
